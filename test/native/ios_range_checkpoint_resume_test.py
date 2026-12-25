"""Portable native tests for scoped iOS checkpoint consumption.

Lineage, checkpoint validation, transactional comparison, and coordinator code
are taken from production verbatim. Darwin transaction I/O and URLSession are
faked. A real iOS simulator remains necessary for opaque-token/wire behavior.
"""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


from ios_range_plugin_sources import stage_plugin_sources


def declaration(path, match):
    source = path.read_text()
    begin = source.index(match)
    end = source.index("\n    }", begin) + len("\n    }")
    return source[begin:end]


FAKES = r'''
import CoreFoundation
import Foundation
struct Task: Codable {
    var taskId = "aw_v2_test123_g1.part.0", taskType = "DownloadTask", group = "animewitcher_parts"
    var url = "http://127.0.0.1:7777/synthetic", httpRequestMethod = "GET", post: String? = nil
    var options: Int? = nil, protocolName: String? = nil
    var headers = ["Range": "bytes=0-4095", "If-Range": "\"exact\""]
    var directory = "isolated.parts", filename = "0.part", baseDirectory = 3
    var requiresWiFi = false, allowPause = true
    var priority = 3, creationTime: Int64 = 1, metaData = ""
}
struct ResumeData: Codable { let task: Task; let data: String }
func taskFrom(jsonString: String) -> Task? { try? JSONDecoder().decode(Task.self, from: Data(jsonString.utf8)) }
func raw<T: Encodable>(_ value: T) -> String {
    String(data: try! JSONEncoder().encode(value), encoding: .utf8)!
}
func validateUrl(_ task: Task) -> URL? { URL(string: task.url) }
func getHost(_ task: Task) -> String { validateUrl(task)?.host ?? "" }

enum State { case paused, running, queued, failedResumable }
struct StoredTaskRow {
    var taskId: String, group: String, host: String, taskType: String
    var parentTaskId: String? = nil
    var priority: Int, creationTime: Int64
    var state: State, generation: Int64, taskJson: String
    var notificationConfigJson: String? = nil, resumeDataJson: String? = nil, canResume: Bool? = nil
    var retryHighWaterBytes: Int64 = 0, retryTotalUsed = 0
    var createdAtMs: Int64 = 1, updatedAtMs: Int64 = 1
}
struct StoreHandle {
    var accessible = true
    func withDatabase<T>(_ body: (Int?) -> T) -> T { body(accessible ? 1 : nil) }
}
final class TaskStore {
    var nativeStore = StoreHandle()
    var row: StoredTaskRow?
    var mutateAtTransaction: ((StoredTaskRow?) -> StoredTaskRow?)?
    var writeBlocked = false
    func runTransactionOrLog<T>(context: String, defaultValue: T, _ body: () -> T) -> T {
        if let mutateAtTransaction {
            row = mutateAtTransaction(row)
            self.mutateAtTransaction = nil
        }
        return body()
    }
    func getTaskLocked(db: Int, taskId: String) -> StoredTaskRow? {
        row?.taskId == taskId ? row : nil
    }
    func getTask(taskId: String) -> StoredTaskRow? { getTaskLocked(db: 1, taskId: taskId) }
    func upsertTaskLocked(db: Int, row: StoredTaskRow) { if !writeBlocked { self.row = row } }
    // The proof store and classifier are exercised separately with their
    // actual production code. These controls model a valid old row with no
    // optional attestation; this still must retain ordinary resume ownership.
    func awRangeProof(for row: StoredTaskRow) -> String? { nil }
    func observeAWRangeProof(for row: StoredTaskRow) -> (available: Bool, json: String?) {
        (false, nil)
    }
    func writeAWRangeProof(_ proof: String?, for row: StoredTaskRow) -> Bool { false }
CAS_METHOD
CONSUME_METHOD
}

final class Worker {
    enum State { case running, suspended, completed, canceling }
    let state: State, taskDescription: String?
    init(_ state: State, _ id: String) { self.state = state; taskDescription = id }
}
enum TaskDescriptionCodec {
    enum Parsed { case v2(String, Int64, Bool), legacySentinel(String), legacyTask(Task, String?) }
    static func parse(_ description: String?) -> Parsed? { description.map { .v2($0, 77, false) } }
}
struct DispatchResult { let success: Bool; let updatedTask: Task? = nil }
final class Dispatcher {
    var workers: [Worker] = []
    var result = true, calls = 0
    var beforeResult: (() -> Void)?
    var observed: (generation: Int64, resumeData: String)?
    func allSessionTasks() async -> [Worker] { workers }
    func dispatch(task: Task, generation: Int64, notificationConfigJsonString: String?,
                  resumeDataAsBase64String: String, earliestBeginDate: Date?, skipEnqueuedStatusUpdate: Bool)
        async -> DispatchResult {
        calls += 1
        observed = (generation, resumeDataAsBase64String)
        beforeResult?()
        return DispatchResult(success: result)
    }
}
struct Registry {
    func clearCanResume(taskId: String, completeWaitersWith: Bool) {}
    func setCanResume(taskId: String, canResume: Bool) {}
}
final class TaskCoordinator {
    var holdingQueueConfig = (isActive: false, limit: 0)
    let taskStore = TaskStore(), dispatcher = Dispatcher(), registry = Registry()
    var canceled: [Int64] = []
    static func nowMs() -> Int64 { 10 }
    func cancelMatchingSessionTasks(taskIds: [String], expectedGeneration: Int64) async { canceled.append(expectedGeneration) }
    func updateModifiedTaskSync(_ task: Task, generation: Int64) {}
    func emitEnqueuedStatus(task: Task, notificationConfigJsonString: String?, notifyGroup: Bool) {}
    func registerEnqueue(task: Task, notificationConfigJsonString: String?, success: Bool) async {}
RESUME_METHOD
}

// Transport attestation is optional for the old ownership controls.
enum AnimeWitcherRangeResumeProvenance {
    static func carry(oldJSON: String?, paused: StoredTaskRow, previous: Task,
                      active: StoredTaskRow, next: Task, opaque: String) -> String? { nil }
    static func rebasedPause(_ json: String?, from paused: StoredTaskRow, to restored: StoredTaskRow) -> String? { nil }
}

struct Fixture {
    let expected: Task, next: Task, paused: StoredTaskRow
    let encoded = "cHJpdmF0ZS1wcmVmaXg=", digest = CONTROL_DIGEST
    init() {
        var old = Task()
        old.metaData = Self.meta(attempt: 4, claim: String(repeating: "a", count: 32))
        expected = old
        var successor = old
        successor.metaData = Self.meta(attempt: 6, claim: String(repeating: "b", count: 32))
        next = successor
        paused = StoredTaskRow(taskId: old.taskId, group: old.group, host: "localhost", taskType: old.taskType,
            priority: old.priority, creationTime: old.creationTime, state: .paused, generation: 22,
            taskJson: raw(old), resumeDataJson: raw(ResumeData(task: old, data: encoded)), canResume: true)
    }
    static func meta(attempt: Int, claim: String, needsValidation: Bool = false) -> String {
        #"{"parentTaskId":"aw_v2_test123_g1","attemptGeneration":\#(attempt),"sourceValidationRequired":\#(needsValidation),"nativeAssemblyId":"sample","nativeAssemblyTotal":4096,"awCapacityClaimId":"\#(claim)"}"#
    }
    func check(row: StoredTaskRow? = nil, before: Task? = nil, after: Task? = nil, supplied: String? = nil) -> String? {
        AnimeWitcherRangeResumeFence.checkpoint(from: row ?? paused, expected: before ?? expected,
            next: after ?? next, expectedDigest: supplied ?? digest)
    }
    func start(_ c: TaskCoordinator) async -> AnimeWitcherRangeResumeResult {
        await c.resumeAnimeWitcherRange(task: next, taskJsonString: raw(next), previous: expected,
            checkpointDigest: digest, notificationConfigJsonString: nil)
    }
}
func need(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
}
@main struct Controls {
    static func main() async {
        let f = Fixture()
        let repeated = String(repeating: "a", count: 32)
        need(f.check() == f.encoded, "exact checkpoint with explicitly authorized monotonic skip")
        need(f.check(supplied: String(repeating: "0", count: 64)) == nil, "wrong opaque digest")
        var row = f.paused
        row.state = .running
        need(f.check(row: row) == nil, "not paused")
        row = f.paused
        row.canResume = false
        need(f.check(row: row) == nil, "missing paused authority")
        row = f.paused
        row.resumeDataJson = raw(ResumeData(task: f.expected, data: "Y2hhbmdlZA=="))
        need(f.check(row: row) == nil, "same task with changed opaque payload")
        row.resumeDataJson = raw(ResumeData(task: f.expected, data: ""))
        need(f.check(row: row) == nil, "empty queued marker")
        row.resumeDataJson = raw(ResumeData(task: f.next, data: f.encoded))
        need(f.check(row: row) == nil, "same blob with mismatched source task")
        row.resumeDataJson = raw(ResumeData(task: f.expected, data: "!bad-b64!"))
        need(f.check(row: row, supplied: CORRUPT_DIGEST) == nil, "matching fingerprint is not proof of valid opaque encoding")
        var nativeOwned = f.expected
        var nativeMeta = try! JSONSerialization.jsonObject(with: Data(nativeOwned.metaData.utf8)) as! [String: Any]
        nativeMeta.removeValue(forKey: "awCapacityClaimId")
        nativeOwned.metaData = String(decoding: try! JSONSerialization.data(withJSONObject: nativeMeta), as: UTF8.self)
        row.taskJson = raw(nativeOwned)
        row.resumeDataJson = raw(ResumeData(task: nativeOwned, data: f.encoded))
        need(f.check(row: row, before: nativeOwned) == f.encoded, "proved old native-owned untagged range")
        for mutate in [
            { (task: inout Task) in task.headers["Range"] = "bytes=1-4095" },
            { (task: inout Task) in task.headers["If-Range"] = "\"changed\"" },
            { (task: inout Task) in task.headers["Authorization"] = "different" },
            { (task: inout Task) in task.directory = "elsewhere" },
            { (task: inout Task) in task.post = "different" },
            { (task: inout Task) in task.url += "?new" },
            { (task: inout Task) in task.group = "other" },
            { (task: inout Task) in task.metaData = Fixture.meta(attempt: 4, claim: String(repeating: "b", count: 32)) },
            { (task: inout Task) in task.metaData = Fixture.meta(attempt: 7, claim: repeated) },
            { (task: inout Task) in task.metaData = Fixture.meta(attempt: 7, claim: String(repeating: "b", count: 32), needsValidation: true) },
            { (task: inout Task) in task.metaData = task.metaData.replacingOccurrences(of: "false", with: "0") },
            { (task: inout Task) in task.metaData = task.metaData.replacingOccurrences(of: "sample", with: "other") },
        ] {
            var changed = f.next
            mutate(&changed)
            need(f.check(after: changed) == nil, "different immutable request or ownership")
        }
        var composed = f.next, decomposed = f.next
        composed.url += "/é"; decomposed.url += "/e\u{301}"
        need(!AnimeWitcherRangeResumeFence.sameRequest(composed, decomposed), "UTF-8 source must be byte equal")

        let exact = TaskCoordinator(); exact.taskStore.row = f.paused
        let started = await f.start(exact)
        need(started == .started && exact.dispatcher.calls == 1, "one admitted writer")
        need(exact.dispatcher.observed?.generation == 23 && exact.dispatcher.observed?.resumeData == f.encoded, "fresh native gen, unchanged opaque bytes")
        need(exact.taskStore.row?.state == .running && exact.taskStore.row?.resumeDataJson == nil, "old blob not authorized to active writer")
        let duplicate = await f.start(exact)
        need(duplicate == .checkpointChanged && exact.dispatcher.calls == 1, "replay cannot create duplicate writer")

        let busy = TaskCoordinator(); busy.taskStore.row = f.paused
        busy.dispatcher.workers = [Worker(.canceling, f.expected.taskId)]
        let held = await f.start(busy)
        need(held == .unavailable && busy.dispatcher.calls == 0 && busy.taskStore.row?.state == .paused, "canceling old native execution occupies slot")

        let changed = TaskCoordinator(); changed.taskStore.row = f.paused
        changed.taskStore.mutateAtTransaction = { row in
            var changed = row!; changed.resumeDataJson = "replaced after validation"; return changed
        }
        let stale = await f.start(changed)
        need(stale == .checkpointChanged && changed.dispatcher.calls == 0, "compare-and-consume catches identical-generation changed data")

        let unavailable = TaskCoordinator(); unavailable.taskStore.row = f.paused
        unavailable.taskStore.writeBlocked = true
        let refused = await f.start(unavailable)
        need(refused == .unavailable && unavailable.dispatcher.calls == 0, "silent commit failure must never dispatch")

        let rejected = TaskCoordinator(); rejected.taskStore.row = f.paused; rejected.dispatcher.result = false
        let rollback = await f.start(rejected)
        need(rollback == .dispatchRejected && rejected.taskStore.row?.generation == 24 &&
            rejected.taskStore.row?.state == .paused && rejected.taskStore.row?.resumeDataJson == f.paused.resumeDataJson, "known failure retains exact old blob on fenced row")
        rejected.dispatcher.result = true
        let retry = await f.start(rejected)
        need(retry == .started && rejected.dispatcher.observed?.generation == 25, "retained original pause can retry")

        let deletion = TaskCoordinator(); deletion.taskStore.row = f.paused; deletion.dispatcher.result = false
        deletion.dispatcher.beforeResult = { deletion.taskStore.row = nil }
        let lost = await f.start(deletion)
        need(lost == .unavailable && deletion.taskStore.row == nil, "do not resurrect deleted row on rollback")
        let interrupted = TaskCoordinator(); interrupted.taskStore.row = f.paused
        interrupted.dispatcher.beforeResult = { interrupted.taskStore.row = nil }
        let ambiguous = await f.start(interrupted)
        need(ambiguous == .unavailable && interrupted.taskStore.row == nil &&
            interrupted.canceled == [23], "successful delayed dispatch is settled only by exact newly assigned native generation")
        print("33 exact request, checkpoint, admission, rollback and cancellation controls passed")
    }
}
'''


