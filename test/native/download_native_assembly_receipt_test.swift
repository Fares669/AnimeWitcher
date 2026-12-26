// Actual production parse/pin/qualify/accept functions, with a fixture documents
// directory and an in-memory sink for the validated handoff. No HTTP requests.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
private enum ReceiptChecks {
  static func main() throws {
    let fm = FileManager.default
    let docs = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()
    let relative = "Downloads/anime/fixture/video.mp4.parts"
    let dir = docs.appendingPathComponent(relative, isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let temporary = docs.appendingPathComponent("callback.tmp")
    let original = Data("abc".utf8); try original.write(to: temporary)
    let parent = "aw_v2_assembly_test", id = "cedd6b7b7227cec7843cb8b20b3d2e9c"
    let child = parent + ".part.0", endpoint = URL(string: "https://example.test/fixture")!
    let identity = DownloadRangeIdentity(taskId: child, parentTaskId: parent, generation: 1)!
    func json(_ data: [String: Any]) throws -> String {
      let bytes = try JSONSerialization.data(withJSONObject: data)
      return String(decoding: bytes, as: UTF8.self)
    }
    let metadata: [String: Any] = ["parentTaskId": parent, "attemptGeneration": 1,
                                   "nativeAssemblyId": id, "nativeAssemblyTotal": 7]
    let requestHeaders = ["Range": "bytes=0-2", "If-Range": "\"version-a\""]
    let headers = ["Content-Range": "bytes 0-2/7", "Content-Length": "3", "ETag": "\"version-a\""]
    let base: [String: Any] = ["taskId": child, "group": "animewitcher_parts", "baseDirectory": 0,
      "directory": relative, "filename": "0.part", "headers": requestHeaders, "metaData": try json(metadata)]
    func parse(change: [String: Any] = [:], req: [String: String]? = nil, status: Int = 206,
               response: [String: String]? = nil, method: String = "GET") throws -> DownloadAssemblyReceipt? {
      var request = URLRequest(url: endpoint); request.httpMethod = method
      for (key,value) in req ?? requestHeaders { request.setValue(value, forHTTPHeaderField: key) }
      let reply = HTTPURLResponse(url: endpoint, statusCode: status, httpVersion: "HTTP/1.1", headerFields: response ?? headers)
      return DownloadAssemblyReceipt.parse(taskJSON: try json(base.merging(change) { _, rhs in rhs }),
                                          request: request, response: reply, temporary: temporary, identity: identity)
    }
    func reject(_ reason: String, _ candidate: DownloadAssemblyReceipt?) {
      precondition(candidate == nil, "unexpected acceptance: \(reason)")
    }
    reject("full response for range", try parse(status: 200))
    reject("HTTP error", try parse(status: 416))
    reject("changed ETag", try parse(response: headers.merging(["ETag": "\"version-b\""]) { _, rhs in rhs }))
    reject("wrong response offset", try parse(response: headers.merging(["Content-Range": "bytes 1-3/7"]) { _, rhs in rhs }))
    reject("wrong response total", try parse(response: headers.merging(["Content-Range": "bytes 0-2/8"]) { _, rhs in rhs }))
    reject("wrong response length", try parse(response: headers.merging(["Content-Length": "7"]) { _, rhs in rhs }))
    reject("encoded selected representation", try parse(response: headers.merging(["Content-Encoding": "gzip"]) { _, rhs in rhs }))
    reject("wrong request verb", try parse(method: "POST"))
    reject("different recorded request range", try parse(req: requestHeaders.merging(["Range": "bytes=1-3"]) { _, rhs in rhs }))
    reject("foreign group", try parse(change: ["group": "default"]))
    reject("wrong filename", try parse(change: ["filename": "1.part"]))
    reject("different native generation", try parse(change: ["metaData":try json(metadata.merging(["attemptGeneration": 2]){_, rhs in rhs})]))
    reject("out of managed root", try parse(change: ["directory": "Other/video.mp4.parts"]))
    reject("out-of-tree relative directory", try parse(change: ["directory": "Downloads/anime/fixture/../video.mp4.parts"]))
    reject("unrecognized base", try parse(change: ["baseDirectory": true]))
    // The real Apple repeat fixture offered original=full, current=previous leg,
    // response=latest suffix, temporary file=full slot. A callback, valid HTTP
    // fields and full file length alone may NOT authorize it.
    func resumed(witness: Int64?, current: String = "bytes=11-12",
                 originRange: String = "bytes=10-12", responseRange: String = "bytes 12-12/17",
                 responseLength: String? = "1", etag: String = "\"version-a\"",
                 responseTag: String? = nil, source: URL? = nil, claim: String? = "c0ffee00c0ffee00c0ffee00c0ffee00") throws -> DownloadAssemblyReceipt? {
      let pinned = ["Range": "bytes=10-12", "If-Range": etag]
      var originalReq = URLRequest(url: endpoint); originalReq.httpMethod = "GET"
      originalReq.setValue(originRange, forHTTPHeaderField: "Range")
      originalReq.setValue(etag, forHTTPHeaderField: "If-Range")
      var currentReq = originalReq; currentReq.setValue(current, forHTTPHeaderField: "Range")
      var received = ["Content-Range": responseRange, "ETag": responseTag ?? etag]
      received["Content-Length"] = responseLength
      let reply = HTTPURLResponse(url: source ?? endpoint, statusCode: 206,
                                  httpVersion: "HTTP/1.1", headerFields: received)
      var resumeMeta = metadata.merging(["nativeAssemblyTotal": 17]) { _, rhs in rhs }
      resumeMeta["awCapacityClaimId"] = claim
      let descriptor = base.merging(["url": endpoint.absoluteString, "headers": pinned,
        "metaData": try json(resumeMeta)]) { _, rhs in rhs }
      return try DownloadAssemblyReceipt.parse(taskJSON: json(descriptor), request: currentReq,
        response: reply, temporary: temporary, identity: identity, originalRequest: originalReq,
        verifiedRetainedPrefix: { expectedId, owner, expectedClaim, from, to, total in
          guard expectedId == id, expectedClaim == "c0ffee00c0ffee00c0ffee00c0ffee00", owner.taskId == child && owner.generation == 1,
                from == 10, to == 12, total == 17 else { return nil }
          return witness
        })
    }
    reject("suffix + full temp without trustworthy native lineage", try resumed(witness: nil))
    reject("missing exact owner claim", try resumed(witness: 2, claim: nil))
    reject("stale owner claim", try resumed(witness: 2, claim: "previous"))
    for (description, generation, token, ok) in [
      ("bd2:7:" + child, Int64(7), "c0ffee00c0ffee00c0ffee00c0ffee00", true),
      ("bd2:6:" + child, 7, "c0ffee00c0ffee00c0ffee00c0ffee00", false),
      ("bd2:07:" + child, 7, "c0ffee00c0ffee00c0ffee00c0ffee00", false),
      ("bd2:7:" + child, 7, "stale-claim", false),
      ("bd2:7:" + child, 7, "aabbccddaabbccddaabbccddaabbccdd", false),
      ("bd2:7:" + child + "1", 7, "c0ffee00c0ffee00c0ffee00c0ffee00", false)
    ] {
      precondition(DownloadAssemblyReceipt.matchesDaemonClaim(description, taskId: child,
        nativeGeneration: generation, expected: "c0ffee00c0ffee00c0ffee00c0ffee00", proven: token) == ok)
    }
    reject("zero prefix cannot authorize a nonzero reply", try resumed(witness: 0))
    reject("late offset not equal to response suffix", try resumed(witness: 1))
    reject("whole slot claimed as prefix", try resumed(witness: 3))
    reject("wrong original immutable range", try resumed(witness: 2, originRange: "bytes=11-12"))
    reject("current request outside original interval", try resumed(witness: 2, current: "bytes=9-12"))
    reject("current request ending at a different byte", try resumed(witness: 2, current: "bytes=11-13"))
    reject("wrong actual suffix geometry", try resumed(witness: 2, responseRange: "bytes 11-12/17"))
    reject("wrong actual source length", try resumed(witness: 2, responseRange: "bytes 12-12/18"))
    reject("wrong suffix body length", try resumed(witness: 2, responseLength: "3"))
    reject("missing suffix body length", try resumed(witness: 2, responseLength: nil))
    reject("weak prefix validator", try resumed(witness: 2, etag: "W/\"version-a\""))
    reject("changed suffix validator", try resumed(witness: 2, responseTag: "\"version-b\""))
    reject("redirected source", try resumed(witness: 2, source: endpoint.appendingPathComponent("other")))
    for current in ["bytes=10-12", "bytes=11-12", "bytes=12-12"] {
      let result = try resumed(witness: 2, current: current)
      precondition(result?.from == 10 && result?.to == 12 && result?.total == 17)
    }
    try Data("b".utf8).write(to: temporary)
    reject("one-byte suffix file must never stand in for full OS tempfile", try resumed(witness: 2))
    // Wide, nonzero-start slot and offsets observed in the real Apple R2
    // trace (predecessor 1,605,632 and last retained prefix 2,670,592).
    let width: Int64 = 12 * 1024 * 1024, previous: Int64 = 1_605_632, retained: Int64 = 2_670_592
    let wideFrom = width, wideTo = width * 2 - 1, wideTotal = width * 2
    let imm = "bytes=\(wideFrom)-\(wideTo)"
    let wideMeta = try json(metadata.merging(["nativeAssemblyTotal": wideTotal,"awCapacityClaimId":"face0000face0000face0000face0000"]) { _, rhs in rhs })
    let child1 = parent + ".part.1", owner1 = DownloadRangeIdentity(taskId: child1, parentTaskId: parent, generation: 1)!
    let wideTask = try json(base.merging(["url": endpoint.absoluteString, "metaData": wideMeta,
      "taskId": child1, "filename": "1.part", "headers": ["Range": imm, "If-Range": "\"version-a\""]]) { _, rhs in rhs })
    var first = URLRequest(url: endpoint); first.httpMethod = "GET"; first.setValue(imm, forHTTPHeaderField: "Range")
    first.setValue("\"version-a\"", forHTTPHeaderField: "If-Range")
    var prior = first; prior.setValue("bytes=\(wideFrom + previous)-\(wideTo)", forHTTPHeaderField: "Range")
    let last = HTTPURLResponse(url: endpoint, statusCode: 206, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Range": "bytes \(wideFrom + retained)-\(wideTo)/\(wideTotal)",
                     "Content-Length": String(width-retained), "ETag":"\"version-a\""])
    let osFile = docs.appendingPathComponent("resumed-full.tmp")
    _ = fm.createFile(atPath: osFile.path, contents: nil)
    let h = try FileHandle(forWritingTo: osFile)
    try h.truncate(atOffset: UInt64(width)); try h.close()
    func wide(_ grant: DownloadAssemblyReceipt.VerifiedRetainedPrefix?) -> DownloadAssemblyReceipt? {
      DownloadAssemblyReceipt.parse(taskJSON: wideTask, request: prior, response: last,
        temporary: osFile, identity: owner1, originalRequest: first, verifiedRetainedPrefix: grant)
    }
    reject("no upgrade on full-width temp and exact captured tail alone", wide(nil))
    guard let wideReceipt = wide({ plan, owner, claim, start, end, size in
      return plan == id && owner == owner1 && claim == "face0000face0000face0000face0000" && start == wideFrom && end == wideTo && size == wideTotal ? retained : nil
    }) else { fatalError("qualified >8MiB Apple resumed slot was lost") }
    precondition(wideReceipt.from == wideFrom && wideReceipt.to == wideTo &&
                 wideReceipt.retainedPrefix == retained)
    wideReceipt.accepted()
    precondition(DownloadNativeAssemblyRuntime.acceptedCandidate == nil, "no post-move authority yet")
    let numberedWide = dir.appendingPathComponent("1.part")
    try fm.moveItem(at: osFile, to: numberedWide); wideReceipt.accepted()
    precondition(DownloadNativeAssemblyRuntime.acceptedCandidate?.taskId == child1 &&
                 DownloadNativeAssemblyRuntime.acceptedCandidate?.retainedPrefix == retained)
    DownloadNativeAssemblyRuntime.acceptedCandidate = nil
    try fm.moveItem(at: numberedWide, to: dir.appendingPathComponent("old-1.part"))
    _ = fm.createFile(atPath: numberedWide.path, contents: nil)
    let replacement = try FileHandle(forWritingTo: numberedWide)
    try replacement.truncate(atOffset: UInt64(width)); try replacement.close()
    wideReceipt.accepted()
    precondition(DownloadNativeAssemblyRuntime.acceptedCandidate == nil,
                 "a same-length foreign wide inode cannot reuse Apple's authentic response")

    try original.write(to: temporary)
    guard let receipt = try parse() else { fatalError("valid same-epoch HTTP 206 response rejected") }
    precondition(DownloadNativeAssemblyRuntime.acceptedCandidate == nil)
    // Delivering before the plugin moves the temp file is not proof of success.
    receipt.accepted(); precondition(DownloadNativeAssemblyRuntime.acceptedCandidate == nil)
    let result = dir.appendingPathComponent("0.part")
    try fm.moveItem(at: temporary, to: result)
    receipt.accepted()
    guard let accepted = DownloadNativeAssemblyRuntime.acceptedCandidate else { fatalError("same moved inode not handed off") }
    precondition(accepted.id == id && accepted.taskId == child && accepted.attemptGeneration == 1 && accepted.from == 0 && accepted.to == 2 && accepted.total == 7 && accepted.retainedPrefix == 0)
    DownloadNativeAssemblyRuntime.acceptedCandidate = nil
    try fm.moveItem(at: result, to: dir.appendingPathComponent("original")); try original.write(to: result)
    receipt.accepted(); precondition(DownloadNativeAssemblyRuntime.acceptedCandidate == nil, "same-length replacement is not the callback's file")
    print("PASS: production receipt parser + exact pre/post move pinning; rejects stale, malformed and unmanaged callbacks")
  }
}
