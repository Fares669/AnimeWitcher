import CoreFoundation
import CryptoKit
import Foundation

/// Positive authority only for one exact, package-owned AW paused range.
/// The resume blob is never interpreted: Foundation is its only consumer.
enum AnimeWitcherRangeResumeResult: String {
    case started
    case checkpointChanged
    case dispatchRejected
    case unavailable
}

enum AnimeWitcherRangeResumeFence {
    static let group = "animewitcher_parts"
    private static let claim = #"^[0-9a-f]{32}$"#
    private static let digest = #"^[0-9a-f]{64}$"#
    private static let part = #"^[0-9]{1,4}$"#

    static func checkpoint(from row: StoredTaskRow, expected: Task, next: Task,
                           expectedDigest: String) -> String? {
        guard row.state == .paused, row.canResume == true,
              row.generation > 0, row.generation < Int64.max - 1,
              row.taskId == expected.taskId, row.group == group,
              row.taskType == "DownloadTask", row.parentTaskId == nil,
              expectedDigest.range(of: digest, options: .regularExpression) != nil,
              let rowModel = taskFrom(jsonString: row.taskJson), exact(rowModel, expected),
              let raw = row.resumeDataJson, let data = raw.data(using: .utf8),
              let checkpoint = try? JSONDecoder().decode(ResumeData.self, from: data),
              exact(checkpoint.task, expected),
              !checkpoint.data.isEmpty,
              lineage(previous: expected, next: next) else { return nil }
        let actualDigest = SHA256.hash(data: Data(checkpoint.data.utf8))
            .map { String(format: "%02x", $0) }.joined()
        guard actualDigest == expectedDigest,
              let opaque = Data(base64Encoded: checkpoint.data), !opaque.isEmpty else { return nil }
        return checkpoint.data
    }

    static func sameRequest(_ lhs: Task, _ rhs: Task) -> Bool {
        sameBytes(lhs.taskId, rhs.taskId) && lhs.taskType == "DownloadTask" && rhs.taskType == "DownloadTask" &&
            lhs.group == group && rhs.group == group &&
            sameBytes(lhs.url, rhs.url) && lhs.httpRequestMethod == "GET" && rhs.httpRequestMethod == "GET" &&
            lhs.post == nil && rhs.post == nil && lhs.allowPause && rhs.allowPause &&
            lhs.options == nil && rhs.options == nil && lhs.protocolName == nil && rhs.protocolName == nil &&
            lhs.requiresWiFi == rhs.requiresWiFi && lhs.headers.count == rhs.headers.count &&
            lhs.headers.allSatisfy({ key, value in
                key.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) &&
                    rhs.headers[key].map({ sameBytes($0, value) }) == true
            }) &&
            sameBytes(lhs.directory, rhs.directory) &&
            sameBytes(lhs.filename, rhs.filename) && lhs.baseDirectory == rhs.baseDirectory
    }

    private static func sameBytes(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.elementsEqual(rhs.utf8)
    }

    private static func exact(_ lhs: Task, _ rhs: Task) -> Bool {
        sameBytes(lhs.metaData, rhs.metaData) && sameRequest(lhs, rhs)
    }

    private static func attributes(_ task: Task) -> [String: Any]? {
        guard let raw = task.metaData.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else { return nil }
        return json
    }

    private static func positiveInt(_ value: Any?) -> Int64? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.int64Value > 0, NSNumber(value: value.int64Value).compare(value) == .orderedSame
        else { return nil }
        return value.int64Value
    }

    static func lineage(previous: Task, next: Task) -> Bool {
        guard sameRequest(previous, next),
              var from = attributes(previous), var to = attributes(next),
              let oldAttempt = positiveInt(from.removeValue(forKey: "attemptGeneration")),
              let newAttempt = positiveInt(to.removeValue(forKey: "attemptGeneration")), newAttempt > oldAttempt,
              let parent = to["parentTaskId"] as? String, parent.hasPrefix("aw_v2_"),
              next.taskId.hasPrefix("\(parent).part."),
              next.taskId.dropFirst(parent.count + 6).range(of: part, options: .regularExpression) != nil,
              let validation = to["sourceValidationRequired"] as? NSNumber,
              CFGetTypeID(validation) == CFBooleanGetTypeID(), !validation.boolValue,
              let previousValidation = from["sourceValidationRequired"] as? NSNumber,
              CFGetTypeID(previousValidation) == CFBooleanGetTypeID(), !previousValidation.boolValue,
              let newClaim = to.removeValue(forKey: "awCapacityClaimId") as? String,
              newClaim.range(of: claim, options: .regularExpression) != nil
        else { return false }
        if let oldClaim = from.removeValue(forKey: "awCapacityClaimId") {
            guard let oldClaim = oldClaim as? String,
                  oldClaim.range(of: claim, options: .regularExpression) != nil, oldClaim != newClaim else { return false }
        }
        // Match all remaining fields (source/admission/assembly), not only an
        // id and attempt counter. Dart separately proves why a generation skip
        // is permitted when no new writer ever started between two pauses.
        guard let oldMetadata = try? JSONSerialization.data(withJSONObject: from, options: [.sortedKeys]),
              let newMetadata = try? JSONSerialization.data(withJSONObject: to, options: [.sortedKeys])
        else { return false }
        return oldMetadata == newMetadata
    }
}
