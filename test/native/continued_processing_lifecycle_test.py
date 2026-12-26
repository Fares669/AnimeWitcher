"""Exercise the production continued-processing manager with platform fakes.

The scheduler can deliver a launch after cancellation, as in the device log.
Only the Apple task/scheduler and bundle boundaries are replaced; all manager
state transitions and completion logic are compiled from the production file.
This portable test does not replace an iOS build or real-device overlay check.
"""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[2]
SOURCE = (ROOT / "ios/Runner/DownloadContinuedProcessingManager.swift").read_text()
SOURCE = SOURCE.removeprefix("#if os(iOS)\n").rstrip().removesuffix("#endif")
SOURCE = SOURCE.replace("import BackgroundTasks\n", "").replace("import UIKit\n", "")
SOURCE = SOURCE.replace("Bundle.main", "TestBundle.main")
SOURCE = SOURCE.replace("#if canImport(background_downloader)", "#if true").replace("import enum background_downloader.AnimeWitcherDownloadSessions\n", "")

# Use the actual native overlay's call into the production manager, including
# its admission scope. Its telemetry snapshot is supplied by the fixture.
QUEUE = (ROOT / "ios/Runner/DownloadNativeWaitingQueue.swift").read_text()
upsert = QUEUE[QUEUE.index("  private static func upsertSessionOverlay("):
               QUEUE.index("  private static func loadLocked()")]
native_begin = upsert.index("_ = try? DownloadContinuedProcessingManager.shared.start(")
native_end = upsert.index("\n        )", native_begin) + len("\n        )")
NATIVE_UPSERT = upsert[native_begin:native_end]
DELEGATE = (ROOT / "ios/Runner/AppDelegate.swift").read_text()
bridge_begin = DELEGATE.index("            let identifier = try manager.start(")
bridge_end = DELEGATE.index("\n            )", bridge_begin) + len("\n            )")
BRIDGE_START = DELEGATE[bridge_begin:bridge_end]

# Drive timer delivery explicitly; Linux MainActor has no UIKit main runloop.
SOURCE = SOURCE.replace("RunLoop.main.add(timer, forMode: .common)", "TestTimers.current = timer")
FAKES = r'''
class UIScene {
  enum ActivationState { case foregroundActive, foregroundInactive, background, unattached }
  var activationState: ActivationState
  init(_ state: ActivationState) { activationState = state }
}
final class UIWindowScene: UIScene {}
@MainActor final class UIApplication {
  static let shared = UIApplication()
  var connectedScenes: [UIScene] = []
}
enum AnimeWitcherDownloadSessions {
  static var lease: AnyObject?
  static func activate(_ value: AnyObject) { lease = value }
  static func deactivate(_ value: AnyObject) { if lease === value { lease = nil } }
}
final class Timer {
  let block: (Timer) -> Void
  var valid = true
  init(timeInterval: TimeInterval, repeats: Bool, block: @escaping (Timer) -> Void) { self.block = block }
  func invalidate() { valid = false }
  func fire() { if valid { block(self) } }
}
enum TestTimers { static var current: Timer? }

struct TestBundle {
  static let main = TestBundle()
  var bundleIdentifier: String? { "com.animewitcher.test" }
  func object(forInfoDictionaryKey key: String) -> Any? {
    ["com.animewitcher.test.download.*"]
  }
}
class BGTask {
  let identifier: String
  var expirationHandler: (() -> Void)?
  var completions: [Bool] = []
  init(identifier: String) { self.identifier = identifier }
  func setTaskCompleted(success: Bool) { completions.append(success) }
}
final class BGContinuedProcessingTask: BGTask {
  let progress = Progress(totalUnitCount: 0)
  var titles: [String] = []
  var subtitles: [String] = []
  func updateTitle(_ title: String, subtitle: String) { titles.append(title); subtitles.append(subtitle) }
}
final class BGContinuedProcessingTaskRequest {
  enum Strategy { case queue }
  let identifier: String
  var strategy = Strategy.queue
  init(identifier: String, title: String, subtitle: String) { self.identifier = identifier }
}
final class BGTaskScheduler {
  static let shared = BGTaskScheduler()
  var handler: ((BGTask) -> Void)?
  var requests: [BGContinuedProcessingTaskRequest] = []
  var canceled: [String] = []
  func register(forTaskWithIdentifier id: String, using queue: DispatchQueue?,
                launchHandler: @escaping (BGTask) -> Void) -> Bool {
    handler = launchHandler
    return true
  }
  func submit(_ request: BGContinuedProcessingTaskRequest) throws { requests.append(request) }
  func cancel(taskRequestWithIdentifier id: String) { canceled.append(id) }
  func deliver(_ task: BGTask) { handler!(task) }
}
enum DownloadNativeDiagnosticLog {
  static var events: [String] = []
  static var fieldsByEvent: [String: [[String: Any]]] = [:]
  static func record(_ event: String, fields: [String: Any] = [:]) {
    events.append(event)
    fieldsByEvent[event, default: []].append(fields)
  }
}
'''

