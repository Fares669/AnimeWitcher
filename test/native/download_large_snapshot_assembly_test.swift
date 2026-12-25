import Foundation
#if canImport(Darwin)
import Darwin
import CryptoKit
#else
import Glibc
import Crypto
#endif

// Portable Linux uses actual byte copying only inside the explicit testing
// injection; it does NOT prove APFS, which is separately exercised on iOS.
// macOS/iOS production always use public exclusive fclonefileat, no fallback.
private typealias IO = DownloadNativeAssemblyIO
private typealias C = DownloadNativeAssemblyCoordinator
private let mib: Int64 = 1024 * 1024
private let first: Int64 = 17 * mib + 123
private let second: Int64 = 9 * mib + 17
private let total = first + second
private let id = "2fba7e21c50d48108a348dfa0af78e77"
private let parent = "aw_v2_apfs_test"

func need(_ good: @autoclosure () throws -> Bool, _ message: String) throws {
  if try !good() { throw NSError(domain: message, code: 1) }
}
private func fill(_ url: URL, size: Int64, seed: UInt8) throws {
  let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, mode_t(0o600))
  try need(fd >= 0,"create")
  defer { close(fd) }
  let buffer = (0..<262144).map { UInt8(truncatingIfNeeded: ($0 * 37) ^ Int(seed)) }
  var pos: Int64 = 0
  while pos < size {
    let count = Int(min(Int64(buffer.count), size-pos))
    let n = buffer.withUnsafeBytes { write(fd, $0.baseAddress, count) }
    try need(n == count,"full real fixture")
    pos += Int64(n)
  }
  try need(fsync(fd) == 0,"sync fixture")
}
#if AW_NATIVE_APFS_TESTING && !os(iOS)
private func fixtureClone(_ source: Int32, _ dir: Int32, _ name:String) -> Int32 {
  // Real independent bytes, explicitly not COW; the actual Apple tests use
  // the real syscall, and standalone iOS probe already proves COW path.
  let dest = openat(dir,name,O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC,mode_t(0o600))
  guard dest >= 0 else { return -1 }
  var done = false
  defer { close(dest); if !done { _ = unlinkat(dir,name,0) } }
  var buffer = [UInt8](repeating:0,count:262144); var offset:Int64=0
  while true {
    let n = buffer.withUnsafeMutableBytes { pread(source,$0.baseAddress,$0.count,off_t(offset)) }
    if n < 0 && errno == EINTR { continue }
    if n < 0 { return -1 }
    if n == 0 { break }
    var written=0
    while written < n {
      let w=buffer.withUnsafeBytes { write(dest,$0.baseAddress!.advanced(by:written),n-written) }
      if w <= 0 { return -1 }
      written+=w
    }
    offset+=Int64(n)
  }
  done=true; return 0
}
#endif

