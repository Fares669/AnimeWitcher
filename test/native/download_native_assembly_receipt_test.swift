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
    guard let receipt = try parse() else { fatalError("valid same-epoch HTTP 206 response rejected") }
    precondition(DownloadNativeAssemblyRuntime.acceptedCandidate == nil)
    // Delivering before the plugin moves the temp file is not proof of success.
    receipt.accepted(); precondition(DownloadNativeAssemblyRuntime.acceptedCandidate == nil)
    let result = dir.appendingPathComponent("0.part")
    try fm.moveItem(at: temporary, to: result)
    receipt.accepted()
    guard let accepted = DownloadNativeAssemblyRuntime.acceptedCandidate else { fatalError("same moved inode not handed off") }
    precondition(accepted.id == id && accepted.taskId == child && accepted.attemptGeneration == 1 && accepted.from == 0 && accepted.to == 2 && accepted.total == 7)
    DownloadNativeAssemblyRuntime.acceptedCandidate = nil
    try fm.moveItem(at: result, to: dir.appendingPathComponent("original")); try original.write(to: result)
    receipt.accepted(); precondition(DownloadNativeAssemblyRuntime.acceptedCandidate == nil, "same-length replacement is not the callback's file")
    print("PASS: production receipt parser + exact pre/post move pinning; rejects stale, malformed and unmanaged callbacks")
  }
}
