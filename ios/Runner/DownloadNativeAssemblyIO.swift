import Foundation
#if canImport(Darwin)
import Darwin
import CryptoKit
#elseif canImport(Glibc)
import Glibc
import Crypto
#endif

/// Unpublished, single-owner staging I/O only. The caller serializes immutable
/// slots of one plan, fences attempts/cancellation and journals the result.
/// This layer never edits a Dart manifest, deletes originals or publishes an MP4.
enum DownloadNativeAssemblyIO {
  struct StoreIdentity: Codable, Equatable, Sendable {
    let device: UInt64
    let inode: UInt64
  }
  enum Failure: Error {
    case path, identity, extent, digest, cancelled, io(Int32)
  }
  static var appHome: URL { URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true) }
  private static let block = 256 * 1024

  fileprivate final class Descriptor: @unchecked Sendable {
    let fd: Int32
    init(_ fd: Int32) throws {
      guard fd >= 0 else { throw Failure.io(errno) }
      self.fd = fd
    }
    func withFD<T>(_ body: (Int32) throws -> T) rethrows -> T {
      try withExtendedLifetime(self) { try body(fd) }
    }
    deinit { _ = close(fd) }
  }
  struct SourceProof: Codable, Equatable, Sendable {
    let id: StoreIdentity
    let size: Int64
    let msec: Int64, mnsec: Int64
    let csec: Int64, cnsec: Int64
    fileprivate init(_ s: stat) throws {
      guard s.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), s.st_nlink == 1, s.st_size >= 0 else { throw Failure.identity }
      id = StoreIdentity(device: UInt64(truncatingIfNeeded: s.st_dev), inode: UInt64(s.st_ino))
      size = Int64(s.st_size)
      #if canImport(Darwin)
      let m = s.st_mtimespec, c = s.st_ctimespec
      #else
      let m = s.st_mtim, c = s.st_ctim
      #endif
      msec = Int64(m.tv_sec); mnsec = Int64(m.tv_nsec)
      csec = Int64(c.tv_sec); cnsec = Int64(c.tv_nsec)
    }
  }
  /// Pins the OS-supplied temporary inode around the plugin callback. Neither
  /// hashing nor the potentially lengthy staging copy runs on its delegate.
  final class PinnedSource: @unchecked Sendable {
    fileprivate let handle: Descriptor
    fileprivate let initial: SourceProof
    fileprivate init(_ handle: Descriptor, _ initial: SourceProof) {
      self.handle = handle; self.initial = initial
    }
  }
  static func pinCallbackFile(at url: URL, expectedLength: Int64) throws -> PinnedSource {
    guard url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0), expectedLength > 0 else { throw Failure.path }
    // This URL is the temporary location supplied by URLSession itself, never
    // a task-provided destination. The numbered file, separately, must lie under root.
    let f = try Descriptor(open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK))
    let proof = try stamp(f)
    guard proof.size == expectedLength else { throw Failure.extent }
    return PinnedSource(f, proof)
  }
  static func sourceProof(at url: URL, root: URL = appHome) throws -> SourceProof {
    try entry(url, root: root).stamp()
  }
  static func qualify(_ pinned: PinnedSource, numberedSource: URL, root: URL = appHome) throws -> SourceProof {
    let before = pinned.initial, after = try stamp(pinned.handle)
    // Moving the temp item into its numbered filename can change ctime but not
    // its identity, byte count or mtime. Capture ctime *after* this rename.
    guard after.id == before.id, after.size == before.size,
          after.msec == before.msec, after.mnsec == before.mnsec,
          try sourceProof(at: numberedSource, root: root) == after else { throw Failure.identity }
    return after
  }
  private struct Entry {
    let parent: Descriptor
    let name: String
    func stamp() throws -> SourceProof {
      var s = stat()
      guard parent.withFD({ fstatat($0, name, &s, AT_SYMLINK_NOFOLLOW) }) == 0 else { throw Failure.io(errno) }
      return try SourceProof(s)
    }
    func file(_ flags: Int32) throws -> Descriptor {
      try parent.withFD { try Descriptor(openat($0, name, flags | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, mode_t(0o600))) }
    }
  }
  private static func stamp(_ handle: Descriptor) throws -> SourceProof {
    var s = stat()
    guard handle.withFD({ fstat($0, &s) }) == 0 else { throw Failure.io(errno) }
    return try SourceProof(s)
  }
  // Walk relative to an open, trusted root. O_NOFOLLOW applies at every
  // component, not just at the leaf; no path supplied by a task can escape.
  private static func entry(_ url: URL, root: URL) throws -> Entry {
    guard url.isFileURL, root.isFileURL, !url.path.utf8.contains(0), !root.path.utf8.contains(0) else { throw Failure.path }
    let parts = url.pathComponents, base = root.pathComponents
    let resolved = root.resolvingSymlinksInPath()
    let canonical = resolved.pathComponents
    guard base.first == "/", parts.first == "/", !parts.contains(".."), !parts.contains(".") else { throw Failure.path }
    let prefix: Int
    if parts.starts(with: base) { prefix = base.count }
    else if parts.starts(with: canonical) { prefix = canonical.count }
    else { throw Failure.path }
    guard parts.count > prefix, let leaf = parts.last, !leaf.isEmpty else { throw Failure.path }
    let flags = O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW
    // Resolve only for comparing normal system aliases (/var and /private/var).
    // Open the trusted root as supplied: replacing the root leaf by a symlink
    // must not redirect an operation. Production uses the app container root.
    var directory = try Descriptor(open(root.path, flags))
    for component in parts.dropFirst(prefix).dropLast() {
      directory = try directory.withFD { try Descriptor(openat($0, component, flags)) }
    }
    return Entry(parent: directory, name: leaf)
  }
  private static func check(_ allowed: () -> Bool) throws {
    guard allowed() else { throw Failure.cancelled }
  }
  private static func done(_ operation: () -> Int32) throws {
    while operation() != 0 { if errno != EINTR { throw Failure.io(errno) } }
  }
  static func createStage(at url: URL, root: URL = appHome) throws -> StoreIdentity {
    let slot = try entry(url, root: root)
    let handle = try slot.file(O_RDWR | O_EXCL | O_CREAT)
    let id = try stamp(handle).id
    try handle.withFD { fd in try done { fsync(fd) } }
    try slot.parent.withFD { fd in try done { fsync(fd) } }
    guard try entry(url, root: root).stamp().id == id else { throw Failure.identity }
    return id
  }
  private static func bounds(_ offset: Int64, _ length: Int64, _ total: Int64) throws {
    guard offset >= 0, length > 0, total >= length, offset <= total - length else { throw Failure.extent }
  }
  // Bounded streaming, positive short reads/writes and EINTR. No seeks or
  // mutable shared file offset across requests, no whole-range heap buffers.
  private static func transfer(from: Descriptor, start: Int64, length: Int64,
                               into: Descriptor? = nil, offset: Int64 = 0,
                               continueIf: () -> Bool) throws -> String {
    defer { withExtendedLifetime((from, into)) {} }
    var hash = SHA256()
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(min(length, Int64(block))), alignment: 16)
    defer { bytes.deallocate() }
    guard let ptr = bytes.baseAddress else { throw Failure.extent }
    var pos: Int64 = 0
    while pos < length {
      try check(continueIf)
      let n = pread(from.fd, ptr, Int(min(length - pos, Int64(bytes.count))), off_t(start + pos))
      if n < 0 && errno == EINTR { continue }
      guard n > 0 else { throw n == 0 ? Failure.extent : .io(errno) }
      hash.update(bufferPointer: UnsafeRawBufferPointer(start: ptr, count: n))
      if let into {
        var written = 0
        while written < n {
          try check(continueIf)
          let w = pwrite(into.fd, ptr.advanced(by: written), n - written, off_t(offset + pos + Int64(written)))
          if w < 0 && errno == EINTR { continue }
          guard w > 0 else { throw Failure.io(w == 0 ? EIO : errno) }
          written += w
        }
      }
      pos += Int64(n)
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }
  // An admission-time digest is historical evidence only when it belongs to
  // the exact qualified source proof, before AND after reading. No bytes from
  // a replacement path, reopened attempt or newly changed stamp can qualify.
  static func receiptDigest(at url: URL, requiredProof: SourceProof,
                            root: URL = appHome, continueIf: () -> Bool) throws -> String {
    try check(continueIf)
    guard requiredProof.size > 0 else { throw Failure.extent }
    let src = try entry(url, root: root).file(O_RDONLY)
    guard try stamp(src) == requiredProof, try entry(url, root: root).stamp() == requiredProof
    else { throw Failure.identity }
    let digest = try transfer(from: src, start: 0, length: requiredProof.size, continueIf: continueIf)
    guard try stamp(src) == requiredProof, try entry(url, root: root).stamp() == requiredProof
    else { throw Failure.identity }
    try check(continueIf)
    return digest
  }
  static func pack(source: URL, store: URL, owner: StoreIdentity,
                   offset: Int64, length: Int64, total: Int64,
                   requiredSource: SourceProof? = nil, root: URL = appHome,
                   continueIf: () -> Bool = { true }) throws -> String {
    try bounds(offset, length, total); try check(continueIf)
    let src = try entry(source, root: root).file(O_RDONLY)
    let srcStamp = try stamp(src)
    guard srcStamp.size == length, srcStamp.id != owner,
          requiredSource == nil || requiredSource == srcStamp else { throw Failure.identity }
    let dst = try entry(store, root: root).file(O_RDWR)
    let initial = try stamp(dst)
    guard initial.id == owner, initial.size <= total else { throw Failure.identity }
    let hash = try transfer(from: src, start: 0, length: length, into: dst, offset: offset, continueIf: continueIf)
    try check(continueIf); try dst.withFD { fd in try done { fsync(fd) } }; try check(continueIf)
    let copied = try stamp(dst)
    guard copied.id == owner, copied.size <= total else { throw Failure.identity }
    let proof = try transfer(from: dst, start: offset, length: length, continueIf: continueIf)
    guard proof == hash else { throw Failure.digest }
    guard try stamp(src) == srcStamp, try entry(source, root: root).stamp() == srcStamp,
          try stamp(dst) == copied, try entry(store, root: root).stamp() == copied else { throw Failure.identity }
    try check(continueIf)
    return proof
  }
  // Source snapshots are native-private immutable historical evidence: never
  // reconstruct one from a late read of a numbered file.
  struct HistoricalSnapshot: Codable, Equatable, Sendable {
    let name: String
    let directory: StoreIdentity
    let proof: SourceProof
  }
  private static func directoryIdentity(_ fd: Int32) throws -> StoreIdentity {
    var st = stat()
    guard fstat(fd, &st) == 0, st.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { throw Failure.identity }
    return .init(device: UInt64(truncatingIfNeeded: st.st_dev), inode: UInt64(truncatingIfNeeded: st.st_ino))
  }
  static func safeSnapshotLeaf(_ name: String) -> Bool {
    !name.isEmpty && name.utf8.count <= 240 &&
      name.utf8.allSatisfy { (45...46).contains($0) || (48...57).contains($0) || (97...122).contains($0) } &&
      name != "." && name != ".."
  }
  private static func snapshotStamp(_ fd: Int32, _ leaf: String) throws -> SourceProof {
    guard safeSnapshotLeaf(leaf) else { throw Failure.path }
    var st = stat()
    guard fstatat(fd, leaf, &st, AT_SYMLINK_NOFOLLOW) == 0 else { throw Failure.io(errno) }
    return try SourceProof(st)
  }
  private static func sameRawInode(_ fd: Int32, _ leaf: String, _ owner: StoreIdentity) -> Bool {
    var st = stat()
    return fstatat(fd, leaf, &st, AT_SYMLINK_NOFOLLOW) == 0 &&
      st.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) &&
      UInt64(truncatingIfNeeded: st.st_dev) == owner.device &&
      UInt64(truncatingIfNeeded: st.st_ino) == owner.inode
  }
  #if AW_NATIVE_APFS_TESTING && !os(iOS)
    // Portable real-file regression only; not present in the iOS binary.
    static var testClone: ((Int32, Int32, String) -> Int32)?
  #endif
  private static func clone(_ source: Int32, _ dir: Int32, _ leaf: String) -> Int32 {
    #if AW_NATIVE_APFS_TESTING && !os(iOS)
      if let injected = testClone { return injected(source, dir, leaf) }
    #endif
    #if canImport(Darwin)
      return fclonefileat(source, dir, leaf, UInt32(CLONE_NOFOLLOW | CLONE_NOOWNERCOPY))
    #else
      errno = ENOTSUP
      return -1
    #endif
  }
  // A real same-volume clone capability probe, not a filesystem name guess.
  // The caller has anchored both directory descriptors and enrolled nothing.
  static func probeSnapshotCapability(sourceDir: Int32, privateDir: Int32) -> Bool {
    let name = ".aw-clone-probe-" + UUID().uuidString.lowercased()
    let cloneName = name + ".snapshot"
    do {
      let a = try directoryIdentity(sourceDir), b = try directoryIdentity(privateDir)
      guard a.device == b.device, a != b else { return false }
      let src = try Descriptor(openat(sourceDir, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600)))
      let srcID = try stamp(src).id
      defer {
        if sameRawInode(sourceDir, name, srcID) { _ = unlinkat(sourceDir, name, 0); _ = fsync(sourceDir) }
      }
      var bytes: [UInt8] = [0xa6, 0x7d, 0x81, 0x32]
      guard bytes.withUnsafeMutableBytes({ write(src.fd, $0.baseAddress, $0.count) }) == bytes.count else { return false }
      try done { fsync(src.fd) }
      let reader = try Descriptor(openat(sourceDir, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK))
      let p = try stamp(reader)
      guard p.id == srcID, try snapshotStamp(sourceDir, name) == p, p.size == Int64(bytes.count),
        clone(reader.fd, privateDir, cloneName) == 0 else { return false }
      let copy = try Descriptor(openat(privateDir, cloneName, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK))
      let q = try stamp(copy)
      defer {
        if sameRawInode(privateDir, cloneName, q.id) { _ = unlinkat(privateDir, cloneName, 0); _ = fsync(privateDir) }
      }
      guard q.id != p.id, q.id.device == p.id.device, q.size == p.size,
        try snapshotStamp(privateDir, cloneName) == q,
        try stamp(reader) == p, try snapshotStamp(sourceDir, name) == p else { return false }
      var actual = [UInt8](repeating: 0, count: bytes.count)
      guard actual.withUnsafeMutableBytes({ pread(copy.fd, $0.baseAddress, $0.count, 0) }) == bytes.count,
        actual == bytes else { return false }
      return true
    } catch { return false }
  }
  static func captureSnapshot(pinned: PinnedSource, source: URL, qualified: SourceProof,
      privateDir: Int32, privateURL: URL, name: String, root: URL = appHome,
      continueIf: () -> Bool) throws -> HistoricalSnapshot {
    guard safeSnapshotLeaf(name), qualified.size > 0 else { throw Failure.path }
    try check(continueIf)
    let origin = try qualify(pinned, numberedSource: source, root: root)
    guard origin == qualified else { throw Failure.identity }
    let dir = try directoryIdentity(privateDir)
    guard dir.device == qualified.id.device else { throw Failure.identity }
    #if os(iOS)
      func verifyPrivatePath() throws {
        var st = stat()
        guard lstat(privateURL.path, &st) == 0,
          st.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
          st.st_mode & mode_t(0o077) == 0,
          UInt64(truncatingIfNeeded: st.st_dev) == dir.device,
          UInt64(truncatingIfNeeded: st.st_ino) == dir.inode,
          privateURL.resolvingSymlinksInPath().path == privateURL.path else { throw Failure.identity }
      }
      try verifyPrivatePath()
      func protection(_ path: URL) throws -> String? {
        let attrs = try FileManager.default.attributesOfItem(atPath: path.path)
        if let value = attrs[.protectionKey] as? FileProtectionType { return value.rawValue }
        return attrs[.protectionKey] as? String
      }
      let protectedBefore = try protection(source)
      #if !targetEnvironment(simulator)
        guard protectedBefore != nil else { throw Failure.identity }
      #endif
    #endif
    try check(continueIf)
    guard try stamp(pinned.handle) == qualified, try sourceProof(at: source, root: root) == qualified
    else { throw Failure.identity }
    try entry(source, root: root).parent.withFD { fd in try done { fsync(fd) } }
    try pinned.handle.withFD { descriptor in
      try done { fsync(descriptor) }
      // Exclusive COW, no fallback normal copy or hard link.
      guard clone(descriptor, privateDir, name) == 0 else { throw Failure.io(errno) }
    }
    var capturedOwner: StoreIdentity?
    var accepted = false
    defer {
      if !accepted, let owner = capturedOwner, sameRawInode(privateDir, name, owner) {
        _ = unlinkat(privateDir, name, 0); _ = fsync(privateDir)
      }
    }
    let initial = try Descriptor(openat(privateDir, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK))
    let initialProof = try stamp(initial)
    capturedOwner = initialProof.id
    guard initialProof.id != qualified.id, initialProof.id.device == qualified.id.device,
      initialProof.size == qualified.size else { throw Failure.identity }
    var st = stat()
    guard fstat(initial.fd, &st) == 0 else { throw Failure.io(errno) }
    if st.st_mode & mode_t(0o777) != mode_t(0o600) { try done { fchmod(initial.fd, mode_t(0o600)) } }
    let snapshot = try Descriptor(openat(privateDir, name, O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK))
    let proof = try stamp(snapshot)
    guard proof.id == initialProof.id, proof.size == initialProof.size,
      proof.msec == initialProof.msec, proof.mnsec == initialProof.mnsec,
      try snapshotStamp(privateDir, name) == proof else { throw Failure.identity }
    #if os(iOS)
      try verifyPrivatePath()
      guard try protection(source) == protectedBefore,
        try protection(privateURL.appendingPathComponent(name)) == protectedBefore else { throw Failure.identity }
    #endif
    // A durable exact private file (not merely an open descriptor).
    try done { fsync(snapshot.fd) }; try done { fsync(privateDir) }
    #if os(iOS)
      try verifyPrivatePath()
    #endif
    guard try directoryIdentity(privateDir) == dir,
      try stamp(snapshot) == proof, try snapshotStamp(privateDir, name) == proof,
      try stamp(pinned.handle) == qualified, try sourceProof(at: source, root: root) == qualified
    else { throw Failure.identity }
    try check(continueIf)
    accepted = true
    return HistoricalSnapshot(name: name, directory: dir, proof: proof)
  }
  static func snapshotIsExact(_ snapshot: HistoricalSnapshot, privateDir: Int32) throws -> Bool {
    try directoryIdentity(privateDir) == snapshot.directory && snapshotStamp(privateDir, snapshot.name) == snapshot.proof
  }
  // Never delete a foreign replacement or an unknown orphan.
  static func retireSnapshot(_ snapshot: HistoricalSnapshot, privateDir: Int32) -> Bool {
    guard (try? directoryIdentity(privateDir)) == snapshot.directory, safeSnapshotLeaf(snapshot.name) else { return false }
    var st = stat()
    if fstatat(privateDir, snapshot.name, &st, AT_SYMLINK_NOFOLLOW) != 0 { return errno == ENOENT }
    guard (try? SourceProof(st)) == snapshot.proof else { return false }
    return unlinkat(privateDir, snapshot.name, 0) == 0 && fsync(privateDir) == 0
  }
  private static func openSnapshot(_ ref: HistoricalSnapshot, privateDir: Int32) throws -> Descriptor {
    guard try snapshotIsExact(ref, privateDir: privateDir) else { throw Failure.identity }
    let fd = try Descriptor(openat(privateDir, ref.name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK))
    guard try stamp(fd) == ref.proof else { throw Failure.identity }
    return fd
  }
  // A bounded extent of PRIVATE historical bytes is compared with the current
  // exact numbered source, then independently read back from the sole stage.
  static func packSnapshotBlock(snapshot: HistoricalSnapshot, privateDir: Int32,
      source: URL, sourceProof required: SourceProof, store: URL, owner: StoreIdentity,
      rangeOffset: Int64, blockStart: Int64, length: Int64, total: Int64,
      root: URL = appHome, continueIf: () -> Bool) throws -> (digest: String, stamp: SourceProof) {
    try bounds(blockStart, length, required.size)
    guard rangeOffset >= 0, blockStart <= Int64.max - rangeOffset else { throw Failure.extent }
    let dest = rangeOffset + blockStart
    try bounds(dest, length, total); try check(continueIf)
    let historical = try openSnapshot(snapshot, privateDir: privateDir)
    let current = try entry(source, root: root).file(O_RDONLY)
    guard snapshot.proof.size == required.size, try stamp(current) == required,
      try entry(source, root: root).stamp() == required,
      required.id != snapshot.proof.id, required.id != owner, snapshot.proof.id != owner
    else { throw Failure.identity }
    let originDigest = try transfer(from: current, start: blockStart, length: length, continueIf: continueIf)
    let historicalDigest = try transfer(from: historical, start: blockStart, length: length, continueIf: continueIf)
    guard originDigest == historicalDigest else { throw Failure.digest }
    guard try stamp(current) == required, try entry(source, root: root).stamp() == required,
      try stamp(historical) == snapshot.proof, try snapshotIsExact(snapshot, privateDir: privateDir)
    else { throw Failure.identity }
    let output = try entry(store, root: root).file(O_RDWR)
    let before = try stamp(output)
    guard before.id == owner, before.size <= total else { throw Failure.identity }
    let copiedHash = try transfer(from: historical, start: blockStart, length: length, into: output, offset: dest, continueIf: continueIf)
    guard copiedHash == historicalDigest else { throw Failure.digest }
    try check(continueIf); try done { fsync(output.fd) }; try check(continueIf)
    let after = try stamp(output)
    guard after.id == owner, after.size <= total else { throw Failure.identity }
    let staged = try transfer(from: output, start: dest, length: length, continueIf: continueIf)
    guard staged == historicalDigest else { throw Failure.digest }
    guard try stamp(output) == after, try entry(store, root: root).stamp() == after,
      try stamp(current) == required, try entry(source, root: root).stamp() == required,
      try stamp(historical) == snapshot.proof, try snapshotIsExact(snapshot, privateDir: privateDir)
    else { throw Failure.identity }
    try check(continueIf)
    return (staged, after)
  }

  /// Whole-slot SHA remains raw SHA-256 (not a Merkle substitute). Advance at
  /// most one bounded block per call. State is memory-only and can be restarted
  /// after process death; durable staged block coverage remains in the ledger.
  struct SnapshotHashProgress {
    let sourceProof: SourceProof
    let snapshot: HistoricalSnapshot
    var offset: Int64 = 0
    fileprivate var sourceHash = SHA256(), historicalHash = SHA256()
    init(sourceProof: SourceProof, snapshot: HistoricalSnapshot) {
      self.sourceProof = sourceProof; self.snapshot = snapshot
    }
  }
  static func advanceSnapshotHash(_ progress: inout SnapshotHashProgress, source: URL,
      privateDir: Int32, length: Int64, root: URL = appHome, continueIf: () -> Bool) throws -> String? {
    let ref = progress.snapshot, required = progress.sourceProof, start = progress.offset
    try bounds(start, length, required.size); try check(continueIf)
    guard required.size == ref.proof.size else { throw Failure.identity }
    let historical = try openSnapshot(ref, privateDir: privateDir)
    let current = try entry(source, root: root).file(O_RDONLY)
    guard try stamp(current) == required, try entry(source, root: root).stamp() == required else { throw Failure.identity }
    // Hash state copies are transactional; an interrupted chunk is discarded.
    var nextSource = progress.sourceHash, nextHistorical = progress.historicalHash
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: block, alignment: 16)
    defer { buffer.deallocate() }
    func append(_ descriptor: Descriptor, _ hash: inout SHA256) throws {
      var pos: Int64 = 0
      while pos < length {
        try check(continueIf)
        let n = pread(descriptor.fd, buffer.baseAddress!, Int(min(Int64(buffer.count), length-pos)), off_t(start+pos))
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw Failure.io(n == 0 ? EIO : errno) }
        hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer.baseAddress, count: n)); pos += Int64(n)
      }
    }
    try append(current, &nextSource); try append(historical, &nextHistorical)
    guard try stamp(current) == required, try entry(source, root: root).stamp() == required,
      try stamp(historical) == ref.proof, try snapshotIsExact(ref, privateDir: privateDir) else { throw Failure.identity }
    try check(continueIf)
    progress.sourceHash = nextSource; progress.historicalHash = nextHistorical; progress.offset += length
    guard progress.offset == required.size else { return nil }
    let a = nextSource.finalize().map { String(format: "%02x", $0) }.joined()
    let b = nextHistorical.finalize().map { String(format: "%02x", $0) }.joined()
    guard a == b else { throw Failure.digest }
    return b
  }

  // Bounded raw whole-range read-only replay when a committed large receipt
  // has ctime drift or the shared stage stamp changed. No private copy or
  // stage is rewritten; exact cumulative hash contexts are process-local.
  struct CommittedHashProgress {
    let sourceProof: SourceProof, stageProof: SourceProof
    let stageOffset: Int64, digest: String
    var offset: Int64 = 0
    fileprivate var sourceHash = SHA256(), stageHash = SHA256()
    init(sourceProof: SourceProof, stageProof: SourceProof, stageOffset: Int64, digest: String) {
      self.sourceProof = sourceProof; self.stageProof = stageProof
      self.stageOffset = stageOffset; self.digest = digest
    }
  }
  static func advanceCommittedHash(_ progress: inout CommittedHashProgress, source: URL, stage: URL,
      length: Int64, root: URL = appHome, continueIf: () -> Bool) throws -> Bool {
    let required = progress.sourceProof, store = progress.stageProof, start = progress.offset
    try bounds(start, length, required.size); try bounds(progress.stageOffset, required.size, store.size)
    try check(continueIf)
    let a = try entry(source, root: root).file(O_RDONLY), b = try entry(stage, root: root).file(O_RDONLY)
    guard required.id != store.id,
      try stamp(a) == required, try entry(source, root: root).stamp() == required,
      try stamp(b) == store, try entry(stage, root: root).stamp() == store else { throw Failure.identity }
    var nextA = progress.sourceHash, nextB = progress.stageHash
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: block, alignment: 16)
    defer { buffer.deallocate() }
    func append(_ descriptor: Descriptor, _ start: Int64, _ hash: inout SHA256) throws {
      var pos: Int64 = 0
      while pos < length {
        try check(continueIf)
        let n = pread(descriptor.fd, buffer.baseAddress!, Int(min(Int64(buffer.count), length-pos)), off_t(start+pos))
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw Failure.io(n == 0 ? EIO : errno) }
        hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer.baseAddress, count: n)); pos += Int64(n)
      }
    }
    try append(a, start, &nextA); try append(b, progress.stageOffset+start, &nextB)
    guard try stamp(a) == required, try entry(source, root: root).stamp() == required,
      try stamp(b) == store, try entry(stage, root: root).stamp() == store else { throw Failure.identity }
    try check(continueIf)
    progress.sourceHash = nextA; progress.stageHash = nextB; progress.offset += length
    guard progress.offset == required.size else { return false }
    guard nextA.finalize().map({String(format:"%02x",$0)}).joined() == progress.digest,
      nextB.finalize().map({String(format:"%02x",$0)}).joined() == progress.digest
    else { throw Failure.digest }
    return true
  }

  static func verify(store: URL, owner: StoreIdentity, offset: Int64, length: Int64, digest: String,
                     requiredProof: SourceProof? = nil,
                     root: URL = appHome, continueIf: () -> Bool = { true }) throws -> Bool {
    guard digest.utf8.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw Failure.digest }
    try check(continueIf)
    let dst = try entry(store, root: root).file(O_RDONLY)
    let before = try stamp(dst)
    guard before.id == owner, requiredProof == nil || before == requiredProof else { throw Failure.identity }
    try bounds(offset, length, before.size)
    let actual = try transfer(from: dst, start: offset, length: length, continueIf: continueIf)
    guard try stamp(dst) == before, try entry(store, root: root).stamp() == before else { throw Failure.identity }
    try check(continueIf)
    return actual == digest
  }
}
