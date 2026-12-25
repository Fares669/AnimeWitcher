import CoreFoundation
import CryptoKit
import Foundation

/// Transport provenance only. The caller must still pin the actual temporary
/// inode, validate its move, and admit an authenticated historical snapshot.
public struct AnimeWitcherResumedRangeTransportProof {
    public let taskId, parentTaskId: String
    public let attemptGeneration, nativeGeneration: Int64
    public let claimId, assemblyId: String
    public let from, to, total, retainedPrefix: Int64
}

enum AnimeWitcherRangeResumeProvenance {
    struct Binding: Codable, Equatable {
        var taskId, parentTaskId: String
        var attemptGeneration, nativeGeneration: Int64
        var claimId, assemblyId, requestDigest: String
        var from, to, total: Int64
        var size: Int64 { to - from + 1 }

        static func make(_ task: Task, _ generation: Int64) -> Self? {
            guard generation > 0, task.taskType == "DownloadTask", task.group == AnimeWitcherRangeResumeFence.group,
                  task.httpRequestMethod == "GET", task.allowPause, task.post == nil, task.options == nil, task.protocolName == nil,
                  let url = URL(string: task.url), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil, url.user == nil, url.password == nil,
                  let attributes = try? JSONSerialization.jsonObject(with: Data(task.metaData.utf8)) as? [String: Any],
                  let parent = attributes["parentTaskId"] as? String, parent.hasPrefix("aw_v2_"),
                  task.taskId.hasPrefix("\(parent).part."),
                  let index = canonicalInt(String(task.taskId.dropFirst(parent.count + 6))),
                  task.filename == "\(index).part",
                  let attempt = number(attributes["attemptGeneration"]), attempt > 0,
                  let total = number(attributes["nativeAssemblyTotal"]), total > 0,
                  let claim = attributes["awCapacityClaimId"] as? String, validId(claim),
                  let assembly = attributes["nativeAssemblyId"] as? String, validId(assembly),
                  let validation = attributes["sourceValidationRequired"] as? NSNumber,
                  CFGetTypeID(validation) == CFBooleanGetTypeID(), !validation.boolValue,
                  let range = header(task, "Range"), let (from, to) = rangeBounds(range), to < total,
                  let tag = header(task, "If-Range"), strongTag(tag),
                  header(task, "Accept-Encoding")?.lowercased() == "identity",
                  let encoded = try? JSONSerialization.data(withJSONObject: [
                    task.taskId, task.group, task.taskType, task.url, task.httpRequestMethod,
                    task.directory, task.filename, task.baseDirectory, task.headers, task.requiresWiFi,
                  ] as [Any], options: [.sortedKeys]), encoded.count <= 64 * 1024 else { return nil }
            return Self(taskId: task.taskId, parentTaskId: parent, attemptGeneration: attempt,
                        nativeGeneration: generation, claimId: claim, assemblyId: assembly,
                        requestDigest: digest(encoded), from: from, to: to, total: total)
        }
    }

