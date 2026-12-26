// Real disk, real production ledger/I/O. OS callback capture and Dart's
// private manifest/owner checks are covered by the separate entry/Flutter tests.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
private typealias C = DownloadNativeAssemblyCoordinator
private typealias IO = DownloadNativeAssemblyIO
private enum Failure: Error { case check(String) }
private func check(_ value: @autoclosure () throws -> Bool, _ why: String) throws {
  if !(try value()) { throw Failure.check(why) }
}

@main
private enum IncrementalChecks {
  static func main() throws {
    let mode = CommandLine.arguments[1], fm = FileManager.default
    let dir = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
      .resolvingSymlinksInPath().appendingPathComponent("e.mp4.parts", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let id = String(repeating: "e", count: 32), parent = "download-episode-1"
    let stage = dir.appendingPathComponent(".settled-\(id).stage")
    let zero = dir.appendingPathComponent("0.part"), one = dir.appendingPathComponent("1.part")
    let head = Data("abc".utf8)
    let large = mode == "ctime-large" || mode == "strict-large"
    let tail = large ? Data(String(repeating: "WXYZ", count: 2*1024*1024).utf8) : Data("WXYZ".utf8)
    let total = Int64(head.count + tail.count)
    let plan: [String: Any] = ["id": id, "parentTaskId": parent, "directory": dir.path, "total": total]
    let prefixSHA = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    let tailSHA = large ? "7a33fd17616d950f1a0b82106e494d204659754b4087792ee1f3cf4e765cda4d" : "21e32f5321cad49ab4cf78ba5ed231e0f36d0c78d34108fda1be939f33fba149"
    func offer(_ i: Int, attempt: Int = 1) throws -> DownloadNativeAssemblyCandidate {
      let url = i == 0 ? zero : one
      return .init(id:id,parentTaskId:parent,taskId:"\(parent).part.\(i)",attemptGeneration:attempt,
                   from:i == 0 ? 0 : 3,to:i == 0 ? 2 : total-1,total:total,source:url,
                   sourceProof:try IO.sourceProof(at:url,root:dir))
    }
    func req(_ i: Int, _ digest: String? = nil, attempt: Int = 1) -> [String:Any] {
      var r: [String:Any] = ["taskId":"\(parent).part.\(i)","attemptGeneration":attempt,
                              "from":i == 0 ? 0 : 3,"to":i == 0 ? 2 : total-1]
      if let digest { r["sourceDigest"] = digest }
      var a = plan; a["range"] = r; return a
    }
    func receipt(_ i: Int, _ digest: String) -> [String:Any] {
      var r = req(i)["range"] as! [String:Any]; r["digest"] = digest; return r
    }
    func covered(_ rows: [[String:Any]]) -> [String:Any] {
      var a = plan; a["adopted"] = rows; return a
    }
    // Real metadata-only ctime mutation, not a forged ledger or synthetic stamp.
    func touchMetadata(_ url: URL) throws {
      // A full nanosecond timestamp is recorded on APFS and Linux. Sleep briefly
      // to avoid accidentally exercising the equal-stamp fast path.
      usleep(20_000)
      try check(chmod(url.path, mode_t(0o400)) == 0, "metadata-only chmod")
    }
    func fileTimes(_ url: URL) throws -> [timespec] {
      var attributes = stat()
      try check(lstat(url.path, &attributes) == 0, "capture real file times")
      #if canImport(Darwin)
      return [attributes.st_atimespec, attributes.st_mtimespec]
      #else
      return [attributes.st_atim, attributes.st_mtim]
      #endif
    }
    func restoreTimes(_ url: URL, _ times: [timespec]) throws {
      try check(times.withUnsafeBufferPointer {
        utimensat(AT_FDCWD, url.path, $0.baseAddress, 0)
      } == 0, "restore original mtime")
    }
    func ctimeOnly(_ old: IO.SourceProof, _ now: IO.SourceProof) throws {
      try check(old.id == now.id && old.size == now.size &&
                old.msec == now.msec && old.mnsec == now.mnsec &&
                (old.csec != now.csec || old.cnsec != now.cnsec),
                "fixture must differ in ctime only")
    }
    switch mode {
    case let variant where variant.hasPrefix("strict-"):
      try check(C.beginIncremental(plan), "enroll strict verification plan")
      try tail.write(to:one); try head.write(to:zero)
      try check(C.enqueue(try offer(0)) && C.drain(directory:dir,id:id), "commit healthy peer")
      if mode == "strict-dart-bound" {
        try check(C.commitRange(req(1,tailSHA))?["digest"] as? String == tailSHA,
                  "prior Dart-only fallback is not an independent transport receipt")
      } else if mode != "strict-absent" {
        try check(C.enqueue(try offer(1)), "capture native transport evidence before mutation")
        if mode != "strict-pending" {
          try check(C.drain(directory:dir,id:id), "commit immutable native historical extent")
        }
      }
      let old = try IO.sourceProof(at:one,root:dir), times = try fileTimes(one)
      var expected = tailSHA
      switch mode {
      case "strict-source-corrupt", "strict-both-corrupt":
        usleep(20_000)
        try Data("zzzz".utf8).write(to:one); try restoreTimes(one,times)
        try ctimeOnly(old,try IO.sourceProof(at:one,root:dir))
        if mode == "strict-both-corrupt" {
          let h = try FileHandle(forWritingTo:stage)
          try h.seek(toOffset:3); try h.write(contentsOf:Data("zzzz".utf8)); try h.close()
        }
        // Simulate Dart actually hashing changed bytes, not supplying the old SHA.
        expected = "2d6ccd34ad7af363159ed4bbe18c0e43c681f606877d9ffc96b62200720d7291"
      case "strict-substitute":
        try fm.moveItem(at:one,to:dir.appendingPathComponent("hold-original"))
        try tail.write(to:one); try restoreTimes(one,times)
        try check(try IO.sourceProof(at:one,root:dir).id != old.id, "distinct identical-content inode")
      case "strict-stage-corrupt":
        let h = try FileHandle(forWritingTo:stage)
        try h.seek(toOffset:3); try h.write(contentsOf:Data("q".utf8)); try h.close()
      case "strict-mtime":
        var shifted = times; shifted[1].tv_sec += 1
        try restoreTimes(one,shifted)
      case "strict-large":
        try touchMetadata(one); try ctimeOnly(old,try IO.sourceProof(at:one,root:dir))
      default: break // pending and absent must fail even when the file stamp matches
      }
      var request = req(1,mode == "strict-no-digest" ? nil : expected,
                        attempt:mode == "strict-attempt" ? 2 : 1)
      var row = request["range"] as! [String:Any]; row["requireCommittedReceipt"] = true
      request["range"] = row
      let journal = dir.deletingLastPathComponent().appendingPathComponent(".fixture-private-native-range-proofs")
        .appendingPathComponent(".native-\(id).json")
      let ledgerBefore = try Data(contentsOf:journal), numbered = try Data(contentsOf:one)
      let stageBefore = try Data(contentsOf:stage)
      var polls = 0
      let answer = C.commitRange(request) {
        polls += 1
        if polls == 4 && mode == "strict-source-during-verify" { _ = chmod(one.path, mode_t(0o400)) }
        if polls == 4 && mode == "strict-stage-during-verify" { _ = chmod(stage.path, mode_t(0o400)) }
        return mode != "strict-cancel" || polls < 3
      }
      if mode == "strict-large" || mode == "strict-equal" {
        try check(answer?["digest"] as? String == tailSHA && answer?["committedReceiptVerified"] as? Bool == true,
                  "strict proof requires explicit receipt after reading both source and stage")
      } else {
        try check(answer?["digest"] == nil && answer?["committedReceiptVerified"] == nil,
                  "strict mode cannot adopt, repair, create, or upgrade insufficient evidence")
      }
      try check(try Data(contentsOf:journal) == ledgerBefore, "strict verification never writes the ledger")
      try check(try Data(contentsOf:stage) == stageBefore && Data(contentsOf:one) == numbered &&
                Data(contentsOf:zero) == head, "never modify, remove or replace range, stage, or healthy peer")
    case "before-ack":
      try check(C.beginIncremental(plan), "enroll new v2 plan")
      try check(!C.begin(plan), "old protocol cannot enroll over v2")
      try tail.write(to:one)
      let item = try offer(1)
      try check(C.enqueue(item) && C.drain(directory:dir,id:id), "background callback packs without Dart")
      try check(!fm.fileExists(atPath:zero.path) && (try Data(contentsOf:stage)) == Data([0,0,0])+tail, "correct midpoint offset before sibling exists")
      try check(C.commitRange(req(1))?["digest"] as? String == tailSHA, "confirmed slot receipt")
      try check(try Data(contentsOf:one) == tail, "Swift never deletes numbered input")
      // Simulated process death after making a native receipt durable, but before
      // any Dart ACK reached its private manifest. Must replay without re-copy.
      _exit(86)
    case "after-ack":
      try check(C.beginIncremental(plan), "same plan reattaches after death")
      try check(C.commitRange(req(1))?["digest"] as? String == tailSHA, "lost ACK recovers exact extent")
      // Stand in for a Dart range whose private verified manifest is now durable.
      try fm.removeItem(at:one); try Data("zzzz".utf8).write(to:one)
      try check(!C.enqueue(try offer(1,attempt:2)), "even a newer callback cannot overwrite a committed extent")
      try check(C.commitRange(req(1,tailSHA,attempt:2))?["conflict"] as? Bool == true, "younger conflict is not permission to repack")
      try check(C.commitRange(req(1,tailSHA))?["conflict"] as? Bool == true, "same-attempt replaced original rejected")
      try check(!C.sealIncremental(req(1,tailSHA)), "losing the conflict ACK cannot permit handoff of the substituted original")
      try head.write(to:zero)
      try check(!C.sealIncremental(req(0,prefixSHA)), "a different range cannot release after an observed sibling is substituted")
      try fm.removeItem(at:one)
      try head.write(to:zero)
      try check(C.commitRange(req(0)) == nil, "without native or live Dart digest do not invent ownership")
      try check(C.commitRange(req(0,prefixSHA))?["digest"] as? String == prefixSHA, "qualified live callback can settle source if native callback missing")
      try check(try Data(contentsOf:stage) == head+tail && Data(contentsOf:zero) == head, "the only good copy of tail unchanged")
      let complete = covered([receipt(0,prefixSHA),receipt(1,tailSHA)])
      try check(C.sealIncremental(complete) && C.sealIncremental(complete), "partial/complete freeze is durable/idempotent")
      try check(C.commitRange(req(0,prefixSHA)) == nil && !C.enqueue(try offer(0)) && !C.beginIncremental(plan), "frozen writer cannot resurrect")
      var staleDiscard = plan; staleDiscard["discardUnadoptedClaim"] = true
      C.retire(staleDiscard)
      try check(try Data(contentsOf:stage) == head+tail && Data(contentsOf:zero) == head && !C.beginIncremental(plan), "ordinary retire preserves adopted file and fence")
      var done = plan; done["deleteOnConfirmedCompletion"] = true
      C.retire(done)
      try check(!fm.fileExists(atPath:stage.path) && (try Data(contentsOf:zero)) == head, "verified alternate publication can release exact leftover store")
    case "dart-before-ack":
      try check(C.beginIncremental(plan), "enroll Dart-bound source")
      try head.write(to:zero)
      try check(C.commitRange(req(0,prefixSHA))?["digest"] as? String == prefixSHA, "confirmed callback bound to digest")
      _exit(86)
    case "dart-after-ack":
      try check(C.commitRange(req(0))?["digest"] as? String == prefixSHA, "cold resume reuses first-admission proof without a new live callback")
      try check(C.commitRange(req(0,tailSHA))?["conflict"] as? Bool == true, "wrong newly offered digest rejected")
    case "adoption", "pending-adoption":
      try check(C.beginIncremental(plan), "enroll native sibling fallback")
      try tail.write(to:one); try head.write(to:zero)
      try check(C.enqueue(try offer(1)), "observe B before A's Dart fallback")
      if mode == "adoption" {
        try check(C.drain(directory:dir,id:id), "commit B even though Dart hasn't accepted it")
        try check(try Data(contentsOf:stage) == Data([0,0,0])+tail, "B's verified, out-of-order extent exists")
      }
      var switchA = req(0,prefixSHA)
      switchA["adopted"] = [[String:Any]]()
      try check(!C.sealIncremental(switchA), "MUST NOT hand off; B is not in the private Dart journal")
      try check(!C.sealIncremental(covered([])), "unbound ordinary handoff must not bypass stronger native sibling either")
      // A file stamp sampled now cannot protect B against future replacements.
      // Refusing above preserves its native authority for a later Dart attempt.
      try check(C.drain(directory:dir,id:id), "false seal did not freeze B")
      guard let b = C.commitRange(req(1))?["digest"] as? String else { throw Failure.check("must still offer B after rejecting premature seal") }
      let claimed: [String:Any] = ["taskId":"\(parent).part.1","attemptGeneration":1,"from":3,"to":6,"digest":b]
      for (key,bad) in [("digest",prefixSHA as Any),("attemptGeneration",2),("from",2),("taskId","\(parent).part.0")] {
        var foreign=claimed; foreign[key]=bad; switchA["adopted"]=[foreign]
        try check(!C.sealIncremental(switchA), "reject mismatched sibling \(key)")
      }
      switchA["adopted"]=[claimed,claimed]
      try check(!C.sealIncremental(switchA), "reject duplicated proof tuple")
      // Simulated acknowledged Dart journal, after its independent byte check.
      try fm.removeItem(at:one); switchA["adopted"]=[claimed]
      try check(C.sealIncremental(switchA) && C.sealIncremental(switchA), "owned A and protected B can safely hand off")
      try Data("zzzz".utf8).write(to:one)
      try check(!C.enqueue(try offer(1,attempt:2)) && C.commitRange(req(1,tailSHA)) == nil, "post-seal B writer still fenced")
      try check(try Data(contentsOf:stage) == Data([0,0,0])+tail, "B cannot change on fallback")
    case "empty-fallback":
      try check(C.beginIncremental(plan), "enroll empty")
      try head.write(to:zero)
      var a = req(0,prefixSHA); a["adopted"] = [[String:Any]]()
      try check(C.sealIncremental(a), "no stronger sibling proof: immediate bound fallback is still allowed")
      try check(try Data(contentsOf:zero) == head, "no data lost")
    case "tamper":
      try check(C.beginIncremental(plan), "enroll tamper")
      try tail.write(to:one); try check(C.enqueue(try offer(1)) && C.drain(directory:dir,id:id), "commit tail")
      let handle = try FileHandle(forWritingTo:stage)
      try handle.seek(toOffset:3); try handle.write(contentsOf:Data("q".utf8)); try handle.close()
      try check(C.commitRange(req(1,tailSHA))?["conflict"] as? Bool == true, "same size changed stage rejected before duplicate may be deleted")
      let authorized = covered([receipt(1,tailSHA)])
      try check(!C.sealIncremental(authorized) && (try Data(contentsOf:one)) == tail, "seal rejects changed bytes/keeps original")
      var stop = plan; stop["stopOnly"] = true
      try check(C.sealIncremental(stop) && !C.sealIncremental(authorized), "can stop damaged writer without conferring ownership")
      var cancel = plan; cancel["deleteOnConfirmedCancel"] = true
      C.retire(cancel)
      try check(!fm.fileExists(atPath:stage.path) && (try Data(contentsOf:one)) == tail, "confirmed cancellation removes only known inode, not numbered input")
    case "conflict":
      try check(C.beginIncremental(plan), "enroll conflict")
      try head.write(to:zero)
      try check(C.commitRange(req(0,String(repeating:"0",count:64)))?["conflict"] as? Bool == true, "numbered bytes disagree with authorized live digest")
      try check(C.commitRange(req(0,prefixSHA))?["conflict"] as? Bool == true, "same-attempt disputed receipt not overwritten by later restat")
      try check(try Data(contentsOf:zero) == head, "Dart still owns original")
    case "ctime-after-restart":
      try check(C.beginIncremental(plan), "reattach verified metadata proof after process death")
      try check(C.commitRange(req(1))?["digest"] as? String == tailSHA, "durable metadata proof replays without fresh digest")
      try check(C.commitRange(req(0))?["digest"] as? String == prefixSHA, "sibling receipt survives reattestation")
      try check(try Data(contentsOf:stage) == head+tail && Data(contentsOf:one) == tail, "both original and fully packed stage retained")
      try check(C.sealIncremental(covered([receipt(0,prefixSHA),receipt(1,tailSHA)])), "verified reattested slot can proceed to ordinary freeze")
    case "ctime-committed", "ctime-large", "ctime-before-restart", "ctime-pending", "ctime-source-corrupt",
         "ctime-inode-changed", "ctime-mtime-changed", "ctime-stage-corrupt",
         "ctime-stage-owner", "ctime-stage-extent", "ctime-stage-oversized", "ctime-cancelled",
         "ctime-source-during-hash", "ctime-stage-during-hash":
      try check(C.beginIncremental(plan), "enroll exact v2 plan")
      try tail.write(to:one); try head.write(to:zero)
      try check(C.enqueue(try offer(1)), "observe a native 206 receipt")
      let old = try IO.sourceProof(at:one,root:dir)
      let pending = mode == "ctime-pending"
      if !pending {
        try check(C.drain(directory:dir,id:id), "commit prior out-of-order range")
        // A second range advances the stage stamp; no sibling may be repacked.
        try check(C.commitRange(req(0,prefixSHA))?["digest"] as? String == prefixSHA,
                  "commit unchanged sibling")
      }
      let times = try fileTimes(one)
      let stageBefore = pending ? nil : try IO.sourceProof(at:stage,root:dir)
      let ledger = dir.deletingLastPathComponent()
        .appendingPathComponent(".fixture-private-native-range-proofs")
        .appendingPathComponent(".native-\(id).json")
      if pending {
        // Simulate the exact pre-transportDigest persisted schema on upgrade.
        // Never bootstrap missing historical evidence from today's source.
        let saved = try Data(contentsOf:ledger)
        var object = try JSONSerialization.jsonObject(with:saved) as! [String:Any]
        var slots = object["slots"] as! [[String:Any]]
        for i in slots.indices { slots[i].removeValue(forKey:"transportDigest") }
        object["slots"] = slots
        try JSONSerialization.data(withJSONObject:object).write(to:ledger)
      }
      let ledgerBefore = try Data(contentsOf:ledger)
      if mode == "ctime-source-corrupt" {
        usleep(20_000)
        try Data("zzzz".utf8).write(to:one)
        try restoreTimes(one,times)
      } else if mode == "ctime-inode-changed" {
        try fm.moveItem(at:one,to:dir.appendingPathComponent("old.part"))
        try tail.write(to:one)
        try restoreTimes(one,times)
      } else if mode == "ctime-mtime-changed" {
        var changed = times; changed[1].tv_sec += 1
        try restoreTimes(one,changed)
      } else {
        try touchMetadata(one)
      }
      let refreshed = try IO.sourceProof(at:one,root:dir)
      if mode == "ctime-inode-changed" {
        try check(old.id != refreshed.id && old.size == refreshed.size &&
                  old.msec == refreshed.msec && old.mnsec == refreshed.mnsec,
                  "same bytes but genuinely substituted inode")
      } else if mode == "ctime-mtime-changed" {
        try check(old.id == refreshed.id && old.msec != refreshed.msec,
                  "genuine mtime change")
      } else {
        try ctimeOnly(old,refreshed)
      }
      if mode == "ctime-stage-corrupt" {
        let handle = try FileHandle(forWritingTo:stage)
        try handle.seek(toOffset:3); try handle.write(contentsOf:Data("q".utf8)); try handle.close()
      } else if mode == "ctime-stage-owner" {
        try fm.moveItem(at:stage,to:dir.appendingPathComponent("old.stage"))
        try (head+tail).write(to:stage)
      } else if mode == "ctime-stage-extent" || mode == "ctime-stage-oversized" {
        let handle = try FileHandle(forWritingTo:stage)
        try handle.truncate(atOffset:mode == "ctime-stage-extent" ? 6 : 8); try handle.close()
      }
      let numberedBytes = try Data(contentsOf:one)
      let stageBytes = pending ? nil : try Data(contentsOf:stage)
      // An omitted/wrong independent digest never attests metadata changes,
      // even if the native private ledger has a committed digest.
      try check(C.commitRange(req(1))?["conflict"] as? Bool == true,
                "missing live digest keeps the original conflict")
      try check(C.commitRange(req(1,prefixSHA))?["conflict"] as? Bool == true,
                "wrong digest keeps the original conflict")
      if !pending {
        try check(C.commitRange(req(1,tailSHA,attempt:2))?["conflict"] as? Bool == true,
                  "new attempt cannot replace committed receipt")
      }
      if pending {
        // Do not send a newer attempt into a pending slot: this is the existing
        // authorized new-attempt path, unrelated to ctime reconciliation.
        try check(C.commitRange(req(1,tailSHA))?["conflict"] as? Bool == true,
                  "uncommitted old slot has no historical content digest")
      } else if mode == "ctime-committed" || mode == "ctime-large" || mode == "ctime-before-restart" {
        try check(C.commitRange(req(1,tailSHA))?["digest"] as? String == tailSHA,
                  "ctime-only change must reattest exact source plus committed stage")
        try check(try IO.sourceProof(at:stage,root:dir) == stageBefore,
                  "reattestation must not write or replace the stage")
        try check(C.commitRange(req(1))?["digest"] as? String == tailSHA,
                  "durable updated source proof replays without a new digest")
        try check(C.beginIncremental(plan) &&
                  C.commitRange(req(1,tailSHA))?["digest"] as? String == tailSHA,
                  "idempotent reattach/replay")
        if mode == "ctime-before-restart" { _exit(86) }
        try check(C.sealIncremental(covered([receipt(0,prefixSHA),receipt(1,tailSHA)])),
                  "verified reattested slot can proceed to the ordinary freeze")
      } else {
        var polls = 0
        let answer = C.commitRange(req(1,tailSHA)) {
          polls += 1
          if polls == 3 {
            if mode == "ctime-source-during-hash" { _ = chmod(one.path, mode_t(0o600)) }
            if mode == "ctime-stage-during-hash" { _ = chmod(stage.path, mode_t(0o400)) }
          }
          return mode != "ctime-cancelled" || polls < 3
        }
        try check(answer?["digest"] == nil, "changed/cancelled extent is never acknowledged")
        if !mode.hasSuffix("during-hash") && mode != "ctime-cancelled" {
          try check(answer?["conflict"] as? Bool == true, "real mismatch is explicitly conflicting")
        }
        if mode == "ctime-cancelled" || mode.hasSuffix("during-hash") {
          try check(polls >= 3, "exercise interruption inside attempted reattestation")
        }
      }
      try check(try Data(contentsOf:one) == numberedBytes, "numbered input never deleted or written")
      if let stageBytes { try check(try Data(contentsOf:stage) == stageBytes, "stage bytes untouched") }
      if mode != "ctime-committed" && mode != "ctime-large" {
        try check(try Data(contentsOf:ledger) == ledgerBefore, "failed reconciliation never mutates authority")
      }
    case "private":
      try check(C.beginIncremental(plan), "enroll with private v2 authority")
      try tail.write(to:one)
      try check(C.enqueue(try offer(1)) && C.drain(directory:dir,id:id), "private journal protects stage")
      let name = ".native-\(id).json"
      let decoy = dir.appendingPathComponent(name)
      try check(!fm.fileExists(atPath:decoy.path), "no writable public v2 authority")
      let meta = dir.deletingLastPathComponent().appendingPathComponent(".fixture-private-native-range-proofs").appendingPathComponent(name)
      var visible = try JSONSerialization.jsonObject(with: Data(contentsOf:meta)) as! [String:Any]
      visible["slots"] = []
      let foreignJSON = try JSONSerialization.data(withJSONObject:visible)
      try foreignJSON.write(to:decoy)
      try fm.removeItem(at:one); try Data("yyyy".utf8).write(to:one)
      try check(!C.enqueue(try offer(1,attempt:2)), "public decoy cannot remove private immutable slot")
      try check(try Data(contentsOf:stage) == Data([0,0,0])+tail, "sole settled extent unchanged")
      var stop = plan; stop["stopOnly"] = true
      try check(C.sealIncremental(stop), "stop exact private writer")
      var erase = plan; erase["deleteOnConfirmedCancel"] = true
      C.retire(erase)
      try check(!fm.fileExists(atPath:stage.path) && !fm.fileExists(atPath:meta.path), "confirmed cancellation removes only exact data and private proof")
      try check(try Data(contentsOf:decoy) == foreignJSON, "unrelated public metadata left untouched")
    case "foreign":
      try check(C.beginIncremental(plan), "enroll before conflict")
      let outside = Data("foreign".utf8)
      try outside.write(to:stage)
      try check(!C.sealIncremental(plan), "never hand foreign inode to a Dart writer")
      var discard = plan; discard["discardUnadoptedClaim"] = true
      var stop = plan; stop["stopOnly"] = true
      try check(C.sealIncremental(stop) && !C.sealIncremental(plan), "foreign stage does not block stopping but can never be adopted")
      discard["deleteOnConfirmedCancel"] = true
      C.retire(discard)
      try check(try Data(contentsOf:stage) == outside, "retire never removes a foreign file")
    default: throw Failure.check("unknown mode")
    }
    print("PASS incremental \(mode)")
  }
}