private struct Fixture {
  let root:URL, dir:URL
  init(_ root:URL) throws { self.root=root; dir=root.appendingPathComponent("movie.parts",isDirectory:true)
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
  }
  var args:[String:Any] { ["id":id,"parentTaskId":parent,"directory":dir.path,"total":total] }
  var stage:URL { dir.appendingPathComponent(".settled-\(id).stage") }
  var privateDir:URL { root.appendingPathComponent(".fixture-private-native-range-proofs",isDirectory:true) }
  func source(_ i:Int)->URL { dir.appendingPathComponent("\(i).part") }
  func range(_ i:Int, attempt:Int=1, digest:String?=nil, historical:Bool=false,
             attest:Bool=false, retained:Int64?=nil) -> [String:Any] {
    var r:[String:Any] = ["taskId":"\(parent).part.\(i)","attemptGeneration":attempt,
      "from":i==0 ? 0:first,"to":i==0 ? first-1:total-1]
    if let digest { r["sourceDigest"]=digest }
    if historical || attest { r["requireSnapshotReceipt"]=true }
    if attest { r["attestWideTransportReceipt"]=true }
    if let retained { r["expectedRetainedPrefix"]=retained }

    return args.merging(["range":r]) { _,b in b }
  }
  func digest(_ i:Int) throws -> String {
    let p=try IO.sourceProof(at:source(i),root:dir)
    return try IO.receiptDigest(at:source(i),requiredProof:p,root:dir,continueIf:{true})
  }
  func admit(_ i:Int, attempt:Int=1, seed:UInt8?=nil, pinned:Bool=true, retained:Int64?=nil) throws -> Bool {
    let tmp=dir.appendingPathComponent("tmp-\(i)-\(attempt)")
    let length=i==0 ? first:second
    try fill(tmp,size:length,seed:seed ?? UInt8(i+40))
    let pin=try IO.pinCallbackFile(at:tmp,expectedLength:length)
    try FileManager.default.moveItem(at:tmp,to:source(i))
    let p=try IO.qualify(pin,numberedSource:source(i),root:dir)
    return C.enqueue(.init(id:id,parentTaskId:parent,taskId:"\(parent).part.\(i)",
      attemptGeneration:attempt,from:i==0 ? 0:first,to:i==0 ? first-1:total-1,total:total,
      source:source(i),sourceProof:p,pinnedSource:pinned ? pin:nil,retainedPrefix:retained))
  }
  func clones() throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at:privateDir,includingPropertiesForKeys:nil)
      .filter{$0.lastPathComponent.hasPrefix(".native-snapshot-")}
  }
  func commit(_ i:Int,digest:String?,historical:Bool=false) throws -> [String:Any] {
    var staged:Int64 = -1, hashed:Int64 = -1
    for _ in 0..<20 {
      guard let r=C.commitRange(range(i,digest:digest,historical:historical)) else { throw NSError(domain:"lost reply",code:1) }
      if r["snapshotPending"] as? Bool == true {
        let a=r["stagedBytes"] as? Int64 ?? -1,b=r["hashedBytes"] as? Int64 ?? -1
        try need(a >= staged && b >= hashed,"monotonic progress")
        staged=a;hashed=b
      } else { return r }
    }
    throw NSError(domain:"stalled",code:1)
  }
}
private func corrupt(_ url:URL,restore:Bool) throws {
  let fd=open(url.path,O_RDWR|O_CLOEXEC); try need(fd>=0,"open mutation")
  defer { close(fd) }
  var st=stat(); try need(fstat(fd,&st)==0,"stat")
  var byte:UInt8=0; try need(pread(fd,&byte,1,0)==1,"read prior")
  byte ^= 0xff; try need(pwrite(fd,&byte,1,0)==1,"tamper")
  try need(fsync(fd)==0,"tamper fsync")
  if restore {
    #if canImport(Darwin)
    var times=[st.st_atimespec,st.st_mtimespec]
    #else
    var times=[st.st_atim,st.st_mtim]
    #endif
    try need(times.withUnsafeMutableBufferPointer{ futimens(fd,$0.baseAddress) }==0,"restore mtime")
  }
}
@main struct Main {
  static func main() throws {
    let mode=CommandLine.arguments[1]
    // The production Runtime passes a Foundation-canonicalized directory to
    // the strict coordinator. Match that fixture contract: Python realpath
    // may report /private/var while Foundation uses the equivalent /var.
    let root=URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
      .resolvingSymlinksInPath()
    #if AW_NATIVE_APFS_TESTING && !canImport(Darwin)
      IO.testClone=fixtureClone
    #endif
    let f=try Fixture(root)
    if mode=="unsupported" {
      #if AW_NATIVE_APFS_TESTING && !os(iOS)
      IO.testClone={_,_,_ in errno=EXDEV;return -1}
      #endif
      try need(!C.beginLargeSnapshots(f.args),"unsupported capability accepted")
      return
    }
    if mode != "after-death" { try need(C.beginLargeSnapshots(f.args),"capability enrollment") }
    if mode=="missing-proof" {
      try need(try !f.admit(0,pinned:false),"late unpinned source admitted")
      let d=try f.digest(0)
      try need(C.commitRange(f.range(0,digest:d))?["conflict"] as? Bool==true,"late Dart enrollment")
      try need(C.commitRange(f.range(0,digest:d,historical:true))?["conflict"] as? Bool==true,"late historical enrollment")
      return
    }
    if mode == "preexisting-target" {
      #if AW_NATIVE_APFS_TESTING && !os(iOS)
      IO.testClone={ _, dir, leaf in
        let fd=openat(dir,leaf,O_WRONLY|O_CREAT|O_EXCL,mode_t(0o600))
        if fd >= 0 { var marker:UInt8=0x71; _=write(fd,&marker,1);close(fd) }
        errno=EEXIST;return -1
      }
      #endif
      try need(try !f.admit(0),"foreign target accepted")
      let files=try f.clones()
      try need(files.count==1 && Data(contentsOf:files[0]) == Data([0x71]),"foreign file overwritten/deleted")
      try need(C.commitRange(f.range(0,digest:try f.digest(0)))?["conflict"] as? Bool==true,"foreign file promoted")
      return
    }
    if mode == "typed-resumed-receipt" || mode == "typed-receipt-legacy" ||
        mode == "typed-receipt-full" || mode == "typed-receipt-missing" {
      let prefix: Int64 = 2_670_592
      let witness: Int64? = mode == "typed-resumed-receipt" ? prefix :
        mode == "typed-receipt-full" ? 0 : nil
      var valid = f.range(0,attest:true,retained:witness == prefix ? prefix : nil)
      if mode == "typed-receipt-missing" {
        try fill(f.source(0),size:first,seed:40)
        try need(C.commitRange(valid)?["conflict"] as? Bool == true,
          "late size-only file cannot mint a native wide receipt")
        try need(!FileManager.default.fileExists(atPath:f.stage.path),"missing witness staged bytes")
        return
      }
      try need(try f.admit(0,retained:witness),"pin + private callback snapshot")
      if mode == "typed-receipt-legacy" {
        try need(C.commitRange(valid)?["conflict"] as? Bool == true,
          "untyped historical receipt reinterpreted as a known resume offset")
        return
      }
      try need(C.commitRange(f.range(0,attest:true,retained:prefix+1))?["conflict"] as? Bool == true,
        "unqualified suffix must not enter receipt processing")
      try need(C.commitRange(f.range(0,attempt:2,attest:true,retained:prefix))?["conflict"] as? Bool == true,
        "wrong attempt may not replay the native witness")
      try need(C.commitRange(f.range(0,digest:try f.digest(0),attest:true))?["conflict"] as? Bool == true,
        "a Dart late digest cannot grant resume authority")
      try need(!FileManager.default.fileExists(atPath:f.stage.path),"negative checks unexpectedly staged bytes")
      let digest=try f.digest(0)
      for _ in 0..<16 {
        guard let reply=C.commitRange(valid) else { throw NSError(domain:"no receipt answer",code:1) }
        if reply["snapshotPending"] as? Bool == true {
          try need(reply["wideTransportReceiptVersion"] == nil && reply["digest"] == nil,
            "partial native work exposed a final receipt")
          continue
        }
        try need(reply["wideTransportReceiptVersion"] as? Int == 1 &&
          reply["snapshotReceiptVerified"] as? Bool == true && reply["digest"] as? String == digest &&
          reply["id"] as? String == id && reply["parentTaskId"] as? String == parent &&
          reply["taskId"] as? String == parent+".part.0" &&
          reply["attemptGeneration"] as? Int == 1 && reply["from"] as? Int64 == 0 &&
          reply["to"] as? Int64 == first-1 && reply["total"] as? Int64 == total &&
          reply["retainedPrefix"] as? Int64 == witness,
          "typed receipt did not bind proof to the exact original attempt and bytes")
        // Scope-less recovery may match the original native attestation;
        // the exact originally observed suffix remains in the durable row.
        valid=f.range(0,attest:true)
        try need(C.commitRange(valid)?["retainedPrefix"] as? Int64 == witness,
          "same-epoch replay lost durable lineage")
        print("PASS: "+mode+" bound to authentic native receipt before logical credit")
        return
      }
      throw NSError(domain:"stalled attestation",code:1)
    }
    if mode != "after-death" {
      try need(try f.admit(0),"callback snapshot")
      try need(try f.clones().count==1,"one private clone")
    }
    let d0=try f.digest(0)
    if mode=="ctime" {
      let p=try IO.sourceProof(at:f.source(0),root:f.dir)
      usleep(20_000);try need(chmod(f.source(0).path,mode_t(0o400))==0,"ctime")
      let q=try IO.sourceProof(at:f.source(0),root:f.dir)
      try need(p != q && p.msec==q.msec && p.mnsec==q.mnsec,"ctime-only")
      let r=try f.commit(0,digest:nil,historical:true)
      try need(r["snapshotReceiptVerified"] as? Bool==true && r["digest"] as? String==d0,"strict historical without repeated Dart hash")
      usleep(20_000)
      try need(chmod(f.source(0).path,mode_t(0o600))==0,"committed receipt ctime drift")
      let pending=C.commitRange(f.range(0,historical:true))
      try need(pending?["snapshotPending"] as? Bool==true &&
        pending?["stagedBytes"] as? Int64==first && pending?["hashedBytes"] as? Int64==8*mib,"bounded committed replay")
      let replay=try f.commit(0,digest:nil,historical:true)
      try need(replay["snapshotReceiptVerified"] as? Bool==true && replay["digest"] as? String==d0,"strict committed replay")
    } else if mode=="ctime-during-block" {
      var checks=0, changed=false
      let reply=C.commitRange(f.range(0,historical:true)) {
        checks+=1
        if checks==12 {
          usleep(20_000)
          changed=chmod(f.source(0).path,mode_t(0o400))==0
        }
        return true
      }
      try need(changed && reply?["snapshotPending"] as? Bool==true &&
        reply?["stagedBytes"] as? Int64==0,"ctime pending not exact")
      let r=try f.commit(0,digest:nil,historical:true)
      try need(r["digest"] as? String==d0,"ctime-only bounded retry")
    } else if mode=="budget-expiry" {
      var checks=0
      let reply=C.commitRange(f.range(0,historical:true)) {
        checks+=1;return checks<14
      }
      try need(reply?["snapshotPending"] as? Bool==true &&
        reply?["stagedBytes"] as? Int64==0,"budget incorrectly credited")
      let r=try f.commit(0,digest:nil,historical:true)
      try need(r["digest"] as? String==d0,"bounded recovery")
    } else if mode=="source-tamper" {
      try corrupt(f.source(0),restore:true)
      let bad=try f.digest(0)
      try need(bad != d0,"changed bytes")
      try need(C.commitRange(f.range(0,digest:bad,historical:true))?["conflict"] as? Bool==true,"tamper accepted")
    } else if mode=="clone-tamper" {
      try corrupt(try f.clones()[0],restore:true)
      let r=C.commitRange(f.range(0,digest:d0,historical:true))
      try need(r?["conflict"] as? Bool==true || r==nil,"tampered clone accepted")
    } else if mode=="replacement" {
      try need(C.commitRange(f.range(0,digest:d0))?["snapshotPending"] as? Bool==true,"first attempt progress")
      // Same range, fresh actual callback and different bytes; old attempt
      // proof must not credit its partial prefix or cancel healthy sibling.
      try need(try f.admit(1),"peer receipt")
      try FileManager.default.moveItem(at:f.source(0),to:f.dir.appendingPathComponent("old.part"))
      try need(try f.admit(0,attempt:2,seed:91),"fresh callback replacement")
      let d=try f.digest(0)
      try need(d != d0 && C.commitRange(f.range(0,digest:d0))?["conflict"] as? Bool==true,"old attempt accepted")
      try need(try f.clones().count==2,"old private copy not exactly retired")
      var r:[String:Any]?
      for _ in 0..<20 {
        r=C.commitRange(f.range(0,attempt:2,digest:d))
        if r?["snapshotPending"] as? Bool != true { break }
      }
      try need(r?["digest"] as? String==d,"fresh exact attempt not committed")
      try need(try f.clones().count==1,"healthy sibling lost")
    } else if mode=="substitute" {
      let old=f.source(0)
      try FileManager.default.moveItem(at:old,to:f.dir.appendingPathComponent("old.part"))
      try fill(old,size:first,seed:40)
      try need(try f.digest(0)==d0,"identical replacement bytes setup")
      try need(C.commitRange(f.range(0,digest:d0,historical:true))?["conflict"] as? Bool==true,"substituted inode accepted")
    } else if mode=="foreign-stage" {
      try fill(f.stage,size:8,seed:99)
      let r=C.commitRange(f.range(0,digest:d0))
      try need(r==nil || r?["conflict"] as? Bool==true,"foreign stage accepted")
      try need((try Data(contentsOf:f.stage)).count==8,"foreign stage modified")
    } else if mode=="stage-tamper" {
      try need(C.commitRange(f.range(0,digest:d0))?["snapshotPending"] as? Bool==true,"initial block")
      try corrupt(f.stage,restore:true)
      try need(C.commitRange(f.range(0,digest:d0))?["conflict"] as? Bool==true,"stage prefix tamper")
    } else if mode=="before-death" {
      try need(C.commitRange(f.range(0,digest:d0))?["stagedBytes"] as? Int64==8*mib,"durable exact first block")
      exit(86)
    } else if mode=="after-death" {
      let r=try f.commit(0,digest:d0);try need(r["digest"] as? String==d0,"recovery final")
    } else if mode=="cancel" {
      try need(C.commitRange(f.range(0,digest:d0))?["snapshotPending"] as? Bool==true,"first block")
      try need(!C.sealIncremental(f.args.merging(["range":f.range(0,digest:d0)["range"]!]){_,b in b}),"pending fallback allowed")
      try need(C.sealIncremental(f.args.merging(["stopOnly":true]){_,b in b}),"explicit stop")
      C.retire(f.args.merging(["deleteOnConfirmedCancel":true]){_,b in b})
      try need(try f.clones().isEmpty,"exact private clone not reclaimed")
      try need(FileManager.default.fileExists(atPath:f.source(0).path),"native wrongly deleted public original")
    } else {
      try need(try f.admit(1),"sibling admitted")
      let d1=try f.digest(1)
      let r=try f.commit(0,digest:d0)
      try need(r["digest"] as? String==d0,"first while sibling pending")
      try need(try f.clones().count==1,"committed clone retired; healthy sibling kept")
      try need(try f.commit(1,digest:d1)["digest"] as? String==d1,"sibling complete")
      let stageProof=try IO.sourceProof(at:f.stage,root:f.dir)
      try need(try IO.verify(store:f.stage,owner:stageProof.id,offset:0,length:first,digest:d0,root:f.dir),"stage first digest")
      try need(try IO.verify(store:f.stage,owner:stageProof.id,offset:first,length:second,digest:d1,root:f.dir),"stage sibling digest")
      try need(try f.clones().isEmpty,"committed private clones not retired")
    }
    print("PASS \(mode)")
  }
}
