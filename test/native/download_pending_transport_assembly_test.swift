// Exercise the production receipt boundary, pending journal and positional I/O on
// real files. Not a simulator, or a claim that iOS granted background time.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
private typealias C = DownloadNativeAssemblyCoordinator
private typealias IO = DownloadNativeAssemblyIO
private enum Failure: Error { case check(String) }
private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
  if !(try value()) { throw Failure.check(message) }
}
private func writeByte(_ url: URL, offset: UInt64, byte: UInt8) throws {
  let f = try FileHandle(forWritingTo: url)
  defer { try? f.close() }
  try f.seek(toOffset: offset); try f.write(contentsOf: Data([byte]))
}
private func readBytes(_ url: URL, offset: UInt64, count: Int) throws -> Data {
  let f = try FileHandle(forReadingFrom: url)
  defer { try? f.close() }
  try f.seek(toOffset: offset); return try f.read(upToCount: count) ?? Data()
}
private func fileTimes(_ url: URL) throws -> [timespec] {
  var s = stat()
  try check(lstat(url.path, &s) == 0, "read actual stat")
  #if canImport(Darwin)
  return [s.st_atimespec, s.st_mtimespec]
  #else
  return [s.st_atim, s.st_mtim]
  #endif
}
private func setTimes(_ url: URL, _ times: [timespec]) throws {
  try check(times.withUnsafeBufferPointer { utimensat(AT_FDCWD, url.path, $0.baseAddress, 0) } == 0,
            "restore exact nanosecond times")
}
@main
private enum PendingChecks {
  static func main() throws {
    let mode = CommandLine.arguments[1]
    let dir = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).resolvingSymlinksInPath()
      .appendingPathComponent("episode.mp4.parts", isDirectory: true)
    let fm = FileManager.default, id = String(repeating: "f", count: 32), parent = "download-episode-1"
    let stage = dir.appendingPathComponent(".settled-\(id).stage")
    let zero = dir.appendingPathComponent("0.part"), three = dir.appendingPathComponent("3.part")
    let journal = dir.deletingLastPathComponent().appendingPathComponent(".fixture-private-native-range-proofs")
      .appendingPathComponent(".native-\(id).json")
    let width: Int64 = 8 * 1024 * 1024, total: Int64 = 1024 * 1024 * 1024
    let from = 3 * width, to = from + width - 1 + (mode == "over-cap" ? 1 : 0)
    let plan: [String:Any] = ["id":id, "parentTaskId":parent, "directory":dir.path, "total":total]
    let head = Data("abc".utf8)
    var bytes = Data(String(repeating:"WXYZ", count:Int(width)/4).utf8)
    if mode == "over-cap" { bytes.append(42) }
    let good = mode == "over-cap" ? "17cebdde76fdece2270dc534164b3da04b8662dd625f91ed930ea8a39ae299c7" : "7a33fd17616d950f1a0b82106e494d204659754b4087792ee1f3cf4e765cda4d"
    let bad = "60988a36a40d75c1803c9790fed525371868571811b72dcf5293dcbc8df8e42c"
    func request(_ digest: String, attempt: Int = 1, strict: Bool = false) -> [String: Any] {
      var a = plan
      var r: [String:Any] = ["taskId":"\(parent).part.3", "attemptGeneration":attempt,
                            "from":from, "to":to, "sourceDigest":digest]
      if strict { r["requireCommittedReceipt"] = true }
      a["range"] = r
      return a
    }
    func pending() throws -> [String:Any]? {
      let blob = try JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as? [String:Any]
      return (blob?["slots"] as? [[String:Any]])?.first { ($0["index"] as? Int) == 3 }
    }
    // Model the real URLSession move, pin and qualification; then call the
    // same enqueue() the native worker calls, without forging ledger evidence.
    func candidate(_ url: URL, _ index: Int, _ payload: Data, attempt: Int = 1) throws -> DownloadNativeAssemblyCandidate {
      let temp = dir.appendingPathComponent(UUID().uuidString)
      try payload.write(to: temp)
      let pin = try IO.pinCallbackFile(at: temp, expectedLength: Int64(payload.count))
      try fm.moveItem(at: temp, to: url)
      return .init(id:id, parentTaskId:parent, taskId:"\(parent).part.\(index)",
                   attemptGeneration:attempt, from:index == 3 ? from : 0,
                   to:index == 3 ? to : Int64(payload.count)-1, total:total, source:url,
                   sourceProof: try IO.qualify(pin, numberedSource:url, root:dir))
    }
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    if mode != "after-death" {
      try check(C.beginIncremental(plan), "enroll exact v2 fixture")
      try check(C.enqueue(try candidate(zero,0,head)) && C.drain(directory:dir,id:id),
                "commit a distinct healthy native sibling")
      let target = try candidate(three,3,bytes,attempt:mode == "old-attempt" ? 2 : 1)
      if mode == "pre-admission-change" {
        usleep(20_000)
        try check(chmod(three.path, mode_t(0o400)) == 0, "change an already qualified inode")
        try check(!C.enqueue(target), "must not hash/re-qualify stale callback proof")
        try check(try pending() == nil && readBytes(stage,offset:0,count:3) == head,
                  "no range3 is trusted, sibling retained")
        return
      }
      try check(C.enqueue(target), "capture exact qualified callback without staging")
      try check(try pending()?["digest"] == nil && IO.sourceProof(at:stage,root:dir).size == 3,
                "range3 still pending; stage contains only sibling")
      if mode == "before-death" { _exit(86) }
    }
    let old = try IO.sourceProof(at:three,root:dir), times = try fileTimes(three)
    usleep(20_000)
    var expected = good, peer = head
    switch mode {
    case "drift-inside-call", "equal": break
    case "substitute":
      try fm.moveItem(at:three,to:dir.appendingPathComponent("prior-inode")); try bytes.write(to:three)
      try setTimes(three,times)
    case "corrupt", "corrupt-native-drain":
      try writeByte(three,offset:0,byte:33); try setTimes(three,times); expected = bad
    case "mtime":
      var changed = times; changed[1].tv_sec += 3; try setTimes(three,changed)
    default:
      try check(chmod(three.path, mode_t(0o400)) == 0, "real ctime-only metadata edit")
      if mode == "damaged-peer" { try writeByte(stage,offset:1,byte:33); peer = Data("a!c".utf8) }
    }
    let changed = try IO.sourceProof(at:three,root:dir)
    if mode == "drift-inside-call" || mode == "equal" {
      try check(changed == old, "no change before normal commit starts")
    } else if mode == "substitute" {
      try check(old.id != changed.id && old.msec == changed.msec && old.mnsec == changed.mnsec,
                "different inode with same contents and original mtime")
    } else if mode == "mtime" {
      try check(old.msec != changed.msec, "mtime genuinely changed")
    } else {
      try check(changed.id == old.id && changed.size == old.size && changed.msec == old.msec &&
                changed.mnsec == old.mnsec && changed != old, "only ctime differs from transport proof")
    }
    let storedBefore = try Data(contentsOf:journal), sourceBefore = try Data(contentsOf:three)
    try check(C.commitRange(request(expected,strict:true))?["digest"] == nil &&
              (try Data(contentsOf:journal)) == storedBefore, "strict read-only mode cannot promote pending evidence")
    var answer: [String: Any]?
    switch mode {
    case "native-drain", "corrupt-native-drain":
      let didDrain = C.drain(directory:dir,id:id)
      try check(didDrain == (mode == "native-drain"), "native drain must verify captured transport bytes")
      if didDrain { answer = C.commitRange(request(good)) }
    case "drift-inside-call":
      var polls = 0, injected = false
      answer = C.commitRange(request(good)) {
        polls += 1
        // First poll admits the call; the second precedes the worker stat.
        if polls == 2 { injected = chmod(three.path, mode_t(0o400)) == 0 }
        return true
      }
      try check(injected && (try IO.sourceProof(at:three,root:dir)) != old,
                "real ctime changed within this method invocation")
    case "stopped":
      var stop = plan; stop["stopOnly"] = true
      try check(C.sealIncremental(stop), "durable explicit stop wins before worker starts")
      answer = C.commitRange(request(good))
    case "change-during-copy":
      var injected = false
      // Keep this fixture writable while preserving the ctime-only condition.
      try check(chmod(three.path, mode_t(0o600)) == 0, "reset writable fixture mode")
      answer = C.commitRange(request(good)) {
        if !injected, let size = try? IO.sourceProof(at:stage,root:dir).size, size > from && size <= to {
          // Mutate an already-copied block. Checking only stage/hash equality
          // would miss this; production must also fence the source after copying.
          do { try writeByte(three,offset:0,byte:33); try setTimes(three,times); injected = true }
          catch { return false }
        }
        return true
      }
      try check(injected && answer?["digest"] == nil && (try pending()?["digest"]) == nil,
                "no committed proof after source changed mid-copy")
      try check(C.commitRange(request(bad))?["digest"] == nil &&
                (try pending()?["digest"]) == nil, "cannot endorse corruption on retry")
      try check(try readBytes(three,offset:0,count:1) == Data([33]) &&
                Data(contentsOf:zero) == head && readBytes(stage,offset:0,count:3) == head,
                "preserve the genuinely changed file and unaffected sibling")
      return
    case "cancel-during-copy":
      var ownedPartial: Int64?
      answer = C.commitRange(request(good)) {
        if let size = try? IO.sourceProof(at:stage,root:dir).size, size > from && size <= to {
          ownedPartial = size - from; return false
        }
        return true
      }
      try check(ownedPartial != nil && answer?["digest"] == nil && (try pending()?["digest"]) == nil,
                "interruption after first true disk write must not commit")
      try check(try readBytes(stage,offset:0,count:3) == head, "partial writes cannot touch sibling")
      answer = C.commitRange(request(good))
    default:
      answer = C.commitRange(request(expected))
    }
    switch mode {
    case "normal", "native-drain", "cancel-during-copy", "after-death", "drift-inside-call", "equal":
      try check(answer?["digest"] as? String == good,
                "normal pending range3 commit must recover qualified 8 MiB ctime-only drift")
      try check(try (pending()?["digest"] as? String) == good &&
                readBytes(stage,offset:UInt64(from),count:Int(width)) == bytes,
                "range3 must be durable and at the exact 25165824 offset")
    default:
      try check(answer?["digest"] == nil && (try pending()?["digest"]) == nil,
                "no committed receipt for uncertain bytes/ownership/attempt")
      try check(try IO.sourceProof(at:stage,root:dir).size == 3,
                "must not copy unvalidated bytes or extend the stage")
    }
    try check(try Data(contentsOf:zero) == head && readBytes(stage,offset:0,count:3) == peer &&
              Data(contentsOf:three) == sourceBefore, "never unlink inputs, alter sibling, or silently fix damaged evidence")
  }
}
