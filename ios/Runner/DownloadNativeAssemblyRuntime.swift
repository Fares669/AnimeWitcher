#if os(iOS)
import Foundation
import CoreFoundation
import Darwin
import BackgroundTasks
import UIKit

/// Positive evidence from exactly one observed plugin execution. Pin the
/// temporary inode before the plugin moves it, never copy or retain its bytes
/// here. Failed/ambiguous moves and replaced numbered paths fall back to Dart.
struct DownloadAssemblyReceipt {
  let id: String, identity: DownloadRangeIdentity, source: URL
  let from: Int64, to: Int64, total: Int64
  let pin: DownloadNativeAssemblyIO.PinnedSource
  // Zero means the complete original request was observed. Positive is the
  // exact offset authenticated by the native resume/claim predecessor.
  let retainedPrefix: Int64

  // Supplied only by the native URLSession delegate and evaluated lazily on
  // a real suffix response. Neither task JSON nor a late file hash can supply
  // this witness. The delegate binds it to the exact concrete writer/claim.
  typealias VerifiedRetainedPrefix = (String, DownloadRangeIdentity, String, Int64, Int64, Int64) -> Int64?
  static func matchesDaemonClaim(_ description: String?, taskId: String, nativeGeneration: Int64,
                                 expected: String, proven: String) -> Bool {
    nativeGeneration > 0 && DownloadNativeAssemblyRuntime.validID(expected) && expected == proven &&
      description == "bd2:\(nativeGeneration):\(taskId)"
  }
  static func parse(taskJSON: String, request: URLRequest?, response: URLResponse?, temporary: URL,
                    identity: DownloadRangeIdentity, originalRequest: URLRequest? = nil,
                    verifiedRetainedPrefix: VerifiedRetainedPrefix? = nil) -> Self? {
    guard let json = try? JSONSerialization.jsonObject(with: Data(taskJSON.utf8)) as? [String: Any],
          json["taskId"] as? String == identity.taskId,
          json["group"] as? String == "animewitcher_parts",
          let raw = json["metaData"] as? String,
          let meta = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
          meta["parentTaskId"] as? String == identity.parentTaskId,
          DownloadRangeIdentity.positiveInteger(meta["attemptGeneration"]) == identity.generation,
          let id = meta["nativeAssemblyId"] as? String, DownloadNativeAssemblyRuntime.validID(id),
          let totalInt = DownloadRangeIdentity.positiveInteger(meta["nativeAssemblyTotal"]),
          let directory = json["directory"] as? String, let filename = json["filename"] as? String,
          let base = json["baseDirectory"] as? NSNumber, CFGetTypeID(base) != CFBooleanGetTypeID(),
          let recorded = json["headers"] as? [String: String], let request,
          request.httpMethod == "GET", let http = response as? HTTPURLResponse, http.statusCode == 206,
          let currentRange = request.value(forHTTPHeaderField: "Range"),
          (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity" else { return nil }
    let recordedRanges = recorded.filter { $0.key.caseInsensitiveCompare("Range") == .orderedSame }.map(\.value)
    guard recordedRanges.count == 1, let range = recordedRanges.first, range.hasPrefix("bytes=") else { return nil }
    let total = Int64(totalInt), bounds = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
    guard bounds.count == 2, let from = Int64(bounds[0]), let to = Int64(bounds[1]),
          from >= 0, to >= from, to < total, range == "bytes=\(from)-\(to)" else { return nil }
    let fullLength = to - from + 1
    let contentRange = http.value(forHTTPHeaderField: "Content-Range")?.lowercased()
    let validators = recorded.filter { $0.key.caseInsensitiveCompare("If-Range") == .orderedSame }.map(\.value)
    let retainedPrefix: Int64
    if currentRange == range && contentRange == "bytes \(from)-\(to)/\(total)" {
      // Original full-slot delivery, including a genuine zero-offset restart.
      if let length = http.value(forHTTPHeaderField: "Content-Length"), Int64(length) != fullLength { return nil }
      retainedPrefix = 0
    } else {
      // Foundation can retain a predecessor's Range on currentRequest even
      // when the actual HTTP response starts at the latest resume offset.
      // The complete OS tempfile belongs to this slot only if the package
      // witnessed the continuous validated transfer through each pause.
      guard let tag = request.value(forHTTPHeaderField: "If-Range"), validators == [tag],
            tag.utf8.count >= 2, tag.utf8.first == 0x22, tag.utf8.last == 0x22,
            tag.dropFirst().dropLast().utf8.allSatisfy({ $0 == 0x21 || (0x23...0x7e).contains($0) || $0 >= 0x80 }),
            http.value(forHTTPHeaderField: "ETag") == tag,
            let originalRequest, originalRequest.httpMethod == "GET",
            originalRequest.value(forHTTPHeaderField: "Range") == range,
            originalRequest.value(forHTTPHeaderField: "If-Range") == tag,
            let url = json["url"] as? String, !url.isEmpty,
            originalRequest.url?.absoluteString == url, request.url?.absoluteString == url,
            http.url?.absoluteString == url, currentRange.hasPrefix("bytes="),
            let expectedClaim = meta["awCapacityClaimId"] as? String,
            DownloadNativeAssemblyRuntime.validID(expectedClaim),
            let retained = verifiedRetainedPrefix?(id, identity, expectedClaim, from, to, total),
            retained > 0, retained < fullLength else { return nil }
      let suffix = from + retained
      let currentBounds = currentRange.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
      guard currentBounds.count == 2, let currentStart = Int64(currentBounds[0]),
            currentStart >= from, currentStart <= suffix,
            currentRange == "bytes=\(currentStart)-\(to)",
            contentRange == "bytes \(suffix)-\(to)/\(total)",
            http.value(forHTTPHeaderField: "Content-Length") == String(fullLength - retained) else { return nil }
      retainedPrefix = retained
    }
    if let validator = request.value(forHTTPHeaderField: "If-Range") {
      guard validators == [validator], !validator.hasPrefix("W/"),
            http.value(forHTTPHeaderField: validator.hasPrefix("\"") ? "ETag" : "Last-Modified") == validator else { return nil }
    } else if !validators.isEmpty { return nil }
    let index = identity.taskId.dropFirst(identity.parentTaskId.count + ".part.".count)
    guard let number = Int(index), number >= 0, String(number) == String(index), filename == "\(number).part",
          !directory.contains("\\"), !directory.contains("\0"), !directory.split(separator: "/").contains("..") else { return nil }
    let dir: URL
    if base.doubleValue == 0, !directory.hasPrefix("/"), let docs = DownloadNativeAssemblyRuntime.documents {
      dir = docs.appendingPathComponent(directory)
    } else if base.doubleValue == 4 {
      dir = URL(fileURLWithPath: "/" + directory.drop(while: { $0 == "/" }))
    } else { return nil }
    guard let safe = DownloadNativeAssemblyRuntime.trustedDirectory(dir.path),
          let pin = try? DownloadNativeAssemblyIO.pinCallbackFile(at: temporary, expectedLength: to - from + 1) else { return nil }
    return Self(id: id, identity: identity, source: safe.appendingPathComponent(filename),
      from: from, to: to, total: total, pin: pin, retainedPrefix: retainedPrefix)
  }
  func accepted(then completion: @escaping () -> Void = {}) {
    guard let proof = try? DownloadNativeAssemblyIO.qualify(pin, numberedSource: source) else { completion(); return }
    DownloadNativeAssemblyRuntime.accept(.init(id: id, parentTaskId: identity.parentTaskId, taskId: identity.taskId,
      attemptGeneration: identity.generation, from: from, to: to, total: total, source: source,
      sourceProof: proof, pinnedSource: pin, retainedPrefix: retainedPrefix), then: completion)
  }
}

/// The journal is authoritative. Hints contain only bounded relative directories
/// and random epochs. Losing a hint affects scheduling only, never integrity.
enum DownloadNativeAssemblyRuntime {
  static let identifier = "com.animewitcher.app.range-assembly"
  private static let key = "AnimeWitcher.RangeAssembly.Pending.v1"
  private static let admission = DispatchQueue(label: "com.animewitcher.assembly.admit", qos: .utility, attributes: .concurrent)
  private static let worker = DispatchQueue(label: "com.animewitcher.assembly.drain", qos: .utility)
  private static let commands = DispatchQueue(label: "com.animewitcher.assembly.claim", qos: .userInitiated, attributes: .concurrent)
  private static let lock = NSLock()
  private static let fenceLock = NSLock()
  private struct ReceiptKey: Hashable { let id: String; let task: String? }
  private static var fences: [ReceiptKey:(DispatchGroup, Int)] = [:]
  private static let deliveries = DispatchGroup()
  static func afterAdmissions(_ done: @escaping () -> Void) {
    deliveries.notify(queue: .main, execute: done)
  }
  // 64 KiB monotonic filter over the random plan ID. A collision simply keeps
  // a new plan on Dart. Never re-enroll a retired epoch from a late command.
  private static var tombstones = [UInt64](repeating: 0, count: 8192)
  private static func retired(_ id: String, marking: Bool = false) -> Bool {
    guard validID(id) else { return true }
    let chars = Array(id.utf8); var found = true
    fenceLock.lock(); defer { fenceLock.unlock() }
    for i in [0, 8, 16, 24] {
      var n = 0
      for char in chars[i..<(i+5)] { n = (n << 4) | Int(char <= 57 ? char-48 : char-87) }
      let slot = (n >> 6) & 8191, bit = UInt64(1) << (n & 63)
      found = found && (tombstones[slot] & bit != 0)
      if marking { tombstones[slot] |= bit }
    }
    return found
  }
  // Enter synchronously *before* forwarding didFinishDownloadingTo: inside
  // the original callback the plugin can already emit a terminal Dart event.
  static func trackReceipt(_ id: String, taskId: String? = nil) -> () -> Void {
    // Full claims wait for the plan; incremental commits wait for just their
    // own package callback. An unrelated slower sibling cannot delay them.
    let plan = ReceiptKey(id: id, task: nil)
    let keys = taskId.map { [plan, ReceiptKey(id: id, task: $0)] } ?? [plan]
    fenceLock.lock()
    for key in keys {
      let (group, count) = fences[key] ?? (DispatchGroup(), 0)
      group.enter(); fences[key] = (group, count + 1)
    }
    deliveries.enter(); fenceLock.unlock()
    var ended = false
    return {
      fenceLock.lock(); defer { fenceLock.unlock() }
      guard !ended else { return }; ended = true
      for key in keys {
        guard let (group, count) = fences[key] else { continue }
        if count == 1 { fences.removeValue(forKey: key) } else { fences[key] = (group, count - 1) }
        group.leave()
      }
      deliveries.leave()
    }
  }
  private static func receiptFence(_ id: String, taskId: String?) -> DispatchGroup? {
    fenceLock.lock(); defer { fenceLock.unlock() }
    return fences[ReceiptKey(id: id, task: taskId)]?.0
  }
  private struct Hint: Codable { var path: String; var revision: UUID; var retries: Int }
  private static var hints: [String:Hint] = {
    guard let data = UserDefaults.standard.data(forKey: key), data.count <= 256 * 1024,
          let entries = try? JSONDecoder().decode([String:Hint].self, from: data), entries.count <= 64 else { return [:] }
    return entries
  }()
  @MainActor private static var registered = false
  @MainActor private static var requested = false
  @MainActor private static var active: Lease?
  @MainActor private static var pendingKick = false
  static var documents: URL? { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first }
  static func validID(_ value: String) -> Bool {
    value.utf8.count == 32 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }
  static func trustedDirectory(_ path: String) -> URL? {
    guard path.hasPrefix("/"), path.utf8.count <= 3000, !path.contains("\0"), !path.contains("\\"),
          !path.split(separator: "/").contains(".."), let docs = documents else { return nil }
    let canonical = docs.resolvingSymlinksInPath()
    var roots = Set([docs.path, canonical.path])
    // /var is an Apple platform alias; never resolve a caller-supplied prefix.
    if canonical.path.hasPrefix("/private/var/") { roots.insert(String(canonical.path.dropFirst(8))) }
    let components = (path as NSString).pathComponents
    for root in roots {
      let prefix = (root as NSString).pathComponents
      guard components.starts(with: prefix) else { continue }
      let tail = Array(components.dropFirst(prefix.count))
      guard (3...32).contains(tail.count), tail.first == "Downloads", tail[1] == "anime",
            let leaf = tail.last, leaf.count > 6, leaf.hasSuffix(".parts"),
            !tail.contains(where: { $0 == "." || $0 == ".." || $0.isEmpty || $0.utf8.count > 255 }) else { continue }
      return tail.reduce(canonical) { $0.appendingPathComponent($1) }
    }
    return nil
  }
  // The planner returns a relative path on iOS. The package normally creates
  // the title directory on its first finished range; enrollment precedes it.
  // Traverse from the trusted Documents descriptor. mkdirat only for missing
  // components of that exact managed path; a file or symlink is never replaced.
  private static func ensurePlanDirectory(_ directory: URL) -> Bool {
    guard let docs = documents, let dir = trustedDirectory(directory.path),
          dir.path == directory.path else { return false }
    let root = docs.resolvingSymlinksInPath(), pieces = dir.pathComponents.dropFirst(root.pathComponents.count)
    let flags = O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW
    var fd = open(root.path, flags)
    guard fd >= 0 else { return false }; defer { close(fd) }
    for component in pieces {
      var next = openat(fd, component, flags)
      if next < 0 && errno == ENOENT {
        guard mkdirat(fd, component, mode_t(0o700)) == 0 || errno == EEXIST else { return false }
        next = openat(fd, component, flags)
      }
      guard next >= 0 else { return false }
      close(fd); fd = next
    }
    return true
  }
  private static func withHints<T>(_ body: (inout [String:Hint]) -> T) -> T {
    lock.lock(); defer { lock.unlock() }; return body(&hints)
  }
  private static func save(_ value: [String:Hint]) {
    if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
  }
  static func accept(_ item: DownloadNativeAssemblyCandidate, then completion: @escaping () -> Void = {}) {
    admission.async {
      defer { completion() }
      guard !retired(item.id), let docs = documents?.resolvingSymlinksInPath().standardizedFileURL,
            let directory = trustedDirectory(item.source.deletingLastPathComponent().path),
            DownloadNativeAssemblyCoordinator.enqueue(item) else { return }
      let suffix = String(directory.path.dropFirst(docs.path.count + 1))
      let remembered = withHints { rows in
        guard !retired(item.id) else { return false }
        if rows[item.id] == nil && rows.count >= 64,
           let exhausted = rows.first(where: { $0.value.retries >= 2 })?.key { rows.removeValue(forKey: exhausted) }
        guard rows[item.id] != nil || rows.count < 64 else { return false }
        rows[item.id] = Hint(path: suffix, revision: UUID(), retries: 0); save(rows); return true
      }
      if remembered { DispatchQueue.main.async { scheduleIfNeeded(); kick() } }
    }
  }
  @MainActor static func install() {
    guard !registered else { return }
    registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
      MainActor.assumeIsolated {
        guard let task = task as? BGProcessingTask else { task.setTaskCompleted(success: false); return }
        requested = false
        let lease = Lease(), finish = Finish()
        finish.action = { ok in task.expirationHandler = nil; task.setTaskCompleted(success: ok); if ok { settleRequest() } }
        task.expirationHandler = { lease.stop(); DispatchQueue.main.async { finish.once(false) } }
        // Pre-schedule remaining credit before heavy work; expiry never needs disk I/O.
        let snapshot = withHints { rows in
          let selected = rows.filter { $0.value.retries < 2 }
          for id in selected.keys { rows[id]?.retries += 1 }
          save(rows); return selected
        }
        scheduleIfNeeded()
        worker.async { let ok = drain(snapshot, lease: lease); DispatchQueue.main.async {
          finish.once(ok && lease.live)
        } }
      }
    }
    scheduleIfNeeded()
  }
  @MainActor private static func scheduleIfNeeded() {
    guard registered, !requested, withHints({ $0.values.contains { $0.retries < 2 } }) else { return }
    let request = BGProcessingTaskRequest(identifier: identifier)
    request.requiresExternalPower = false; request.requiresNetworkConnectivity = false
    do { try BGTaskScheduler.shared.submit(request); requested = true } catch { /* OS discretion; data intact */ }
  }
  @MainActor private static func settleRequest() {
    if requested && !withHints({ $0.values.contains { $0.retries < 2 } }) {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier); requested = false
    }
  }
  private final class Lease: @unchecked Sendable {
    private let gate = NSLock(); private var stopped = false
    var live: Bool { gate.lock(); defer { gate.unlock() }; return !stopped }
    func stop() { gate.lock(); stopped = true; gate.unlock() }
  }
  @MainActor private final class Finish {
    var action: ((Bool) -> Void)?
    func once(_ ok: Bool) { let fn = action; action = nil; fn?(ok) }
  }
  @MainActor private static func kick() {
    if active != nil { pendingKick = true; return }
    let lease = Lease(); active = lease
    let finish = Finish()
    let token = UIApplication.shared.beginBackgroundTask(withName: "Settle downloaded ranges") {
      // UIKit calls expiry on main; surrender the token before returning.
      // Stop cooperatively. Never wait here for disk or receipt admission.
      lease.stop(); finish.once(false)
    }
    guard token != .invalid else { active = nil; return }
    finish.action = { completed in
      UIApplication.shared.endBackgroundTask(token); active = nil; if completed { settleRequest() }
      let again = pendingKick && completed; pendingKick = false
      if again { kick() }
    }
    // UIKit can deny or expire immediately. If it called out before returning
    // a valid token, release that token now and don't dispatch a stopped drain.
    guard lease.live else { finish.once(false); return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { lease.stop(); finish.once(false) }
    worker.async { _ = drain(withHints { $0 }, lease: lease); DispatchQueue.main.async {
      let completed = lease.live; lease.stop(); finish.once(completed)
    } }
  }
  private static func drain(_ snapshot: [String:Hint], lease: Lease) -> Bool {
    var done = true
    for (id, hint) in snapshot {
      guard lease.live else { return false }
      if retired(id) { continue }
      guard validID(id), let docs = documents,
            let dir = trustedDirectory(docs.appendingPathComponent(hint.path).path) else { done = false; continue }
      guard DownloadNativeAssemblyCoordinator.drain(directory: dir, id: id, continueIf: { lease.live && !retired(id) }) else { done = false; continue }
      withHints { rows in if rows[id]?.revision == hint.revision { rows.removeValue(forKey: id); save(rows) } }
    }
    return done
  }
  enum Method: String {
    case begin = "beginNativeAssembly", claim = "claimNativeAssembly", retire = "retireNativeAssembly"
    case beginIncremental = "beginIncrementalNativeAssembly", commit = "commitNativeAssemblyRange"
    case verifyCommitted = "verifyCommittedNativeAssemblyRange"
    case beginLargeSnapshots = "beginLargeRangeSnapshotAssemblyV1"
    case commitHistoricalSnapshot = "commitHistoricalNativeAssemblyRange"
    case attestWideTransport = "attestWideNativeAssemblyRangeV1"
    case seal = "sealIncrementalNativeAssembly"
  }
  static func method(_ name: String, args: [String:Any], result: @escaping (Any?) -> Void) {
    guard let method = Method(rawValue: name) else { result(nil); return }
    guard let path = args["directory"] as? String, let dir = trustedDirectory(path),
          let id = args["id"] as? String, validID(id) else {
      result(method == .begin || method == .beginIncremental || method == .seal ? false : nil); return
    }
    var normalized = args; normalized["directory"] = dir.path
    let arguments = normalized
    if method == .retire { _ = retired(id, marking: true) }
    let deadline = DispatchTime.now() + .seconds(3)
    commands.async {
      switch method {
      case .begin, .beginIncremental, .beginLargeSnapshots:
        var enrolled = false
        if !retired(id), DownloadNativeWaitingQueue.nativePromotionAvailable, ensurePlanDirectory(dir) {
          switch method {
          case .beginLargeSnapshots: enrolled = DownloadNativeAssemblyCoordinator.beginLargeSnapshots(arguments)
          case .beginIncremental: enrolled = DownloadNativeAssemblyCoordinator.beginIncremental(arguments)
          default: enrolled = DownloadNativeAssemblyCoordinator.begin(arguments)
          }
        }
        if enrolled && retired(id) {
          // Only the explicit v2 seal may hand its shared stage to Dart.
          if method == .begin { DownloadNativeAssemblyCoordinator.retire(arguments) }
          enrolled = false
        }
        let accepted = enrolled
        DispatchQueue.main.async {
          if method == .beginLargeSnapshots {
            result(accepted && !retired(id) ? ["id": id, "largeRangeSnapshotsVersion": 1, "ready": true] : nil)
          } else { result(accepted && !retired(id)) }
        }
      case .claim, .commit, .verifyCommitted, .commitHistoricalSnapshot, .attestWideTransport:
        // A distinct method never permits older binaries to silently treat a
        // verification-only request as a normal (possibly stage-creating) commit.
        let range = arguments["range"] as? [String:Any]
        if method == .attestWideTransport {
          guard let flag = range?["attestWideTransportReceipt"] as? NSNumber,
            CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue,
            range?["sourceDigest"] == nil else { DispatchQueue.main.async { result(nil) }; return }
        } else if range?["attestWideTransportReceipt"] != nil || range?["expectedRetainedPrefix"] != nil {
          DispatchQueue.main.async { result(nil) }; return
        }
        if method == .verifyCommitted || method == .commitHistoricalSnapshot || method == .attestWideTransport {
          let key = method == .verifyCommitted ? "requireCommittedReceipt" : "requireSnapshotReceipt"
          let other = method == .verifyCommitted ? "requireSnapshotReceipt" : "requireCommittedReceipt"
          guard let flag = range?[key] as? NSNumber,
            CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue, range?[other] == nil
          else { DispatchQueue.main.async { result(nil) }; return }
        } else if range?["requireCommittedReceipt"] != nil || range?["requireSnapshotReceipt"] != nil {
          DispatchQueue.main.async { result(nil) }; return
        }
        let taskId = range?["taskId"] as? String
        guard method == .claim || (taskId?.isEmpty == false && (taskId?.utf8.count ?? 0) <= 1100) else {
          DispatchQueue.main.async { result(nil) }; return
        }
        let allowed = { DispatchTime.now() < deadline && !retired(id) }
        // This is a work budget, not a delivery deadline. A suspended main
        // queue may receive a positively verified result long after disk I/O.
        let deadlineReply: () -> [String: Any]? = {
          method != .claim && DispatchTime.now() >= deadline && !retired(id)
            ? ["id": id, "deferred": true] : nil
        }
        guard allowed(), receiptFence(id, taskId: method == .claim ? nil : taskId)?.wait(timeout: deadline) != .timedOut, allowed() else {
          let reply = deadlineReply()
          DispatchQueue.main.async { result(retired(id) ? nil : reply) }; return
        }
        if method != .claim {
          // A slow negative disk/owner result is still negative. Defer only
          // when the worker actually observed the budget expiring.
          var exhausted = false
          let answer = DownloadNativeAssemblyCoordinator.commitRange(arguments) {
            guard DispatchTime.now() < deadline else { exhausted = true; return false }
            return !retired(id)
          }
          let reply = answer ?? (exhausted ? deadlineReply() : nil)
          // Still fence a later writer handoff or cancel at delivery; never
          // hide a genuine conflict behind the fact that time has passed.
          DispatchQueue.main.async { result(retired(id) ? nil : reply) }
        } else {
          let answer = DownloadNativeAssemblyCoordinator.claim(arguments, continueIf: allowed)
          DispatchQueue.main.async { result(allowed() ? answer : nil) }
        }
      case .seal:
        // Unlike retire, this is a durable ownership transfer, not cleanup.
        // The coordinator serializes it with writers. A timeout, malformed
        // plan or uncertain write must never authorize a Dart writer.
        var exhausted = false
        let sealed = DownloadNativeAssemblyCoordinator.sealIncremental(arguments) {
          guard DispatchTime.now() < deadline else { exhausted = true; return false }
          return true
        }
        if sealed {
          _ = retired(id, marking: true)
          withHints { rows in rows.removeValue(forKey: id); save(rows) }
        }
        if !sealed && exhausted && !retired(id) {
          DispatchQueue.main.async { result(retired(id) ? false as Any : ["id": id, "deferred": true]) }
        } else {
          DispatchQueue.main.async { if sealed { settleRequest() }; result(sealed) }
        }
      case .retire:
        DownloadNativeAssemblyCoordinator.retire(arguments)
        withHints { rows in rows.removeValue(forKey: id); save(rows) }
        DispatchQueue.main.async { settleRequest(); result(nil) }
      }
    }
  }
}
#endif
