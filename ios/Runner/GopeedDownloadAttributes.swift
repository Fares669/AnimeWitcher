// Adapted from GopeedLab/gopeed
// (ui/flutter/ios/Runner/GopeedDownloadAttributes.swift,
// commit 663a74bfa0395396935bd264b2a0d6861c49db2f).
// Licensed under the GNU General Public License v3.0 (GPLv3).

import ActivityKit
import Foundation

@available(iOS 16.2, *)
struct GopeedDownloadAttributes: ActivityAttributes {

    struct ContentState: Codable, Hashable {
        // Real confirmed progress.
        var progress: Double

        var downloaded: Int64
        var total: Int64
        var speed: Int64

        var status: String
        var isGroup: Bool

        // Used by the self-moving estimated progress bar.
        var estimatedStart: Date
        var estimatedEnd: Date
        var usesEstimatedProgress: Bool
    }

    // Static properties.
    var taskId: String
    var fileName: String
    var generation: String
}
