#!/usr/bin/env python3
"""Paired optimized Swift witness for real iOS task/generation selection.

Extract the original production methods and the real Gopeed attribute
value type. ActivityKit's immutable attributes and array snapshot are a
controlled host boundary, not a simulation of the OS activity lifecycle.
Use the already-verified C37 public AddressSanitizer allocation hooks for
actual optimized host allocations, with C/Swift positive controls. No
production counters or disabled protections. A real Xcode iOS build remains
a separate required gate.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
from ios_gopeed_group_set_probe import HEADER, C_SOURCE, RUNNER, extract_between


HOST = r'''
// ActivityKit boundary only. Its public API has final let attributes and
// static var activities: [Activity<Attributes>] { get }. Use the real
// GopeedDownloadAttributes value type below with the equivalent protocol
// bounds. No mutable attribute getters, cached filters, or test filter.
protocol ActivityAttributes: Codable {
    associatedtype ContentState: Codable & Hashable
}

final class Activity<Attributes: ActivityAttributes> {
    let id: String
    let attributes: Attributes

    init(id: String, attributes: Attributes) {
        self.id = id
        self.attributes = attributes
    }

    static var activities: [Activity<Attributes>] {
        ActivityFixture.snapshotReads += 1
        // Only the actual Gopeed attribute type is used in this witness.
        return ActivityFixture.rows as! [Activity<Attributes>]
    }
}

enum ActivityFixture {
    static var rows: [Activity<GopeedDownloadAttributes>] = []
    static var snapshotReads = 0
}
'''


WRAPPERS = r'''
    @inline(never)
    func lookup(_ taskID: String, _ generation: UUID) -> [Activity<GopeedDownloadAttributes>] {
        findActivities(taskID: taskID, generation: generation)
    }
    @inline(never)
    func allForTask(_ taskID: String) -> [Activity<GopeedDownloadAttributes>] {
        findActivities(taskID: taskID)
    }
'''


TESTS = r'''
typealias Row = Activity<GopeedDownloadAttributes>
let current = UUID(uuidString: "ABCDEF00-1234-4567-89AB-ABCDEF123456")!
let older = UUID(uuidString: "01234567-89AB-CDEF-0123-456789ABCDEF")!
let task = "anime/雪-01"
let unrelated = "another-02"

func row(_ id: String, _ taskID: String, _ generation: String) -> Row {
    Row(id: id, attributes: GopeedDownloadAttributes(taskId: taskID,
                                                      fileName: id + ".mp4",
                                                      generation: generation))
}
let hit = row("primary", task, current.uuidString)
let duplicate = row("duplicate", task, current.uuidString)
let stale = row("stale", task, older.uuidString)
let caseMismatch = row("case-mismatch", task, current.uuidString.lowercased())
let other = row("other-task", unrelated, current.uuidString)
let another = row("another", task, current.uuidString)
let fourth = row("fourth", task, current.uuidString)
let fifth = row("fifth", task, current.uuidString)

struct Work {
    let name: String
    let rows: [Row]
    let expected: [Row]
    let taskOnly: [Row]
}

// ActivityKit may have multiple live instances for a task across
// generations. Their relative order is observable by the caller that
// updates the first result and dismisses duplicates. Include a genuine
// one-card workload, five-card workload, and exact empty/stale/mismatch
// controls rather than relying on unrealistically large activity counts.
let workloads: [Work] = [
    Work(name: "empty", rows: [], expected: [], taskOnly: []),
    Work(name: "one-hit", rows: [hit], expected: [hit], taskOnly: [hit]),
    Work(name: "one-unrelated", rows: [other], expected: [], taskOnly: []),
    Work(name: "one-stale", rows: [stale], expected: [], taskOnly: [stale]),
    Work(name: "five-mixed", rows: [stale, hit, other, duplicate, caseMismatch],
         expected: [hit, duplicate], taskOnly: [stale, hit, duplicate, caseMismatch]),
    Work(name: "five-hits", rows: [duplicate, fifth, hit, fourth, another],
         expected: [duplicate, fifth, hit, fourth, another],
         taskOnly: [duplicate, fifth, hit, fourth, another]),
    Work(name: "five-stale", rows: [stale, other, caseMismatch, fourth, duplicate],
         expected: [fourth, duplicate], taskOnly: [stale, caseMismatch, fourth, duplicate]),
    Work(name: "five-no-generation", rows: [
            stale, caseMismatch, row("old-2", task, older.uuidString),
            row("old-3", task, older.uuidString), row("old-4", task, older.uuidString)
         ], expected: [], taskOnly: [
            // Filled below from the exact same immutable snapshot objects.
         ])
]

// Prevent the optimized harness from reducing result use to an unused
// count. The real caller needs the complete array (identity and order).
@inline(never)
func check(_ actual: [Row], _ expected: [Row]) -> Int {
    precondition(actual.count == expected.count)
    for index in actual.indices {
        precondition(actual[index] === expected[index], "wrong activity identity or ordering")
    }
    return actual.count
}

func expectedAll(_ work: Work) -> [Row] {
    if work.name == "five-no-generation" { return work.rows }
    return work.taskOnly
}

let manager = SelectionProbe()
var observed: [String] = []

// Query task-only and task+generation from changing snapshots, including
// repeated identical queries after replacing the global snapshot.
let traceCases = workloads + [workloads[1], workloads[4], workloads[0], workloads[1]]
for work in traceCases {
    ActivityFixture.rows = work.rows
    ActivityFixture.snapshotReads = 0
    let matching = manager.lookup(task, current)
    let all = manager.allForTask(task)
    _ = check(matching, work.expected)
    _ = check(all, expectedAll(work))
    precondition(ActivityFixture.snapshotReads == 2, "expected one snapshot per real method call")
    observed.append(work.name + "|" + matching.map { $0.id }.joined(separator: ",")
                    + "|" + all.map { $0.id }.joined(separator: ",")
                    + "|" + String(ActivityFixture.snapshotReads))
}
// Never accidentally fold the generation or task identifier.
// Compare the actual older generation with the exact old row and a
// mismatched task ID that differs only in case.
ActivityFixture.rows = [stale, hit, caseMismatch]
ActivityFixture.snapshotReads = 0
let selectedOld = manager.lookup(task, older)
let selectedCase = manager.lookup(task.uppercased(), current)
_ = check(selectedOld, [stale])
_ = check(selectedCase, [])
precondition(ActivityFixture.snapshotReads == 2)
observed.append("older|" + selectedOld.map { $0.id }.joined(separator: ","))
observed.append("different-task-case|" + selectedCase.map { $0.id }.joined(separator: ","))
let traceData = try! JSONEncoder().encode(observed)
Swift.print("C40_ACTIVITY_TRACE_JSON " + String(data: traceData, encoding: .utf8)!)

// Existing C37 positive controls prove both native malloc and Swift
// collections actually reach the supported host allocator hook.
precondition(c37_install() > 0, "ASan allocator hook installation failed")
c37_begin()
c37_control()
let controlC = c37_end()
let controlCBytes = c37_bytes()
precondition(controlC > 0 && controlCBytes >= 4096)
Swift.print("C40_ACTIVITY_POSITIVE_C \(controlC) \(controlCBytes)")

let keys = (0..<64).map { "control-\($0)" }
c37_begin()
var controlSet = Set<String>()
for key in keys { controlSet.insert(key) }
let controlSwift = c37_end()
let controlSwiftBytes = c37_bytes()
precondition(controlSet.count == keys.count && controlSwift > 0 && controlSwiftBytes > 0)
Swift.print("C40_ACTIVITY_POSITIVE_SWIFT \(controlSwift) \(controlSwiftBytes)")

let iterations = 1024
for work in workloads {
    ActivityFixture.rows = work.rows
    // Warm Swift bridging and array metadata for each case outside the
    // measurement. Neither the fixture construction nor expected arrays
    // nor trace strings are allocated inside the measured work.
    for _ in 0..<16 { _ = check(manager.lookup(task, current), work.expected) }
    for repetition in 1...3 {
        ActivityFixture.snapshotReads = 0
        var accepted = 0
        c37_begin()
        for _ in 0..<iterations {
            accepted += check(manager.lookup(task, current), work.expected)
        }
        let allocations = c37_end()
        let bytes = c37_bytes()
        let snapshots = ActivityFixture.snapshotReads
        precondition(snapshots == iterations && accepted == iterations * work.expected.count)
        Swift.print("C40_ACTIVITY_ALLOC \(work.name) \(repetition) \(iterations) \(snapshots) \(accepted) \(allocations) \(bytes)")
    }
}
'''


def generated_source(stock: bool) -> str:
    live = (RUNNER / "GopeedLiveActivityManager.swift").read_text()
    attrs = (RUNNER / "GopeedDownloadAttributes.swift").read_text()
    assert attrs.count("import ActivityKit\n") == 1
    # Remove only the framework import. Compile the genuine attribute
    # struct, including its actual field types, Codable and ContentState.
    attrs = attrs.replace("import ActivityKit\n", "", 1)
    methods = extract_between(
        live,
        "    @available(iOS 16.2, *)\n    private func findActivities(taskID: String) -> [Activity<GopeedDownloadAttributes>] {",
        "    @available(iOS 16.2, *)\n    private func collapseDuplicateActivities(",
    )
    old = "return findActivities(taskID: taskID).filter { $0.attributes.generation == generationID }"
    new = "$0.attributes.taskId == taskID && $0.attributes.generation == generationID"
    assert methods.count(old) == int(stock)
    assert methods.count(new) == int(not stock)
    assert methods.count("Activity<GopeedDownloadAttributes>.activities.filter") == (1 if stock else 2)
    return "\n".join(["import Foundation", HOST, attrs, "final class SelectionProbe {", WRAPPERS, methods, "}", TESTS])


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="ios-gopeed-activity-filter-") as tmp:
        work = Path(tmp)
        source, header, cfile, obj, exe = (
            work / "main.swift", work / "probe.h", work / "probe.c",
            work / "probe.o", work / "probe",
        )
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
    for prefix in ("C40_ACTIVITY_POSITIVE_C ", "C40_ACTIVITY_POSITIVE_SWIFT "):
        controls = [line for line in lines if line.startswith(prefix)]
        assert len(controls) == 1
        _, allocations, size = controls[0].split()
        assert int(allocations) > 0 and int(size) > 0
        print(controls[0])
    trace = [line for line in lines if line.startswith("C40_ACTIVITY_TRACE_JSON ")]
    assert len(trace) == 1
    observed = json.loads(trace[0].split(" ", 1)[1])
    assert len(observed) == 14
    stable = json.dumps(observed, ensure_ascii=False, separators=(",", ":")).encode()
    print(f"C40_ACTIVITY_TRACE {len(observed)} {hashlib.sha256(stable).hexdigest()}")
    expected = {
        "empty": 0, "one-hit": 1, "one-unrelated": 0, "one-stale": 0,
        "five-mixed": 2, "five-hits": 5, "five-stale": 2, "five-no-generation": 0,
    }
    measurements = [line for line in lines if line.startswith("C40_ACTIVITY_ALLOC ")]
    assert len(measurements) == 3 * len(expected), measurements
    keys = set()
    for line in measurements:
        _, name, rep, calls, snapshots, accepted, allocations, size = line.split()
        assert name in expected and int(rep) in (1, 2, 3)
        assert int(calls) == int(snapshots) == 1024
        assert int(accepted) == 1024 * expected[name]
        assert int(allocations) >= 0 and int(size) >= 0
        key = (name, rep)
        assert key not in keys
        keys.add(key)
        print(f"C40_ACTIVITY_ALLOC {variant} {name} {rep} {calls} {snapshots} {accepted} {allocations} {size}")


if __name__ == "__main__":
    main()
