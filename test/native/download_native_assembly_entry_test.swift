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
    DownloadNativeAssemblyRuntime.setForeground(true)
    try exercise(incremental:false)
    try exercise(incremental:true)
  }
  @MainActor static func exercise(incremental: Bool) throws {
    let fm = FileManager.default, docs = DownloadNativeAssemblyRuntime.documents!
    try fm.createDirectory(at: docs, withIntermediateDirectories:true)
    let id = String(repeating:incremental ? "e" : "d", count:32), parent="aw_v2_entry"
    let rel = incremental ? "Downloads/anime/sample/incremental.mp4.parts" : "Downloads/anime/sample/episode.mp4.parts"
    let dir = docs.appendingPathComponent(rel), begin = incremental ? "beginIncrementalNativeAssembly" : "beginNativeAssembly"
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
    if !incremental {
      let largeDir=docs.appendingPathComponent("Downloads/anime/sample/too-big.mp4.parts")
      precondition(call(begin,base(largeDir,tooLarge)) as? Bool == false)
      precondition(!fm.fileExists(atPath:largeDir.appendingPathComponent(".native-\(id).stage").path))
    }
    precondition(call(begin,base(dir,7)) as? Bool == true)
    precondition(fm.fileExists(atPath:dir.path))
    let u=URL(string:"https://example.test/fixture")!, chunks=[Data("abc".utf8),Data("WXYZ".utf8)]
    let adopted = dir.appendingPathComponent(".settled-\(id).stage")
    let stage = incremental ? adopted : dir.appendingPathComponent(".native-\(id).stage")
    var ranges=[[String:Any]](), adoptions=[[String:Any]](), headDigest:String?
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
      let endReceipt = DownloadNativeAssemblyRuntime.trackReceipt(id, taskId:child)
      try fm.moveItem(at:tmp,to:numbered); receipt.accepted(then:endReceipt)
      // Observe bytes in the actual native stage before any Dart claim; this
      // catches an implementation that only writes/replays during final claim.
      wait { guard let data=try? Data(contentsOf:stage),data.count>to else { return false }; return data.subdata(in:from..<(to+1))==chunks[i] }
      let range: [String:Any] = ["taskId":child,"attemptGeneration":1,"from":from,"to":to]
      ranges.insert(range, at:0)
      if incremental {
        var perRange = base(dir,7); perRange["range"] = range
        let proof = call("commitNativeAssemblyRange",perRange) as? [String:Any]
        precondition(proof?["id"] as? String == id && (proof?["digest"] as? String)?.count == 64)
        var strict = range; strict["sourceDigest"] = proof?["digest"]
        var strictArgs = base(dir,7); strictArgs["range"] = strict
        precondition(call("verifyCommittedNativeAssemblyRange",strictArgs) == nil, "strict entry cannot degrade when marker is missing")
        strict["requireCommittedReceipt"] = true; strictArgs["range"] = strict
        let historical = call("verifyCommittedNativeAssemblyRange",strictArgs) as? [String:Any]
        precondition(historical?["committedReceiptVerified"] as? Bool == true &&
                     historical?["digest"] as? String == proof?["digest"] as? String)
        var row = range; row["digest"] = proof?["digest"]; adoptions.append(row)
        if i == 0 { headDigest = proof?["digest"] as? String }
        // Tail committed before the head exists; Swift never removes originals
        // merely because it copied one. Dart alone verifies/journals/unlinks.
        precondition(fm.fileExists(atPath:numbered.path))
        if i == 1 { precondition(!fm.fileExists(atPath:dir.appendingPathComponent("0.part").path)) }
      }
    }
    var args=base(dir,7); args["ranges"]=ranges
    if incremental {
      precondition(call("claimNativeAssembly",args) == nil)
      // The exact method-channel arguments survive normalization. A lost
      // commit ACK cannot be converted into a seal for different bytes.
      var seal = base(dir,7), head = ranges[0]
      seal["adopted"] = adoptions
      head["sourceDigest"] = String(repeating:"0",count:64); seal["range"] = head
      precondition(call("sealIncrementalNativeAssembly",seal) as? Bool == false)
      var stop = base(dir,7); stop["stopOnly"] = true
      precondition(call("sealIncrementalNativeAssembly",stop) as? Bool == true)
      var old = base(dir,7); old["range"] = ranges[0]
      precondition(call("commitNativeAssemblyRange",old) == nil)
      precondition(call("beginIncrementalNativeAssembly",base(dir,7)) as? Bool == false)
      // Stopping forbids late writers but doesn't block explicit, separately
      // validated handoff (or its retry) on the same live epoch.
      head["sourceDigest"] = headDigest!; seal["range"] = head
      precondition(call("sealIncrementalNativeAssembly",seal) as? Bool == true)
      precondition(call("sealIncrementalNativeAssembly",seal) as? Bool == true)
    } else {
      let answer=call("claimNativeAssembly",args) as? [String:Any]
      precondition((answer?["digests"] as? [String])?.count==2)
    }
    let assembled=try Data(contentsOf:adopted); precondition(assembled==chunks[0]+chunks[1]);
    print("PASS runtime entry (incremental: \(incremental)): autonomous tail placement, exact handoff, no original deletion by Swift")
  }
}
