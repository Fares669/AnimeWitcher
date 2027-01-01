#!/usr/bin/env python3
"""Compare the real iOS continued-processing entry/worker event dispatch.

Run this same script in the stock worktree (--stock) and candidate worktree.
The actual Swift decoder and dispatch/setting/lock methods are extracted, not
reimplemented. A deterministic held FIFO tests the ordering at the scheduling
boundary; the BGCPT APIs and ownership/notification helpers are recording stubs.
Only the generated temporary Swift file has a decoder call counter. This is a
host source-work probe, not a device power or latency measurement; separately
compile the real iOS Runner with Xcode.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
MANAGER = ROOT / "ios/Runner/GopeedContinuedProcessingManager.swift"
EVENT = ROOT / "ios/Runner/GopeedTaskEvent.swift"


def extract_between(source: str, start: str, end: str) -> str:
    assert source.count(start) == source.count(end) == 1, (start, end)
    first, last = source.index(start), source.index(end)
    assert first < last
    return source[first:last]


STUBS = r'''
enum DecodeProbe {
    static var calls = 0
}

final class HeldQueue {
    private var jobs: [() -> Void] = []
    var pending: Int { jobs.count }

    func async(_ block: @escaping () -> Void) {
        jobs.append(block)
    }

    func drain() {
        // The setting/event handlers only queue a bounded number of jobs.
        var count = 0
        while !jobs.isEmpty {
            count += 1
            precondition(count < 4096, "Runaway fake queue")
            let block = jobs.removeFirst()
            block()
        }
    }
}

func rawType(_ type: GopeedTaskEventType) -> String {
    switch type {
    case .start: return "task.start"
    case .progress: return "task.progress"
    case .pause: return "task.pause"
    case .done: return "task.done"
    case .error: return "task.error"
    case .delete: return "task.delete"
    case .other(let raw): return raw
    }
}

final class ProbeManager {
    // Shadow only the main-queue boundary in the actual setEnabled method.
    enum DispatchQueue {
        static let main = HeldQueue()
    }

    let workerQueue = HeldQueue()
    private let stateLock = NSLock()
    private var enabledSnapshot = false

    struct ExpiringTaskState {
        let identifier: String
        let generation: UUID
    }

    var memberToGroup: [String: String] = [:]
    var taskGenerations: [String: UUID] = [:]
    var progressRecoveryTokens: [String: UUID] = [:]
    var expiringTasks: [String: ExpiringTaskState] = [:]
    var trace: [String] = []

    // The production ownership and BGCPT helpers are unchanged by this patch.
    // Record calls to those boundaries, including synchronous start ownership.
    func setTaskOwnership(taskID: String, handled: Bool) {
        trace.append("own-task|\(taskID)|\(handled)")
    }

    func setMemberOwnership(memberID: String, handled: Bool) {
        trace.append("own-member|\(memberID)|\(handled)")
    }

    func handleGroupedTaskEvent(_ event: GopeedTaskEvent, groupID: String) {
        let groupTotal = event.groupTotal.map { String($0) } ?? "<nil>"
        let fields: [String] = [
            "group", groupID, rawType(event.type), event.taskID, event.name,
            event.displayName ?? "<nil>", event.groupID ?? "<nil>",
            event.groupName ?? "<nil>", groupTotal,
            event.error ?? "<nil>", event.displayTitle, event.effectiveGroupTitle
        ]
        trace.append(fields.joined(separator: "|"))
    }

    func beginTask(taskID: String, name: String) {
        trace.append("begin|\(taskID)|\(name)")
    }
    func updateProgress(taskID: String, generation: UUID, force: Bool) {
        trace.append("progress|\(taskID)|\(generation.uuidString)|\(force)")
    }
    func recoverTaskFromProgress(taskID: String, name: String, probeTaskID: String? = nil) {
        precondition(probeTaskID == nil)
        trace.append("recover|\(taskID)|\(name)")
    }
    func finishExpirationCleanup(
        taskID: String, memberID: String?, identifier: String, generation: UUID, force: Bool = false
    ) {
        precondition(!force)
        trace.append("expiration|\(taskID)|\(memberID ?? "<nil>")|\(identifier)|\(generation.uuidString)")
    }
    func finishTask(taskID: String, success: Bool, finalSubtitle: String) {
        trace.append("finish|\(taskID)|\(success)|\(finalSubtitle)")
    }
    func stopAllContinuedTasks() {
        trace.append("stop-all")
    }

    // Capture invalid/setting logs from the original methods at their actual
    // execution point rather than simulating them in fixture assertions.
    func print(_ message: String) {
        trace.append("log|\(message)")
    }
    func print(_ message: String, _ value: Bool) {
        trace.append("log|\(message)|\(value)")
    }
'''

TESTS = r'''
let stock = CommandLine.arguments.contains("--stock")
let workerDecodeMultiplier = stock ? 2 : 1
let generation = UUID(uuidString: "00000000-0000-0000-0000-000000000033")!
let mainQueue = ProbeManager.DispatchQueue.main
let invalidLog = "log|ContinuedProcessing: invalid event"
var observed: [String] = []

func verifyTrace(_ actual: [String], _ expected: [String], _ phase: String) {
    precondition(actual == expected, "\(phase): expected \(expected), got \(actual)")
    observed.append("phase|\(phase)")
    observed.append(contentsOf: actual)
}

func settingLog(_ enabled: Bool) -> String {
    "log|ContinuedProcessing: enabled =|\(enabled)"
}

func enabledManager() -> ProbeManager {
    let manager = ProbeManager()
    manager.setEnabled(true) { result in
        manager.trace.append("completion|\(result)")
    }
    precondition(manager.trace.isEmpty && manager.workerQueue.pending == 1)
    manager.workerQueue.drain()
    precondition(mainQueue.pending == 1)
    verifyTrace(manager.trace, [settingLog(true)], "initial enabling worker")
    mainQueue.drain()
    verifyTrace(manager.trace, [settingLog(true), "completion|true"], "initial enabling main")
    manager.trace.removeAll()
    return manager
}

func progressPayload(_ taskID: String) -> String {
    "{\"type\":\"task.progress\",\"taskId\":\"\(taskID)\"}"
}

do {
    let manager = enabledManager()
    DecodeProbe.calls = 0
    var expected: [String] = []
    for i in 0..<512 {
        let taskID = "active-\(i % 16)"
        manager.taskGenerations[taskID] = generation
        manager.handleTaskEventPayload(progressPayload(taskID))
        expected.append("progress|\(taskID)|\(generation.uuidString)|false")
    }
    precondition(manager.workerQueue.pending == 512 && manager.trace.isEmpty)
    precondition(DecodeProbe.calls == 512, "The caller must decode each enabled event once")
    manager.workerQueue.drain()
    precondition(manager.workerQueue.pending == 0 && mainQueue.pending == 0)
    precondition(DecodeProbe.calls == 512 * workerDecodeMultiplier)
    verifyTrace(manager.trace, expected, "512 held progress events")
    Swift.print("C33_BGCPT_DECODE_COUNTS \(stock ? "stock" : "candidate") \(DecodeProbe.calls)")
}

do {
    let manager = enabledManager()
    manager.progressRecoveryTokens["solo"] = generation
    manager.taskGenerations["known"] = generation
    manager.memberToGroup["legacy"] = "old-group"
    manager.expiringTasks["expiring"] = .init(identifier: "bg-identifier", generation: generation)
    let events = [
        #"{"type":"task.start","taskId":"solo","name":"  show-012345abcdef.mp4 "}"#,
        #"{"type":"task.start","taskId":"member","groupId":" group ","groupName":" Chapter 7 ","groupTotal":12,"name":"file","displayName":" Page 1 ","error":"fixture"}"#,
        #"{"type":"task.progress","taskId":"member","groupId":" group ","groupName":" ","groupTotal":-2,"displayName":" "}"#,
        #"{"type":"task.progress","taskId":"legacy","groupId":"   "}"#,
        #"{"type":"task.progress","taskId":"known"}"#,
        "{malformed",
        #"{"type":"task.progress","taskId":"recover","displayName":" Recovery title "}"#,
        #"{"type":"task.pause","taskId":"expiring"}"#,
        #"{"type":"task.pause","taskId":"paused"}"#,
        #"{"type":"task.progress"}"#,
        #"{"type":"task.done","taskId":"done"}"#,
        #"{"type":"task.error","taskId":"error","error":"fixture error"}"#,
        #"{"type":"task.delete","taskId":"deleted"}"#,
        #"{"type":"task.progress","taskId":"wrong","groupTotal":"12"}"#,
        #"{"type":"task.unknown","taskId":"ignored"}"#,
        #"{"type":"task.unknown","taskId":"unknown-member","groupId":"group","groupTotal":0}"#,
        #"{"type":"task.start","taskId":"invalid-start","displayName":5}"#
    ]
    DecodeProbe.calls = 0
    for payload in events {
        manager.handleTaskEventPayload(payload)
    }
    let early = ["own-task|solo|true", "own-task|group|true", "own-member|member|true"]
    verifyTrace(manager.trace, early, "mixed synchronous ownership")
    precondition(manager.progressRecoveryTokens["solo"] == generation)
    precondition(DecodeProbe.calls == events.count)
    precondition(manager.workerQueue.pending == events.count)
    manager.workerQueue.drain()
    verifyTrace(manager.trace, early + [
        "begin|solo|show.mp4",
        "group|group|task.start|member|file|Page 1|group|Chapter 7|12|fixture|Page 1|Chapter 7",
        "group|group|task.progress|member|Download|<nil>|group|<nil>|<nil>|<nil>|Download|Chapter",
        "group|old-group|task.progress|legacy|Download|<nil>|<nil>|<nil>|<nil>|<nil>|Download|Chapter",
        "progress|known|\(generation.uuidString)|false",
        invalidLog,
        "recover|recover|Recovery title",
        "expiration|expiring|expiring|bg-identifier|\(generation.uuidString)",
        "finish|paused|true|Paused",
        invalidLog,
        "finish|done|true|Download complete",
        "finish|error|false|Download failed",
        "finish|deleted|true|Download removed",
        invalidLog,
        "group|group|task.unknown|unknown-member|Download|<nil>|group|<nil>|<nil>|<nil>|Download|Chapter",
        invalidLog
    ], "mixed worker sequence")
    precondition(manager.progressRecoveryTokens["solo"] == nil)
    precondition(DecodeProbe.calls == events.count * workerDecodeMultiplier)
    precondition(manager.workerQueue.pending == 0 && mainQueue.pending == 0)
}

do {
    let manager = ProbeManager()
    DecodeProbe.calls = 0
    manager.handleTaskEventPayload(progressPayload("initially-disabled"))
    manager.handleTaskEventPayload("{malformed")
    precondition(DecodeProbe.calls == 0 && manager.workerQueue.pending == 0)
    verifyTrace(manager.trace, [], "disabled direct entry")

    manager.setEnabled(true) { result in manager.trace.append("enable|\(result)") }
    manager.handleTaskEventPayload(progressPayload("before-enable"))
    precondition(DecodeProbe.calls == 0 && manager.workerQueue.pending == 1)
    manager.workerQueue.drain()
    verifyTrace(manager.trace, [settingLog(true)], "held initial enable")
    mainQueue.drain()
    verifyTrace(manager.trace, [settingLog(true), "enable|true"], "held initial enable ack")

    manager.trace.removeAll()
    manager.setEnabled(false) { result in manager.trace.append("disable|\(result)") }
    manager.handleTaskEventPayload(#"{"type":"task.start","taskId":"late-start","groupId":"late-group"}"#)
    manager.handleTaskEventPayload("{malformed")
    manager.handleTaskEventPayload(progressPayload("late-progress"))
    let early = ["own-task|late-group|true", "own-member|late-start|true"]
    verifyTrace(manager.trace, early, "enabled caller ahead of queued disable")
    precondition(DecodeProbe.calls == 3 && manager.workerQueue.pending == 4)
    manager.workerQueue.drain()
    // Disabled worker discards even invalid payloads without a log or action.
    precondition(DecodeProbe.calls == 3)
    verifyTrace(manager.trace, early + ["stop-all", settingLog(false)], "disable before event worker")
    mainQueue.drain()
    verifyTrace(manager.trace, early + ["stop-all", settingLog(false), "disable|true"], "disable ack")

    manager.trace.removeAll()
    manager.setEnabled(true) { result in manager.trace.append("reenable|\(result)") }
    manager.handleTaskEventPayload("{malformed")
    manager.handleTaskEventPayload(progressPayload("still-disabled"))
    precondition(DecodeProbe.calls == 3 && manager.workerQueue.pending == 1)
    manager.workerQueue.drain()
    mainQueue.drain()
    verifyTrace(manager.trace, [settingLog(true), "reenable|true"], "disabled caller before reenable")

    manager.trace.removeAll()
    DecodeProbe.calls = 0
    manager.setEnabled(false) { result in manager.trace.append("disable|\(result)") }
    manager.setEnabled(true) { result in manager.trace.append("enable|\(result)") }
    manager.handleTaskEventPayload(#"{"type":"task.start","taskId":"after-reenable"}"#)
    manager.handleTaskEventPayload("{malformed")
    let ownership = ["own-task|after-reenable|true"]
    verifyTrace(manager.trace, ownership, "caller before queued disable and reenable")
    precondition(DecodeProbe.calls == 2 && manager.workerQueue.pending == 4)
    manager.workerQueue.drain()
    let worker = ownership + [
        "stop-all", settingLog(false), settingLog(true), "begin|after-reenable|Download", invalidLog
    ]
    verifyTrace(manager.trace, worker, "worker after queued disable and reenable")
    precondition(DecodeProbe.calls == 2 * workerDecodeMultiplier && mainQueue.pending == 2)
    mainQueue.drain()
    verifyTrace(manager.trace, worker + ["disable|true", "enable|true"], "ordered setting acks")
    precondition(mainQueue.pending == 0 && manager.workerQueue.pending == 0)
}

do {
    var manager: ProbeManager? = enabledManager()
    weak var weakManager = manager
    let queue = manager!.workerQueue
    DecodeProbe.calls = 0
    manager!.handleTaskEventPayload(progressPayload("dropped"))
    var acks: [Bool] = []
    manager!.setEnabled(false) { result in acks.append(result) }
    manager = nil
    precondition(weakManager == nil && DecodeProbe.calls == 1 && queue.pending == 2)
    queue.drain()
    precondition(DecodeProbe.calls == 1 && mainQueue.pending == 1 && acks.isEmpty)
    mainQueue.drain()
    precondition(acks == [false] && mainQueue.pending == 0)
    verifyTrace(acks.map { "completion|\($0)" }, ["completion|false"], "weak manager lifetime")
}

let traceData = try! JSONEncoder().encode(observed)
Swift.print("C33_BGCPT_TRACE_JSON " + String(data: traceData, encoding: .utf8)!)
'''


def generated_source() -> str:
    event = EVENT.read_text(encoding="utf-8")
    manager = MANAGER.read_text(encoding="utf-8")
    marker = "    ) -> GopeedTaskEvent? {\n"
    assert event.count(marker) == 1
    event = event.replace(marker, marker + "        DecodeProbe.calls += 1\n")
    lock_methods = extract_between(
        manager, "    private func currentEnabledSnapshot() -> Bool {",
        "    private func setHandledSnapshot(",
    )
    setting = extract_between(
        manager, "    func setEnabled(_ enabled: Bool, completion: @escaping (Bool) -> Void) {",
        "    // MARK: - Event entry point",
    )
    dispatch = extract_between(
        manager, "    func handleTaskEventPayload(_ payload: String) {",
        "    private func handleGroupedTaskEvent(",
    )
    return "\n".join([event, STUBS, lock_methods, setting, dispatch, "}", TESTS])


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="ios-gopeed-event-probe-") as tmp:
        source = Path(tmp) / "main.swift"
        exe = Path(tmp) / "probe"
        source.write_text(generated_source(), encoding="utf-8")
        subprocess.run(
            ["swiftc", "-swift-version", "5", str(source), "-o", str(exe)],
            check=True, timeout=120,
        )
        command = [str(exe)] + (["--stock"] if args.stock else [])
        result = subprocess.run(command, capture_output=True, text=True, timeout=30)
        if result.returncode != 0:
            print(result.stdout)
            print(result.stderr)
            result.check_returncode()

    lines = result.stdout.splitlines()
    count = [line for line in lines if line.startswith("C33_BGCPT_DECODE_COUNTS ")]
    trace = [line for line in lines if line.startswith("C33_BGCPT_TRACE_JSON ")]
    expected_count = "C33_BGCPT_DECODE_COUNTS " + ("stock 1024" if args.stock else "candidate 512")
    assert count == [expected_count], count
    assert len(trace) == 1, trace
    observed = json.loads(trace[0].split(" ", 1)[1])
    stable = json.dumps(observed, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    print(count[0])
    print(f"C33_BGCPT_TRACE {len(observed)} {hashlib.sha256(stable).hexdigest()}")


if __name__ == "__main__":
    main()
