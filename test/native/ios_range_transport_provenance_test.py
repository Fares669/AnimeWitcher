"""Execute the actual native provenance classifier and its callback lifecycle.

Only Foundation's daemon task, native SQLite accessor and plugin row binding are
simulated in the Swift control program. HTTPURLResponse/URLRequest and the
production proof are real; Linux uses platform SHA-256 instead of CryptoKit.
Separately verifies the actual additive SQLite table/cleanup using SQLite.
This is not a physical iOS test.
"""
from pathlib import Path
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile

from ios_range_plugin_sources import stage_plugin_sources

FAKES = r'''
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
struct Task: Codable {
    var taskId = "aw_v2_test_g1.part.1", taskType = "DownloadTask", group = "animewitcher_parts"
    var url = "http://127.0.0.1:9876/synthetic", httpRequestMethod = "GET", post: String? = nil
    var options: Int? = nil, protocolName: String? = nil
    var headers = ["Range": "bytes=12582912-25165823", "If-Range": "\"stable\"", "Accept-Encoding": "identity"]
    var directory = "isolated.parts", filename = "1.part", baseDirectory = 4
    var requiresWiFi = false, allowPause = true, metaData = ""
}
struct ResumeData: Codable { var task: Task; var data: String }
func raw<T: Encodable>(_ value: T) -> String { String(decoding: try! JSONEncoder().encode(value), as: UTF8.self) }
func taskFrom(jsonString: String) -> Task? { try? JSONDecoder().decode(Task.self, from: Data(jsonString.utf8)) }
enum AnimeWitcherRangeResumeFence { static let group = "animewitcher_parts" }
enum State { case paused, running }
struct StoredTaskRow {
    var taskId: String, taskJson: String
    var generation: Int64, state: State
    var resumeDataJson: String? = nil, canResume: Bool? = nil
}
public final class URLSession {
    struct Config { var identifier: String? = "test-daemon" }
    var configuration = Config()
}
public class URLSessionTask {
    var taskIdentifier: Int, taskDescription: String?
    var originalRequest: URLRequest?, currentRequest: URLRequest?, response: URLResponse?
    var countOfBytesReceived: Int64 = 0, countOfBytesExpectedToReceive: Int64 = 0
    var canceled = false
    init(_ id: Int, _ description: String) { taskIdentifier = id; taskDescription = description }
    func cancel() { canceled = true }
}
public final class URLSessionDownloadTask: URLSessionTask {}
public final class UrlSessionDelegate {
    static let sessionIdentifier = "test-daemon"
    static var urlSession: URLSession? = URLSession()
}
final class TaskStore {
    static let shared = TaskStore()
    var row: StoredTaskRow?, proof: String?, proofGen: Int64 = 0
    var writable = true
    func getTask(taskId: String) -> StoredTaskRow? { row?.taskId == taskId ? row : nil }
    func observeAWRangeProof(for expected: StoredTaskRow) -> (available: Bool, json: String?) {
        guard let row, row.generation == expected.generation, row.taskJson == expected.taskJson,
              row.state == expected.state, row.resumeDataJson == expected.resumeDataJson
        else { return (false, nil) }
        return (true, proofGen == row.generation ? proof : nil)
    }
    func awRangeProof(for row: StoredTaskRow) -> String? { observeAWRangeProof(for: row).json }
    func setAWRangeProof(_ replacement: String?, for row: StoredTaskRow, replacing expected: String?) -> Bool {
        let prior = observeAWRangeProof(for: row)
        guard writable, prior.available, prior.json == expected else { return false }
        proof = replacement; proofGen = row.generation; return true
    }
    func revokeAWRangeProof(_ replacement: String, for row: StoredTaskRow) -> Bool {
        guard writable, observeAWRangeProof(for: row).available else { return false }
        proof = replacement; proofGen = row.generation; return true
    }
    func install(_ row: StoredTaskRow, _ proof: String? = nil) {
        self.row = row; self.proof = proof; proofGen = row.generation; writable = true
    }
}
struct Resolved { let task: Task; let row: StoredTaskRow? }
enum TaskDescriptionCodec {
    static func encode(taskId: String, generation: Int64) -> String { "bd2:\(generation):\(taskId)" }
    static func resolve(urlSessionTask: URLSessionTask) -> Resolved? {
        guard let row = TaskStore.shared.row,
              urlSessionTask.taskDescription == encode(taskId: row.taskId, generation: row.generation),
              let model = taskFrom(jsonString: row.taskJson) else { return nil }
        return Resolved(task: model, row: row)
    }
}

typealias P = AnimeWitcherRangeResumeProvenance
let S: Int64 = 12 * 1024 * 1024
let T = S * 2
func model(_ attempt: Int, _ token: String) -> Task {
    var result = Task()
    result.metaData = #"{"parentTaskId":"aw_v2_test_g1","attemptGeneration":\#(attempt),"sourceValidationRequired":false,"nativeAssemblyId":"10101010101010101010101010101010","nativeAssemblyTotal":\#(T),"awCapacityClaimId":"\#(String(repeating: token, count: 32))"}"#
    return result
}
func row(_ model: Task, _ gen: Int64, _ state: State = .running, opaque: String? = nil) -> StoredTaskRow {
    StoredTaskRow(taskId: model.taskId, taskJson: raw(model), generation: gen, state: state,
        resumeDataJson: opaque.map { raw(ResumeData(task: model, data: $0)) }, canResume: opaque != nil)
}
func req(_ start: Int64, tag: String = "\"stable\"", url: String = "http://127.0.0.1:9876/synthetic") -> URLRequest {
    var q = URLRequest(url: URL(string: url)!)
    q.httpMethod = "GET"; q.setValue("bytes=\(start)-\(T-1)", forHTTPHeaderField: "Range")
    q.setValue(tag, forHTTPHeaderField: "If-Range"); return q
}
func resp(_ start: Int64, tag: String = "\"stable\"", status: Int = 206, length: Int64? = nil,
          encoding: String = "identity", total: Int64 = T, end: Int64? = nil,
          url: String = "http://127.0.0.1:9876/synthetic") -> HTTPURLResponse {
    HTTPURLResponse(url: URL(string: url)!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [
        "ETag": tag, "Content-Range": "bytes \(start)-\(end ?? T-1)/\(total)",
        "Content-Length": "\(length ?? T-start)", "Content-Encoding": encoding,
    ])!
}
func worker(_ model: Task, _ gen: Int64, _ id: Int, current: Int64 = S) -> URLSessionDownloadTask {
    let task = URLSessionDownloadTask(id, TaskDescriptionCodec.encode(taskId: model.taskId, generation: gen))
    task.originalRequest = req(S); task.currentRequest = req(current); task.countOfBytesExpectedToReceive = S
    return task
}
var controls = 0
func need(_ value: @autoclosure () -> Bool, _ message: String) {
    controls += 1
    precondition(value(), message)
}
func done(_ task: URLSessionDownloadTask) -> AnimeWitcherResumedRangeTransportProof? {
    UrlSessionDelegate.animeWitcherValidatedResumedRange(session: UrlSessionDelegate.urlSession!, task: task)
}

@main struct Runner {
    static func main() {
        let store = TaskStore.shared
        // String canonical equality is not byte identity for HTTP validators.
        // A transport receipt cannot grant a historical prefix if Foundation's
        // actual header differs in bytes (including a non-ASCII spelling).
        var asciiModel = model(1, "a")
        asciiModel.headers["If-Range"] = "\"K\""
        let asciiTag = "\"K\"", changedTag = "\"\u{212A}\""
        need(asciiTag == changedTag && !asciiTag.utf8.elementsEqual(changedTag.utf8),
             "fixture distinguishes canonical and byte equality")
        let binding = P.Binding.make(asciiModel, 1)!
        let validRequest = req(S, tag: asciiTag)
        let changedRequest = req(S, tag: changedTag)
        let validResponse = resp(S, tag: asciiTag)
        let changedResponse = resp(S, tag: changedTag)
        need(changedResponse.value(forHTTPHeaderField: "ETag")?.utf8.elementsEqual(changedTag.utf8) == true,
             "Foundation keeps the actual distinct response header bytes")
        need(P.qualifiedResponseStart(binding: binding, phase: .fresh, retained: nil, priorStart: nil,
                                     priorCurrentStart: nil, original: validRequest, current: validRequest,
                                     response: validResponse, model: asciiModel) == S,
             "identical validators remain eligible")
        need(P.qualifiedResponseStart(binding: binding, phase: .fresh, retained: nil, priorStart: nil,
                                     priorCurrentStart: nil, original: validRequest, current: validRequest,
                                     response: changedResponse, model: asciiModel) == nil,
             "reject distinct actual response validator bytes")
        need(P.qualifiedResponseStart(binding: binding, phase: .fresh, retained: nil, priorStart: nil,
                                     priorCurrentStart: nil, original: changedRequest, current: validRequest,
                                     response: validResponse, model: asciiModel) == nil,
             "reject distinct original request validator bytes")
        need(P.qualifiedResponseStart(binding: binding, phase: .fresh, retained: nil, priorStart: nil,
                                     priorCurrentStart: nil, original: validRequest, current: changedRequest,
                                     response: validResponse, model: asciiModel) == nil,
             "reject distinct current request validator bytes")
        let suffixRequest = req(S + 64, tag: asciiTag)
        need(P.qualifiedResponseStart(binding: binding, phase: .resuming, retained: 64, priorStart: S,
                                     priorCurrentStart: S, original: validRequest, current: suffixRequest,
                                     response: resp(S + 64, tag: asciiTag), model: asciiModel) == S + 64,
             "exact resumed suffix with matching strong validator remains eligible")
        need(P.qualifiedResponseStart(binding: binding, phase: .resuming, retained: 64, priorStart: S,
                                     priorCurrentStart: S, original: validRequest, current: suffixRequest,
                                     response: resp(S + 64, tag: changedTag), model: asciiModel) == nil,
             "reject distinct resumed suffix validator bytes")
        var m = model(1, "a"), r = row(m, 1)
        var task = worker(m, 1, 1)
        store.install(r)
        P.didCreate(session: UrlSessionDelegate.urlSession!, task: task, model: m, generation: 1, resumeData: "")
        need(P.decode(store.proof)?.phase == .fresh, "actual fresh dispatch")
        task.response = resp(S); task.countOfBytesReceived = 655360
        var previousResponseStart = S
        var oldestCurrentStart = S
        var used: Set<String> = []
        for i in 0..<3 {
            let oldProof = store.awRangeProof(for: r)
            let opaque = Data("opaque-fixture-\(i)".utf8)
            let checkpoint = opaque.base64EncodedString()
            let pauseRow = row(m, r.generation+1, .paused, opaque: checkpoint)
            let paused = P.pauseProof(oldJSON: oldProof, task: task, model: m, oldGeneration: r.generation,
                                     pausedGeneration: pauseRow.generation, resumeData: opaque)
            need(P.decode(paused)?.phase == .paused, "validated stopped predecessor")
            let next = model(i+2, ["b","c","d"][i]), nextRow = row(next, pauseRow.generation+1)
            need(used.insert(P.Binding.make(next, nextRow.generation)!.claimId).inserted, "fresh claim")
            let carried = P.carry(oldJSON: paused, paused: pauseRow, previous: m, active: nextRow, next: next, opaque: checkpoint)
            need(P.decode(carried)?.retainedPrefix == nil && P.decode(carried)?.phase == .resuming, "carry alone proves no byte offset")
            need(P.carry(oldJSON: paused, paused: pauseRow, previous: m, active: nextRow, next: next,
                         opaque: "tampered") == nil, "opaque substitution")
            var changed = next
            changed.url += "?other"
            need(P.carry(oldJSON: paused, paused: pauseRow, previous: m, active: nextRow, next: changed,
                         opaque: checkpoint) == nil, "source replacement")
            // Cold environment reuses physical task identifier, not native row
            // generation or AW claim. Keep the persisted proof bytes.
            if i == 1 { UrlSessionDelegate.urlSession = URLSession() }
            store.install(nextRow, carried)
            let offset = task.countOfBytesReceived
            let retired = task
            task = worker(next, nextRow.generation, i == 1 ? 1 : i+2, current: oldestCurrentStart)
            P.didCreate(session: UrlSessionDelegate.urlSession!, task: task, model: next,
                        generation: nextRow.generation, resumeData: checkpoint)
            P.observeOffset(session: UrlSessionDelegate.urlSession!, task: retired, offset: offset, expected: S)
            need(P.decode(store.proof)?.retainedPrefix == nil, "old concrete callback is ignored")
            P.observeOffset(session: UrlSessionDelegate.urlSession!, task: task, offset: offset, expected: S)
            need(P.decode(store.proof)?.retainedPrefix == offset, "OS offset witnessed even before response")
            need(P.qualifiedStart(task: task, model: next, record: P.decode(store.proof)!) == nil, "missing HTTP response")
            previousResponseStart = S+offset
            task.response = resp(previousResponseStart)
            task.countOfBytesReceived = [1359872,2162688,S][i]
            need(P.qualifiedStart(task: task, model: next, record: P.decode(store.proof)!) == previousResponseStart, "actual suffix and lagged current")
            if i == 0 { oldestCurrentStart = previousResponseStart } // can lag two legs
            m = next; r = nextRow
        }

        let good = store.proof!, current = task.currentRequest!, response = task.response!, original = task.originalRequest!
        let suffix = previousResponseStart
        need(done(task)?.retainedPrefix == suffix-S, "final actual full-width temp transport proof")
        need(UrlSessionDelegate.animeWitcherValidatedResumedRange(session: URLSession(), task: task) == nil, "other daemon object")
        for bad in [resp(suffix-1), resp(suffix, tag: "\"changed\""), resp(suffix, tag: "W/\"stable\""),
                    resp(suffix, status: 200), resp(suffix, length: T-suffix-1), resp(suffix, encoding: "gzip"),
                    resp(suffix, total: T+1), resp(suffix, end: T-2), resp(suffix, url: "http://127.0.0.1:9876/foreign")] {
            task.response = bad
            need(done(task) == nil, "bad actual HTTP suffix")
        }
        task.response = response
        task.originalRequest = req(suffix); need(done(task) == nil, "missing original full range"); task.originalRequest = original
        task.currentRequest = req(suffix-1); need(done(task) == nil, "unproved current request"); task.currentRequest = current
        task.currentRequest = req(S, tag: "\"other\""); need(done(task) == nil, "mismatched current validator"); task.currentRequest = current
        task.countOfBytesReceived = S-1; need(done(task) == nil, "not full extent"); task.countOfBytesReceived = S
        task.countOfBytesExpectedToReceive = T; need(done(task) == nil, "wrong expected extent"); task.countOfBytesExpectedToReceive = S

        var invalid = P.decode(good)!
        invalid.retainedPrefix = nil; store.install(r, P.encode(invalid)); need(done(task) == nil, "missing resume observation")
        invalid = P.decode(good)!; invalid.priorUpperBound = 1; store.install(r, P.encode(invalid)); need(done(task) == nil, "offset exceeds predecessor")
        invalid = P.decode(good)!; invalid.binding.assemblyId = String(repeating: "f", count: 32)
        store.install(r, P.encode(invalid)); need(done(task) == nil, "foreign assembly nonce")
        invalid = P.decode(good)!; invalid.binding.nativeGeneration -= 2
        store.install(r, P.encode(invalid)); need(done(task) == nil, "stale native generation")
        invalid = P.decode(good)!; invalid.producerClaim = invalid.binding.claimId
        store.install(r, P.encode(invalid)); need(done(task) == nil, "self predecessor claim")
        store.install(r, good)
        let foreign = worker(m, r.generation, task.taskIdentifier+99)
        need(!P.revokeForRedirect(task: foreign) && done(task) != nil, "foreign physical owner cannot poison real writer")
        P.observeOffset(session: UrlSessionDelegate.urlSession!, task: task, offset: suffix-S-1, expected: S)
        need(done(task) == nil && P.decode(store.proof)?.phase == .revoked, "conflicting offset permanently revokes")

        // New process would see the durable revoked row. On failed durable
        // revocation the actual concrete task is canceled and poisoned.
        let failure = worker(m, r.generation, 99, current: oldestCurrentStart)
        var failureRecord = P.decode(good)!; failureRecord.sessionTaskIdentifier = 99
        store.install(r, P.encode(failureRecord))
        failure.response = response; failure.countOfBytesReceived = S
        need(done(failure) != nil, "second independent concrete fixture")
        store.writable = false
        need(!P.revokeForRedirect(task: failure) && failure.canceled && done(failure) == nil, "failed durable revoke fail closed")

        // Generic by-ID resume with no acknowledged lineage or fresh token
        // must never qualify a suffix, even if all file/HTTP geometry matches.
        let unguarded = worker(m, r.generation, 101, current: oldestCurrentStart)
        store.install(r)
        P.didCreate(session: UrlSessionDelegate.urlSession!, task: unguarded, model: m,
                    generation: r.generation, resumeData: "opaque")
        P.observeOffset(session: UrlSessionDelegate.urlSession!, task: unguarded, offset: suffix-S, expected: S)
        unguarded.response = response; unguarded.countOfBytesReceived = S
        need(done(unguarded) == nil, "untrusted resume")
        print("\(controls) actual Swift transport provenance controls passed")
    }
}
'''


