"""Exercise the exact native HTTP failure delegate -> observer -> retry store.

Apple's URLSession callback itself runs only in the official simulator. This
portable harness executes actual production Swift blocks against a real
Foundation HTTPURLResponse. Only TaskCoordinator's actor/registry transaction
is replaced by its exact final-status forwarding call and harmless stubs.
The emitted failed wire arguments deliberately omit response headers, as in
the installed package. The native metadata record must precede this handoff.
"""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import uuid

root=Path(__file__).resolve().parents[2]
pkg=root/"packages/background_downloader/ios/background_downloader/Sources/background_downloader"
# Match Podfile's generated-copy patch; do not mutate the pinned vendor source.
with tempfile.TemporaryDirectory(prefix="ios-http-retry-build-copy-") as d:
    copy=Path(d)
    for file in ("UrlSessionDelegate.swift", "TaskCoordinator+Lifecycle.swift", "TaskCoordinator+Controls.swift"):
        shutil.copyfile(pkg/file, copy/file)
    original=(pkg/"UrlSessionDelegate.swift").read_bytes()
    subprocess.run([
        "ruby", "-r", str(root/"ios/downloader_resume_patch.rb"), "-e",
        "patch_background_downloader_resumable_failures(ARGV.fetch(0))", str(copy),
    ],check=True)
    delegate=(copy/"UrlSessionDelegate.swift").read_text()
    assert (pkg/"UrlSessionDelegate.swift").read_bytes()==original, "Frozen vendor mutated"
events=(pkg/"TaskCoordinator+Events.swift").read_text()
lifecycle=(pkg/"TaskCoordinator+Lifecycle.swift").read_text()
helpers=(pkg/"Helpers.swift").read_text()
models=(pkg/"Task.swift").read_text()
functions=(pkg/"TaskFunctions.swift").read_text()
queue=(root/"ios/Runner/DownloadNativeWaitingQueue.swift").read_text()
compat=(root/"ios/Runner/DownloadCallbackCompatibility.swift").read_text()


def braced(source,marker):
    a=source.index(marker)
    b=source.index("{",a);level=0
    for i in range(b,len(source)):
        if source[i]=="{":level+=1
        if source[i]=="}":
            level-=1
            if level==0:return source[a:i+1]
    raise AssertionError("Swift fixture seam not found: "+marker)


branch=braced(delegate,"if !(200...206).contains(response.statusCode)")
assert "completeTransferSync(" in branch and "status: .failed" in branch
# Actual final-status actor dispatch forwards exactly these values. Extract
# the call itself; native ownership/stale-transaction paths retain their
# existing independent native tests.
final=lifecycle[lifecycle.rindex("case .finalStatus(let keepResumable"): ]
a=final.index("let statusUpdate = emitStatus(")
b=final.index("\n            )",a)+len("\n            )")
forward=final[a:b]
for token in ("responseHeaders: responseHeaders","responseStatusCode: responseStatusCode","taskException: taskException"):
    assert token in forward,token

if not shutil.which("swiftc"):
    # Still reject the exact old lossy branch when Swift isn't installed.
    # Never treat this source inspection as an executed native proof.
    assert "responseHeaders:" in branch and "responseStatusCode: response.statusCode" in branch, (
        "Non-2xx delegate drops native retry response headers/status")
    print("SKIP: Swift unavailable; production delegate forwarding source gate passed")
    raise SystemExit(0)

suite="animewitcher.retry-forwarding-test."+str(uuid.uuid4())
identity=compat[compat.index("struct DownloadRangeIdentity"):compat.index("/// Installs only compatible")]
store=queue[queue.index("enum DownloadNativeRetryMetadata"):queue.index("/// Keep the large queue")]
store=store.replace("UserDefaults.standard",f'UserDefaults(suiteName: "{suite}")!')
observer=queue[queue.index("    guard !task.taskId.isEmpty else { return }",queue.index("private static func handleSupportedPluginStatus(")):
               queue.index("    let inactiveForSpeed: Bool",queue.index("private static func handleSupportedPluginStatus("))]
