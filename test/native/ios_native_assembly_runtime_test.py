"""Exercise production scheduling code against deterministic OS lifecycle doubles.

This is not a test of iOS background scheduling policy or protected-file access
on a locked device. Those require the OS and a physical iPhone respectively.
"""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
PREFIX = '''import Foundation
import CoreFoundation
final class BGTask {
  var expirationHandler: (() -> Void)?
  var results: [Bool] = []
  func setTaskCompleted(success: Bool) { results.append(success) }
}
'''.replace('final class BGTask', 'class BGTask') + '''
final class BGProcessingTask: BGTask {}
final class BGProcessingTaskRequest {
  init(identifier: String) { self.identifier = identifier }; let identifier: String
  var requiresNetworkConnectivity = true, requiresExternalPower = true
}
final class BGTaskScheduler {
  static let shared = BGTaskScheduler(); var handler: ((BGTask) -> Void)?; var submissions = 0
  func register(forTaskWithIdentifier id: String, using queue: DispatchQueue?, launchHandler: @escaping (BGTask) -> Void) -> Bool {
    precondition(handler == nil && id == "com.animewitcher.app.range-assembly")
    handler = launchHandler; return true
  }
  func submit(_ request: BGProcessingTaskRequest) throws {
    precondition(!request.requiresExternalPower && !request.requiresNetworkConnectivity); submissions += 1
  }
  func cancel(taskRequestWithIdentifier id: String) {}
}
struct FakeToken: Equatable { let raw: Int; static let invalid = FakeToken(raw: -1) }
@MainActor final class UIApplication {
  static let shared = UIApplication(); var expiration: (@MainActor @Sendable () -> Void)?
  var started = 0, ended = 0, onEnd: (@MainActor () -> Void)?
  var expireDuringBegin = false, denyDuringBegin = false
  private var endedTokens = Set<Int>()
  func beginBackgroundTask(withName name: String, expirationHandler: (@MainActor @Sendable () -> Void)?) -> FakeToken {
    started += 1; expiration = expirationHandler
    if expireDuringBegin { expirationHandler?() }
    return denyDuringBegin ? .invalid : FakeToken(raw: started)
  }
  func endBackgroundTask(_ token: FakeToken) {
    precondition(token != .invalid && endedTokens.insert(token.raw).inserted, "invalid or duplicate end")
    ended += 1; let callback = onEnd; onEnd = nil; callback?()
  }
}
struct DownloadNativeAssemblyCandidate { let id: String, source: URL }
enum DownloadNativeWaitingQueue {
 static let nativePromotionAvailable = true; static var installs = 0
 static func installUrlSessionHook() { installs += 1 }
}
enum BDPlugin {
 static var received = 0
 static func handleEventsForBackgroundURLSession(identifier: String, completionHandler: @escaping () -> Void) -> Bool {
   guard identifier == "owned" else { return false }; received += 1; completionHandler(); return true
 }
}
class StubAppDelegate {
 var fallback = 0
 func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                  completionHandler: @escaping () -> Void) { fallback += 1; completionHandler() }
}
enum DownloadNativeAssemblyCoordinator {
 static let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
 static var permit = false
 static func enqueue(_ item: DownloadNativeAssemblyCandidate) -> Bool { true }
 static func drain(directory: URL, id: String, continueIf: ()->Bool) -> Bool {
   entered.signal(); _ = release.wait(timeout: .now()+3); return continueIf()
 }
 static let claimStarted = DispatchSemaphore(value: 0), claimRelease = DispatchSemaphore(value: 0)
 static let aboutToWait = DispatchSemaphore(value: 0)
 static func claim(_ args: [String:Any], continueIf: () -> Bool) -> [String:Any]? {
   claimStarted.signal(); _ = claimRelease.wait(timeout: .now()+3); return continueIf() ? ["ok":true] : nil
 }
 static var retireCalls = 0, freezeAllowed = true
 static let commitEntered = DispatchSemaphore(value: 0), commitRelease = DispatchSemaphore(value: 0)
 static let admitted = DispatchSemaphore(value: 0)
 static let proofReady = DispatchSemaphore(value: 0)
 static var signalProofReady = false
 static func beginIncremental(_ args: [String:Any]) -> Bool { admitted.signal(); return true }
 static func beginLargeSnapshots(_ args: [String:Any]) -> Bool { admitted.signal(); return true }
 static func commitRange(_ args: [String:Any], continueIf: () -> Bool) -> [String:Any]? {
   commitEntered.signal(); _ = commitRelease.wait(timeout: .now()+3)
   guard continueIf(), let id = args["id"] as? String else { return nil }
   if signalProofReady { proofReady.signal() }
   return ["id":id,"digest":"proof"]
 }
 static func sealIncremental(_ args: [String:Any], continueIf: () -> Bool) -> Bool { freezeAllowed && continueIf() }
 static func retire(_ args: [String:Any]) { retireCalls += 1 }
 static func begin(_ args: [String:Any]) -> Bool { true }
}
'''
TEST = '''
@main enum LifecycleTests {
 @MainActor static func until(_ predicate: () -> Bool) {
   let end = Date().addingTimeInterval(2)
   while !predicate() { precondition(Date() < end, "timeout"); RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
 }
 @MainActor static func main() {
   let id = String(repeating:"a",count:32), docs = DownloadNativeAssemblyRuntime.documents!
   let dir = docs.appendingPathComponent("Downloads/anime/test.mp4.parts")
   precondition(DownloadNativeAssemblyRuntime.trustedDirectory(dir.path) != nil)
   precondition(DownloadNativeAssemblyRuntime.trustedDirectory(docs.appendingPathComponent("Downloads2/other.parts").path) == nil)
   precondition(DownloadNativeAssemblyRuntime.trustedDirectory("/tmp/test.parts") == nil)
   precondition(!DownloadNativeAssemblyRuntime.validID(String(repeating:"A",count:32)))
   DownloadNativeAssemblyRuntime.install(); DownloadNativeAssemblyRuntime.install()
   precondition(!FileManager.default.fileExists(atPath: dir.path))
   var enrolled: Bool?; DownloadNativeAssemblyRuntime.method("beginNativeAssembly", args:["id":id,"directory":dir.path,"total":6,"parentTaskId":"aw_v2_test"]) { enrolled = $0 as? Bool }
   until { enrolled != nil }; precondition(enrolled == true && FileManager.default.fileExists(atPath:dir.path))
   let blocked = dir.deletingLastPathComponent().appendingPathComponent("other"); try! FileManager.default.createSymbolicLink(at:blocked,withDestinationURL:docs)
   var refused: Bool?; DownloadNativeAssemblyRuntime.method("beginNativeAssembly",args:["id":id,"directory":blocked.appendingPathComponent("escape.parts").path]) { refused = $0 as? Bool }
   until { refused != nil }; precondition(refused == false && !FileManager.default.fileExists(atPath:docs.appendingPathComponent("escape.parts").path))
   let scheduler = BGTaskScheduler.shared, app = UIApplication.shared
   var completionCount = 0; let delegate = AppDelegate()
   for name in ["owned", "other"] { delegate.application(app, handleEventsForBackgroundURLSession:name) { completionCount += 1 } }
   precondition(completionCount == 2 && delegate.fallback == 1 && BDPlugin.received == 1 && DownloadNativeWaitingQueue.installs == 2)
   precondition(scheduler.handler != nil && scheduler.submissions == 0)
   DownloadNativeAssemblyRuntime.accept(.init(id:id,source:dir.appendingPathComponent("0.part")))
   until { app.started == 1 && scheduler.submissions == 1 }
   until { DownloadNativeAssemblyCoordinator.entered.wait(timeout:.now()) == .success }
   let immediateExpiry = app.expiration!; app.onEnd = immediateExpiry; immediateExpiry()
   precondition(app.ended == 1, "assembly expiry returned without surrendering the UIKit token")
   immediateExpiry(); precondition(app.ended == 1 && app.started == 1)
   let bg = BGProcessingTask(); scheduler.handler!(bg); let backgroundExpiry = bg.expirationHandler!
   backgroundExpiry(); backgroundExpiry(); until { bg.results == [false] }
   // The disk operation was blocked throughout expiry. Late worker completion
   // must not acknowledge either lease or schedule an unauthorized new attempt.
   DownloadNativeAssemblyCoordinator.release.signal(); DownloadNativeAssemblyCoordinator.release.signal()
   RunLoop.current.run(until:Date().addingTimeInterval(0.15))
   precondition(app.ended == 1 && bg.results == [false]); precondition(scheduler.submissions == 2)
   // Enter the callback gate before Dart sees the plugin's terminal status.
   let args: [String:Any] = ["id":id,"directory":dir.path,"total":6,"parentTaskId":"aw_v2_test"]
   let release = DownloadNativeAssemblyRuntime.trackReceipt(id)
   var delivered = false; DownloadNativeAssemblyRuntime.afterAdmissions { delivered = true }
   var claimReturned = false, didRetire = false, claimWasNil = false
   DownloadNativeAssemblyRuntime.method("claimNativeAssembly", args:args) { result in claimWasNil = result == nil; claimReturned = true }
   until { DownloadNativeAssemblyCoordinator.aboutToWait.wait(timeout:.now()) == .success }
   precondition(DownloadNativeAssemblyCoordinator.claimStarted.wait(timeout:.now()) == .timedOut)
   precondition(!delivered); release(); release(); until { delivered }
   until { DownloadNativeAssemblyCoordinator.claimStarted.wait(timeout:.now()) == .success }
   DownloadNativeAssemblyRuntime.method("retireNativeAssembly", args:args) { _ in didRetire = true }
   until { didRetire }; precondition(!claimReturned)
   DownloadNativeAssemblyCoordinator.claimRelease.signal(); until { claimReturned }; precondition(claimWasNil)
   var reenrolled: Bool?; DownloadNativeAssemblyRuntime.method("beginNativeAssembly",args:args) { reenrolled = $0 as? Bool }
   until { reenrolled != nil }; precondition(reenrolled == false)
   // v2 uses its authenticated range's callback-admission barrier, never a
   // whole-episode barrier. A slow sibling remains live throughout this call.
   let v2 = String(repeating:"d",count:32), parent="aw_v2_fixture", child=parent+".part.0"
   let v2args: [String:Any] = ["id":v2,"parentTaskId":parent,"directory":dir.path,"total":6,
       "range":["taskId":child,"from":0,"to":2,"attemptGeneration":1]]
   func call(_ method: String, _ args: [String:Any]) -> Any? {
     var done=false, answer:Any?; DownloadNativeAssemblyRuntime.method(method, args:args) { answer=$0; done=true }; until { done }; return answer
   }
   precondition(call("beginIncrementalNativeAssembly",v2args) as? Bool == true)
   precondition(DownloadNativeAssemblyCoordinator.admitted.wait(timeout:.now()) == .success)
   let releaseSibling = DownloadNativeAssemblyRuntime.trackReceipt(v2, taskId:parent+".part.1")
   let releaseChild = DownloadNativeAssemblyRuntime.trackReceipt(v2, taskId:child)
   var receiptDone=false, digest:String?
   DownloadNativeAssemblyRuntime.method("commitNativeAssemblyRange",args:v2args) { answer in
     digest = (answer as? [String:Any])?["digest"] as? String; receiptDone=true
   }
   until { DownloadNativeAssemblyCoordinator.aboutToWait.wait(timeout:.now()) == .success }
   precondition(DownloadNativeAssemblyCoordinator.commitEntered.wait(timeout:.now()) == .timedOut)
   releaseChild(); releaseChild()
   until { DownloadNativeAssemblyCoordinator.commitEntered.wait(timeout:.now()) == .success }
   DownloadNativeAssemblyCoordinator.commitRelease.signal(); until { receiptDone }; precondition(digest == "proof")
   // A valid range receipt completed inside the real 3s I/O budget. Do not
   // turn it into a cache miss because the main/UI thread could not deliver
   // the reply until after suspension. No expiry extension for actual I/O.
   var lateDelivered=false, lateDigest:String?
   DownloadNativeAssemblyCoordinator.signalProofReady=true
   DownloadNativeAssemblyRuntime.method("commitNativeAssemblyRange",args:v2args) { answer in
     lateDigest = (answer as? [String:Any])?["digest"] as? String; lateDelivered=true
   }
   precondition(DownloadNativeAssemblyCoordinator.commitEntered.wait(timeout:.now()+2) == .success)
   DownloadNativeAssemblyCoordinator.commitRelease.signal()
   precondition(DownloadNativeAssemblyCoordinator.proofReady.wait(timeout:.now()+2) == .success)
   Thread.sleep(forTimeInterval:3.2)
   until { lateDelivered }
   precondition(lateDigest == "proof", "main delivery delay discarded a verified range receipt")
   DownloadNativeAssemblyCoordinator.signalProofReady=false
   // A genuine receipt barrier timeout instead reports deferral, never proof.
   let releaseLate = DownloadNativeAssemblyRuntime.trackReceipt(v2, taskId:child)
   var timedOut=false, deferred:[String:Any]?
   DownloadNativeAssemblyRuntime.method("commitNativeAssemblyRange",args:v2args) { answer in
     deferred = answer as? [String:Any]; timedOut=true
   }
   Thread.sleep(forTimeInterval:3.2)
   until { timedOut }; releaseLate()
   precondition(deferred?["id"] as? String == v2 && deferred?["deferred"] as? Bool == true && deferred?["digest"] == nil)
   precondition(DownloadNativeAssemblyCoordinator.commitEntered.wait(timeout:.now()) == .timedOut)
   // Failed freeze is NOT evidence to switch writers or discard the plan.
   DownloadNativeAssemblyCoordinator.freezeAllowed=false
   precondition(call("sealIncrementalNativeAssembly",v2args) as? Bool == false)
   DownloadNativeAssemblyCoordinator.freezeAllowed=true
   let beforeRetire=DownloadNativeAssemblyCoordinator.retireCalls
   var staleReturned=false, stale:Any?
   DownloadNativeAssemblyRuntime.method("commitNativeAssemblyRange",args:v2args) { stale=$0; staleReturned=true }
   until { DownloadNativeAssemblyCoordinator.commitEntered.wait(timeout:.now()) == .success }
   precondition(call("sealIncrementalNativeAssembly",v2args) as? Bool == true)
   DownloadNativeAssemblyCoordinator.commitRelease.signal(); until { staleReturned }; precondition(stale == nil)
   precondition(call("commitNativeAssemblyRange",v2args) == nil)
   precondition(call("beginIncrementalNativeAssembly",v2args) as? Bool == false)
   precondition(call("sealIncrementalNativeAssembly",v2args) as? Bool == true) // lost ACK retry
   precondition(call("unknownAssemblyName",v2args) == nil)
   precondition(DownloadNativeAssemblyCoordinator.retireCalls == beforeRetire) // seal is never cleanup
   releaseSibling()
   // Actual finish-events integration forwards the original immediately, but
   // its ten-second UIKit assertion spans durable admission AND slot refill.
   for expireEarly in [false, true] {
     let old = app.ended, started = app.started, releaseAdmission = DownloadNativeAssemblyRuntime.trackReceipt(id)
     var forwarded = false
     DownloadNativeWaitingQueue.refillAfterBackgroundEvents(on:NSObject()) { forwarded = true }
     precondition(forwarded && app.started == started+1 && app.ended == old)
     DownloadNativeWaitingQueue.refillCompletion?(); DownloadNativeWaitingQueue.refillCompletion = nil
     RunLoop.current.run(until:Date().addingTimeInterval(0.01)); precondition(app.ended == old)
     if expireEarly {
       let expiry = app.expiration!; expiry()
       precondition(app.ended == old+1, "refill expiry returned without surrendering the UIKit token")
       expiry()
     }
     releaseAdmission(); until { app.ended == old+1 }; RunLoop.current.run(until:Date().addingTimeInterval(0.01))
     precondition(app.ended == old+1)
   }
   // A denial or expiry while UIKit is still returning the identifier must
   // not dispatch a drain, end .invalid, or end a granted token twice.
   while DownloadNativeAssemblyCoordinator.entered.wait(timeout:.now()) == .success {}
   app.expireDuringBegin = true
   for (index, denied) in [false, true].enumerated() {
     let before = app.ended, starts = app.started; app.denyDuringBegin = denied
     let id = String(repeating: index == 0 ? "b" : "c", count:32)
     DownloadNativeAssemblyRuntime.accept(.init(id:id,source:dir.appendingPathComponent("0.part")))
     until { app.started == starts+1 }
     precondition(app.ended == before+(denied ? 0 : 1), "missed expiry while acquiring assembly lease")
     app.expiration?()
     RunLoop.current.run(until: Date().addingTimeInterval(0.02))
     precondition(DownloadNativeAssemblyCoordinator.entered.wait(timeout:.now()) == .timedOut,
       "a stopped assembly lease dispatched work")
     precondition(app.ended == before+(denied ? 0 : 1))
   }
   app.expireDuringBegin = false; app.denyDuringBegin = false
   let before = app.ended, starts = app.started
   DownloadNativeAssemblyRuntime.accept(.init(id:String(repeating:"e",count:32),source:dir.appendingPathComponent("0.part")))
   until { app.started == starts+1 }
   until { DownloadNativeAssemblyCoordinator.entered.wait(timeout:.now()) == .success }
   immediateExpiry(); precondition(app.ended == before, "stale assembly expiry ended the new owner")
   app.expiration?(); precondition(app.ended == before+1)
   DownloadNativeAssemblyCoordinator.release.signal()
   // The real delegate callback is not main-actor-isolated. If UIKit is busy,
   // forwarding must not wait synchronously for the optional refill lease.
   // The lease must still precede the plugin's subsequently scheduled main
   // completion, span both gates, and handle expiry/late receipts exactly once.
   RunLoop.current.run(until:Date().addingTimeInterval(0.05))
   for mode in ["native-first", "receipt-first", "expiry", "receipt-before-acquire", "denied", "expiry-during-acquire"] {
     let starts = app.started, ends = app.ended
     app.denyDuringBegin = mode == "denied"
     app.expireDuringBegin = mode == "expiry-during-acquire"
     let expectedEnds = ends + (mode == "denied" ? 0 : 1)
     let receipt = DownloadNativeAssemblyRuntime.trackReceipt(id)
     let forwarded = DispatchSemaphore(value:0), returned = DispatchSemaphore(value:0)
     var pluginCompletions = 0
     DispatchQueue.global(qos:.utility).async {
       DownloadNativeWaitingQueue.refillAfterBackgroundEvents(on:NSObject()) {
         forwarded.signal()
         DispatchQueue.main.async {
           precondition(app.started == starts+1, "refill lease not ordered before plugin main completion")
           pluginCompletions += 1
         }
       }
       returned.signal()
     }
     // Deliberately do not pump main until the delegate has forwarded and
     // returned. An actual main.sync in the extracted method deadlocks here.
     precondition(forwarded.wait(timeout:.now()+2) == .success, "finish-events forwarding blocked on UIKit main")
     precondition(returned.wait(timeout:.now()+2) == .success, "finish-events delegate did not return")
     precondition(app.started == starts && app.ended == ends)
     let refill = DownloadNativeWaitingQueue.refillCompletion!
     DownloadNativeWaitingQueue.refillCompletion = nil
     if mode == "receipt-before-acquire" { receipt(); receipt(); refill() }
     until { pluginCompletions == 1 }
     let expiry = app.expiration!
     if mode == "receipt-before-acquire" {
       until { app.ended == expectedEnds }
     } else if mode == "denied" || mode == "expiry-during-acquire" {
       precondition(app.ended == expectedEnds, "invalid or expired assertion mishandled during begin")
       receipt(); receipt(); refill()
     } else {
       precondition(app.ended == ends)
       if mode == "native-first" {
         refill()
         RunLoop.current.run(until:Date().addingTimeInterval(0.01))
         precondition(app.ended == ends, "native-only completion released both gates")
         receipt(); receipt()
       } else if mode == "receipt-first" {
         receipt(); receipt()
         RunLoop.current.run(until:Date().addingTimeInterval(0.01))
         precondition(app.ended == ends, "receipt-only completion released both gates")
         refill()
       } else {
         expiry(); expiry()
         precondition(app.ended == ends+1, "refill expiry did not surrender UIKit synchronously")
         receipt(); receipt(); refill()
       }
       until { app.ended == ends+1 }
     }
     expiry(); expiry()
     RunLoop.current.run(until:Date().addingTimeInterval(0.01))
     precondition(app.started == starts+1 && app.ended == expectedEnds && pluginCompletions == 1)
     print("PASS nonblocking finish-events: " + mode)
   }
   app.denyDuringBegin = false; app.expireDuringBegin = false
   print("PASS lifecycle: fresh secure enrollment, unknown/owned session forwarding, immediate double expiry, final receipt barrier, cancel during claim, independent range admission, late main-queue proof delivery, explicit deadline deferral, durable seal ACK, stale commit fencing, no late re-enroll")
 }
}
'''

