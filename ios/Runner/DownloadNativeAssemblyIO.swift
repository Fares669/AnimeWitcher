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
