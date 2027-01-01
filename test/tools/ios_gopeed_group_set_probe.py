#!/usr/bin/env python3
"""Compare actual optimized Swift Gopeed grouped event handlers and allocation.

Extract both real handlers and their unchanged ownership/cleanup helpers.
Native BGTask/ActivityKit actions are recording boundaries; the real
Dictionary<String, Set<String>>, event values and grouped dispatch run on the
host. AddressSanitizer's public allocator hooks count actual requested bytes
and allocations on the synchronous test thread, with C and Swift positive
controls. There are no release-source counters or protection overrides.
Run the identical fixture on the pinned stock and candidate macOS trees;
a separate real Xcode iOS build remains required.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
RUNNER = ROOT / "ios/Runner"

HEADER = r'''
#include <stdint.h>
int c37_install(void);
void c37_begin(void);
uint64_t c37_end(void);
uint64_t c37_bytes(void);
void c37_control(void);
'''

C_SOURCE = r'''
#include "probe.h"
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdlib.h>
#include <sanitizer/allocator_interface.h>

static pthread_t probe_thread;
static atomic_bool measuring = false;
static uint64_t allocations, bytes;

static void allocation_hook(const volatile void *ptr, size_t size) {
    if (ptr && atomic_load_explicit(&measuring, memory_order_acquire) &&
        pthread_equal(pthread_self(), probe_thread)) {
        ++allocations;
        bytes += (uint64_t)size;
    }
}
static void free_hook(const volatile void *ptr) { (void)ptr; }

int c37_install(void) {
    probe_thread = pthread_self();
    return __sanitizer_install_malloc_and_free_hooks(allocation_hook, free_hook);
}
void c37_begin(void) {
    allocations = bytes = 0;
    atomic_store_explicit(&measuring, true, memory_order_release);
}
uint64_t c37_end(void) {
    atomic_store_explicit(&measuring, false, memory_order_release);
    return allocations;
}
uint64_t c37_bytes(void) { return bytes; }

void c37_control(void) {
    // A real allocation (not a compiler-elided unused malloc).
    void *(*volatile allocate)(size_t) = malloc;
    void *p = allocate(4096);
    if (!p) abort();
    *((volatile unsigned char *)p) = 1;
    free(p);
}
'''

COMMON_FUNCTIONS = r'''
let fixtureGeneration = UUID(uuidString: "00000000-0000-0000-0000-000000000037")!

func eventType(_ type: GopeedTaskEventType) -> String {
    switch type {
    case .start: return "start"
    case .progress: return "progress"
    case .pause: return "pause"
    case .done: return "done"
    case .error: return "error"
    case .delete: return "delete"
    case .other(let raw): return raw
    }
}

func groupEvent(_ type: GopeedTaskEventType, _ member: String, _ group: String,
                title: String? = nil, total: Int? = nil) -> GopeedTaskEvent {
    GopeedTaskEvent(type: type, taskID: member, name: member, displayName: member,
                    groupID: group, groupName: title, groupTotal: total, error: nil)
}

func describeSets(_ sets: [String: Set<String>]) -> String {
    sets.keys.sorted().map { key in
        key + "=" + sets[key]!.sorted().joined(separator: ",")
    }.joined(separator: ";")
}
func describeStrings(_ values: [String: String]) -> String {
    values.keys.sorted().map { key in key + "=" + values[key]! }.joined(separator: ";")
}
func describeTotals(_ values: [String: Int]) -> String {
    values.keys.sorted().map { key in key + "=" + String(values[key]!) }.joined(separator: ";")
}
'''

COMMON_MEMBERS = r'''
    var capture = true
    private(set) var callbacks = 0
    private var trace: [String] = []

    // Avoid interpolating or storing trace strings inside the allocation
    // witness. The actual callback count remains observable in both modes.
    func note(_ message: @autoclosure () -> String) {
        callbacks += 1
        if capture { trace.append(message()) }
    }
    func takeTrace() -> [String] {
        let values = trace
        trace = []
        return values
    }
    func active(_ key: String) -> Set<String>? { groupActiveMembers[key] }
    func completed(_ key: String) -> Set<String>? { groupCompletedMembers[key] }
    func failed(_ key: String) -> Set<String>? { groupFailedMembers[key] }
    func mapped(_ member: String) -> String? { memberToGroup[member] }
    func total(_ key: String) -> Int? { groupTotals[key] }
    func mappingCount() -> Int { memberToGroup.count }
    func setStaleMapping(_ member: String, _ group: String) { memberToGroup[member] = group }
    func counts(_ group: String) -> String {
        "\(groupActiveMembers[group]?.count ?? 0)|\(groupCompletedMembers[group]?.count ?? 0)|\(groupFailedMembers[group]?.count ?? 0)|\(groupTotals[group] ?? 0)"
    }
    func commonSnapshot() -> String {
        [
            "active=" + describeSets(groupActiveMembers),
            "completed=" + describeSets(groupCompletedMembers),
            "failed=" + describeSets(groupFailedMembers),
            "totals=" + describeTotals(groupTotals),
            "map=" + describeStrings(memberToGroup)
        ].joined(separator: "/")
    }

    func send(_ event: GopeedTaskEvent) {
        handleGroupedTaskEvent(event, groupID: event.groupID!)
    }
    func clear(_ group: String) { clearGroupState(groupID: group) }
    // System timer cancellation is the recording boundary here.
    private func cancelGroupCloseTimer(groupID: String) { note("cancel|\(groupID)") }
'''

CONTINUED_MEMBERS = r'''
    private let stateLock = NSLock()
    private var handledTaskIDs = Set<String>()
    private var handledMemberIDs = Set<String>()
    private var taskNames: [String: String] = [:]
    private var taskGenerations: [String: UUID] = [:]
    private var progressRecoveryTokens: [String: UUID] = [:]
    private struct ExpiringTaskState {
        let identifier: String
        let generation: UUID
        var pendingMemberIDs: Set<String>
    }
    private var expiringTasks: [String: ExpiringTaskState] = [:]

    func seedGeneration(_ group: String) { taskGenerations[group] = fixtureGeneration }
    func seedRecovery(_ group: String) { progressRecoveryTokens[group] = fixtureGeneration }
    func recoveryPending(_ group: String) -> Bool { progressRecoveryTokens[group] != nil }
    func seedExpiration(_ group: String) {
        expiringTasks[group] = ExpiringTaskState(identifier: "expired-id", generation: fixtureGeneration,
                                               pendingMemberIDs: active(group) ?? [])
    }
    func expiringMembers(_ group: String) -> Set<String>? { expiringTasks[group]?.pendingMemberIDs }
    func heldMembers() -> Set<String> { handledMemberIDs }
    func heldTasks() -> Set<String> { handledTaskIDs }
    func title(_ group: String) -> String? { taskNames[group] }
    func ownStale(_ member: String, _ group: String) {
        setStaleMapping(member, group)
        setMemberOwnership(memberID: member, handled: true)
    }
    func snapshot() -> String {
        commonSnapshot() + "/titles=" + describeStrings(taskNames) +
        "/generations=" + taskGenerations.keys.sorted().joined(separator: ",") +
        "/recovery=" + progressRecoveryTokens.keys.sorted().joined(separator: ",") +
        "/expiring=" + expiringTasks.keys.sorted().joined(separator: ",") +
        "/owned-members=" + handledMemberIDs.sorted().joined(separator: ",") +
        "/owned-tasks=" + handledTaskIDs.sorted().joined(separator: ",")
    }

    // The real lock-protected task ownership mutation is extracted below.
    // The external ActivityKit suppression call is the recording boundary.
    private func setTaskOwnership(taskID: String, handled: Bool) {
        setHandledSnapshot(taskID: taskID, handled: handled)
        note("task|\(taskID)|\(handled)")
    }
    private func beginTask(taskID: String, name: String) {
        note("begin|\(taskID)|\(name)")
    }
    private func updateGroupProgress(groupID: String, generation: UUID, force: Bool) {
        precondition(taskGenerations[groupID] == generation)
        note("update|\(groupID)|\(force)|\(counts(groupID))")
    }
    private func recoverTaskFromProgress(taskID: String, name: String, probeTaskID: String? = nil) {
        note("recover|\(taskID)|\(name)|\(probeTaskID ?? "<nil>")")
    }
    private func evaluateGroupCompletion(groupID: String, lastEvent: GopeedTaskEventType) {
        note("eval|\(groupID)|\(eventType(lastEvent))|\(counts(groupID))")
    }
    private func finishExpirationCleanup(taskID: String, memberID: String?, identifier: String,
                                         generation: UUID, force: Bool = false) {
        precondition(generation == expiringTasks[taskID]?.generation && !force)
        note("expire|\(taskID)|\(memberID ?? "<nil>")|\(identifier)")
    }
'''

LIVE_MEMBERS = r'''
    private let stateLock = NSLock()
    private var suppressedTaskIDs = Set<String>()
    private var taskGenerations: [String: UUID] = [:]
    private var lastUpdateTime: [String: Date] = [:]

    func seedGeneration(_ group: String) {
        stateLock.lock()
        taskGenerations[group] = fixtureGeneration
        stateLock.unlock()
    }
    func seedSuppression(_ group: String) {
        stateLock.lock()
        suppressedTaskIDs.insert(group)
        stateLock.unlock()
    }
    func title(_ group: String) -> String? { groupNames[group] }
    func snapshot() -> String {
        commonSnapshot() + "/titles=" + describeStrings(groupNames) +
        "/generations=" + taskGenerations.keys.sorted().joined(separator: ",") +
        "/suppressed=" + suppressedTaskIDs.sorted().joined(separator: ",")
    }
    private func pushGroupState(groupID: String, name: String, generation: UUID, status: String, force: Bool) {
        precondition(taskGenerations[groupID] == generation)
        note("push|\(groupID)|\(name)|\(status)|\(force)|\(counts(groupID))")
    }
    private func evaluateGroupCompletion(groupID: String, title: String, lastEvent: GopeedTaskEventType) {
        note("eval|\(groupID)|\(title)|\(eventType(lastEvent))|\(counts(groupID))")
    }
'''

TESTS = r'''
var observed: [String] = []

func observe(_ phase: String, _ actual: [String], _ expected: [String], _ state: String) {
    precondition(actual == expected, "\(phase): got \(actual), want \(expected)")
    observed.append(phase)
    observed.append(contentsOf: actual)
    observed.append(state)
}

func continuedTrace() {
    let p = ContinuedProbe()
    func check(_ phase: String, _ expected: [String]) {
        observe("continued|" + phase, p.takeTrace(), expected, p.snapshot())
    }
    p.seedRecovery("A")
    p.send(groupEvent(.start,"a1","A",title:"One",total:2))
    precondition(p.active("A") == Set(["a1"]) && !p.recoveryPending("A"))
    precondition(p.heldTasks() == Set(["A"]) && p.heldMembers() == Set(["a1"]))
    check("start", ["cancel|A","member|a1|true","task|A|true","begin|A|One"])
    p.seedGeneration("A")
    p.send(groupEvent(.progress,"a1","A",total:1))
    check("duplicate progress", ["cancel|A","member|a1|true","update|A|false|1|0|0|2"])
    p.send(groupEvent(.start,"a2","A"))
    let retained = p.active("A")!
    precondition(retained == Set(["a1","a2"]))
    check("second start", ["cancel|A","member|a2|true","task|A|true","update|A|true|2|0|0|2"])
    p.send(groupEvent(.progress,"b1","B",title:"Two",total:3))
    precondition(p.mapped("b1") == "B")
    check("other group recovery", ["cancel|B","member|b1|true","recover|B|Two|b1"])
    p.send(groupEvent(.done,"a1","A"))
    precondition(retained == Set(["a1","a2"]) && p.active("A") == Set(["a2"]))
    precondition(p.completed("A") == Set(["a1"]) && !p.heldMembers().contains("a1"))
    check("done", ["member|a1|false","eval|A|done|1|1|0|2"])
    let retainedCompleted = p.completed("A")!
    p.send(groupEvent(.progress,"a1","A",title:"Ignored",total:4))
    precondition(p.total("A") == 4 && p.title("A") == "One")
    check("ignored completed progress", [])
    p.send(groupEvent(.error,"a2","A"))
    precondition(p.failed("A") == Set(["a2"]))
    check("error", ["member|a2|false","eval|A|error|0|1|1|4"])
    p.send(groupEvent(.start,"a2","A"))
    precondition(p.failed("A") == Set<String>())
    check("retry", ["cancel|A","member|a2|true","task|A|true","update|A|true|1|1|0|4"])
    p.send(groupEvent(.done,"a2","A"))
    check("retry done", ["member|a2|false","eval|A|done|0|2|0|4"])
    p.send(groupEvent(.done,"a2","A"))
    precondition(retainedCompleted == Set(["a1"]) && p.completed("A") == Set(["a1","a2"]))
    check("duplicate done", ["member|a2|false","eval|A|done|0|2|0|4"])
    p.seedExpiration("B")
    p.send(groupEvent(.progress,"b2","B",total:2))
    precondition(p.expiringMembers("B") == Set(["b1"]) && p.active("B") == Set(["b1","b2"]))
    check("expiring progress", ["cancel|B","member|b2|true"])
    p.send(groupEvent(.pause,"b1","B"))
    check("expiring pause", ["member|b1|false","expire|B|b1|expired-id"])
    p.send(groupEvent(.delete,"b2","B"))
    check("delete", ["member|b2|false","eval|B|delete|0|0|0|3"])
    p.send(groupEvent(.other("future"),"c1","C",title:"Other",total:5))
    precondition(p.active("C") == nil && p.title("C") == nil && p.total("C") == 5)
    check("unknown event", [])

    // Exercise the actual cleanup helper. Set traversal within this helper
    // has no ordering contract; only normalize those unordered releases.
    p.ownStale("stale","A")
    precondition(p.takeTrace() == ["member|stale|true"])
    p.clear("A")
    let cleanup = p.takeTrace()
    precondition(cleanup.first == "cancel|A")
    let releases = Array(cleanup.dropFirst()).sorted()
    precondition(releases == ["member|a1|false","member|a2|false","member|stale|false"])
    precondition(p.active("A") == nil && p.completed("A") == nil && p.failed("A") == nil)
    precondition(p.total("A") == nil && p.mapped("a1") == nil && p.mapped("a2") == nil && p.mapped("stale") == nil)
    precondition(p.mapped("b1") == "B" && p.heldMembers().isEmpty)
    observe("continued|clear", ["cancel|A"] + releases, ["cancel|A"] + releases, p.snapshot())
}

func liveTrace() {
    let p = LiveProbe()
    func check(_ phase: String, _ expected: [String]) {
        observe("live|" + phase, p.takeTrace(), expected, p.snapshot())
    }
    p.seedSuppression("X")
    p.send(groupEvent(.start,"x1","X",title:"Hidden",total:9))
    precondition(p.active("X") == nil && p.title("X") == nil && p.total("X") == nil)
    check("suppressed", [])
    p.send(groupEvent(.start,"a1","A",title:"One",total:2))
    check("start", ["cancel|A","push|A|One|running|true|1|0|0|2"])
    p.send(groupEvent(.progress,"a1","A",total:1))
    check("duplicate progress", ["cancel|A","push|A|One|running|false|1|0|0|2"])
    p.send(groupEvent(.start,"a2","A"))
    let retained = p.active("A")!
    precondition(retained == Set(["a1","a2"]))
    check("second start", ["cancel|A","push|A|One|running|true|2|0|0|2"])
    p.send(groupEvent(.progress,"b1","B",title:"Two",total:3))
    check("other group", ["cancel|B","push|B|Two|running|false|1|0|0|3"])
    p.send(groupEvent(.done,"a1","A"))
    precondition(retained == Set(["a1","a2"]) && p.active("A") == Set(["a2"]))
    check("done", ["eval|A|One|done|1|1|0|2"])
    let retainedCompleted = p.completed("A")!
    p.send(groupEvent(.progress,"a1","A",title:"Renamed",total:4))
    precondition(p.total("A") == 4 && p.title("A") == "Renamed")
    check("ignored completed progress", [])
    p.send(groupEvent(.error,"a2","A"))
    check("error", ["eval|A|Renamed|error|0|1|1|4"])
    p.send(groupEvent(.start,"a2","A"))
    precondition(p.failed("A") == Set<String>())
    check("retry", ["cancel|A","push|A|Renamed|running|true|1|1|0|4"])
    p.send(groupEvent(.done,"a2","A"))
    check("retry done", ["eval|A|Renamed|done|0|2|0|4"])
    p.send(groupEvent(.done,"a2","A"))
    precondition(retainedCompleted == Set(["a1"]) && p.completed("A") == Set(["a1","a2"]))
    check("duplicate done", ["eval|A|Renamed|done|0|2|0|4"])
    p.send(groupEvent(.progress,"b2","B"))
    check("group progress", ["cancel|B","push|B|Two|running|false|2|0|0|3"])
    p.send(groupEvent(.pause,"b1","B"))
    check("pause", ["eval|B|Two|pause|1|0|0|3"])
    p.send(groupEvent(.delete,"b2","B"))
    check("delete", ["eval|B|Two|delete|0|0|0|3"])
    p.send(groupEvent(.other("future"),"c1","C",title:"Other",total:5))
    precondition(p.active("C") == nil && p.title("C") == "Other" && p.total("C") == 5)
    check("unknown event", [])
    p.setStaleMapping("stale","A")
    p.clear("A")
    precondition(p.active("A") == nil && p.completed("A") == nil && p.failed("A") == nil)
    precondition(p.title("A") == nil && p.total("A") == nil && p.mapped("a1") == nil &&
                 p.mapped("a2") == nil && p.mapped("stale") == nil && p.mapped("b1") == "B")
    check("clear", ["cancel|A"])
}

struct Workload {
    let events: [GopeedTaskEvent]
    let members: Set<String>
    let continuedCallbacks: Int
    let liveCallbacks: Int
}
func workload(_ pages: Int) -> Workload {
    let ids = (0..<pages).map { "page-\($0)" }
    var events: [GopeedTaskEvent] = []
    var continued = 0, live = 0
    func add(_ type: GopeedTaskEventType, _ i: Int, _ bc: Int, _ lc: Int) {
        events.append(groupEvent(type,ids[i],"chapter",title:"Chapter",total:pages))
        continued += bc
        live += lc
    }
    // Eight active pages, progress duplicates, retryable errors and
    // terminal duplicates. The real grouped event code sees the same input.
    for start in stride(from: 0, to: pages, by: 8) {
        let end = min(start+8, pages)
        for i in start..<end { add(.start,i,4,2) }
        for i in start..<end {
            add(.progress,i,3,2)
            add(.progress,i,3,2)
        }
        for i in start..<end {
            if i % 11 == 0 {
                add(.error,i,2,1)
                add(.start,i,4,2)
            }
            add(.done,i,2,1)
            // Stop at the final completion boundary. A real system
            // completion may clear the group after that last callback.
            if i + 1 < pages {
                if i % 5 == 0 { add(.done,i,2,1) }
                add(.progress,i,0,0) // completed progress is ignored
            }
        }
    }
    return Workload(events:events,members:Set(ids),continuedCallbacks:continued,liveCallbacks:live)
}

func measureContinued(_ work: Workload, _ report: Bool, _ repetition: Int) {
    let p = ContinuedProbe()
    p.capture = false
    p.seedGeneration("chapter")
    if report { c37_begin() }
    for event in work.events { p.send(event) }
    let allocations = report ? c37_end() : 0
    let bytes = report ? c37_bytes() : 0
    precondition(p.completed("chapter") == work.members && p.active("chapter") == Set<String>() &&
                 p.failed("chapter") == Set<String>() && p.total("chapter") == work.members.count &&
                 p.mappingCount() == work.members.count && p.heldMembers().isEmpty &&
                 p.heldTasks() == Set(["chapter"]) && p.callbacks == work.continuedCallbacks)
    if report {
        Swift.print("C37_GROUP_ALLOC continued \(work.members.count) \(repetition) \(work.events.count) \(p.callbacks) \(allocations) \(bytes)")
    }
}
func measureLive(_ work: Workload, _ report: Bool, _ repetition: Int) {
    let p = LiveProbe()
    p.capture = false
    p.seedGeneration("chapter")
    if report { c37_begin() }
    for event in work.events { p.send(event) }
    let allocations = report ? c37_end() : 0
    let bytes = report ? c37_bytes() : 0
    precondition(p.completed("chapter") == work.members && p.active("chapter") == Set<String>() &&
                 p.failed("chapter") == Set<String>() && p.total("chapter") == work.members.count &&
                 p.mappingCount() == work.members.count && p.callbacks == work.liveCallbacks)
    if report {
        Swift.print("C37_GROUP_ALLOC live \(work.members.count) \(repetition) \(work.events.count) \(p.callbacks) \(allocations) \(bytes)")
    }
}

precondition(c37_install() > 0, "ASan allocator hook installation failed")
c37_begin()
c37_control()
let cControl = c37_end()
let cBytes = c37_bytes()
precondition(cControl > 0 && cBytes >= 4096, "malloc hook positive control failed")
Swift.print("C37_GROUP_POSITIVE_C \(cControl) \(cBytes)")
let keys = (0..<64).map { "control-\($0)" }
c37_begin()
var controlSet = Set<String>()
for key in keys { controlSet.insert(key) }
let swiftControl = c37_end()
let swiftBytes = c37_bytes()
precondition(controlSet.count == keys.count && swiftControl > 0 && swiftBytes > 0,
             "Swift Set allocator positive control failed")
Swift.print("C37_GROUP_POSITIVE_SWIFT \(swiftControl) \(swiftBytes)")

continuedTrace()
liveTrace()
let traceData = try! JSONEncoder().encode(observed)
Swift.print("C37_GROUP_TRACE_JSON " + String(data: traceData, encoding: .utf8)!)

let warm = workload(8)
measureContinued(warm,false,0)
measureLive(warm,false,0)
for count in [48,128] {
    let work = workload(count)
    for repetition in 1...3 {
        measureContinued(work,true,repetition)
        measureLive(work,true,repetition)
    }
}
'''


def extract_between(source: str, start: str, end: str) -> str:
    assert source.count(start) == source.count(end) == 1, (start, end)
    i, j = source.index(start), source.index(end)
    assert i < j
    return source[i:j]


def generated_source(stock: bool) -> str:
    continued = (RUNNER / "GopeedContinuedProcessingManager.swift").read_text()
    live = (RUNNER / "GopeedLiveActivityManager.swift").read_text()
    event = (RUNNER / "GopeedTaskEvent.swift").read_text()
    handler_start = "    private func handleGroupedTaskEvent(_ event: GopeedTaskEvent, groupID: String) {"
    continued_handler = extract_between(continued, handler_start, "    private func evaluateGroupCompletion(")
    live_handler = extract_between(
        live, handler_start, "    @available(iOS 16.2, *)\n    private func pushGroupState("
    )
    # Prove this fixture runs the expected real stock/candidate variant,
    # without substituting any implementation of the grouped event handler.
    for body in (continued_handler, live_handler):
        assert body.count("[groupID, default: []].insert(memberID)") == (0 if stock else 4)
        assert body.count("var active = groupActiveMembers[groupID] ?? []") == (2 if stock else 0)
        assert body.count("var completed = groupCompletedMembers[groupID] ?? []") == (1 if stock else 0)
        assert body.count("var failed = groupFailedMembers[groupID] ?? []") == (1 if stock else 0)

    fields_start = "    private var memberToGroup: [String: String] = [:]"
    fields_end = "    private var groupCloseWorkItems:"
    continued_fields = extract_between(continued, fields_start, fields_end)
    live_fields = extract_between(live, fields_start, fields_end)
    continued_clear = extract_between(continued, "    private func clearGroupState(", "    // MARK: - Setting")
    live_clear = extract_between(live, "    private func clearGroupState(", "    // MARK: - Gopeed event entry point")
    ownership = extract_between(
        continued, "    private func setHandledSnapshot(", "    private func handledTaskIDsSnapshot("
    )
    member_start = ownership.index("    private func setMemberOwnership(")
    task_own, member_own = ownership[:member_start], ownership[member_start:]
    marker = "        stateLock.unlock()\n    }"
    assert member_own.count(marker) == 1
    # Actual ownership mutation is unchanged. Record after its lock release
    # in this generated host fixture, never in the production app.
    member_own = member_own.replace(
        marker, '        stateLock.unlock()\n        note("member|\\(memberID)|\\(handled)")\n    }'
    )
    generation = extract_between(
        live, "    private func isTaskSuppressed(",
        "    @discardableResult\n    private func invalidateGeneration(",
    )
    return "\n".join([
        event, COMMON_FUNCTIONS, "final class ContinuedProbe {",
        continued_fields, COMMON_MEMBERS, CONTINUED_MEMBERS, task_own, member_own,
        continued_handler, continued_clear, "}",
        "final class LiveProbe {", live_fields, COMMON_MEMBERS, LIVE_MEMBERS,
        generation, live_handler, live_clear, "}", TESTS,
    ])


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="ios-gopeed-group-set-") as tmp:
        work = Path(tmp)
        source = work / "main.swift"
        header = work / "probe.h"
        cfile = work / "probe.c"
        obj = work / "probe.o"
        exe = work / "probe"
        source.write_text(generated_source(args.stock))
        header.write_text(HEADER)
        cfile.write_text(C_SOURCE)
        subprocess.run(
            ["clang", "-O2", "-std=c11", "-c", str(cfile), "-o", str(obj)],
            check=True, timeout=120,
        )
        subprocess.run(
            ["swiftc", "-O", "-swift-version", "5", "-sanitize=address",
             "-import-objc-header", str(header), str(source), str(obj), "-o", str(exe)],
            check=True, timeout=240,
        )
        result = subprocess.run([str(exe)], capture_output=True, text=True, timeout=60)
        if result.returncode != 0:
            print(result.stdout)
            print(result.stderr)
            result.check_returncode()

    lines = result.stdout.splitlines()
    variant = "stock" if args.stock else "candidate"
    for positive in ("C37_GROUP_POSITIVE_C ", "C37_GROUP_POSITIVE_SWIFT "):
        control = [line for line in lines if line.startswith(positive)]
        assert len(control) == 1
        _, allocations, size = control[0].split()
        assert int(allocations) > 0 and int(size) > 0, control
        print(control[0])
    trace = [line for line in lines if line.startswith("C37_GROUP_TRACE_JSON ")]
    assert len(trace) == 1
    observed = json.loads(trace[0].split(" ", 1)[1])
    stable = json.dumps(observed, ensure_ascii=False, separators=(",", ":")).encode()
    print(f"C37_GROUP_TRACE {len(observed)} {hashlib.sha256(stable).hexdigest()}")
    measurements = [line for line in lines if line.startswith("C37_GROUP_ALLOC ")]
    assert len(measurements) == 12, measurements
    keys = set()
    for line in measurements:
        _, manager, pages, rep, events, callbacks, allocations, size = line.split()
        assert manager in ("continued", "live") and int(pages) in (48, 128) and int(rep) in (1, 2, 3)
        assert int(events) > 0 and int(callbacks) > 0 and int(allocations) > 0 and int(size) > 0
        key = (manager, pages, rep)
        assert key not in keys
        keys.add(key)
        print(f"C37_GROUP_ALLOC {variant} {manager} {pages} {rep} {events} {callbacks} {allocations} {size}")


if __name__ == "__main__":
    main()