def sqlite_control(plugin_sources):
    source = (plugin_sources / "NativeStore.swift").read_text()
    table = re.search(r'CREATE TABLE IF NOT EXISTS aw_range_resume_proofs.*?;', source, re.S).group()
    prune = re.search(r'DELETE FROM aw_range_resume_proofs\s+WHERE NOT EXISTS .*?;', source, re.S).group()
    with sqlite3.connect(":memory:") as conn:
        conn.execute("CREATE TABLE tasks(task_id TEXT PRIMARY KEY, generation INTEGER, state TEXT)")
        conn.execute(table)
        conn.execute("INSERT INTO tasks VALUES('a',1,'running')")
        conn.execute("INSERT INTO aw_range_resume_proofs VALUES('a',1,'fresh')")
        conn.commit()
        conn.execute("BEGIN IMMEDIATE")
        conn.execute("UPDATE tasks SET generation=2,state='paused' WHERE task_id='a'")
        conn.execute("INSERT OR REPLACE INTO aw_range_resume_proofs VALUES('a',2,'pause')")
        conn.rollback()
        assert conn.execute("SELECT generation,state FROM tasks").fetchone() == (1,'running')
        assert conn.execute("SELECT generation,proof_json FROM aw_range_resume_proofs").fetchone() == (1,'fresh')
        conn.execute("DELETE FROM tasks WHERE task_id='a'")
        conn.execute(prune)
        assert conn.execute("SELECT count(*) FROM aw_range_resume_proofs").fetchone()[0] == 0
        conn.execute("DROP TABLE aw_range_resume_proofs")
        conn.execute("INSERT INTO tasks VALUES('other',1,'running')")
        conn.execute("DELETE FROM tasks WHERE task_id='other'")
    print("Actual SQLite private sidecar transaction/retirement controls passed")


