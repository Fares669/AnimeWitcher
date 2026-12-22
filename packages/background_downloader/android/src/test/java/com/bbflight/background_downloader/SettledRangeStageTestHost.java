package com.bbflight.background_downloader;
import java.io.*;
import java.nio.file.*;
import java.util.*;
public class SettledRangeStageTestHost {
    static int checks;
    static void ok(boolean v) { if (!v) throw new AssertionError("case "+checks); checks++; }
    static void rejects(Checked op) throws Exception { try { op.run(); } catch(IOException expected) { checks++; return; } throw new AssertionError(); }
    interface Checked { void run() throws Exception; }
    public static void main(String[] args) throws Exception {
        File root=Files.createTempDirectory("android-range-test").toFile();
        File a=new File(root,"a"), b=new File(root,"b"), c=new File(root,"c");
        byte[] left=new byte[128*1024+15]; new Random(715).nextBytes(left);
        Files.write(a.toPath(),left); Files.write(b.toPath(),new byte[]{7,13,28}); Files.write(c.toPath(),new byte[]{40,72});
        final int n=left.length, total=n+5;
        SettledRangeStage.Part A=new SettledRangeStage.Part(a,0,n-1), B=new SettledRangeStage.Part(b,n,n+2), C=new SettledRangeStage.Part(c,n+3,n+4);
        var parts=List.of(C,B,A); byte[] want=new byte[total];
        System.arraycopy(left,0,want,0,n); System.arraycopy(new byte[]{7,13,28,40,72},0,want,n,5);
        var cache=new File(root,"bd-settled-v1");
        try (var stage=new SettledRangeStage(root,parts,total); var concurrent=new SettledRangeStage(root,parts,total)) {
            stage.offer(C,0,()->true);
            File[] files=cache.listFiles((d,k)->k.endsWith(".stage")); ok(files!=null && files.length==1);
            try(var read=new RandomAccessFile(files[0],"r")){read.seek(C.start); ok(read.read()==40); ok(read.read()==72);}
            concurrent.offer(B,0,()->true); ok(files[0].isFile());
            stage.offer(C,0,()->true); stage.offer(A,0,()->true); stage.offer(B,0,()->true);
            var finished=stage.finish(()->true); ok(Arrays.equals(Files.readAllBytes(finished.toPath()),want)); ok(a.isFile()&&b.isFile()&&c.isFile());
            var target=new File(root,"movie"); Files.createLink(target.toPath(),finished.toPath());
            rejects(()->Files.createLink(target.toPath(),finished.toPath())); ok(Arrays.equals(Files.readAllBytes(target.toPath()),want));
            try(var fallback = new ByteArrayOutputStream()){ stage.copyOriginals(fallback::write,()->true); ok(Arrays.equals(fallback.toByteArray(),want)); }
            concurrent.close(); ok(concurrent.finish(()->true)==null);
        }
        ok(cache.listFiles((d,k)->k.endsWith(".stage")).length==0);
        // Unknown/aborted stage must never become resume evidence.
        var orphan=new File(cache,"range-stale.stage"); Files.write(orphan.toPath(),new byte[]{99});
        try (var resume=new SettledRangeStage(root,parts,total)) {
            resume.offer(C,0,()->true); ok(!orphan.exists()); ok(Arrays.equals(Files.readAllBytes(resume.finish(()->true).toPath()),want));
        }
        try(var stage=new SettledRangeStage(root,parts,total)){
            Files.write(b.toPath(),new byte[]{0}); stage.offer(B,0,()->true); ok(stage.finish(()->true)==null);
            rejects(()->stage.copyOriginals((x,o,l)->{},()->true)); ok(b.exists());
            Files.write(b.toPath(),new byte[]{7,13,28});
        }
        try(var stage=new SettledRangeStage(root,parts,total)){
            int[] allows={0}; stage.offer(A,0,()->++allows[0]<3); ok(stage.finish(()->true)==null); ok(a.length()==n);
        }
        rejects(()->new SettledRangeStage(root,List.of(A,C),total));
        rejects(()->new SettledRangeStage(root,List.of(A,A),total));
        rejects(()->new SettledRangeStage(root,List.of(new SettledRangeStage.Part(a,0,Long.MAX_VALUE)),Long.MAX_VALUE));
        long reserve=8L*1024*1024;
        ok(SettledRangeStage.hasRoom(reserve+100,100,50,50));
        ok(!SettledRangeStage.hasRoom(reserve+99,100,50,50));
        ok(!SettledRangeStage.hasRoom(Long.MAX_VALUE,Long.MAX_VALUE,0,Long.MAX_VALUE));
        try(var stage=new SettledRangeStage(root,parts,total)){
            stage.offer(C,0,()->true);
            stage.offer(B,Long.MAX_VALUE,()->true);
            ok(stage.finish(()->true)==null && a.isFile() && b.isFile() && c.isFile());
        }
        System.out.println("PASS "+checks+" host assertions (real JVM/disk; no Android runtime)");
    }
}
