package com.bbflight.background_downloader;

import java.io.*;
import java.nio.channels.*;
import java.util.*;

/** One worker, one writer, no durable checkpoint. All source chunks remain authoritative. */
final class SettledRangeStage implements Closeable {
    interface Continue { boolean allowed(); }
    static final class Part {
        final File file;
        final long start, end;
        Part(File file, long start, long end) { this.file = file; this.start = start; this.end = end; }
        long length() { return end - start + 1; }
    }

    private final File ownerDir;
    private final long total;
    private final List<Part> parts;
    private final byte[] buffer = new byte[128 * 1024];
    private final Map<Long, Long> copied = new HashMap<>();
    private RandomAccessFile writer;
    private FileLock lease;
    private File file;
    private boolean disabled;
    private long stagedBytes;
    // Serialize the short create/lease/cleanup transaction across isolates and OS processes.
    private static final Set<File> LIVE = Collections.synchronizedSet(new HashSet<>());
    private static final Object GATE = new Object();

    SettledRangeStage(File privateCache, List<Part> layout, long total) throws IOException {
        this.ownerDir = new File(privateCache, "bd-settled-v1");
        this.total = total;
        this.parts = new ArrayList<>(layout);
        Collections.sort(this.parts, (a,b) -> Long.compare(a.start,b.start));
        long next = 0;
        Set<File> sources = new HashSet<>();
        for (Part p : this.parts) {
            if (p.start != next || p.end < next || p.end == Long.MAX_VALUE ||
                    !sources.add(p.file.getCanonicalFile())) throw new IOException("Invalid chunk layout");
            next = p.end + 1;
        }
        if (next != total || total <= 0) throw new IOException("Incomplete chunk layout");
    }

    private static void sweep(File dir) {
        File[] items = dir.listFiles((d, n) -> n.startsWith("range-") && n.endsWith(".stage"));
        if (items == null) return;
        for (File old : items) {
            if (LIVE.contains(old)) continue; // Closing another descriptor can release process locks on Linux.
            try (RandomAccessFile other = new RandomAccessFile(old, "rw")) {
                try (FileLock lock = other.getChannel().tryLock()) {
                    if (lock != null) old.delete();
                }
            } catch (IOException | OverlappingFileLockException ignored) {
                // In use by another process or worker. It owns this file.
            }
        }
    }

    private void openStage(long nativeRemaining) throws IOException {
        synchronized (GATE) {
            if (!ownerDir.isDirectory() && !ownerDir.mkdirs() && !ownerDir.isDirectory())
                throw new IOException("Cannot create private stage directory");
            try (RandomAccessFile guard = new RandomAccessFile(new File(ownerDir, ".gate"), "rw");
                 FileLock gate = guard.getChannel().lock()) {
                sweep(ownerDir);
                // Keep room for the original transfer. Never allocate/truncate to the final size here.
                if (!hasRoom(ownerDir.getUsableSpace(), total, stagedBytes, nativeRemaining))
                    throw new IOException("Insufficient space for optimistic assembly");
                file = File.createTempFile("range-", ".stage", ownerDir);
                writer = new RandomAccessFile(file, "rw");
                lease = writer.getChannel().lock();
                LIVE.add(file);
            }
        }
    }

    static boolean hasRoom(long free, long total, long staged, long nativeRemaining) {
        final long reserve = 8L * 1024 * 1024;
        if (free < reserve || total < 0 || staged < 0 || staged > total || nativeRemaining < 0) return false;
        long room = free - reserve;
        if (nativeRemaining > room) return false;
        return total - staged <= room - nativeRemaining; // overflow-safe, including near Long.MAX_VALUE
    }

    /** Copies only after the owner's complete callback, never deletes or truncates the source. */
    void offer(Part p, long nativeRemaining, Continue active) {
        if (disabled || !active.allowed()) return;
        Long stamp = copied.get(p.start);
        try {
            if (writer == null) openStage(nativeRemaining);
            else if (!hasRoom(ownerDir.getUsableSpace(), total, stagedBytes, nativeRemaining))
                throw new IOException("Preserve space for outstanding native ranges");
            if (stamp != null && stamp == p.file.lastModified() && p.file.length() == p.length()) return;
            long before = p.file.lastModified();
            writer.seek(p.start);
            copy(p, writer::write, active);
            if (p.file.lastModified() != before) throw new IOException("Settled chunk changed");
            if (copied.put(p.start, before) == null) stagedBytes += p.length();
        } catch (IOException | RuntimeException e) {
            close(); // Scratch failure never changes child state or byte evidence.
        }
    }

    File finish(Continue active) throws IOException {
        if (disabled || writer == null) return null;
        for (Part p : parts) {
            offer(p, 0, active);
            if (disabled || !active.allowed()) return null;
        }
        if (copied.size() != parts.size() || writer.length() != total)
            throw new IOException("Incomplete staged ranges");
        writer.getFD().sync();
        return file;
    }

    interface Sink { void write(byte[] bytes, int off, int len) throws IOException; }
    void copyOriginals(Sink sink, Continue active) throws IOException {
        for (Part p : parts) copy(p, sink, active);
    }

    private void copy(Part p, Sink sink, Continue active) throws IOException {
        if (!p.file.isFile() || p.file.length() != p.length()) throw new IOException("Wrong chunk size");
        try (FileInputStream in = new FileInputStream(p.file)) {
            long left = p.length();
            while (left > 0) {
                if (!active.allowed()) throw new InterruptedIOException("Assembly interrupted");
                int n = in.read(buffer, 0, (int)Math.min(left, buffer.length));
                if (n <= 0) throw new EOFException("Truncated chunk");
                sink.write(buffer, 0, n);
                left -= n;
            }
            if (in.read() != -1) throw new IOException("Oversized chunk");
        }
    }

    @Override public void close() {
        disabled = true;
        // Unlink only our private unique scratch file before releasing its lease. A sweeper
        // that listed it beforehand can at most open and delete an empty non-authoritative file.
        if (file != null) file.delete();
        try { if (lease != null) lease.release(); } catch (IOException ignored) {}
        try { if (writer != null) writer.close(); } catch (IOException ignored) {}
        if (file != null) LIVE.remove(file);
        file = null; writer = null; lease = null;
    }
}