def main():
    import hashlib

    compiler = os.environ.get("SWIFTC") or shutil.which("swiftc")
    if not compiler:
        raise SystemExit("swiftc is required")
    with tempfile.TemporaryDirectory(prefix="aw-ios-resume-") as scratch:
        root = Path(scratch)
        plugin_sources = stage_plugin_sources(root)
        fence = (plugin_sources / "AnimeWitcherRangeResumeFence.swift").read_text()
        stubs = FAKES.replace("CAS_METHOD", declaration(plugin_sources / "TaskStore.swift", "    func compareAndReplaceRangeRow("))
        stubs = stubs.replace("CONSUME_METHOD", declaration(plugin_sources / "TaskStore.swift", "    func consumeRangeResume("))
        stubs = stubs.replace("RESUME_METHOD", declaration(plugin_sources / "TaskCoordinator.swift", "    func resumeAnimeWitcherRange("))
        stubs = stubs.replace("CONTROL_DIGEST", '"' + hashlib.sha256(b"cHJpdmF0ZS1wcmVmaXg=").hexdigest() + '"')
        stubs = stubs.replace("CORRUPT_DIGEST", '"' + hashlib.sha256(b"!bad-b64!").hexdigest() + '"')
        flags = []
        if sys.platform != "darwin":
            # Test only: use the platform's standard libcrypto SHA-256 on Linux
            # instead of Darwin CryptoKit. Production receives opaque bytes.
            module = root / "CSHA"
            module.mkdir()
            (module / "api.h").write_text(
                "#include <stddef.h>\nunsigned char *SHA256(const unsigned char *, size_t, unsigned char *);\n"
            )
            (module / "module.modulemap").write_text('module CSHA { header "api.h" link "crypto" export * }\n')
            fence = fence.replace("import CryptoKit", """import CSHA
enum SHA256 {
    static func hash(data: Data) -> [UInt8] {
        var digest = [UInt8](repeating: 0, count: 32)
        data.withUnsafeBytes { bytes in
            _ = CSHA.SHA256(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &digest)
        }
        return digest
    }
}
""")
            flags += ["-I", str(root)]
        (root / "Fence.swift").write_text(fence)
        (root / "Controls.swift").write_text(stubs)
        executable = root / "controls"
        subprocess.run([compiler, *flags, str(root / "Fence.swift"), str(root / "Controls.swift"),
                        "-o", str(executable)], check=True, timeout=90)
        subprocess.run([str(executable)], check=True, timeout=30)


if __name__ == "__main__":
    main()