def main():
    compiler = os.environ.get("SWIFTC") or shutil.which("swiftc")
    if not compiler:
        raise SystemExit("swiftc required")
    with tempfile.TemporaryDirectory(prefix="aw-native-tail-controls-") as scratch:
        root = Path(scratch)
        plugin_sources = stage_plugin_sources(root)
        source = (plugin_sources / "AnimeWitcherRangeResumeProvenance.swift").read_text()
        flags = []
        if sys.platform != "darwin":
            module = root / "CSHA"
            module.mkdir()
            (module / "api.h").write_text(
                "#include <stddef.h>\nunsigned char *SHA256(const unsigned char *, size_t, unsigned char *);\n")
            (module / "module.modulemap").write_text('module CSHA { header "api.h" link "crypto" export * }\n')
            source = source.replace("import CryptoKit", """import FoundationNetworking
import CSHA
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
        (root / "Proof.swift").write_text(source)
        (root / "Fakes.swift").write_text(FAKES)
        executable = root / "controls"
        subprocess.run([compiler, *flags, str(root / "Proof.swift"), str(root / "Fakes.swift"), "-o", str(executable)], check=True)
        subprocess.run([str(executable)], check=True, timeout=30)
        sqlite_control(plugin_sources)


if __name__ == "__main__":
    main()
