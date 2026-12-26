// Exercise the real on-disk coordinator, not a model of its data protocol.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private typealias Coordinator = DownloadNativeAssemblyCoordinator
private typealias Candidate = DownloadNativeAssemblyCandidate
private typealias IO = DownloadNativeAssemblyIO
private enum FixtureError: Error { case assertion(String) }
private func require(_ value: @autoclosure () throws -> Bool, _ why: String) throws {
  guard try value() else { throw FixtureError.assertion(why) }
}

@main
private enum CoordinatorChecks {
  static func main() throws {
    let mode = CommandLine.arguments[1]
    let dir = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).resolvingSymlinksInPath().appendingPathComponent("video.mp4.parts", isDirectory: true)
    let parent = "aw_v2_assembly_test", id = "cedd6b7b7227cec7843cb8b20b3d2e9c"
    let fm = FileManager.default
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let prefix = Data("abc".utf8), suffix = Data("WXYZ".utf8)
    let inputs = [dir.appendingPathComponent("0.part"), dir.appendingPathComponent("1.part")]
    let sealed = dir.appendingPathComponent(".settled-\(id).stage")
    let native = dir.appendingPathComponent(".native-\(id).stage")
    let abcDigest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    let xyzDigest = "21e32f5321cad49ab4cf78ba5ed231e0f36d0c78d34108fda1be939f33fba149"
    func range(_ i: Int, gen: Int = 1) -> [String: Any] {
      ["taskId": "\(parent).part.\(i)", "attemptGeneration": gen, "from": i == 0 ? 0 : 3, "to": i == 0 ? 2 : 6]
    }
    func request(_ ranges: [[String:Any]]) -> [String: Any] {
      ["id": id, "parentTaskId": parent, "directory": dir.path, "total": 7, "ranges": ranges]
    }
    let exact = request([range(0),range(1)])
    if mode == "kill-pending" || mode == "finish-pending" {
      let large = Data(repeating: 0x7d, count: 1_200_000), total = Int64(3 + large.count)
      func pending(_ i: Int) throws -> Candidate {
        Candidate(id: id, parentTaskId: parent, taskId: "\(parent).part.\(i)", attemptGeneration: 1,
                  from: i == 0 ? 0 : 3, to: i == 0 ? 2 : total - 1, total: total, source: inputs[i], sourceProof: try IO.sourceProof(at: inputs[i], root: dir))
      }
      if mode == "kill-pending" {
        try require(Coordinator.begin(["id":id,"parentTaskId":parent,"directory":dir.path,"total":total]), "enroll pending range crash")
        try prefix.write(to: inputs[0]); try large.write(to: inputs[1]);
        try require(Coordinator.enqueue(try pending(0)) && Coordinator.drain(directory:dir,id:id), "first range durable")
        try require(Coordinator.enqueue(try pending(1)), "second range durably pending")
        _ = Coordinator.drain(directory:dir,id:id,continueIf: {
          guard let f = try? FileHandle(forReadingFrom: native) else { return true }
          defer { try? f.close() }
          if (try? f.seek(toOffset: 3)) != nil, (try? f.read(upToCount: 1))?.first == 0x7d { _exit(86) }
          return true
        })
        throw FixtureError.assertion("no interruption window after actual second-range writes")
      }
      try require(Coordinator.drain(directory:dir,id:id), "fresh process resumes incomplete range without losing committed prefix")
      var bigRange = range(1); bigRange["to"] = total - 1
      var complete = request([range(0),bigRange]); complete["total"] = total
      try require(Coordinator.claim(complete) != nil, "restart claims recovered stage")
      try require(try Data(contentsOf: sealed) == prefix + large, "after crash all bytes in correct order")
      try require(try Data(contentsOf: inputs[0]) == prefix && Data(contentsOf: inputs[1]) == large, "crash retained recoverable originals")
      print("PASS: crash mid-second-range with a committed first slot, fresh process recovers byte-exact")
      return
    }
    if mode == "parallel-plans" {
      let start = DispatchSemaphore(value: 0), joined = DispatchGroup()
      let executor = DispatchQueue(label:"two simultaneous downloads", attributes:.concurrent)
      for episode in 0..<2 {
        joined.enter(); executor.async {
          defer { joined.leave() }; start.wait()
          do {
            let nonce = String(repeating:episode == 0 ? "3" : "e",count:32)
            let parent = "aw_v2_parallel_\(episode)", directory = dir.appendingPathComponent("video\(episode).mp4.parts")
            try fm.createDirectory(at:directory,withIntermediateDirectories:true)
            let n = 384 * 1024, total = Int64(2 * n)
            let args:[String:Any] = ["id":nonce,"parentTaskId":parent,"directory":directory.path,"total":total]
            try require(Coordinator.begin(args), "enroll simultaneous plan")
            let chunks = [Data(repeating:UInt8(0x10 + episode),count:n),Data(repeating:UInt8(0x70 + episode),count:n)]
            var ranges = [[String:Any]]()
            for i in [1,0] {
              let byteFrom = Int64(i*n), byteTo = byteFrom + Int64(n) - 1
              let file=directory.appendingPathComponent("\(i).part"), task=parent+".part.\(i)"
              try chunks[i].write(to:file)
              let item=Candidate(id:nonce,parentTaskId:parent,taskId:task,attemptGeneration:1,from:byteFrom,to:byteTo,total:total,source:file,sourceProof:try IO.sourceProof(at:file,root:directory))
              try require(Coordinator.enqueue(item) && Coordinator.drain(directory:directory,id:nonce), "concurrent drain")
              ranges.insert(["taskId":task,"attemptGeneration":1,"from":byteFrom,"to":byteTo],at:0)
            }
            var claim=args; claim["ranges"]=ranges
            try require(Coordinator.claim(claim) != nil,"independent claim")
            try require(try Data(contentsOf:directory.appendingPathComponent(".settled-\(nonce).stage")) == chunks[0]+chunks[1],"episode bytes cannot cross over")
          } catch { fatalError("simultaneous plan: \(error)") }
        }
      }
      start.signal(); start.signal(); try require(joined.wait(timeout:.now()+20) == .success,"parallel drains completed")
      print("PASS: two concurrent native episode plans, both out-of-order, no cross-file bytes")
      return
    }
    let enrollment: [String: Any] = ["id": id, "parentTaskId": parent, "directory": dir.path, "total": 7]
    if mode == "capacity" {
      var oversized = enrollment
      // Derive an impossible reserve from the actual filesystem; no giant
      // allocation/real disk exhaustion. The app must keep originals usable.
      let fs = try fm.attributesOfFileSystem(forPath: dir.path)
      guard let free = fs[.systemFreeSize] as? NSNumber, free.int64Value > 0 else { throw FixtureError.assertion("cannot read fixture free capacity") }
      oversized["total"] = free.int64Value
      try prefix.write(to: inputs[0]); try require(!Coordinator.begin(oversized), "insufficient extra capacity must decline enrollment")
      try require(!fm.fileExists(atPath: native.path) && !fm.fileExists(atPath: sealed.path), "no stage published for insufficient capacity")
      try require(try Data(contentsOf: inputs[0]) == prefix, "low headroom did not delete original")
      print("PASS: low headroom rejected without allocating disk or touching numbered input")
      return
    }
    if mode == "staggered-v2-before-claim" {
      try require(Coordinator.beginIncremental(enrollment), "durable incremental plan enrollment")
    } else if mode != "finish" {
      try require(Coordinator.begin(enrollment), "durable plan enrollment")
    }
    func candidate(_ i: Int, gen: Int = 1) throws -> Candidate {
      let proof = try IO.sourceProof(at: inputs[i], root: dir)
      return Candidate(id: id, parentTaskId: parent, taskId: "\(parent).part.\(i)", attemptGeneration: gen,
                       from: i == 0 ? 0 : 3, to: i == 0 ? 2 : 6, total: 7,
                       source: inputs[i], sourceProof: proof)
    }
    func drain() -> Bool { Coordinator.drain(directory: dir, id: id, continueIf: { true }) }
    func both() throws {
      try prefix.write(to: inputs[0]); try suffix.write(to: inputs[1]);
      try require(Coordinator.enqueue(try candidate(1)), "enqueue tail")
      try require(Coordinator.enqueue(try candidate(0)), "enqueue prefix")
      try require(drain(), "drain real staged ranges")
      try require(try Data(contentsOf: inputs[0]) == prefix && Data(contentsOf: inputs[1]) == suffix, "no numbered file deleted")
    }
    switch mode {
    case "staggered-v2-before-claim":
      // A genuine callback for just the tail has arrived. No Dart commit/claim,
      // no prefix callback and no final publication can have written these bytes.
      try suffix.write(to: inputs[1]); try require(Coordinator.enqueue(try candidate(1)), "enqueue tail only")
      try require(drain(), "background drain must not wait for missing prefix")
      let partial = try Data(contentsOf: sealed)
      try require(partial == Data(repeating: 0, count: 3) + suffix, "tail already at the correct offset")
      try require(!fm.fileExists(atPath: inputs[0].path), "prefix not delivered yet")
      try require(!fm.fileExists(atPath: native.path), "no competing v1 byte store")
      try require(try Data(contentsOf: inputs[1]) == suffix, "Swift alone never retires the source before Dart checkpoints")
      try require(!fm.fileExists(atPath: dir.deletingPathExtension().path), "no early final media")
      print("PASS: v2 native callback drained an out-of-order range before any Dart call; original remains intact")
    case "tail":
      try suffix.write(to: inputs[1]); try require(Coordinator.enqueue(try candidate(1)), "enqueue out-of-order callback")
      _ = Coordinator.drain(directory: dir, id: id, continueIf: { false })
      try require(!fm.fileExists(atPath: sealed.path), "expiration cannot publish incomplete output")
      try require(drain(), "partial plan can resume drain")
      try require(Coordinator.claim(exact) == nil, "missing prefix cannot claim")
      try require(try Data(contentsOf: inputs[1]) == suffix, "partial claim keeps original")
      print("PASS: interrupted native processing keeps original and incomplete plan cannot publish")
    case "finish":
      try prefix.write(to: inputs[0]); try require(Coordinator.enqueue(try candidate(0)), "fresh process reopens journal and receives missing range")
      _ = Coordinator.enqueue(try candidate(1)); try require(drain(), "replay of tail and new prefix drained")
      try require(Coordinator.claim(request([range(0),range(1, gen: 2)])) == nil, "mismatched generation cannot claim")
      try require(Coordinator.claim(exact, continueIf: { false }) == nil, "expired claim cannot rename")
      try require(!fm.fileExists(atPath: sealed.path), "expired claim left publication untouched")
      let first = Coordinator.claim(exact)
      try require(first?["digests"] as? [String] == [abcDigest, xyzDigest], "claim exact contiguous ranges in caller order")
      try require(try Data(contentsOf: sealed) == prefix + suffix, "sealed file is byte-identical")
      let again = Coordinator.claim(exact)
      try require(again?["digests"] as? [String] == [abcDigest, xyzDigest], "repeat claim after lost acknowledgement is idempotent")
      Coordinator.retire(exact)
      try require(try Data(contentsOf: sealed) == prefix + suffix, "retirement cannot erase Dart-owned sealed file")
      try require(try Data(contentsOf: inputs[0]) == prefix && Data(contentsOf: inputs[1]) == suffix, "source retained through claim")
      try require(!Coordinator.enqueue(try candidate(1)), "late callback cannot revive retired eligibility")
      print("PASS: restart + duplicate/epoch fencing + exact claim + lost-ack retry + retire")
    case "attempt":
      try prefix.write(to: inputs[0]); try suffix.write(to: inputs[1]);
      let first = try candidate(0)
      try require(Coordinator.enqueue(first), "first generation observed")
      try require(drain(), "first generation staged")
      // A retry can install a different file of identical length at the same path.
      let newer = Data("def".utf8)
      try fm.moveItem(at: inputs[0], to: dir.appendingPathComponent("old.part"))
      try newer.write(to: inputs[0]); try require(Coordinator.enqueue(try candidate(0, gen: 2)), "new attempt supersedes old evidence")
      try require(!Coordinator.enqueue(first), "old finish cannot supersede new attempt")
      try require(Coordinator.enqueue(try candidate(1)) && drain(), "rest of ranges settled")
      try require(Coordinator.claim(exact) == nil, "old generation cannot seal newer bytes")
      try require(Coordinator.claim(request([range(0, gen: 2),range(1)])) != nil, "current generation can seal")
      try require(try Data(contentsOf: sealed) == newer + suffix, "only the correct generation reached output")
      print("PASS: younger attempt replaces already-staged bytes; stale callback and former epoch rejected")
    case "conflict":
      try both(); let unrelated = Data("foreign".utf8); try unrelated.write(to: sealed)
      try require(Coordinator.claim(exact) == nil, "pre-existing foreign sealed target not replaceable")
      Coordinator.retire(exact)
      try require(try Data(contentsOf: sealed) == unrelated && Data(contentsOf: inputs[1]) == suffix, "reject and retire preserve unrelated output and original")
      print("PASS: exclusive destination conflict preserves foreign bytes")
    case "interleaved-damage":
      try prefix.write(to: inputs[0]); try require(Coordinator.enqueue(try candidate(0)) && drain(), "first slot committed")
      let handle = try FileHandle(forWritingTo: native); try handle.write(contentsOf: Data("z".utf8)); try handle.close()
      try suffix.write(to: inputs[1]); _ = Coordinator.enqueue(try candidate(1)); _ = drain()
      if Coordinator.claim(exact) != nil {
        try require(try Data(contentsOf: sealed) == prefix + suffix, "a later valid tail cannot bless corrupted prefix")
      } else {
        try require(!fm.fileExists(atPath: sealed.path), "corrupt unsealed stage stayed private")
      }
      try require(try Data(contentsOf: inputs[0]) == prefix && Data(contentsOf: inputs[1]) == suffix, "both originals retained")
      print("PASS: earlier staged damage cannot hide behind newer range commit")
    case "tamper":
      try both()
      let handle = try FileHandle(forWritingTo: native); try handle.write(contentsOf: Data("z".utf8)); try handle.close()
      try require(Coordinator.claim(exact) == nil, "tampered staged range cannot be sealed")
      try require(!fm.fileExists(atPath: sealed.path), "damaged stage not promoted")
      try require(try Data(contentsOf: inputs[0]) == prefix, "usable input survives")
      print("PASS: staged-byte damage rejected with usable original intact")
    default: throw FixtureError.assertion("unknown mode")
    }
  }
}
