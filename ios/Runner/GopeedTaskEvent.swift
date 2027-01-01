// Adapted from GopeedLab/gopeed (ui/flutter/ios/Runner/GopeedTaskEvent.swift,
// commit 663a74bfa0395396935bd264b2a0d6861c49db2f).
// Licensed under the GNU General Public License v3.0 (GPLv3).

import Foundation

enum GopeedTaskEventType: Equatable, Sendable {
    case start
    case progress
    case pause
    case done
    case error
    case delete
    case other(String)

    init(rawValue: String) {
        switch rawValue {
        case "task.start":
            self = .start
        case "task.progress":
            self = .progress
        case "task.pause":
            self = .pause
        case "task.done":
            self = .done
        case "task.error":
            self = .error
        case "task.delete":
            self = .delete
        default:
            self = .other(rawValue)
        }
    }
}

struct GopeedTaskEvent: Sendable {
    let type: GopeedTaskEventType
    let taskID: String
    let name: String
    let displayName: String?
    let groupID: String?
    let groupName: String?
    let groupTotal: Int?
    let error: String?

    var displayTitle: String {
        if let displayName, !displayName.isEmpty {
            return displayName
        }
        let cleaned = Self.stripDownloadHashSuffix(name)
        return cleaned.isEmpty ? "Download" : cleaned
    }

    var effectiveGroupTitle: String {
        if let groupName, !groupName.isEmpty {
            return groupName
        }
        return "Chapter"
    }

    private struct Payload: Decodable {
        let type: String
        let taskId: String
        let name: String?
        let displayName: String?
        let groupId: String?
        let groupName: String?
        let groupTotal: Int?
        let error: String?
    }

    private static let hashSuffixRegex = try? NSRegularExpression(
        pattern: "-[0-9a-fA-F]{12}(\\.[^./\\\\]+)?$"
    )

    static func stripDownloadHashSuffix(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let regex = hashSuffixRegex else {
            return trimmed
        }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        let stripped = regex.stringByReplacingMatches(
            in: trimmed,
            options: [],
            range: range,
            withTemplate: "$1"
        )
        return stripped.isEmpty ? trimmed : stripped
    }

    static func decode(
        _ payload: String
    ) -> GopeedTaskEvent? {
        guard
            let data = payload.data(using: .utf8),
            let decoded =
                try? JSONDecoder().decode(
                    Payload.self,
                    from: data
                )
        else {
            return nil
        }

        let trimmedDisplay = decoded.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGroupID = decoded.groupId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGroupName = decoded.groupName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validGroupTotal = (decoded.groupTotal ?? 0) > 0 ? decoded.groupTotal : nil

        return GopeedTaskEvent(
            type:
                GopeedTaskEventType(
                    rawValue: decoded.type
                ),
            taskID: decoded.taskId,
            name: decoded.name ?? "Download",
            displayName: (trimmedDisplay?.isEmpty == false) ? trimmedDisplay : nil,
            groupID: (trimmedGroupID?.isEmpty == false) ? trimmedGroupID : nil,
            groupName: (trimmedGroupName?.isEmpty == false) ? trimmedGroupName : nil,
            groupTotal: validGroupTotal,
            error: decoded.error
        )
    }
}