CHECKS = r'''
struct CheckFailure: Error, CustomStringConvertible { let description: String }
func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
  if !condition() { throw CheckFailure(description: message) }
}
struct NativeOverlayFixture {
  let sessionDisplayName = "Episode"
  let sessionTotalBytes: Int64 = 100
  let sessionCompletedCount = 0
  let sessionBatchTotal = 1
  let sessionSpeedBytesPerSecond: Double = 2
  let sessionCurrentIndex = 1
  let sessionCompletedPages: Int? = nil
  let sessionTotalPages: Int? = nil
}
@MainActor func nativeUpsert(_ progress: Double, totalBytes: Int64 = 100) {
  let currentTaskId = "episode"
  let displayName = "Episode"
  let pageProgress = progress
  let transferredBytes = Int64((100 * progress).rounded())
  let snapshot = NativeOverlayFixture()
  __NATIVE_UPSERT__
}
@MainActor func bridgeDelivery(progress: Double) throws -> String? {
  let manager = DownloadContinuedProcessingManager.shared
  let taskId = "episode", displayName = "Episode"
  let totalBytes: Int64 = 100, transferredBytes = Int64((100 * progress).rounded())
  let completedCount = 0, batchTotal = 1, currentIndex = 1
  let speedBytesPerSecond: Double = 2
  let arguments: [String: Any] = [:]
  __BRIDGE_START__
  return identifier
}
@main enum LifecycleChecks {
  @MainActor static func drainCallbacks() async {
    for _ in 0..<20 { await Task.yield() }
  }
  @MainActor static func main() async {
    do {
      try await run(CommandLine.arguments[1])
      print("PASS: " + CommandLine.arguments[1])
    } catch {
      print("FAIL: \(error)")
      exit(1)
    }
  }
  @MainActor static func run(_ scenario: String) async throws {
    let manager = DownloadContinuedProcessingManager.shared
    let scheduler = BGTaskScheduler.shared
    if scenario.hasPrefix("bridge-") {
      let app = UIApplication.shared
      var expectedNew = false
      var id: String?
      switch scenario {
      case "bridge-background-delivery":
        app.connectedScenes = [UIWindowScene(.background)]
        id = try bridgeDelivery(progress: 0.38)
      case "bridge-no-connected-scenes":
        app.connectedScenes = []
        id = try bridgeDelivery(progress: 0.38)
      case "bridge-non-window-active-scene":
        app.connectedScenes = [UIScene(.foregroundActive), UIWindowScene(.unattached)]
        id = try bridgeDelivery(progress: 0.38)
      case "bridge-foreground-send-hidden-delivery":
        app.connectedScenes = [UIWindowScene(.foregroundActive)]
        let delivery = Task { @MainActor in try bridgeDelivery(progress: 0.38) }
        // Execution stays on the caller's main actor until the await, so
        // the queued method delivery deterministically sees this background.
        app.connectedScenes = [UIWindowScene(.background)]
        id = try await delivery.value
      case "bridge-foreground-active", "bridge-foreground-inactive":
        app.connectedScenes = [UIWindowScene(.background),
          UIWindowScene(scenario == "bridge-foreground-active" ? .foregroundActive : .foregroundInactive)]
        id = try bridgeDelivery(progress: 0.38)
        expectedNew = true
      case "bridge-background-update-queued", "bridge-background-update-attached":
        app.connectedScenes = [UIWindowScene(.foregroundActive)]
        let first = try bridgeDelivery(progress: 0.14)!
        let task = BGContinuedProcessingTask(identifier: first)
        if scenario == "bridge-background-update-attached" {
          scheduler.deliver(task)
          await drainCallbacks()
        }
        app.connectedScenes = [UIWindowScene(.background)]
        let existing = try bridgeDelivery(progress: 0.63)
        try check(existing == first, "existing lease accepts background snapshot")
        if scenario == "bridge-background-update-queued" {
          scheduler.deliver(task)
          await drainCallbacks()
        }
        try check(scheduler.requests.count == 1 && task.progress.completedUnitCount == 63 &&
                  AnimeWitcherDownloadSessions.lease === task,
                  "existing queued/attached lease updates, never resubmits")
        manager.stop(taskId: "session", endSession: true)
        return
      default: throw CheckFailure(description: "unknown bridge scenario")
      }
      if expectedNew {
        try check(id != nil && scheduler.requests.count == 1,
                  "actual foregroundActive and foregroundInactive remain eligible")
      } else {
        try check(id == nil && scheduler.requests.isEmpty,
                  "no actual foreground window at delivery: no OS submission")
        try check(!manager.update(taskId: "episode", progress: 0.45, totalBytes: 100),
                  "denied bridge call must not repopulate stale presentation")
      }
      return
    }
    if scenario == "native-upsert-never-had-lease" {
      nativeUpsert(0.42)
      try check(scheduler.requests.isEmpty, "native background progress is not permission to submit")
      try check(AnimeWitcherDownloadSessions.lease == nil, "no native lease created")
      try check(!manager.update(taskId: "episode", progress: 0.44, totalBytes: 100),
                "a refused passive upsert must not seed a speculative snapshot")
      return
    }
    let id = try manager.start(taskId: "episode", displayName: "Episode", progress: 0.14,
                               totalBytes: 100, transferredBytes: 14)!
    let task = BGContinuedProcessingTask(identifier: id)
    try check(AnimeWitcherDownloadSessions.lease == nil, "submission alone cannot authorize direct transport")
    switch scenario {
    case "native-upsert-pending":
      nativeUpsert(0.36)
      try check(scheduler.requests.count == 1, "native progress updates a queued session without another request")
      try check(AnimeWitcherDownloadSessions.lease == nil, "queued request isn't transport authority")
      scheduler.deliver(task)
      await drainCallbacks()
      try check(task.progress.completedUnitCount == 36, "queued lease attaches latest native sample")
      try check(AnimeWitcherDownloadSessions.lease === task, "original lease attaches")
      manager.stop(taskId: "session", endSession: true)
    case "native-upsert-attached":
      scheduler.deliver(task)
      await drainCallbacks()
      nativeUpsert(0.56)
      try check(scheduler.requests.count == 1, "attached lease doesn't resubmit")
      try check(task.progress.completedUnitCount == 56 && AnimeWitcherDownloadSessions.lease === task,
                "native progress still presents on the exact attached lease")
      manager.stop(taskId: "session", endSession: true)
    case "native-upsert-expired", "native-upsert-stopped", "explicit-foreground-after-expiry":
      scheduler.deliver(task)
      await drainCallbacks()
      if scenario == "native-upsert-stopped" {
        manager.stop(taskId: "session", endSession: true)
      } else {
        task.expirationHandler!()
      }
      try check(task.completions == [false] && AnimeWitcherDownloadSessions.lease == nil,
                "old lease completed once and authority revoked")
      await drainCallbacks()
      try check(!manager.update(taskId: "episode", progress: 0.21, totalBytes: 100),
                "old presentation snapshot released")
      try check(scheduler.requests.count == 1, "expiry/stop itself doesn't submit")
      if scenario == "explicit-foreground-after-expiry" {
        let nextId = try manager.start(taskId: "episode", displayName: "Episode",
                                      progress: 0.65, totalBytes: 100, transferredBytes: 65)!
        try check(nextId == id && scheduler.requests.count == 2, "explicit foreground can request another lease")
        let next = BGContinuedProcessingTask(identifier: nextId)
        scheduler.deliver(next)
        await drainCallbacks()
        try check(AnimeWitcherDownloadSessions.lease === next && next.progress.completedUnitCount == 65,
                  "new explicit lease owns latest progress")
        manager.stop(taskId: "session", endSession: true)
      } else {
        nativeUpsert(0.67)
        try check(scheduler.requests.count == 1, "native progress must not resubmit after lease release")
        try check(AnimeWitcherDownloadSessions.lease == nil && task.completions == [false],
                  "released lease stays released")
        try check(!manager.update(taskId: "episode", progress: 0.70, totalBytes: 100),
                  "refusal does not seed a speculative snapshot")
      }
    case "native-upsert-expiration-actor-hop":
      scheduler.deliver(task)
      await drainCallbacks()
      task.expirationHandler!()
      // Native telemetry on main before the expiration cleanup actor hop.
      nativeUpsert(0.48)
      try check(scheduler.requests.count == 1 && AnimeWitcherDownloadSessions.lease == nil,
                "pending cleanup never permits another request or transport lease")
      await drainCallbacks()
      try check(task.completions == [false], "expiration acknowledged once")
    case "cancel-before-attach":
      manager.stop(taskId: "session", endSession: true)
      scheduler.deliver(task)
      await drainCallbacks()
      try check(task.completions == [false], "a late launch after cancellation must be completed immediately")
      try check(task.titles.isEmpty, "a canceled session must not attach an orphan overlay")
      try check(!manager.update(taskId: "episode", progress: 0.14, totalBytes: 100), "the canceled session stays inactive")
      manager.stop(taskId: "session", endSession: true)
      try check(task.completions == [false], "a rejected task must not be completed twice")
    case "finish-before-attach":
      manager.finish(taskId: "session", success: true, status: "completed", endSession: true)
      scheduler.deliver(task)
      await drainCallbacks()
      try check(task.completions == [false], "a launch after session finish must not revive the session")
    case "cancel-between-delivery-and-actor-hop":
      scheduler.deliver(task)
      manager.stop(taskId: "session", endSession: true)
      await drainCallbacks()
      try check(task.completions == [false], "cancel must win before the queued main-actor attachment executes")
      try check(task.titles.isEmpty, "the queued callback must not resurrect a stopped overlay")
    case "valid-attach-and-stop":
      scheduler.deliver(task)
      await drainCallbacks()
      try check(AnimeWitcherDownloadSessions.lease === task, "only attached leases authorize direct transport")
      try check(task.completions.isEmpty && task.progress.completedUnitCount == 14, "a live session attaches with its checkpoint")
      try check(manager.update(taskId: "episode", progress: 0.25, totalBytes: 100), "a live lease accepts progress")
      try check(task.progress.completedUnitCount == 25, "the real manager updates the attached lease")
      manager.stop(taskId: "session", endSession: true)
      manager.stop(taskId: "session", endSession: true)
      try check(AnimeWitcherDownloadSessions.lease == nil, "explicit stop revokes direct transport")
      try check(task.completions == [false], "stop completes the lease exactly once")
      try check(task.expirationHandler == nil, "explicit stop detaches the expiration callback")
      try check(scheduler.canceled == [id], "explicit stop withdraws the pending request once")
      try check(!DownloadNativeDiagnosticLog.events.contains("continued.expired"),
                "explicit app stop is not an ambiguous expiration")
      try check(DownloadNativeDiagnosticLog.fieldsByEvent["continued.finished"]?.last?["status"] as? String == "canceled",
                "explicit app stop records a known canceled status")
    case "duplicate-attach":
      scheduler.deliver(task)
      await drainCallbacks()
      let duplicate = BGContinuedProcessingTask(identifier: id)
      scheduler.deliver(duplicate)
      await drainCallbacks()
      try check(duplicate.completions == [false], "an additional task cannot overwrite and leak the current lease")
      manager.stop(taskId: "session", endSession: true)
      try check(task.completions == [false], "the original active task remains owned until stop")
    case "repeat-same-task":
      scheduler.deliver(task)
      await drainCallbacks()
      scheduler.deliver(task)
      await drainCallbacks()
      try check(task.completions.isEmpty, "a repeated callback for the owned task must not finish it")
      manager.stop(taskId: "session", endSession: true)
      try check(task.completions == [false], "the owned task still completes once")
    case "wrong-identifier":
      let wrong = BGContinuedProcessingTask(identifier: id + ".stale")
      scheduler.deliver(wrong)
      await drainCallbacks()
      try check(wrong.completions == [false], "an unrelated identifier must not acquire the current session")
      scheduler.deliver(task)
      await drainCallbacks()
      manager.stop(taskId: "session", endSession: true)
      try check(task.completions == [false], "rejecting a stale task must preserve the pending current request")
    case "expiration-only":
      scheduler.deliver(task)
      await drainCallbacks()
      task.expirationHandler!()
      try check(AnimeWitcherDownloadSessions.lease == nil, "expiration synchronously revokes direct transport before actor cleanup")
      try check(task.completions == [false], "expiration acknowledges the OS before the main-actor cleanup")
      try check(scheduler.canceled.isEmpty, "ambiguous expiration must not issue an explicit cancellation")
      await drainCallbacks()
      try check(!manager.update(taskId: "episode", progress: 0.25, totalBytes: 100),
                "expiration releases the old presentation lease")
      try check(scheduler.requests.count == 1, "expiration must not submit a replacement background lease")
      try check(DownloadNativeDiagnosticLog.events.contains("continued.expired")
                && !DownloadNativeDiagnosticLog.events.contains("continued.finished"),
                "expiration is not relabeled as an explicit stop or successful download")
      let fields = DownloadNativeDiagnosticLog.fieldsByEvent["continued.expired"]!.last!
      try check(fields["reason"] == nil && fields["status"] == nil,
                "a reasonless Apple callback must not fabricate a user-cancel reason")
    case "expiration-and-stop", "stop-and-expiration":
      scheduler.deliver(task)
      await drainCallbacks()
      let expiration = task.expirationHandler!
      if scenario == "stop-and-expiration" {
        manager.stop(taskId: "session", endSession: true)
      }
      expiration()
      manager.stop(taskId: "session", endSession: true)
      await drainCallbacks()
      expiration()
      await drainCallbacks()
      try check(task.completions == [false], "expiration racing explicit stop acknowledges the OS once")
    case "manga-network-activity":
      manager.stop(taskId: "session", endSession: true)
      let mangaId = try manager.start(taskId: "aw_v2_manga_test_g1", displayName: "Chapter",
        progress: 0, totalBytes: -1, completedCount: 0, batchTotal: 2,
        completedPages: 0, totalPages: 10)!
      let mangaTask = BGContinuedProcessingTask(identifier: mangaId)
      scheduler.deliver(mangaTask)
      await drainCallbacks()
      _ = manager.updateFromNativeIfCurrent(taskId: "aw_v2_manga_test_g1_p0001", progress: 0)
      let before = mangaTask.progress.completedUnitCount
      try check(manager.updateFromNativeIfCurrent(taskId: "aw_v2_manga_test_g1_p0001", progress: 0.001),
                "partial page transfer must reach its owning chapter before any page completes")
      try await Task.sleep(nanoseconds: 1_100_000_000)
      _ = manager.updateFromNativeIfCurrent(taskId: "aw_v2_manga_test_g1_p0001", progress: 0.002)
      try check(mangaTask.progress.completedUnitCount > before, "sub-page network activity advances real system progress")
      try check(mangaTask.titles.count > 0, "chapter stays attached")
      try check(!manager.updateFromNativeIfCurrent(taskId: "aw_v2_manga_other_g1_p0001", progress: 0.9),
                "unrelated chapter activity cannot advance this session")
      let partialUnits = mangaTask.progress.completedUnitCount
      _ = manager.updateFromNativeIfCurrent(taskId: "aw_v2_manga_test_g1_p0001", progress: 1)
      try await Task.sleep(nanoseconds: 1_100_000_000)
      TestTimers.current?.fire()
      await drainCallbacks()
      try check(mangaTask.progress.completedUnitCount > partialUnits, "a fully received page still contributes network work before validation")
      let completedUnits = mangaTask.progress.completedUnitCount
      _ = manager.updateFromNativeIfCurrent(taskId: "aw_v2_manga_test_g1_p0001", progress: 0.5)
      try await Task.sleep(nanoseconds: 1_100_000_000)
      TestTimers.current?.fire()
      await drainCallbacks()
      try check(mangaTask.progress.completedUnitCount == completedUnits, "duplicate or regressing callbacks cannot invent more work")
      try check(mangaTask.completions.isEmpty, "partial network progress must not finish a chapter")
      try check(mangaTask.subtitles.last?.contains("0/10 pages") == true,
                "native network completion must not increment validated page counts")
      try check(!manager.updateFromNativeIfCurrent(taskId: "aw_v2_manga_test_g1_p0001_p0002", progress: 1),
                "malformed child identities must be rejected")
      mangaTask.expirationHandler!()
      await drainCallbacks()
      let nextId = try manager.start(taskId: "aw_v2_manga_new_g2", displayName: "New chapter",
        progress: 0, totalBytes: -1, completedCount: 0, batchTotal: 2,
        completedPages: 0, totalPages: 10)!
      let nextTask = BGContinuedProcessingTask(identifier: nextId)
      scheduler.deliver(nextTask)
      await drainCallbacks()
      _ = manager.updateFromNativeIfCurrent(taskId: "aw_v2_manga_new_g2_p0001", progress: 0)
      _ = manager.updateFromNativeIfCurrent(taskId: "aw_v2_manga_new_g2_p0001", progress: 0.1)
      try await Task.sleep(nanoseconds: 1_100_000_000)
      TestTimers.current?.fire()
      await drainCallbacks()
      try check(abs(nextTask.progress.fractionCompleted - 0.005) < 0.000001,
                "expired chapter fractions must not leak into the next lease")
      manager.stop(taskId: "session", endSession: true)
    case "batch-progress-does-not-reset":
      manager.stop(taskId: "session", endSession: true)
      let batchId = try manager.start(taskId: "first", displayName: "First", progress: 0.9,
        totalBytes: 100, transferredBytes: 90, completedCount: 0, batchTotal: 2)!
      let batchTask = BGContinuedProcessingTask(identifier: batchId)
      scheduler.deliver(batchTask)
      await drainCallbacks()
      let before = batchTask.progress.fractionCompleted
      _ = manager.update(taskId: "second", progress: 0, totalBytes: 100,
                         transferredBytes: 0, completedCount: 1, batchTotal: 2)
      try check(batchTask.progress.fractionCompleted >= before,
                "moving to the next episode must not reset the session progress")
      try check(batchTask.progress.completedUnitCount < batchTask.progress.totalUnitCount,
                "an unfinished queue must not report completed system progress")
      manager.stop(taskId: "session", endSession: true)
    case "queued-growth-preserves-forward-progress":
      manager.stop(taskId: "session", endSession: true)
      let batchId = try manager.start(taskId: "first", displayName: "First", progress: 0.90,
        totalBytes: 100, transferredBytes: 90, completedCount: 0, batchTotal: 1)!
      let batchTask = BGContinuedProcessingTask(identifier: batchId)
      scheduler.deliver(batchTask)
      await drainCallbacks()
      let before = batchTask.progress.fractionCompleted
      _ = try manager.start(taskId: "first", displayName: "First", progress: 0.91,
        totalBytes: 100, transferredBytes: 91, completedCount: 0, batchTotal: 2)
      let firstRebase = batchTask.progress.fractionCompleted
      try check(firstRebase >= before, "adding queued work must never regress system progress")
      _ = try manager.start(taskId: "first", displayName: "First", progress: 0.92,
        totalBytes: 100, transferredBytes: 92, completedCount: 0, batchTotal: 2)
      let advancing = batchTask.progress.fractionCompleted
      try check(advancing > firstRebase,
        "progress must advance when a second queued task was added")
      _ = try manager.start(taskId: "first", displayName: "First", progress: 0.93,
        totalBytes: 100, transferredBytes: 93, completedCount: 0, batchTotal: 3)
      let secondRebase = batchTask.progress.fractionCompleted
      _ = try manager.start(taskId: "first", displayName: "First", progress: 0.94,
        totalBytes: 100, transferredBytes: 94, completedCount: 0, batchTotal: 3)
      try check(secondRebase >= advancing
        && batchTask.progress.fractionCompleted > secondRebase,
        "repeated queue growth must preserve forward progress")
      manager.stop(taskId: "session", endSession: true)
    case "zero-speed-is-not-activity", "positive-speed-is-activity", "stale-speed-is-not-activity":
      _ = manager.update(taskId: "episode", progress: 0.14, totalBytes: 100,
                         speedBytesPerSecond: scenario == "zero-speed-is-not-activity" ? 0 : 1)
      scheduler.deliver(task)
      await drainCallbacks()
      try await Task.sleep(nanoseconds: scenario == "stale-speed-is-not-activity" ? 3_100_000_000 : 1_100_000_000)
      TestTimers.current?.fire()
      await drainCallbacks()
      try await Task.sleep(nanoseconds: 1_100_000_000)
      TestTimers.current?.fire()
      await drainCallbacks()
      let active = scenario == "positive-speed-is-activity"
      try check(task.titles.last?.hasPrefix(active ? "◉" : "○") == true,
                "indicator must reflect fresh positive speed, including tiny nonzero speeds")
      try check(task.progress.completedUnitCount == 14, "a timer or cached speed must never fabricate transferred work")
      manager.stop(taskId: "session", endSession: true)
    case "presentation-rate-limit":
      scheduler.deliver(task)
      await drainCallbacks()
      try check(task.progress.completedUnitCount == 14, "attach presents the checkpoint")
      let titlesAfterAttach = task.titles.count
      try check(manager.update(taskId: "episode", progress: 0.25, totalBytes: 100), "the first update is accepted")
      try check(task.progress.completedUnitCount == 25, "the first update after attach presents immediately")
      try check(manager.update(taskId: "episode", progress: 0.30, totalBytes: 100), "a rapid second update is still accepted")
      try check(task.progress.completedUnitCount == 25, "a second presentation inside one second is gated, not applied")
      try check(task.titles.count == titlesAfterAttach + 1, "exactly one progress presentation reached the task")
      manager.stop(taskId: "session", endSession: true)
    case "background-dart-advances":
      // The snapshot from the preamble sits at 14/100 bytes for "episode".
      try check(!manager.acceptsDartUpdate(inForeground: false, completedPages: nil,
                                           taskId: "episode", progress: 0.14, transferredBytes: 14),
                "a duplicate background Dart update must stay rejected")
      try check(!manager.acceptsDartUpdate(inForeground: false, completedPages: nil,
                                           taskId: "episode", progress: 0.10, transferredBytes: 10),
                "a stale background Dart update must stay rejected")
      try check(manager.acceptsDartUpdate(inForeground: false, completedPages: nil,
                                          taskId: "episode", progress: 0.20, transferredBytes: 20),
                "an advancing background Dart update must be accepted")
      try check(manager.acceptsDartUpdate(inForeground: false, completedPages: nil,
                                          taskId: "episode", progress: 0.30, transferredBytes: -1),
                "a progress-only advancing background Dart update must be accepted")
      try check(manager.acceptsDartUpdate(inForeground: false, completedPages: nil,
                                          taskId: "other-episode", progress: 0, transferredBytes: 0),
                "a background Dart episode switch must be accepted")
      try check(manager.acceptsDartUpdate(inForeground: false, completedPages: 3),
                "page checkpoints keep their background Dart precedence")
    case "restart-late-old-first", "restart-late-new-first":
      manager.stop(taskId: "session", endSession: true)
      let nextId = try manager.start(taskId: "new-episode", displayName: "New Episode", progress: 0.60,
                                    totalBytes: 100, transferredBytes: 60)!
      try check(nextId == id, "the regression must reuse the fixed scheduler identifier")
      let next = BGContinuedProcessingTask(identifier: nextId)
      // Exercise each ordering explicitly; do not assume the scheduler is FIFO.
      let first = scenario == "restart-late-old-first" ? task : next
      let second = first === task ? next : task
      scheduler.deliver(first)
      await drainCallbacks()
      scheduler.deliver(second)
      await drainCallbacks()
      try check(first.completions.isEmpty && second.completions == [false],
                "exactly one same-identifier lease can own the live umbrella session")
      try check(first.progress.completedUnitCount == 60 && first.titles.last == "◉ Downloading “New Episode”",
                "the owning lease must bind the current valid snapshot, never the canceled episode")
      try check(manager.update(taskId: "new-episode", progress: 0.70, totalBytes: 100),
                "rejecting the additional lease cannot deactivate the current session")
      try check(first.progress.completedUnitCount == 70 && second.titles.isEmpty,
                "only the owned lease receives the new episode progress")
      manager.stop(taskId: "session", endSession: true)
      try check(task.completions == [false] && next.completions == [false],
                "both concrete leases must finish exactly once after the new session stops")
    case "old-expiration-after-restart", "queued-old-expiration-during-restart":
      scheduler.deliver(task)
      await drainCallbacks()
      let oldExpiration = task.expirationHandler!
      if scenario == "queued-old-expiration-during-restart" {
        oldExpiration()
      }
      manager.stop(taskId: "session", endSession: true)
      let nextId = try manager.start(taskId: "new-episode", displayName: "New Episode", progress: 0.60,
                                    totalBytes: 100, transferredBytes: 60)!
      try check(nextId == id, "expiration fencing must use concrete task identity, not the reused identifier")
      let next = BGContinuedProcessingTask(identifier: nextId)
      scheduler.deliver(next)
      await drainCallbacks()
      oldExpiration()
      await drainCallbacks()
      try check(task.completions == [false] && next.completions.isEmpty,
                "an old expiration cannot finish the new concrete lease")
      try check(manager.update(taskId: "new-episode", progress: 0.70, totalBytes: 100),
                "an old expiration callback must not clear the current snapshot or identifier")
      try check(AnimeWitcherDownloadSessions.lease === next, "stale expiration must preserve the current transport lease")
      try check(next.progress.completedUnitCount == 70, "the new lease still receives current progress")
      manager.stop(taskId: "session", endSession: true)
      try check(next.completions == [false], "the new lease stays owned until its own stop")
    default: throw CheckFailure(description: "unknown scenario")
    }
  }
}
'''