    enum Phase: String, Codable { case fresh, paused, resuming, revoked }
    struct Record: Codable, Equatable {
        var version = 1
        var binding: Binding
        var phase: Phase
        var sessionTaskIdentifier: Int?
        var priorUpperBound: Int64?
        var priorResponseStart: Int64?
        var priorCurrentStart: Int64?
        var checkpointDigest: String?
        var retainedPrefix: Int64?
        var producerAttempt: Int64?
        var producerGeneration: Int64?
        var producerClaim: String?
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func digest(_ text: String) -> String { digest(Data(text.utf8)) }
    static func validId(_ text: String) -> Bool {
        text.utf8.count == 32 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func number(_ value: Any?) -> Int64? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              NSNumber(value: n.int64Value).compare(n) == .orderedSame else { return nil }
        return n.int64Value
    }
    static func canonicalInt(_ text: String) -> Int64? {
        guard let value = Int64(text), value >= 0, String(value) == text else { return nil }
        return value
    }
    static func rangeBounds(_ text: String) -> (Int64, Int64)? {
        guard text.hasPrefix("bytes=") else { return nil }
        let parts = text.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let from = canonicalInt(String(parts[0])),
              let to = canonicalInt(String(parts[1])), to >= from else { return nil }
        return (from, to)
    }
    static func header(_ task: Task, _ key: String) -> String? {
        let fields = task.headers.filter { $0.key.caseInsensitiveCompare(key) == .orderedSame }
        return fields.count == 1 ? fields.first?.value : nil
    }
    static func strongTag(_ text: String) -> Bool {
        guard text.utf8.count <= 512 else { return false }
        let bytes = Array(text.utf8)
        return bytes.count >= 2 && bytes.first == 34 && bytes.last == 34 &&
            bytes.dropFirst().dropLast().allSatisfy { $0 == 33 || (35...126).contains($0) }
    }