def main():
    runtime = (ROOT / 'ios/Runner/DownloadNativeAssemblyRuntime.swift').read_text()
    runtime = runtime[runtime.index('enum DownloadNativeAssemblyRuntime {'):].rsplit('#endif', 1)[0]
    # Isolate test preferences from a developer's real account/test runs.
    runtime = runtime.replace('UserDefaults.standard', 'UserDefaults(suiteName: suite)!')
    runtime = runtime.replace('guard allowed(), receiptFence(id,', 'DownloadNativeAssemblyCoordinator.aboutToWait.signal(); guard allowed(), receiptFence(id,')
    with tempfile.TemporaryDirectory(prefix='aw-assembly-lifecycle-') as tmp:
        f = Path(tmp)/'Harness.swift'
        docs = Path(tmp).resolve()/'Documents'
        docs.mkdir()
        runtime = runtime.replace('FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first', 'URL(fileURLWithPath: "'+str(docs)+'")')
        delegate = (ROOT / 'ios/Runner/AppDelegate.swift').read_text()
        marker = delegate.index('  /// URLSession wakes')
        target = delegate[delegate.index('  override func application(', marker):delegate.index('  // This is required', marker)]
        target = target.replace('#if canImport(background_downloader)', '#if true')
        shim = 'final class AppDelegate: StubAppDelegate {\n'+target+'}\n'
        queue = (ROOT / 'ios/Runner/DownloadNativeWaitingQueue.swift').read_text()
        assertion = queue[queue.index('@MainActor\nprivate final class DownloadRangeBackgroundAssertion'):queue.index('/// Keeps only the plugin',queue.index('private final class DownloadRangeBackgroundAssertion'))]
        start = queue.index('  static func refillAfterBackgroundEvents(')
        method = queue[start:queue.index('  static func promoteMultipartIfPossible(',start)].replace('on session: URLSession','on session: NSObject')
        helper_start = queue.index('  private static func runOnMainActor<')
        main_hop = queue[helper_start:queue.index('\n  }',helper_start)+len('\n  }')]
        shim += '\ntypealias UIBackgroundTaskIdentifier = FakeToken\n'+assertion+'\nextension DownloadNativeWaitingQueue {\n'+method+"\n"+main_hop+"""
          static var refillCompletion: (() -> Void)?
          static func promoteMultipartIfPossible(on session:NSObject,completion:@escaping () -> Void) { refillCompletion = completion }
          static func isAppInForeground() -> Bool { false }
        }\n"""
        f.write_text(PREFIX+shim+'\nlet suite = "aw-assembly-qa-" + UUID().uuidString\n'+runtime+TEST.replace('let id =', 'defer { UserDefaults(suiteName:suite)?.removePersistentDomain(forName:suite) }; let id =', 1))
        binary = Path(tmp)/'checks'
        subprocess.run(['swiftc','-module-cache-path',str(Path(tmp)/'modules'),'-parse-as-library',str(f),'-o',str(binary)],check=True,timeout=90)
        subprocess.run([str(binary)],check=True,timeout=25)

if __name__ == '__main__':
    main()