swiftc = shutil.which("swiftc")
if not swiftc:
    raise SystemExit("Swift compiler is required for the production lifecycle behavior test")
flags = []
if os.environ.get("SWIFT_MODULE_CACHE"):
    flags += ["-module-cache-path", os.environ["SWIFT_MODULE_CACHE"], "-use-ld=lld"]

with tempfile.TemporaryDirectory(prefix="continued-processing-lifecycle-") as directory:
    main = Path(directory) / "lifecycle.swift"
    main.write_text("import Foundation\nimport CoreFoundation\n" + FAKES + SOURCE
                    + CHECKS.replace("__NATIVE_UPSERT__", NATIVE_UPSERT)
                            .replace("__BRIDGE_START__", BRIDGE_START))
    executable = Path(directory) / "checks"
    subprocess.run([swiftc, *flags, "-parse-as-library", str(main), "-o", str(executable)], check=True)
    failures = []
    for scenario in (
        "bridge-background-delivery", "bridge-no-connected-scenes", "bridge-non-window-active-scene",
        "bridge-foreground-send-hidden-delivery", "bridge-foreground-active", "bridge-foreground-inactive",
        "bridge-background-update-queued", "bridge-background-update-attached",
        "native-upsert-never-had-lease", "native-upsert-expired", "native-upsert-stopped",
        "native-upsert-pending", "native-upsert-attached", "explicit-foreground-after-expiry",
        "native-upsert-expiration-actor-hop",
        "cancel-before-attach", "finish-before-attach", "cancel-between-delivery-and-actor-hop",
        "valid-attach-and-stop", "duplicate-attach", "repeat-same-task", "wrong-identifier",
        "expiration-only", "expiration-and-stop", "stop-and-expiration",
        "restart-late-old-first", "restart-late-new-first",
        "old-expiration-after-restart", "queued-old-expiration-during-restart",
        "background-dart-advances", "presentation-rate-limit",
        "manga-network-activity", "batch-progress-does-not-reset",
        "queued-growth-preserves-forward-progress",
        "zero-speed-is-not-activity", "positive-speed-is-activity", "stale-speed-is-not-activity",
    ):
        result = subprocess.run([str(executable), scenario], check=False)
        if result.returncode:
            failures.append(scenario)
    if failures:
        raise SystemExit("Failed lifecycle scenarios: " + ", ".join(failures))
