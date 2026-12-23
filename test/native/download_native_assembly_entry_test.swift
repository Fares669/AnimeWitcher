// Real production method entry -> receipt parser -> native writer -> claim.
// UIKit/BGTask scheduling are doubles, no native lock-screen assertion here.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
private enum EntryChecks {
  @MainActor static func wait(_ done: () -> Bool) {
    let end = Date().addingTimeInterval(10)
    while !done() { precondition(Date() < end, "native work timed out"); RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
  }
  @MainActor static func main() throws {
    let fm = FileManager.default, docs = DownloadNativeAssemblyRuntime.documents!
    try fm.createDirectory(at: docs, withIntermediateDirectories:true)
    let id = String(repeating:"d", count:32), parent="aw_v2_entry"
    let rel="Downloads/anime/sample/episode.mp4.parts", dir=docs.appendingPathComponent(rel)
    func base(_ path: URL, _ total: Int64) -> [String:Any] {
      ["id":id,"parentTaskId":parent,"directory":path.path,"total":total]
    }
    func call(_ name:String,_ args:[String:Any]) -> Any? {
      var returned=false, value:Any?; DownloadNativeAssemblyRuntime.method(name,args:args) { value=$0; returned=true }
      wait { returned }; return value
    }
    func json(_ data:[String:Any]) throws -> String { String(decoding:try JSONSerialization.data(withJSONObject:data),as:UTF8.self) }
    precondition(!fm.fileExists(atPath:dir.path)); let capacity=try fm.attributesOfFileSystem(forPath:docs.path)
    let tooLarge=(capacity[.systemFreeSize] as! NSNumber).int64Value
    // Real capacity response, not an injected false. This must not allocate a huge file.
    let largeDir=docs.appendingPathComponent("Downloads/anime/sample/too-big.mp4.parts")
    precondition(call("beginNativeAssembly",base(largeDir,tooLarge)) as? Bool == false)
    precondition(!fm.fileExists(atPath:largeDir.appendingPathComponent(".native-\(id).stage").path))
    precondition(call("beginNativeAssembly",base(dir,7)) as? Bool == true)
    precondition(fm.fileExists(atPath:dir.path))
    let u=URL(string:"https://example.test/fixture")!, chunks=[Data("abc".utf8),Data("WXYZ".utf8)]
    let stage=dir.appendingPathComponent(".native-\(id).stage"), adopted=dir.appendingPathComponent(".settled-\(id).stage")
    var ranges=[[String:Any]]()
    for i in [1,0] {
      let from=i==0 ? 0 : 3, to=i==0 ? 2 : 6, child=parent+".part.\(i)", bounds="\(from)-\(to)"
      let reqHeaders=["Range":"bytes=\(bounds)"]
      var req=URLRequest(url:u); req.httpMethod="GET"; req.setValue(reqHeaders["Range"],forHTTPHeaderField:"Range")
      let resp=HTTPURLResponse(url:u,statusCode:206,httpVersion:"HTTP/1.1",headerFields:["Content-Range":"bytes \(bounds)/7"])
      let fields:[String:Any]=["taskId":child,"group":"animewitcher_parts","baseDirectory":0,"directory":rel,"filename":"\(i).part","headers":reqHeaders,"metaData":try json(["parentTaskId":parent,"attemptGeneration":1,"nativeAssemblyId":id,"nativeAssemblyTotal":7])]
      let tmp=docs.appendingPathComponent("temporary\(i)"), numbered=dir.appendingPathComponent("\(i).part")
      try chunks[i].write(to:tmp)
      let identity=DownloadRangeIdentity(taskId:child,parentTaskId:parent,generation:1)!
      guard let receipt=DownloadAssemblyReceipt.parse(taskJSON:try json(fields),request:req,response:resp,temporary:tmp,identity:identity) else { preconditionFailure("valid finished part rejected") }
      try fm.moveItem(at:tmp,to:numbered); receipt.accepted()
      // Observe bytes in the actual native stage before any Dart claim; this
      // catches an implementation that only writes/replays during final claim.
      wait { guard let data=try? Data(contentsOf:stage),data.count>to else { return false }; return data.subdata(in:from..<(to+1))==chunks[i] }
      ranges.insert(["taskId":child,"attemptGeneration":1,"from":from,"to":to],at:0)
    }
    var args=base(dir,7); args["ranges"]=ranges
    let answer=call("claimNativeAssembly",args) as? [String:Any]
    precondition((answer?["digests"] as? [String])?.count==2)
    let assembled=try Data(contentsOf:adopted); precondition(assembled==chunks[0]+chunks[1]);
    print("PASS: native runtime declines actual capacity shortfall, creates a fresh parts directory, consumes both receipts, writes both ranges with Flutter absent, and hands off exact bytes")
  }
}