parents=braced(queue,"private static func parentTaskId(\n    fromPluginTask").replace("background_downloader.Task","Task")
generations=braced(queue,"private static func attemptGeneration(\n    fromPluginTask").replace("background_downloader.Task","Task")
native_capture="enum NativeCapture {\n"+parents+"\n"+generations+"\nstatic func capture(_ task: Task, _ statusUpdate: TaskStatusUpdate) {\n"+observer+"\n}}\n"
fakes=r'''
public struct Task: Codable {
  let taskId: String
  let group: String
  let metaData: String
}
func providesStatusUpdates(downloadTask: Task) -> Bool { true }
let log = 0
enum FakeLogType { case info }
func os_log(_ str: String, log: Int, type: FakeLogType, _ args: Any...) {}
func readFile(url: URL,maxBytes: Int) -> String? { "fixture-failed-response-body-not-metadata" }
enum UrlSessionDelegate { static let maxErrorBodyBytes = 128 }
enum BDPlugin {
  static var onNativeTaskStatusChange: ((Task,TaskStatusUpdate)->Void)?
}
final class Outbox {
  var onEnqueue: ((Task,TaskStatusUpdate)->Void)?
  func enqueueStatusUpdate(task: Task,statusUpdate: TaskStatusUpdate) {
    onEnqueue?(task,statusUpdate)
  }
}
'''
types="\n".join(braced(models,m) for m in ("public enum TaskStatus:","public struct TaskStatusUpdate:","public enum ExceptionType:","public struct TaskException"))
status_helpers="\n".join(braced(functions,m) for m in ("func isNotFinalState(","func isFinalState("))
emit=braced(events,"nonisolated func emitStatus(")
coordinator=r'''
final class TaskCoordinator {
  static let shared=TaskCoordinator()
  let outbox=Outbox()
  func completeTransferSync(task: Task,generation: Int64?,status: TaskStatus,
        taskException: TaskException? = nil,responseBody: String? = nil,
        responseHeaders: [AnyHashable:Any]? = nil,responseStatusCode: Int? = nil,
        mimeType: String? = nil,charSet: String? = nil,notificationConfigJson: String? = nil) {
    let effectiveNotifConfig=notificationConfigJson
    _=generation
'''+forward+'''
    _=statusUpdate
  }
'''+emit+"\n}\n"
driver=r'''
func dispatchFailure(_ task: Task, code: Int, headers: [String:String]) {
  let response = HTTPURLResponse(url: URL(string:"https://fixture.invalid/video")!,
       statusCode: code,httpVersion:"HTTP/1.1",headerFields:headers)!
  let gen:Int64? = 1
  let location = URL(fileURLWithPath:"/unused-fixture")
  let notificationConfigJson:String? = nil
  let responseHeaders=response.allHeaderFields
'''+branch+"\n}\n"
checks=r'''
func id(_ generation: Int) -> DownloadRangeIdentity {
  DownloadRangeIdentity(taskId:"aw_v2_retry_g1.part.0",parentTaskId:"aw_v2_retry_g1",generation:generation)!
}
func task(_ identity: DownloadRangeIdentity) -> Task {
  let metadata = try! JSONSerialization.data(withJSONObject:[
    "parentTaskId": identity.parentTaskId, "attemptGeneration": identity.generation
  ])
  return Task(taskId:identity.taskId,group:"animewitcher_parts",
              metaData:String(data:metadata,encoding:.utf8)!)
}
func args(_ i: DownloadRangeIdentity)->[String:Any] {
  ["taskId":i.taskId,"parentTaskId":i.parentTaskId,"attemptGeneration":i.generation]
}
let first=id(1),second=id(2)
var observations=[[String:Any]]()
var emitted=[TaskStatusUpdate]()
let expectedNames=Set(["taskId","parentTaskId","attemptGeneration","httpStatus",
                        "retryAfter","responseDate"])
BDPlugin.onNativeTaskStatusChange=NativeCapture.capture
TaskCoordinator.shared.outbox.onEnqueue={ t,u in
  emitted.append(u)
  let generation=DownloadRangeIdentity.positiveInteger(
     (try! JSONSerialization.jsonObject(with:Data(t.metaData.utf8)) as! [String:Any])["attemptGeneration"])!
  if let saved=DownloadNativeRetryMetadata.lookup(args(id(generation))) {observations.append(saved)}
}
func send(_ i: DownloadRangeIdentity, _ code: Int, _ extra: [String:String]) {
  var headers=extra
  headers["Set-Cookie"]="not-shared-cookie"
  headers["Authorization"]="not-shared-auth"
  headers["Location"]="https://fixture.invalid/private"
  headers["X-Retry-Other"]="not-allowlisted"
  dispatchFailure(task(i),code:code,headers:headers)
}
let serverDate="Tue, 22 Dec 2026 08:03:00 GMT"
send(first,429,["rEtRy-AfTeR":"3","DaTe":serverDate])
let a=DownloadNativeRetryMetadata.lookup(args(first))!
send(second,503,["Retry-After":"4","Date":serverDate])
let b=DownloadNativeRetryMetadata.lookup(args(second))!
if CommandLine.arguments.count>1 {
  // Produce exact native records for the independent Dart integration test,
  // also on the baseline so the loss of delay fails at the real planner.
  let data=try! JSONSerialization.data(withJSONObject:["429":a,"503":b],options:[.sortedKeys])
  try! data.write(to:URL(fileURLWithPath:CommandLine.arguments[1]),options:.atomic)
}
precondition(observations.count==2,"Native retry record wasn't visible before failed outbox")
precondition(a["retryAfter"] as? String=="3","REAL HTTP 429 branch dropped server wait")
precondition(b["retryAfter"] as? String=="4","REAL HTTP 503 branch dropped server wait")
precondition(a["httpStatus"] as? Int==429 && b["httpStatus"] as? Int==503)
precondition(a["responseDate"] as? String==serverDate && b["responseDate"] as? String==serverDate)
precondition(Set(a.keys)==expectedNames && Set(b.keys)==expectedNames,"Unexpected metadata persisted")
for u in emitted {
  precondition(u.responseBody==nil)
  precondition(u.responseHeaders?.keys.allSatisfy{["retry-after","date"].contains($0)}==true)
  precondition(u.argList().count==5 && !u.argList().contains{$0 is [String:String]},"Failed wire contract changed")
}
send(first,429,["Retry-After":"1"])
precondition(DownloadNativeRetryMetadata.lookup(args(first))==nil)
precondition(DownloadNativeRetryMetadata.lookup(args(second))?["retryAfter"] as? String=="4","Stale attempt displaced current wait")
let date="Tue, 22 Dec 2026 08:05:00 GMT"
send(id(3),503,["Retry-After":date,"Date":serverDate])
precondition(DownloadNativeRetryMetadata.lookup(args(id(3)))?["retryAfter"] as? String==date)
send(id(4),503,["Retry-After":String(repeating:"x",count:512),"Date":serverDate])
precondition(DownloadNativeRetryMetadata.lookup(args(id(4)))?["retryAfter"]==nil,"Unbounded header retained")
send(id(5),403,["Retry-After":"120","Date":serverDate])
precondition(DownloadNativeRetryMetadata.lookup(args(id(5)))?["retryAfter"]==nil,"Nonretryable status forwarded retry metadata")
DownloadNativeRetryMetadata.remove(identity:id(4))
precondition(DownloadNativeRetryMetadata.lookup(args(id(5))) != nil,"Old completion erased current metadata")
send(id(6),503,["Date":serverDate])
precondition(DownloadNativeRetryMetadata.lookup(args(id(6)))?["retryAfter"]==nil,"Missing Retry-After became a wait")
precondition(DownloadNativeRetryMetadata.lookup(args(id(6)))?["responseDate"]==nil,"Date without Retry-After leaked")
send(id(7),503,["Retry-After":"nonsense","Date":String(repeating:"x",count:512)])
precondition(DownloadNativeRetryMetadata.lookup(args(id(7)))?["retryAfter"] as? String=="nonsense","Planner must classify bounded malformed Retry-After")
precondition(DownloadNativeRetryMetadata.lookup(args(id(7)))?["responseDate"]==nil,"Unbounded Date retained")
send(id(8),408,["Retry-After":"2"])
precondition(DownloadNativeRetryMetadata.lookup(args(id(8)))?["retryAfter"] as? String=="2")
send(id(9),425,["Retry-After":"0"])
precondition(DownloadNativeRetryMetadata.lookup(args(id(9)))?["retryAfter"] as? String=="0")
DownloadNativeRetryMetadata.removeParent(first.parentTaskId)
precondition(DownloadNativeRetryMetadata.lookup(args(id(9)))==nil,"Parent cleanup failed")
print("PASS: actual failed HTTP delegate -> exact final-status forwarding -> synchronous retry observer -> native metadata; bounded allowlist; generations")
'''
with tempfile.TemporaryDirectory(prefix="ios-http-retry-forward-") as d:
    p=Path(d)/"main.swift"
    p.write_text("""import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import CoreFoundation
"""+fakes+types+"\n"+status_helpers+"\n"+braced(helpers,"func lowerCasedStringStringMap(")+"\n"+
        identity+store+native_capture+coordinator+driver+checks+
        f'\nUserDefaults(suiteName:"{suite}")!.removePersistentDomain(forName:"{suite}")\n')
    binary=Path(d)/"checks"
    subprocess.run(["swiftc",str(p),"-o",str(binary)],check=True)
    args=[str(binary)]
    fixture=os.environ.get("AW_RETRY_HANDOFF_FIXTURE")
    if fixture:args.append(fixture)
    subprocess.run(args,check=True)