    static func decode(_ json: String?) -> Record? {
        guard let json, json.utf8.count <= 4096,
              let value = try? JSONDecoder().decode(Record.self, from: Data(json.utf8)),
              value.version == 1 else { return nil }
        return value
    }
    static func encode(_ record: Record?) -> String? {
        guard let record, let data = try? JSONEncoder().encode(record), data.count <= 4096 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Existing guarded native checkpoint CAS is the sole source of this
    /// resuming state. Generic retry/by-ID resume never synthesize it.
    static func carry(oldJSON: String?, paused: StoredTaskRow, previous: Task,
                      active: StoredTaskRow, next: Task, opaque: String) -> String? {
        guard paused.state == .paused, paused.canResume == true, active.state == .running,
              active.generation > paused.generation, paused.taskId == active.taskId,
              let old = decode(oldJSON), old.phase == .paused,
              old.binding == Binding.make(previous, paused.generation),
              let pausedModel = taskFrom(jsonString: paused.taskJson),
              old.binding == Binding.make(pausedModel, paused.generation),
              let activeModel = taskFrom(jsonString: active.taskJson),
              let binding = Binding.make(next, active.generation),
              binding == Binding.make(activeModel, active.generation),
              binding.requestDigest == old.binding.requestDigest,
              binding.assemblyId == old.binding.assemblyId,
              binding.claimId != old.binding.claimId,
              binding.attemptGeneration > old.binding.attemptGeneration,
              let upper = old.priorUpperBound, upper > 0, upper <= binding.size,
              let start = old.priorResponseStart, start >= binding.from, start <= binding.to,
              let oldCurrent = old.priorCurrentStart, oldCurrent >= binding.from, oldCurrent <= start,
              let rawResume = paused.resumeDataJson,
              let resume = try? JSONDecoder().decode(ResumeData.self, from: Data(rawResume.utf8)),
              resume.data == opaque, old.binding == Binding.make(resume.task, paused.generation),
              old.checkpointDigest == digest(opaque) else { return nil }
        return encode(Record(binding: binding, phase: .resuming, priorUpperBound: upper,
                             priorResponseStart: start, priorCurrentStart: oldCurrent, checkpointDigest: old.checkpointDigest,
                             producerAttempt: old.binding.attemptGeneration,
                             producerGeneration: paused.generation, producerClaim: old.binding.claimId))
    }

    static func rebasedPause(_ json: String?, from paused: StoredTaskRow, to restored: StoredTaskRow) -> String? {
        guard paused.state == .paused, restored.state == .paused,
              paused.taskId == restored.taskId, restored.generation > paused.generation,
              var old = decode(json), old.phase == .paused,
              let model = taskFrom(jsonString: paused.taskJson),
              old.binding == Binding.make(model, paused.generation),
              restored.taskJson.utf8.elementsEqual(paused.taskJson.utf8),
              let raw = paused.resumeDataJson, restored.resumeDataJson == raw,
              let blob = try? JSONDecoder().decode(ResumeData.self, from: Data(raw.utf8)),
              old.binding == Binding.make(blob.task, paused.generation),
              old.checkpointDigest == digest(blob.data) else { return nil }
        old.binding.nativeGeneration = restored.generation
        return encode(old)
    }

    /// Bind the daemon identity before handing the actual download task to
    /// Foundation. An ordinary opaque resume cannot become an authorized one.
    static func didCreate(session: URLSession, task: URLSessionDownloadTask, model: Task,
                          generation: Int64, resumeData: String) {
        guard model.group == AnimeWitcherRangeResumeFence.group,
              session.configuration.identifier == UrlSessionDelegate.sessionIdentifier,
              let row = TaskStore.shared.getTask(taskId: model.taskId), row.generation == generation,
              row.state == .running, let binding = Binding.make(model, generation),
              let rowModel = taskFrom(jsonString: row.taskJson),
              binding == Binding.make(rowModel, generation),
              task.taskDescription == TaskDescriptionCodec.encode(taskId: model.taskId, generation: generation)
        else { return }
        let observation = TaskStore.shared.observeAWRangeProof(for: row)
        guard observation.available else { return }
        let old = observation.json
        var next: Record?
        if resumeData.isEmpty {
            if old == nil { next = Record(binding: binding, phase: .fresh) }
        } else if let record = decode(old), record.phase == .resuming, record.binding == binding,
                  record.checkpointDigest == digest(resumeData), record.sessionTaskIdentifier == nil {
            next = record
        }
        next?.sessionTaskIdentifier = task.taskIdentifier
        if next == nil { next = Record(binding: binding, phase: .revoked) }
        let saved = TaskStore.shared.setAWRangeProof(encode(next), for: row, replacing: old)
        if !saved, old != nil, next?.phase == .revoked {
            _ = revokeQualified(task: task, row: row, binding: binding)
        }
    }

    private final class WeakTask {
        weak var task: URLSessionTask?
        init(_ task: URLSessionTask) { self.task = task }
    }
    private static let negativeLock = NSLock()
    private static var negativeWriters: [ObjectIdentifier: WeakTask] = [:]
    private static func poison(_ task: URLSessionTask) {
        negativeLock.lock(); defer { negativeLock.unlock() }
        negativeWriters = negativeWriters.filter { $0.value.task != nil }
        negativeWriters[ObjectIdentifier(task)] = WeakTask(task)
    }
    static func negativelyObserved(_ task: URLSessionTask) -> Bool {
        negativeLock.lock(); defer { negativeLock.unlock() }
        return negativeWriters[ObjectIdentifier(task)]?.task === task
    }

    static func isConcrete(_ task: URLSessionTask, binding: Binding, record: Record) -> Bool {
        task.taskIdentifier == record.sessionTaskIdentifier &&
            task.taskDescription == TaskDescriptionCodec.encode(taskId: binding.taskId, generation: binding.nativeGeneration)
    }

    static func observeOffset(session: URLSession, task: URLSessionDownloadTask, offset: Int64,
                              expected: Int64) {
        guard session === UrlSessionDelegate.urlSession,
              let resolved = TaskDescriptionCodec.resolve(urlSessionTask: task), let row = resolved.row,
              row.state == .running, let binding = Binding.make(resolved.task, row.generation),
              let old = TaskStore.shared.awRangeProof(for: row), var record = decode(old),
              record.binding == binding, record.phase == .resuming,
              isConcrete(task, binding: binding, record: record) else { return }

        // Foundation may deliver HTTP metadata after this notification. Only
        // the public offset is persisted; later exact HTTP evidence is required.
        guard let upper = record.priorUpperBound, offset > 0, offset < binding.size,
              offset <= upper, expected == binding.size,
              let previousStart = record.priorResponseStart, previousStart >= binding.from,
              offset >= previousStart - binding.from else {
            _ = revokeQualified(task: task, row: row, binding: binding)
            return
        }
        if let previous = record.retainedPrefix {
            if previous == offset { return }
            _ = revokeQualified(task: task, row: row, binding: binding)
            return
        }
        record.retainedPrefix = offset
        // If the observation races a revoke or a real pause, there is no
        // positive authority. The current row and proof are re-read on use.
        _ = TaskStore.shared.setAWRangeProof(encode(record), for: row, replacing: old)
    }

    @discardableResult
    private static func revokeQualified(task: URLSessionTask, row: StoredTaskRow, binding: Binding) -> Bool {
        poison(task)
        guard let proof = encode(Record(binding: binding, phase: .revoked)),
              TaskStore.shared.revokeAWRangeProof(proof, for: row) else {
            // Do not permit a contradictory old witness to survive a failed
            // revocation followed by process death. Cancel THIS native owner.
            task.cancel()
            return false
        }
        return true
    }

    static func revokeForRedirect(task: URLSessionTask) -> Bool {
        guard let resolved = TaskDescriptionCodec.resolve(urlSessionTask: task), let row = resolved.row,
              row.state == .running, let binding = Binding.make(resolved.task, row.generation) else { return true }
        let old = TaskStore.shared.observeAWRangeProof(for: row)
        if old.available && old.json == nil { return true }
        if let record = decode(old.json) {
            if record.binding != binding { return false }
            // Further redirects cannot revive an already revoked receipt.
            if record.phase == .revoked { return true }
            if !isConcrete(task, binding: binding, record: record) { return false }
        }
        return revokeQualified(task: task, row: row, binding: binding)
    }

    static func sameURL(_ actual: URL?, _ expected: URL) -> Bool {
        actual?.absoluteString.utf8.elementsEqual(expected.absoluteString.utf8) == true
    }

    // Actual iOS can expose a previous tail in currentRequest after repeated
    // resume. Only original full, previous proved suffix, or actual suffix
    // are allowed. The public offset and positive HTTP response are authority.
    static func qualifiedResponseStart(binding b: Binding, phase: Phase, retained: Int64?,
                                       priorStart: Int64?, priorCurrentStart: Int64?,
                                       original: URLRequest?, current: URLRequest?,
                                       response: URLResponse?, model: Task) -> Int64? {
        guard let source = URL(string: model.url), let original, let current,
              original.httpMethod == "GET", current.httpMethod == "GET",
              sameURL(original.url, source), sameURL(current.url, source),
              let http = response as? HTTPURLResponse, sameURL(http.url, source), http.statusCode == 206,
              let tag = header(model, "If-Range"), strongTag(tag),
              original.value(forHTTPHeaderField: "If-Range")?.utf8.elementsEqual(tag.utf8) == true,
              current.value(forHTTPHeaderField: "If-Range")?.utf8.elementsEqual(tag.utf8) == true,
              http.value(forHTTPHeaderField: "ETag")?.utf8.elementsEqual(tag.utf8) == true,
              (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity",
              original.value(forHTTPHeaderField: "Range") == "bytes=\(b.from)-\(b.to)" else { return nil }
        let start: Int64
        var allowed = Set([b.from])
        switch phase {
        case .fresh: start = b.from
        case .resuming:
            guard let retained, retained > 0, retained < b.size,
                  let priorStart, priorStart >= b.from, priorStart <= b.to,
                  retained >= priorStart - b.from else { return nil }
            start = b.from + retained
            allowed.insert(priorStart)
            guard let priorCurrentStart, priorCurrentStart >= b.from,
                  priorCurrentStart <= priorStart else { return nil }
            allowed.insert(priorCurrentStart)
        default: return nil
        }
        allowed.insert(start)
        guard allowed.contains(where: { current.value(forHTTPHeaderField: "Range") == "bytes=\($0)-\(b.to)" }),
              http.value(forHTTPHeaderField: "Content-Range") == "bytes \(start)-\(b.to)/\(b.total)",
              http.value(forHTTPHeaderField: "Content-Length") == "\(b.to-start+1)" else { return nil }
        return start
    }

    static func qualifiedStart(task: URLSessionDownloadTask, model: Task, record: Record) -> Int64? {
        let b = record.binding
        guard !negativelyObserved(task), isConcrete(task, binding: b, record: record),
              b == Binding.make(model, b.nativeGeneration) else { return nil }
        if record.phase == .resuming {
            guard let retained = record.retainedPrefix, let upper = record.priorUpperBound,
                  retained > 0, retained <= upper, upper <= b.size,
                  let producer = record.producerAttempt, producer > 0, producer < b.attemptGeneration,
                  let gen = record.producerGeneration, gen > 0, gen < b.nativeGeneration,
                  let claim = record.producerClaim, validId(claim), claim != b.claimId,
                  record.checkpointDigest?.utf8.count == 64 else { return nil }
        }
        return qualifiedResponseStart(binding: b, phase: record.phase, retained: record.retainedPrefix,
            priorStart: record.priorResponseStart, priorCurrentStart: record.priorCurrentStart,
            original: task.originalRequest, current: task.currentRequest,
            response: task.response, model: model)
    }

    /// The old writer was fenced before cancelByProducingResumeData. Its
    /// pre-fence native row accompanies the real returned opaque token. The
    /// count is only a bound on what Foundation may later attest.
    static func pauseProof(oldJSON: String?, task: URLSessionDownloadTask, model: Task,
                           oldGeneration: Int64, pausedGeneration: Int64, resumeData: Data) -> String? {
        guard let old = decode(oldJSON), old.binding.nativeGeneration == oldGeneration,
              pausedGeneration > oldGeneration,
              let start = qualifiedStart(task: task, model: model, record: old),
              !resumeData.isEmpty else { return nil }
        let written = task.countOfBytesReceived
        guard let rawCurrentRange = task.currentRequest?.value(forHTTPHeaderField: "Range"),
              let (currentStart, _) = rangeBounds(rawCurrentRange), currentStart <= start,
              written > 0, written <= old.binding.size,
              written >= (old.retainedPrefix ?? 0) else { return nil }
        var binding = old.binding
        binding.nativeGeneration = pausedGeneration
        return encode(Record(binding: binding, phase: .paused, priorUpperBound: written,
                             priorResponseStart: start, priorCurrentStart: currentStart,
                             checkpointDigest: digest(resumeData.base64EncodedString())))
    }
}

public extension UrlSessionDelegate {
    static func animeWitcherValidatedResumedRange(session: URLSession,
                                                  task: URLSessionDownloadTask) -> AnimeWitcherResumedRangeTransportProof? {
        let p = AnimeWitcherRangeResumeProvenance.self
        guard session === urlSession,
              session.configuration.identifier == sessionIdentifier,
              let resolved = TaskDescriptionCodec.resolve(urlSessionTask: task), let row = resolved.row,
              row.state == .running,
              let record = p.decode(TaskStore.shared.awRangeProof(for: row)), record.phase == .resuming,
              let start = p.qualifiedStart(task: task, model: resolved.task, record: record),
              let retained = record.retainedPrefix, task.countOfBytesReceived == record.binding.size,
              task.countOfBytesExpectedToReceive == record.binding.size else { return nil }
        let b = record.binding
        guard start == b.from + retained else { return nil }
        return AnimeWitcherResumedRangeTransportProof(taskId: b.taskId, parentTaskId: b.parentTaskId,
            attemptGeneration: b.attemptGeneration, nativeGeneration: b.nativeGeneration,
            claimId: b.claimId, assemblyId: b.assemblyId, from: b.from, to: b.to,
            total: b.total, retainedPrefix: retained)
    }
}
