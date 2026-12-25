import CoreFoundation
import Foundation

#if canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

// A speculative native writer: only Dart may delete source ranges, publish the
// episode or mark the parent complete. No credentials enter this small ledger.
struct DownloadNativeAssemblyCandidate {
  let id: String, parentTaskId: String, taskId: String
  let attemptGeneration: Int
  let from: Int64, to: Int64, total: Int64
  let source: URL
  let sourceProof: DownloadNativeAssemblyIO.SourceProof
  // Retain the exact OS-delivered inode through asynchronous admission.
  var pinnedSource: DownloadNativeAssemblyIO.PinnedSource? = nil
  // Only runtime's authenticated URLSession callback supplies this marker.
  var retainedPrefix: Int64? = nil
}

enum DownloadNativeAssemblyCoordinator {
  private typealias IO = DownloadNativeAssemblyIO
  private enum Fault: Error { case invalid, conflict }
  private static let lanes = (0..<32).map { _ in NSLock() }
  private static let stopLock = NSLock()
  private static var stopping = Set<String>()
  private static let reserve: Int64 = 8 * 1024 * 1024
  private static let maxSlots = 512
  // At most one bounded 8 MiB read for a qualified v2 receipt. Admission
  // already runs on Runtime's utility queue, never on UIKit or the delegate.
  // Larger/expired admissions retain legacy stamp-only fail-closed behavior.
  private static let transportDigestLimit: Int64 = 8 * 1024 * 1024
  private static let snapshotBlockBytes: Int64 = 8 * 1024 * 1024
  private static let maxSnapshotBlocks = 4096
  private static let hashLock = NSLock()
  private static var hashProgress = [String: IO.SnapshotHashProgress]()
  private static var replayProgress = [String: IO.CommittedHashProgress]()
  private static func progressKey(_ id: String, _ slot: Slot) -> String { "\(id):\(slot.index):\(slot.attempt)" }
  private static func hashFor(_ key: String, source: IO.SourceProof, snapshot: IO.HistoricalSnapshot) -> IO.SnapshotHashProgress {
    hashLock.lock(); defer { hashLock.unlock() }
    if let existing = hashProgress[key], existing.sourceProof == source, existing.snapshot == snapshot {
      return existing
    }
    return IO.SnapshotHashProgress(sourceProof: source, snapshot: snapshot)
  }
  private static func rememberHash(_ key: String, _ value: IO.SnapshotHashProgress?) {
    hashLock.lock(); defer { hashLock.unlock() }
    if value != nil && hashProgress[key] == nil && hashProgress.count >= 64,
       let oldest = hashProgress.keys.first { hashProgress.removeValue(forKey: oldest) }
    hashProgress[key] = value
  }
  private static func replayFor(_ key: String, source: IO.SourceProof, stage: IO.SourceProof,
      offset: Int64, digest: String) -> IO.CommittedHashProgress {
    hashLock.lock(); defer { hashLock.unlock() }
    if let existing = replayProgress[key], existing.sourceProof == source, existing.stageProof == stage,
       existing.stageOffset == offset, existing.digest == digest { return existing }
    return IO.CommittedHashProgress(sourceProof: source, stageProof: stage, stageOffset: offset, digest: digest)
  }
  private static func rememberReplay(_ key: String, _ value: IO.CommittedHashProgress?) {
    hashLock.lock(); defer { hashLock.unlock() }
    if value != nil && replayProgress[key] == nil && replayProgress.count >= 64,
       let oldest = replayProgress.keys.first { replayProgress.removeValue(forKey: oldest) }
    replayProgress[key] = value
  }
  private static func discardHashes(_ id: String) {
    hashLock.lock(); defer { hashLock.unlock() }
    for key in Array(hashProgress.keys) where key.hasPrefix(id + ":") { hashProgress.removeValue(forKey: key) }
    for key in Array(replayProgress.keys) where key.hasPrefix(id + ":") { replayProgress.removeValue(forKey: key) }
  }
  private static func blocks(_ size: Int64) -> Int64 { (size - 1) / snapshotBlockBytes + 1 }
  private static func snapshotPrefix(_ id: String, _ index: Int, _ attempt: Int) -> String {
    ".native-snapshot-\(id)-\(index)-\(attempt)-"
  }
  private struct Slot: Codable {
    var task: String, index: Int, attempt: Int, from: Int64, to: Int64
    var proof: IO.SourceProof, digest: String?
    var expectedDigest: String? = nil  // provided only for Dart-bound fallback input
    var transportDigest: String? = nil  // historical, captured before pending admission
    var snapshot: IO.HistoricalSnapshot? = nil
    var snapshotBlocks: [String]? = nil // exact independently written/read-back prefix chunks
    // nil is an older (untyped) receipt, never evidence of a zero offset.
    var retainedPrefix: Int64? = nil
  }
  private struct Ledger: Codable {
    var version = 1, id: String, parent: String, total: Int64
    var directory: IO.StoreIdentity
    var stage: IO.StoreIdentity?, stamp: IO.SourceProof?, sealed = false, slots: [Slot] = []
    var handedOff: Bool? = nil   // A stop-only fence never confers file ownership.
    var requiresLargeSnapshots: Bool? = nil
  }
  private struct Context {
    let id: String, parent: String, dir: URL, total: Int64
    var stage: String { ".native-\(id).stage" }
    var settled: String { ".settled-\(id).stage" }
    var ledger: String { ".native-\(id).json" }
  }
  private static func number(_ value: Any?) -> Int64? {
    guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
      let i = Int64(n.stringValue), i >= 0
    else { return nil }
    return i
  }
  private static func validId(_ id: String) -> Bool {
    id.utf8.count == 32 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }
  private static func index(_ task: String, parent: String) -> Int? {
    let prefix = parent + ".part."
    guard task.hasPrefix(prefix), let n = Int(task.dropFirst(prefix.count)), n >= 0, n < maxSlots,
      task == prefix + String(n)
    else { return nil }
    return n
  }
  private static func context(_ args: [String: Any], wantsTotal: Bool = true) -> Context? {
    guard let id = args["id"] as? String, validId(id), let parent = args["parentTaskId"] as? String,
      !parent.isEmpty, parent.utf8.count <= 1024, let p = args["directory"] as? String,
      p.hasPrefix("/"), !p.utf8.contains(0), p.hasSuffix(".parts")
    else { return nil }
    let d = URL(fileURLWithPath: p, isDirectory: true).standardizedFileURL
    guard d.path == p, d.resolvingSymlinksInPath().path == p else { return nil }
    let total = number(args["total"]) ?? 0
    guard !wantsTotal || total > 0 else { return nil }
    return Context(id: id, parent: parent, dir: d, total: total)
  }
  private static func identity(_ s: stat) -> IO.StoreIdentity {
    IO.StoreIdentity(device: UInt64(truncatingIfNeeded: s.st_dev), inode: UInt64(s.st_ino))
  }
  private static func withDir<T>(_ c: Context, _ body: (Int32, IO.StoreIdentity) throws -> T) throws
    -> T
  {
    let root = ioRoot(c.dir)
    // An iOS app can open its own sandbox but not enumerate shared container
    // ancestors. Anchor there and walk only descendants without following links.
    #if os(iOS)
      guard root.path == IO.appHome.resolvingSymlinksInPath().path else { throw Fault.invalid }
    #endif
    let base = root.pathComponents
    let components = c.dir.pathComponents
    guard components.starts(with: base) else { throw Fault.invalid }
    let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    var fd = open(root.path, flags)
    guard fd >= 0 else { throw Fault.invalid }
    defer { _ = close(fd) }
    for component in components.dropFirst(base.count) {
      guard !component.isEmpty, component != ".", component != ".." else { throw Fault.invalid }
      let next = openat(fd, component, flags)
      guard next >= 0 else { throw Fault.invalid }
      _ = close(fd)
      fd = next
    }
    var st = stat()
    guard fstat(fd, &st) == 0 else { throw Fault.invalid }
    return try body(fd, identity(st))
  }
  private static func leaf(_ fd: Int32, _ name: String) throws -> stat? {
    var st = stat()
    if fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 { return st }
    guard errno == ENOENT else { throw Fault.invalid }
    return nil
  }
  private static func regular(_ st: stat) -> Bool { (st.st_mode & S_IFMT) == S_IFREG }
  // v2 metadata can protect the last good copy of a range. Editing a
  // public Files JSON must never unfreeze an already-committed extent.
  private static func privateJournalRootAndComponents(_ c: Context) -> (URL, [String]) {
    #if os(iOS)
      return (IO.appHome.resolvingSymlinksInPath(), ["Library", "Application Support", "AnimeWitcherNativeRangeProofsV2"])
    #else
      return (c.dir.deletingLastPathComponent(), [".fixture-private-native-range-proofs"])
    #endif
  }
  private static func privateJournalURL(_ c: Context) -> URL {
    let (root, components) = privateJournalRootAndComponents(c)
    return components.reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }
  }
  private static func privateJournalDirectory(_ c: Context, create: Bool) throws -> Int32? {
    let (root, components) = privateJournalRootAndComponents(c)
    let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    var fd = open(root.path, flags)
    guard fd >= 0 else { throw Fault.invalid }
    do {
      for component in components {
        var next = openat(fd, component, flags)
        if next < 0 && errno == ENOENT {
          if !create { _ = close(fd); return nil }
          let created = mkdirat(fd, component, mode_t(0o700))
          guard created == 0 || errno == EEXIST else { throw Fault.invalid }
          next = openat(fd, component, flags)
          guard next >= 0 else { throw Fault.invalid }
          if fsync(next) != 0 || fsync(fd) != 0 { _ = close(next); throw Fault.invalid }
        }
        guard next >= 0 else { throw Fault.invalid }
        _ = close(fd); fd = next
      }
      return fd
    } catch { _ = close(fd); throw error }
  }
  private static func withJournal<T>(_ version: Int, _ c: Context, _ bytes: Int32,
                                     create: Bool = false, _ body: (Int32) throws -> T) throws -> T {
    if version == 1 { return try body(bytes) }
    guard version == 2, let metadata = try privateJournalDirectory(c, create: create) else { throw Fault.invalid }
    defer { _ = close(metadata) }
    return try body(metadata)
  }
  private static func readLedger(_ c: Context, _ fd: Int32, _ dir: IO.StoreIdentity) throws -> Ledger? {
    if let metadata = try privateJournalDirectory(c, create: false) {
      defer { _ = close(metadata) }
      if let l = try readLedgerFile(c, metadata, dir, version: 2) { return l }
    }
    return try readLedgerFile(c, fd, dir, version: 1)
  }
  private static func readLedgerFile(_ c: Context, _ fd: Int32, _ dir: IO.StoreIdentity, version: Int) throws
    -> Ledger?
  {
    let f = openat(fd, c.ledger, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard f >= 0 else {
      if errno == ENOENT { return nil }
      throw Fault.invalid
    }
    defer { _ = close(f) }
    var st = stat()
    guard fstat(f, &st) == 0, regular(st), st.st_nlink == 1, st.st_size > 0, st.st_size <= 1_048_576
    else { throw Fault.invalid }
    var data = Data(count: Int(st.st_size))
    try data.withUnsafeMutableBytes { (b: UnsafeMutableRawBufferPointer) in
      guard let p = b.baseAddress else { throw Fault.invalid }
      var off = 0
      while off < b.count {
        let n = pread(f, p.advanced(by: off), b.count - off, off_t(off))
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw Fault.invalid }
        off += n
      }
    }
    var end = stat()
    guard fstat(f, &end) == 0, end.st_size == st.st_size, identity(end) == identity(st) else {
      throw Fault.invalid
    }
    let l = try JSONDecoder().decode(Ledger.self, from: data)
    guard l.version == version, l.id == c.id, c.parent.isEmpty || c.parent == l.parent,
      c.total == 0 || c.total == l.total, l.directory == dir, l.total > 0,
      l.slots.count <= maxSlots, !l.parent.isEmpty, l.parent.utf8.count <= 1024,
      l.requiresLargeSnapshots != true || (version == 2 && blocks(l.total) <= Int64(maxSnapshotBlocks))
    else { throw Fault.invalid }
    var seen = Set<Int>()
    var previous: Int64 = -1
    var blockCount: Int64 = 0
    for s in l.slots.sorted(by: { $0.from < $1.from }) {
      guard s.from >= 0, s.from > previous, s.to >= s.from, s.to < l.total, s.attempt > 0,
        index(s.task, parent: l.parent) == s.index, seen.insert(s.index).inserted,
        s.proof.size == s.to - s.from + 1, s.digest.map(validDigest) ?? true,
        s.expectedDigest.map(validDigest) ?? true, s.transportDigest.map(validDigest) ?? true,
        s.transportDigest == nil || (l.version == 2 && s.expectedDigest == nil),
        s.digest == nil || s.expectedDigest == nil || s.digest == s.expectedDigest,
        s.digest == nil || s.transportDigest == nil || s.digest == s.transportDigest,
        s.retainedPrefix.map({ s.snapshot != nil && $0 >= 0 && $0 < s.proof.size }) ?? true
      else { throw Fault.invalid }
      if let snapshot = s.snapshot {
        let prefix = snapshotPrefix(l.id, s.index, s.attempt)
        let suffix = String(snapshot.name.dropFirst(prefix.count))
        guard version == 2, l.requiresLargeSnapshots == true, s.expectedDigest == nil, s.transportDigest == nil,
          s.proof.size > transportDigestLimit, snapshot.proof.size == s.proof.size,
          snapshot.proof.id != s.proof.id, snapshot.proof.id.device == s.proof.id.device,
          snapshot.directory.device == snapshot.proof.id.device,
          snapshot.name.hasPrefix(prefix), suffix.count == 32, validId(suffix), IO.safeSnapshotLeaf(snapshot.name),
          let digests = s.snapshotBlocks, Int64(digests.count) <= blocks(s.proof.size),
          digests.allSatisfy(validDigest),
          s.digest == nil || digests.isEmpty else { throw Fault.invalid }
        blockCount += blocks(s.proof.size)
        guard blockCount <= Int64(maxSnapshotBlocks) else { throw Fault.invalid }
      } else {
        guard s.snapshotBlocks == nil,
          l.requiresLargeSnapshots != true || s.proof.size <= transportDigestLimit else { throw Fault.invalid }
      }
      previous = s.to
    }
    return l
  }
  private static func save(_ l: Ledger, _ c: Context, _ fd: Int32, create: Bool = false) throws {
    try withJournal(l.version, c, fd, create: create) { metadata in
      try saveFile(l, c, metadata, create: create)
    }
  }
  private static func saveFile(_ l: Ledger, _ c: Context, _ fd: Int32, create: Bool) throws {
    let tmp = ".native-tmp-" + UUID().uuidString
    let f = openat(fd, tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
    guard f >= 0 else { throw Fault.invalid }
    defer {
      _ = close(f)
      _ = unlinkat(fd, tmp, 0)
    }
    let data = try JSONEncoder().encode(l)
    guard data.count <= 1_048_576 else { throw Fault.invalid }
    try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
      guard let p = bytes.baseAddress else { throw Fault.invalid }
      var pos = 0
      while pos < bytes.count {
        let n = write(f, p.advanced(by: pos), bytes.count - pos)
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw Fault.invalid }
        pos += n
      }
    }
    guard fsync(f) == 0 else { throw Fault.invalid }
    if create {
      guard linkat(fd, tmp, fd, c.ledger, 0) == 0, unlinkat(fd, tmp, 0) == 0 else {
        throw Fault.invalid
      }
    } else {
      guard renameat(fd, tmp, fd, c.ledger) == 0 else { throw Fault.invalid }
    }
    guard fsync(fd) == 0 else { throw Fault.invalid }
  }
  private static func available(_ dir: URL) -> Int64 {
    let attr = try? FileManager.default.attributesOfFileSystem(forPath: dir.path)
    return (attr?[.systemFreeSize] as? NSNumber)?.int64Value ?? -1
  }
  private static func onLane<T>(_ id: String, _ body: () throws -> T) rethrows -> T {
    let lane = lanes[(Int(id.prefix(2), radix: 16) ?? 0) % lanes.count]
    lane.lock()
    defer { lane.unlock() }
    return try body()
  }
  private static func live(_ id: String) -> Bool {
    stopLock.lock()
    defer { stopLock.unlock() }
    return !stopping.contains(id)
  }
  private static func ioRoot(_ dir: URL) -> URL {
    let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).resolvingSymlinksInPath()
    return dir.path.hasPrefix(home.path + "/") ? home : dir
  }
  static func begin(_ args: [String: Any]) -> Bool { begin(args, version: 1) }
  static func beginIncremental(_ args: [String: Any]) -> Bool { begin(args, version: 2) }
  static func beginLargeSnapshots(_ args: [String: Any]) -> Bool { begin(args, version: 2, requiresLarge: true) }
  private static func begin(_ args: [String: Any], version: Int, requiresLarge: Bool = false) -> Bool {
    guard let c = context(args) else { return false }
    return
      (try? onLane(c.id) {
        try withDir(c) { fd, di in
          guard live(c.id) else { return false }
          if let existing = try readLedger(c, fd, di) {
            return existing.version == version && (version == 1 || !existing.sealed) &&
              (!requiresLarge || existing.requiresLargeSnapshots == true)
          }
          let free = available(c.dir)
          // v2 releases each trusted duplicate while the app runs. Check capacity
          // per actual range at write time rather than requiring two whole episodes.
          guard free >= reserve, (version == 2 || c.total <= (free - reserve) / 2),
            try leaf(fd, c.stage) == nil, try leaf(fd, c.settled) == nil
          else { return false }
          if requiresLarge {
            guard version == 2, blocks(c.total) <= Int64(maxSnapshotBlocks),
              let metadata = try privateJournalDirectory(c, create: true) else { return false }
            defer { _ = close(metadata) }
            guard IO.probeSnapshotCapability(sourceDir: fd, privateDir: metadata) else { return false }
          }
          let ledger = Ledger(version: version, id: c.id, parent: c.parent, total: c.total,
                              directory: di, requiresLargeSnapshots: requiresLarge ? true : nil)
          try save(ledger, c, fd, create: true)
          return true
        }
      }) ?? false
  }
  static func enqueue(_ x: DownloadNativeAssemblyCandidate) -> Bool {
    let dir = x.source.deletingLastPathComponent()
    guard
      let c = context([
        "id": x.id, "parentTaskId": x.parentTaskId, "directory": dir.path, "total": x.total,
      ]),
      let i = index(x.taskId, parent: c.parent), x.source.lastPathComponent == "\(i).part",
      x.attemptGeneration > 0, x.from >= 0, x.to >= x.from, x.to < c.total,
      x.sourceProof.size == x.to - x.from + 1,
      x.retainedPrefix.map({ $0 >= 0 && $0 < x.sourceProof.size }) ?? true
    else { return false }
    return
      (try? onLane(c.id) {
        try withDir(c) { fd, di in
          guard live(c.id), var l = try readLedger(c, fd, di), !l.sealed,
            try IO.sourceProof(at: x.source, root: ioRoot(c.dir)) == x.sourceProof
          else { return false }
          let existing = l.slots.firstIndex(where: { $0.index == i })
          if let existing {
            let old = l.slots[existing]
            guard old.task == x.taskId, old.from == x.from, old.to == x.to else { return false }
            if old.attempt == x.attemptGeneration { return old.proof == x.sourceProof }
            // A v2 digest may already be Dart's only surviving durable copy.
            guard old.attempt < x.attemptGeneration, l.version == 1 || old.digest == nil else { return false }
          } else {
            guard l.slots.count < maxSlots,
              !l.slots.contains(where: { $0.from <= x.to && x.from <= $0.to })
            else { return false }
          }
          var historicalDigest: String?
          var captured: IO.HistoricalSnapshot?
          if l.requiresLargeSnapshots == true && x.sourceProof.size > transportDigestLimit {
            guard let pinned = x.pinnedSource,
              l.slots.filter({ $0.index != i && $0.snapshot != nil }).reduce(Int64(0), { $0 + blocks($1.proof.size) })
                + blocks(x.sourceProof.size) <= Int64(maxSnapshotBlocks),
              let privateFd = try privateJournalDirectory(c, create: false) else { return false }
            defer { _ = close(privateFd) }
            let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            let name = snapshotPrefix(c.id, i, x.attemptGeneration) + nonce
            captured = try IO.captureSnapshot(pinned: pinned, source: x.source, qualified: x.sourceProof,
              privateDir: privateFd, privateURL: privateJournalURL(c), name: name, root: ioRoot(c.dir),
              continueIf: { live(c.id) })
          } else if l.version == 2 && x.sourceProof.size <= transportDigestLimit {
            let deadline = DispatchTime.now() + .seconds(1)
            historicalDigest = try? IO.receiptDigest(
              at: x.source, requiredProof: x.sourceProof, root: ioRoot(c.dir),
              continueIf: { live(c.id) && DispatchTime.now() < deadline })
          }
          // A failed/interrupted hash is not proof, nor permission to record
          // a newly changed source. Keep the exact legacy receipt only when
          // the original stamp still matches; nothing is reconstructed later.
          var saved = false
          defer {
            if !saved, let captured, let metadata = try? privateJournalDirectory(c, create: false) {
              _ = IO.retireSnapshot(captured, privateDir: metadata); _ = close(metadata)
            }
          }
          guard live(c.id), try IO.sourceProof(at: x.source, root: ioRoot(c.dir)) == x.sourceProof
          else { return false }
          let replaced = existing.map { l.slots[$0] }
          let replacement = Slot(
            task: x.taskId, index: i, attempt: x.attemptGeneration, from: x.from, to: x.to,
            proof: x.sourceProof, digest: nil, transportDigest: historicalDigest, snapshot: captured,
            snapshotBlocks: captured == nil ? nil : [],
            retainedPrefix: captured == nil ? nil : x.retainedPrefix)
          if let j = existing {
            l.slots[j] = replacement
          } else {
            l.slots.append(replacement)
          }
          // If the journal rename lands but fsync fails, do NOT remove the
          // snapshot; the durable state may already reference it.
          saved = true
          try save(l, c, fd)
          if let replaced, let snapshot = replaced.snapshot,
             let metadata = try? privateJournalDirectory(c, create: false) {
            _ = IO.retireSnapshot(snapshot, privateDir: metadata); _ = close(metadata)
            rememberHash(progressKey(c.id, replaced), nil)
          }
          return true
        }
      }) ?? false
  }
  private static func sameSourceExceptChangeTime(_ original: IO.SourceProof, _ current: IO.SourceProof) -> Bool {
    original.id == current.id && original.size == current.size &&
      original.msec == current.msec && original.mnsec == current.mnsec
  }
  private static func stagedSnapshotBytes(_ slot: Slot) -> Int64 {
    slot.digest != nil ? slot.proof.size :
      min(slot.proof.size, Int64(slot.snapshotBlocks?.count ?? 0) * snapshotBlockBytes)
  }
  private static func snapshotPending(_ l: Ledger, _ c: Context, _ j: Int) -> [String: Any] {
    let s = l.slots[j]
    hashLock.lock()
    let key = progressKey(c.id, s)
    let hashed = replayProgress[key]?.offset ?? hashProgress[key]?.offset ?? 0
    hashLock.unlock()
    return ["id": c.id, "snapshotPending": true, "taskId": s.task,
      "attemptGeneration": s.attempt, "from": s.from, "to": s.to,
      "stagedBytes": stagedSnapshotBytes(s), "hashedBytes": hashed]
  }
  // Verify every durable extent after a changed stage, including private
  // snapshot prefixes. A torn unjournalled write cannot become credit.
  private static func checkStageCoverage(_ l: Ledger, _ c: Context, _ stage: URL,
      owner: IO.StoreIdentity, stamp: IO.SourceProof, keep: () -> Bool) throws {
    guard stamp.id == owner, stamp.size <= l.total else { throw Fault.conflict }
    if l.stamp == stamp { return }
    let root = ioRoot(c.dir)
    for s in l.slots {
      if let digest = s.digest {
        guard try IO.verify(store: stage, owner: owner, offset: s.from,
          length: s.proof.size, digest: digest, requiredProof: stamp, root: root,
          continueIf: { keep() && live(c.id) }) else { throw Fault.conflict }
      } else if let blocks = s.snapshotBlocks {
        for (index, digest) in blocks.enumerated() {
          let start = Int64(index) * snapshotBlockBytes
          let length = min(snapshotBlockBytes, s.proof.size - start)
          guard try IO.verify(store: stage, owner: owner, offset: s.from + start,
            length: length, digest: digest, requiredProof: stamp, root: root,
            continueIf: { keep() && live(c.id) }) else { throw Fault.conflict }
        }
      }
    }
    guard try IO.sourceProof(at: stage, root: root) == stamp else { throw Fault.conflict }
  }
  // At most one bounded block per lane acquisition. Durable staged blocks
  // survive process death; the raw SHA context can restart without recopying.
  private static func processSnapshot(_ l: inout Ledger, _ c: Context, _ fd: Int32, _ i: Int,
      _ keep: () -> Bool) throws -> Bool {
    let s = l.slots[i]
    guard live(c.id), keep() else { throw IO.Failure.cancelled }
    guard let snapshot = s.snapshot, let proofs = s.snapshotBlocks, s.digest == nil,
      l.version == 2, l.requiresLargeSnapshots == true, !l.sealed,
      let privateFd = try privateJournalDirectory(c, create: false)
    else { throw Fault.invalid }
    defer { _ = close(privateFd) }
    let root = ioRoot(c.dir), source = c.dir.appendingPathComponent("\(s.index).part"),
      stage = c.dir.appendingPathComponent(c.settled)
    let current = try IO.sourceProof(at: source, root: root)
    guard sameSourceExceptChangeTime(s.proof, current), current.size == s.proof.size,
      try IO.snapshotIsExact(snapshot, privateDir: privateFd) else { throw Fault.conflict }
    let staged = stagedSnapshotBytes(s)
    guard staged <= s.proof.size, staged >= 0 else { throw Fault.conflict }
    if l.stage == nil {
      guard staged == 0, try leaf(fd, c.settled) == nil else { throw Fault.invalid }
      l.stage = try IO.createStage(at: stage, root: root)
      try save(l, c, fd)
    }
    guard let owner = l.stage else { throw Fault.invalid }
    let before = try IO.sourceProof(at: stage, root: root)
    try checkStageCoverage(l, c, stage, owner: owner, stamp: before, keep: keep)
    if l.stamp != before {
      // Re-attested all durable chunks; record this exact stage stamp, not
      // any uncredited tail bytes. Avoid rescanning every block on restart.
      l.stamp = before
      try save(l, c, fd)
    }
    func sourceCTimeChanged() -> Bool {
      guard keep(), live(c.id), let now = try? IO.sourceProof(at: source, root: root),
        now != current, sameSourceExceptChangeTime(current, now),
        (try? IO.snapshotIsExact(snapshot, privateDir: privateFd)) == true,
        let storeNow = try? IO.sourceProof(at: stage, root: root), storeNow.id == owner
      else { return false }
      return true
    }
    if staged < s.proof.size {
      let count = min(snapshotBlockBytes, s.proof.size - staged)
      guard keep(), live(c.id) else { throw IO.Failure.cancelled }
      guard available(c.dir) - reserve >= count else { throw Fault.invalid }
      do {
        let verified = try IO.packSnapshotBlock(snapshot: snapshot, privateDir: privateFd,
          source: source, sourceProof: current, store: stage, owner: owner,
          rangeOffset: s.from, blockStart: staged, length: count, total: l.total, root: root,
          continueIf: { keep() && live(c.id) })
        guard live(c.id), keep() else { throw IO.Failure.cancelled }
        guard try IO.sourceProof(at: stage, root: root) == verified.stamp,
          try IO.sourceProof(at: source, root: root) == current,
          try IO.snapshotIsExact(snapshot, privateDir: privateFd) else {
          if sourceCTimeChanged() { return false }
          throw Fault.conflict
        }
        l.slots[i].snapshotBlocks = proofs + [verified.digest]
        l.stamp = verified.stamp
        try save(l, c, fd)
        return false
      } catch IO.Failure.identity {
          // Retain prior journal. Fresh next-block comparison against the
          // private snapshot must prove new ctime; never credit this write.
          if sourceCTimeChanged() { return false }
          throw Fault.conflict
        }
        catch IO.Failure.extent { throw Fault.conflict }
        catch IO.Failure.digest { throw Fault.conflict }
    }
    let key = progressKey(c.id, s)
    var state = hashFor(key, source: current, snapshot: snapshot)
    let length = min(snapshotBlockBytes, s.proof.size - state.offset)
    guard length > 0 else { rememberHash(key, nil); throw Fault.invalid }
    do {
      let digest = try IO.advanceSnapshotHash(&state, source: source, privateDir: privateFd,
        length: length, root: root, continueIf: { keep() && live(c.id) })
      guard keep(), live(c.id) else { throw IO.Failure.cancelled }
      guard try IO.sourceProof(at: source, root: root) == current,
        try IO.sourceProof(at: stage, root: root) == before,
        try IO.snapshotIsExact(snapshot, privateDir: privateFd) else {
        if sourceCTimeChanged() { rememberHash(key, nil); return false }
        throw Fault.conflict
      }
      if let digest {
        rememberHash(key, nil)
        // Raw whole SHA from both exact sources. Every staged chunk was
        // independently read back against those immutable historical bytes.
        l.slots[i].proof = current
        l.slots[i].digest = digest
        l.slots[i].snapshotBlocks = []
        l.stamp = before
        try save(l, c, fd)
        // Only AFTER durable committed digest, retire exact private copy.
        _ = IO.retireSnapshot(snapshot, privateDir: privateFd)
        return true
      }
      rememberHash(key, state)
      return false
    } catch IO.Failure.identity {
        rememberHash(key, nil)
        if sourceCTimeChanged() { return false }
        throw Fault.conflict
      }
      catch IO.Failure.extent { rememberHash(key, nil); throw Fault.conflict }
      catch IO.Failure.digest { rememberHash(key, nil); throw Fault.conflict }
  }

  @discardableResult
  private static func process(_ l: inout Ledger, _ c: Context, _ fd: Int32, _ keep: () -> Bool, only indexWanted: Int? = nil)
    throws -> Bool
  {
    let name = l.version == 2 ? c.settled : c.stage
    let stage = c.dir.appendingPathComponent(name)
    let root = ioRoot(c.dir)
    for i in l.slots.indices where l.slots[i].digest == nil && (indexWanted == nil || indexWanted == l.slots[i].index) {
      let s = l.slots[i]
      if s.snapshot != nil {
        if try !processSnapshot(&l, c, fd, i, keep) { return false }
        continue
      }
      let n = s.to - s.from + 1
      guard !l.sealed, keep(), live(c.id), n > 0, available(c.dir) - reserve >= n,
        s.from >= 0, s.to >= s.from, s.to < l.total, s.proof.size == n,
        index(s.task, parent: l.parent) == s.index
      else { throw Fault.invalid }
      let source = c.dir.appendingPathComponent("\(s.index).part")
      let current = try IO.sourceProof(at: source, root: root)
      if current != s.proof {
        // A pending slot has no committed stage digest. Only an actual earlier
        // transport hash can qualify metadata-only drift, before any write.
        guard l.version == 2, let historical = s.transportDigest, s.expectedDigest == nil,
          sameSourceExceptChangeTime(s.proof, current), keep(), live(c.id) else { throw Fault.conflict }
        do {
          guard try IO.verify(store: source, owner: current.id, offset: 0, length: n,
              digest: historical, requiredProof: current, root: root,
              continueIf: { keep() && live(c.id) }) else { throw Fault.conflict }
        } catch IO.Failure.identity { throw Fault.conflict }
          catch IO.Failure.extent { throw Fault.conflict }
          catch IO.Failure.digest { throw Fault.conflict }
      }
      if l.stage == nil {
        guard try leaf(fd, name) == nil else { throw Fault.invalid }
        l.stage = try IO.createStage(at: stage, root: root)
        try save(l, c, fd)
      }
      guard let owner = l.stage else { throw Fault.invalid }
      // A killed pending write can legitimately change the stamp. Only resume
      // if the already-committed ranges still match every durable digest.
      let before = try IO.sourceProof(at: stage, root: root)
      guard before.id == owner else { throw Fault.invalid }
      if l.requiresLargeSnapshots == true {
        try checkStageCoverage(l, c, stage, owner: owner, stamp: before, keep: keep)
      } else {
      if l.stamp != before {
        for committed in l.slots where committed.digest != nil {
          guard
            try IO.verify(
              store: stage, owner: owner, offset: committed.from,
              length: committed.to - committed.from + 1, digest: committed.digest!,
              root: root, continueIf: { keep() && live(c.id) })
          else { throw Fault.invalid }
        }
        guard try IO.sourceProof(at: stage, root: root) == before else { throw Fault.invalid }
      }
      }
      let digest = try IO.pack(
        source: source, store: stage, owner: owner, offset: s.from, length: n, total: l.total,
        requiredSource: current, root: root, continueIf: { keep() && live(c.id) })
      guard keep(), live(c.id), digest.utf8.count == 64 else { throw Fault.invalid }
      if let expected = s.expectedDigest, expected != digest { throw Fault.conflict }
      if let historical = s.transportDigest, historical != digest { throw Fault.conflict }
      let stamp = try IO.sourceProof(at: stage, root: root)
      guard stamp.id == owner else { throw Fault.invalid }
      l.stamp = stamp
      // Record the newly verified stamp only with a durable, independently
      // read-back extent. An interruption leaves the old pending proof intact.
      l.slots[i].proof = current
      l.slots[i].digest = digest
      try save(l, c, fd)
    }
    return true
  }
  static func drain(directory: URL, id: String, continueIf: () -> Bool = { true }) -> Bool {
    guard validId(id), directory.path.hasSuffix(".parts"),
      directory.standardizedFileURL.path == directory.path,
      directory.resolvingSymlinksInPath().path == directory.path
    else { return false }
    let c = Context(id: id, parent: "", dir: directory, total: 0)
    // Release the per-plan lane after each large checkpoint, allowing a
    // healthy sibling's receipt and explicit controls to acquire it.
    while continueIf(), live(id) {
      do {
        let done: Bool? = try onLane(id) {
          try withDir(c) { fd, di -> Bool? in
            guard var l = try readLedger(c, fd, di), live(id) else { return nil }
            if l.sealed { return true }
            return try process(&l, c, fd, continueIf)
          }
        }
        guard let done else { return false }
        if done { return true }
      } catch { return false }
    }
    return false
  }
  static func record(_ x: DownloadNativeAssemblyCandidate, continueIf: () -> Bool = { true })
    -> Bool
  {
    enqueue(x)
      && drain(directory: x.source.deletingLastPathComponent(), id: x.id, continueIf: continueIf)
  }
  private static func validDigest(_ s: String) -> Bool {
    s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }
  static func claim(_ args: [String: Any], continueIf: () -> Bool = { true }) -> [String: Any]? {
    guard let c = context(args), let requested = args["ranges"] as? [[String: Any]],
      !requested.isEmpty, requested.count <= maxSlots
    else { return nil }
    do {
      return try onLane(c.id) {
        try withDir(c) { fd, di -> [String: Any]? in
          guard continueIf(), live(c.id), var l = try readLedger(c, fd, di),
            l.version == 1, l.slots.count == requested.count
          else { return nil }
          var used = Set<Int>()
          var next: Int64 = 0
          for s in l.slots.sorted(by: { $0.from < $1.from }) {
            guard s.from == next else { return nil }
            next = s.to + 1
          }
          guard next == c.total else { return nil }
          let order = try requested.map { r -> Int in
            guard let task = r["taskId"] as? String, let i = index(task, parent: c.parent),
              used.insert(i).inserted, let j = l.slots.firstIndex(where: { $0.index == i }),
              let attempt = number(r["attemptGeneration"]), let from = number(r["from"]),
              let to = number(r["to"]),
              l.slots[j].task == task, Int64(l.slots[j].attempt) == attempt,
              l.slots[j].from == from, l.slots[j].to == to
            else { throw Fault.invalid }
            return j
          }
          if !l.sealed { try process(&l, c, fd, { continueIf() && live(c.id) }) }
          guard continueIf(), live(c.id), let owner = l.stage else { return nil }
          let digests = try order.map { j -> String in
            let s = l.slots[j]
            let url = c.dir.appendingPathComponent("\(s.index).part")
            guard continueIf(), live(c.id), let digest = s.digest, validDigest(digest),
              try IO.sourceProof(at: url, root: ioRoot(c.dir)) == s.proof
            else { throw Fault.invalid }
            return digest
          }
          let src = try leaf(fd, c.stage)
          let dst = try leaf(fd, c.settled)
          func ours(_ s: stat) -> Bool {
            regular(s) && identity(s) == owner && s.st_size == c.total
          }
          if let src { guard ours(src) else { return nil } }
          if let dst { guard l.sealed && ours(dst) else { return nil } }  // no unrelated replacement
          guard src != nil || dst != nil else { return nil }
          guard continueIf(), live(c.id) else { return nil }
          let alreadySealed = l.sealed
          if !alreadySealed || (src != nil && dst == nil) {
            guard let stamp = l.stamp,
              try IO.sourceProof(at: c.dir.appendingPathComponent(c.stage), root: ioRoot(c.dir))
                == stamp
            else { return nil }
          }
          if !l.sealed {
            l.sealed = true
            try save(l, c, fd)
          }  // recover an interruption at any step below
          if dst == nil {
            guard linkat(fd, c.stage, fd, c.settled, 0) == 0, fsync(fd) == 0 else { return nil }
          }
          guard let target = try leaf(fd, c.settled), ours(target) else { return nil }
          if let current = try leaf(fd, c.stage) {
            guard ours(current), target.st_nlink == 2, unlinkat(fd, c.stage, 0) == 0 else {
              return nil
            }
          }
          guard fsync(fd) == 0, let sole = try leaf(fd, c.settled), ours(sole), sole.st_nlink == 1
          else { return nil }
          // link/unlink legitimately changes ctime. Only the exceptional repeated
          // handoff needs to recheck the sealed bytes rather than the old stamp.
          if alreadySealed && dst != nil {
            let settled = c.dir.appendingPathComponent(c.settled)
            for (j, digest) in zip(order, digests) {
              let slot = l.slots[j]
              guard
                try IO.verify(
                  store: settled, owner: owner, offset: slot.from,
                  length: slot.to - slot.from + 1, digest: digest, root: ioRoot(c.dir),
                  continueIf: { continueIf() && live(c.id) })
              else { return nil }
            }
          }
          guard continueIf(), live(c.id) else { return nil }
          return ["id": c.id, "digests": digests]
        }
      }
    } catch { return nil }
  }
  // Only called by Dart after accepting a closed, attempt-qualified child.
  // Never take a path from the range payload: use the enrolled directory and
  // canonical index leaf. A previously observed inode cannot be substituted.
  static func commitRange(_ args: [String: Any], continueIf: () -> Bool = { true }) -> [String: Any]? {
    guard let c = context(args), let r = args["range"] as? [String: Any],
      let task = r["taskId"] as? String, let i = index(task, parent: c.parent),
      let a = number(r["attemptGeneration"]), let attempt = Int(exactly: a), attempt > 0,
      let from = number(r["from"]), let to = number(r["to"]), from <= to, to < c.total
    else { return nil }
    let conflict: [String: Any] = ["id": c.id, "conflict": true]
    do {
      return try onLane(c.id) {
        try withDir(c) { fd, di -> [String: Any]? in
          guard continueIf(), live(c.id), var l = try readLedger(c, fd, di), l.version == 2, !l.sealed
          else { return nil }
          let root = ioRoot(c.dir), url = c.dir.appendingPathComponent("\(i).part")
          let proof = try IO.sourceProof(at: url, root: root)
          guard proof.size == to - from + 1 else { return conflict }
          let expected = r["sourceDigest"] as? String
          guard r["sourceDigest"] == nil || expected.map(validDigest) == true else { return conflict }
          // This mode may only replay a pre-existing transport receipt. A hash
          // computed by Dart *after* noticing a ctime change is not permission
          // to create a new slot, promote a pending one or adopt another attempt.
          let strict = r["requireCommittedReceipt"] != nil
          let snapshotStrict = r["requireSnapshotReceipt"] != nil
          let attestWide = r["attestWideTransportReceipt"] != nil
          guard !(strict && snapshotStrict) else { return conflict }
          if attestWide {
            guard snapshotStrict, expected == nil,
              let flag = r["attestWideTransportReceipt"] as? NSNumber,
              CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue else { return conflict }
          } else if r["expectedRetainedPrefix"] != nil { return conflict }
          let existing = l.slots.firstIndex(where: { $0.index == i })
          if strict {
            guard let flag = r["requireCommittedReceipt"] as? NSNumber,
              CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue,
              let expected, let existing else { return conflict }
            let prior = l.slots[existing]
            guard prior.task == task, prior.attempt == attempt, prior.from == from, prior.to == to,
              prior.expectedDigest == nil, prior.digest == expected,
              prior.proof.id == proof.id, prior.proof.size == proof.size,
              prior.proof.msec == proof.msec, prior.proof.mnsec == proof.mnsec
            else { return conflict }
          }
          if snapshotStrict {
            guard let flag = r["requireSnapshotReceipt"] as? NSNumber,
              CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue,
              let existing, l.requiresLargeSnapshots == true else { return conflict }
            let prior = l.slots[existing]
            guard prior.task == task, prior.attempt == attempt, prior.from == from, prior.to == to,
              prior.snapshot != nil, prior.expectedDigest == nil,
              expected == nil || prior.digest == nil || prior.digest == expected,
              sameSourceExceptChangeTime(prior.proof, proof) else { return conflict }
            if attestWide {
              guard let retained = prior.retainedPrefix else { return conflict }
              if r["expectedRetainedPrefix"] != nil {
                guard retained > 0, number(r["expectedRetainedPrefix"]) == retained else { return conflict }
              }
            }
          }
          let j: Int
          var reattest = strict
          let current = Slot(task: task, index: i, attempt: attempt, from: from, to: to, proof: proof, digest: nil, expectedDigest: expected)
          if let found = existing {
            j = found
            let prior = l.slots[j]
            guard prior.task == task, prior.from == from, prior.to == to else { return conflict }
            if prior.attempt == attempt {
              guard expected == nil || prior.expectedDigest == nil || expected == prior.expectedDigest,
                expected == nil || prior.transportDigest == nil || expected == prior.transportDigest else { return conflict }
              if prior.digest == nil, prior.proof != proof {
                // A newly read Dart digest cannot bless a pending slot. Only a
                // native transport hash captured while that proof was current
                // permits process() to re-attest and commit the exact extent.
                guard !strict, (prior.transportDigest != nil || prior.snapshot != nil), prior.expectedDigest == nil,
                  sameSourceExceptChangeTime(prior.proof, proof) else { return conflict }
              } else if prior.proof != proof {
                // A metadata-only ctime change (e.g. file attributes) is not
                // necessarily a substituted range. Never refresh the stamp
                // without all three agreeing: a newly accepted Dart digest,
                // the immutable private committed digest, and both disk copies.
                // A pending slot has no historical committed content proof.
                guard prior.proof.id == proof.id, prior.proof.size == proof.size,
                  prior.proof.msec == proof.msec, prior.proof.mnsec == proof.mnsec,
                  prior.digest != nil,
                  (snapshotStrict && expected == nil) || (expected != nil && prior.digest == expected)
                else { return conflict }
                reattest = true
              }
            } else {
              guard prior.attempt < attempt, prior.digest == nil, expected != nil,
                !(l.requiresLargeSnapshots == true && proof.size > transportDigestLimit) else { return conflict }
              l.slots[j] = current
              try save(l, c, fd)
            }
          } else {
            guard !(l.requiresLargeSnapshots == true && proof.size > transportDigestLimit) else { return conflict }
            guard expected != nil else { return nil } // no independently captured transport receipt
            guard l.slots.count < maxSlots, !l.slots.contains(where: { $0.from <= to && from <= $0.to })
            else { return conflict }
            j = l.slots.count
            l.slots.append(current)
            try save(l, c, fd)
          }
          // Only expose the scope proven by the same private ledger row; a
          // typed ACK never reconstructs lineage from Dart or a late file read.
          func snapshotReply(_ digest: String) -> [String: Any] {
            var reply: [String: Any] = ["id": l.id, "digest": digest, "snapshotReceiptVerified": true]
            if attestWide, let retained = l.slots[j].retainedPrefix {
              reply["wideTransportReceiptVersion"] = 1
              reply["parentTaskId"] = l.parent
              reply["taskId"] = l.slots[j].task
              reply["attemptGeneration"] = l.slots[j].attempt
              reply["from"] = l.slots[j].from
              reply["to"] = l.slots[j].to
              reply["total"] = l.total
              reply["retainedPrefix"] = retained
            }
            return reply
          }
          var confirmedSource = proof
          if l.slots[j].digest == nil {
            do {
              if try !process(&l, c, fd, continueIf, only: i) {
                return snapshotPending(l, c, j)
              }
            } catch IO.Failure.cancelled {
              if l.slots[j].snapshot != nil, live(c.id) { return snapshotPending(l, c, j) }
              throw IO.Failure.cancelled
            }
            // A metadata change between this call's stat and the worker's
            // stat may itself have been fully re-attested by process().
            confirmedSource = l.slots[j].proof
          }
          let stage = c.dir.appendingPathComponent(c.settled)
          guard continueIf(), live(c.id), let owner = l.stage, let stamp = l.stamp,
            let digest = l.slots[j].digest, validDigest(digest) else { return nil }
          let sourceNow = try IO.sourceProof(at: url, root: root)
          guard expected == nil || expected == digest else { return conflict }
          if sourceNow != confirmedSource {
            if snapshotStrict && sameSourceExceptChangeTime(confirmedSource, sourceNow) {
              return snapshotPending(l, c, j)
            }
            return conflict
          }
          let now = try IO.sourceProof(at: stage, root: root)
          guard now.id == owner else { return conflict }
          if snapshotStrict && now != stamp { reattest = true }
          if reattest && snapshotStrict {
            // The older committed-only bridge retains its exact semantics.
            // New large receipts can re-attest raw full digest in bounded
            // read-only blocks (no 640MiB re-read on every ACK).
            let key = progressKey(c.id, l.slots[j])
            var state = replayFor(key, source: proof, stage: now, offset: from, digest: digest)
            let length = min(snapshotBlockBytes, proof.size - state.offset)
            guard length > 0 else { rememberReplay(key, nil); return conflict }
            do {
              let done = try IO.advanceCommittedHash(&state, source: url, stage: stage,
                length: length, root: root, continueIf: { continueIf() && live(c.id) })
              guard continueIf(), live(c.id) else { return snapshotPending(l, c, j) }
              guard try IO.sourceProof(at: url, root: root) == proof,
                    try IO.sourceProof(at: stage, root: root) == now else { return conflict }
              if !done {
                rememberReplay(key, state)
                return snapshotPending(l, c, j)
              }
              rememberReplay(key, nil)
              return snapshotReply(digest)
            } catch IO.Failure.cancelled {
              return snapshotPending(l, c, j)
            } catch IO.Failure.identity {
              rememberReplay(key, nil)
              if let fresh = try? IO.sourceProof(at: url, root: root), fresh != proof,
                 sameSourceExceptChangeTime(proof, fresh),
                 (try? IO.sourceProof(at: stage, root: root)) == now {
                return snapshotPending(l, c, j)
              }
              return conflict
            } catch IO.Failure.digest { rememberReplay(key, nil); return conflict }
              catch IO.Failure.extent { rememberReplay(key, nil); return conflict }
          }
          if reattest {
            // Read both exact immutable extents, even when the stage stamp
            // otherwise matches. Verify the captured proofs on open and after
            // hashing. Do not rewrite the stage or refresh its plan-wide stamp.
            guard now.size <= l.total else { return conflict }
            do {
              guard try IO.verify(store: url, owner: proof.id, offset: 0, length: proof.size,
                      digest: digest, requiredProof: proof, root: root, continueIf: { continueIf() && live(c.id) }),
                try IO.verify(store: stage, owner: owner, offset: from, length: to - from + 1,
                      digest: digest, requiredProof: now, root: root, continueIf: { continueIf() && live(c.id) }),
                try IO.sourceProof(at: url, root: root) == proof,
                try IO.sourceProof(at: stage, root: root) == now else { return conflict }
            } catch IO.Failure.identity { return conflict }
              catch IO.Failure.extent { return conflict }
              catch IO.Failure.digest { return conflict }
            guard continueIf(), live(c.id) else { return nil }
            // Verification-only cannot rewrite even the private source proof.
            // Preserve its original transport provenance for strict replay.
            if !strict && !snapshotStrict {
              l.slots[j].proof = proof
              try save(l, c, fd)
            }
            // A later edit remains a conflict, even if the new private proof
            // is already durable. A lost ACK can replay this verified stamp.
            guard try IO.sourceProof(at: url, root: root) == proof,
                  try IO.sourceProof(at: stage, root: root) == now else { return conflict }
          } else if now != stamp {
            guard try IO.verify(store: stage, owner: owner, offset: from, length: to - from + 1,
                    digest: digest, root: root, continueIf: { continueIf() && live(c.id) }) else { return conflict }
          }
          guard continueIf(), live(c.id) else { return nil }
          if strict { return ["id": c.id, "digest": digest, "committedReceiptVerified": true] }
          if snapshotStrict {
            rememberReplay(progressKey(c.id, l.slots[j]), nil)
            return snapshotReply(digest)
          }
          guard fsync(fd) == 0, try withJournal(l.version, c, fd, { fsync($0) == 0 }) else { return nil }
          return ["id": c.id, "digest": digest]
        }
      }
    } catch Fault.conflict { return conflict } catch { return nil }
  }

  // This switches the writer for the *entire* file. A sibling checked by
  // Swift but not yet journalled by Dart cannot be overwritten by its later
  // fallback. A byte/mtime check now would not protect a subsequent write.
  private static func handoffCoverage(_ args: [String: Any], _ c: Context, _ l: Ledger) -> Bool {
    let offered: [[String: Any]]
    if let raw = args["adopted"] {
      guard let rows = raw as? [[String: Any]], rows.count <= maxSlots else { return false }
      offered = rows
    } else { offered = [] }
    let bound = (args["range"] as? [String: Any])?["taskId"] as? String
    let byIndex = Dictionary(uniqueKeysWithValues: l.slots.map { ($0.index, $0) })
    var matched = Set<Int>()
    for r in offered {
      guard let task = r["taskId"] as? String, let i = index(task, parent: c.parent),
        matched.insert(i).inserted, let s = byIndex[i], s.task == task,
        let a = number(r["attemptGeneration"]), a == Int64(s.attempt),
        let from = number(r["from"]), from == s.from, let to = number(r["to"]), to == s.to,
        let digest = r["digest"] as? String, validDigest(digest), s.digest == digest
      else { return false }
    }
    // A pending native source also holds stronger provenance. Leave native
    // running until it can offer a digest and Dart has durably accepted it.
    return l.slots.allSatisfy { slot in
      (slot.snapshot == nil || slot.digest != nil) &&
        (slot.task == bound || matched.contains(slot.index))
    }
  }

  // After a nil/lost slot acknowledgement, only this exact, closed original
  // may fall back to Dart. A lost *conflict* must not become authorization.
  private static func handoffRange(_ raw: Any?, _ c: Context, _ l: Ledger, _ fd: Int32,
                                   _ keep: () -> Bool) throws -> Bool {
    guard let raw else { return true }
    guard let r = raw as? [String: Any], let task = r["taskId"] as? String,
      let i = index(task, parent: c.parent), let a = number(r["attemptGeneration"]),
      let attempt = Int(exactly: a), attempt > 0,
      let from = number(r["from"]), let to = number(r["to"]), from <= to, to < l.total,
      let digest = r["sourceDigest"] as? String, validDigest(digest), keep()
    else { return false }
    let source = c.dir.appendingPathComponent("\(i).part"), root = ioRoot(c.dir)
    // The fallback switches the whole writer, not only this slot. A sibling
    // already observed by native may itself have been replaced in Files.
    for sibling in l.slots where sibling.index != i {
      guard keep() else { return false }
      let name = "\(sibling.index).part"
      if let present = try leaf(fd, name) {
        guard regular(present), present.st_nlink == 1,
          try IO.sourceProof(at: c.dir.appendingPathComponent(name), root: root) == sibling.proof
        else { return false }
      } else if sibling.digest == nil { return false }
    }
    let p = try IO.sourceProof(at: source, root: root)
    guard p.size == to - from + 1,
      l.requiresLargeSnapshots != true || p.size <= transportDigestLimit ||
        l.slots.contains(where: { $0.index == i && $0.snapshot != nil && $0.digest != nil })
    else { return false }
    if let prior = l.slots.first(where: { $0.index == i }) {
      guard prior.task == task, prior.attempt == attempt, prior.from == from, prior.to == to,
        prior.proof == p, prior.expectedDigest == nil || prior.expectedDigest == digest
      else { return false }
      if let committed = prior.digest { return committed == digest }
    } else if l.slots.contains(where: { $0.from <= to && from <= $0.to }) { return false }
    return try IO.verify(store: source, owner: p.id, offset: 0, length: p.size,
                         digest: digest, root: root, continueIf: keep)
  }

  // Freezes *all* potential native mutations under the same plan lane.
  // Partials are valid: Dart's private per-slot manifest is the only authority
  // for which extents it adopts. Unknown ledger/foreign inode never discarded.
  static func sealIncremental(_ args: [String: Any], continueIf: () -> Bool = { true }) -> Bool {
    guard let c = context(args) else { return false }
    return (try? onLane(c.id) {
      try withDir(c) { fd, di in
        guard continueIf(), live(c.id) else { return false }
        let stopOnly = (args["stopOnly"] as? Bool) == true
        guard !stopOnly || args["range"] == nil else { return false }
        let existing = try readLedger(c, fd, di)
        var l = existing ?? Ledger(version: 2, id: c.id, parent: c.parent, total: c.total, directory: di)
        guard l.version == 2 else { return false }
        if stopOnly {
          // Quiescence for confirmed cancellation, *not* an ownership proof.
          // In particular a damaged/missing/foreign stage must remain cancellable.
          l.sealed = true
          try save(l, c, fd, create: existing == nil)
          return true
        }
        guard handoffCoverage(args, c, l),
          try handoffRange(args["range"], c, l, fd, { continueIf() && live(c.id) }) else { return false }
        if existing == nil, try leaf(fd, c.stage) != nil { return false }
        if l.sealed, l.handedOff == true {
          let current = try leaf(fd, c.settled)
          if let owner = l.stage {
            guard let current, regular(current), current.st_nlink == 1, identity(current) == owner else { return false }
          } else if current != nil { return false }
          return try withJournal(l.version, c, fd) { fsync($0) == 0 }
        }
        let root = ioRoot(c.dir), stage = c.dir.appendingPathComponent(c.settled)
        if let owner = l.stage {
          let current = try IO.sourceProof(at: stage, root: root)
          guard current.id == owner else { return false }
          if current != l.stamp {
            for s in l.slots {
              guard let digest = s.digest else { continue }
              guard try IO.verify(store: stage, owner: owner, offset: s.from, length: s.to - s.from + 1,
                      digest: digest, root: root, continueIf: { continueIf() && live(c.id) }) else { return false }
            }
            guard try IO.sourceProof(at: stage, root: root) == current else { return false }
          }
        } else if try leaf(fd, c.settled) != nil {
          return false
        }
        guard continueIf(), live(c.id) else { return false }
        l.sealed = true
        l.handedOff = true
        try save(l, c, fd, create: existing == nil)
        return true
      }
    }) ?? false
  }

  static func requestStop(id: String) {
    guard validId(id) else { return }
    stopLock.lock()
    stopping.insert(id)
    stopLock.unlock()
  }
  static func retire(_ args: [String: Any]) {
    guard let c = context(args, wantsTotal: false) else { return }
    requestStop(id: c.id)
    discardHashes(c.id)
    defer {
      stopLock.lock()
      stopping.remove(c.id)
      stopLock.unlock()
    }
    try? onLane(c.id) {
      try withDir(c) { fd, di in
        guard let l = try readLedger(c, fd, di) else { return }
        let terminal = (args["deleteOnConfirmedCancel"] as? Bool) == true ||
          (args["deleteOnConfirmedCompletion"] as? Bool) == true
        if let owner = l.stage {
          if l.version == 1, let n = try leaf(fd, c.stage), regular(n), identity(n) == owner {
            guard unlinkat(fd, c.stage, 0) == 0 else { throw Fault.invalid }
          }
          // Never unlink the handed-off store on an ambiguous Dart manifest write.
          if l.sealed, ((l.version == 1 && (args["discardUnadoptedClaim"] as? Bool) == true) ||
                        (l.version == 2 && terminal)),
            let n = try leaf(fd, c.settled), regular(n), identity(n) == owner, n.st_nlink == 1
          {
            guard unlinkat(fd, c.settled, 0) == 0 else { throw Fault.invalid }
          }
        }
        // Never resurrect a v2 writer while the handed-off store survives.
        if l.version == 2, !terminal, try leaf(fd, c.settled) != nil {
          var sealed = l
          sealed.sealed = true
          try save(sealed, c, fd)
          return
        }
        if l.version == 2, let metadata = try privateJournalDirectory(c, create: false) {
          defer { _ = close(metadata) }
          for slot in l.slots {
            if let snapshot = slot.snapshot, !IO.retireSnapshot(snapshot, privateDir: metadata) {
              // An uncertain or substituted private file is never unlinked.
              throw Fault.invalid
            }
          }
        }
        guard fsync(fd) == 0,
          try withJournal(l.version, c, fd, { unlinkat($0, c.ledger, 0) == 0 && fsync($0) == 0 })
        else {
          throw Fault.invalid
        }
      }
    }
  }
}
