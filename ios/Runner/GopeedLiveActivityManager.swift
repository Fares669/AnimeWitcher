// Adapted from GopeedLab/gopeed
// (ui/flutter/ios/Runner/GopeedLiveActivityManager.swift,
// commit 663a74bfa0395396935bd264b2a0d6861c49db2f).
// Licensed under the GNU General Public License v3.0 (GPLv3).

import ActivityKit
import Foundation
import Libgopeed
import UIKit

@objcMembers
final class GopeedLiveActivityManager: NSObject {

    static let shared = GopeedLiveActivityManager()

    // Gopeed emits progress approximately every 350 ms.
    // There is no reason to hit ActivityKit that frequently.
    private let minimumUpdateInterval: TimeInterval = 2.0
    private let groupDoneGraceInterval: TimeInterval = 2.5
    private let groupErrorGraceInterval: TimeInterval = 1.5
    private let groupPauseGraceInterval: TimeInterval = 0.5

    private let stateLock = NSLock()
    private let groupQueue = DispatchQueue(label: "com.animewitcher.live-activity-groups")

    private var lastUpdateTime: [String: Date] = [:]
    private var suppressedTaskIDs = Set<String>()
    private var taskGenerations: [String: UUID] = [:]
    private var activityCreationInProgress: [String: UUID] = [:]

    // Grouped download state (e.g., manga chapters share ONE Live Activity card).
    private var memberToGroup: [String: String] = [:]
    private var groupActiveMembers: [String: Set<String>] = [:]
    private var groupCompletedMembers: [String: Set<String>] = [:]
    private var groupFailedMembers: [String: Set<String>] = [:]
    private var groupTotals: [String: Int] = [:]
    private var groupNames: [String: String] = [:]
    private var groupCloseWorkItems: [String: DispatchWorkItem] = [:]

    private override init() {
        super.init()
    }

    // MARK: - BGCPT coordination

    func setTaskSuppressed(_ suppressed: Bool, taskID: String) {
        stateLock.lock()
        if suppressed {
            suppressedTaskIDs.insert(taskID)
            taskGenerations.removeValue(forKey: taskID)
            lastUpdateTime.removeValue(forKey: taskID)
        } else {
            suppressedTaskIDs.remove(taskID)
        }
        stateLock.unlock()

        if suppressed {
            groupQueue.async { [weak self] in
                self?.clearGroupState(groupID: taskID)
            }
            guard #available(iOS 16.2, *) else {
                return
            }
            Task { [weak self] in
                guard let self else { return }
                guard self.isTaskSuppressed(taskID) else { return }
                await self.removeAllActivities(
                    taskID: taskID,
                    reason: "suppressed by continued processing"
                )
            }
        }
    }

    private func isTaskSuppressed(_ taskID: String) -> Bool {
        stateLock.lock()
        let suppressed = suppressedTaskIDs.contains(taskID)
        stateLock.unlock()
        return suppressed
    }

    private func startGeneration(taskID: String) -> UUID {
        let generation = UUID()
        stateLock.lock()
        taskGenerations[taskID] = generation
        lastUpdateTime.removeValue(forKey: taskID)
        stateLock.unlock()
        return generation
    }

    private func generationForProgress(taskID: String) -> UUID? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !suppressedTaskIDs.contains(taskID) else {
            return nil
        }
        if let generation = taskGenerations[taskID] {
            return generation
        }
        let generation = UUID()
        taskGenerations[taskID] = generation
        lastUpdateTime.removeValue(forKey: taskID)
        return generation
    }

    @discardableResult
    private func invalidateGeneration(taskID: String) -> UUID? {
        stateLock.lock()
        let generation = taskGenerations.removeValue(forKey: taskID)
        lastUpdateTime.removeValue(forKey: taskID)
        stateLock.unlock()
        return generation
    }

    private func isCurrentGeneration(taskID: String, generation: UUID) -> Bool {
        stateLock.lock()
        let isCurrent = taskGenerations[taskID] == generation
        stateLock.unlock()
        return isCurrent
    }

    private func beginActivityCreation(taskID: String, generation: UUID) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard
            !suppressedTaskIDs.contains(taskID),
            taskGenerations[taskID] == generation
        else {
            return false
        }
        if activityCreationInProgress[taskID] == generation {
            return false
        }
        activityCreationInProgress[taskID] = generation
        return true
    }

    private func endActivityCreation(taskID: String, generation: UUID) {
        stateLock.lock()
        if activityCreationInProgress[taskID] == generation {
            activityCreationInProgress.removeValue(forKey: taskID)
        }
        stateLock.unlock()
    }

    private func shouldHandleProgress(taskID: String, generation: UUID, now: Date, force: Bool) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard
            !suppressedTaskIDs.contains(taskID),
            taskGenerations[taskID] == generation
        else {
            return false
        }
        if !force,
           let previous = lastUpdateTime[taskID],
           now.timeIntervalSince(previous) < minimumUpdateInterval {
            return false
        }
        lastUpdateTime[taskID] = now
        return true
    }

    // MARK: - Group helpers (run on groupQueue)

    private func cancelGroupCloseTimer(groupID: String) {
        groupCloseWorkItems.removeValue(forKey: groupID)?.cancel()
    }

    private func clearGroupState(groupID: String) {
        cancelGroupCloseTimer(groupID: groupID)
        let active = groupActiveMembers.removeValue(forKey: groupID) ?? []
        let completed = groupCompletedMembers.removeValue(forKey: groupID) ?? []
        let failed = groupFailedMembers.removeValue(forKey: groupID) ?? []
        groupTotals.removeValue(forKey: groupID)
        groupNames.removeValue(forKey: groupID)
        for memberID in active.union(completed).union(failed) {
            if memberToGroup[memberID] == groupID {
                memberToGroup.removeValue(forKey: memberID)
            }
        }
        let stale = memberToGroup.filter { $0.value == groupID }
        for (memberID, _) in stale {
            memberToGroup.removeValue(forKey: memberID)
        }
    }

    // MARK: - Gopeed event entry point

    @objc(handleTaskEventPayload:)
    func handleTaskEventPayload(_ payload: String) {
        guard #available(iOS 16.2, *) else {
            return
        }

        guard let event = GopeedTaskEvent.decode(payload) else {
            print("LiveActivity: invalid task event payload")
            return
        }

        if let groupID = event.groupID {
            groupQueue.async { [weak self] in
                self?.handleGroupedTaskEvent(event, groupID: groupID)
            }
            return
        }

        groupQueue.async { [weak self] in
            guard let self else { return }
            if let mappedGroupID = self.memberToGroup[event.taskID] {
                self.handleGroupedTaskEvent(event, groupID: mappedGroupID)
                return
            }
            self.handleSingleTaskEvent(event)
        }
    }

    @available(iOS 16.2, *)
    private func handleSingleTaskEvent(_ event: GopeedTaskEvent) {
        let taskID = event.taskID
        guard !isTaskSuppressed(taskID) else {
            return
        }
        let name = event.displayTitle

        switch event.type {
        case .start:
            let generation = startGeneration(taskID: taskID)
            Task {
                await refreshActivity(
                    taskID: taskID,
                    name: name,
                    generation: generation,
                    allowStart: true
                )
            }

        case .progress:
            guard let generation = generationForProgress(taskID: taskID) else {
                return
            }
            handleProgress(taskID: taskID, name: name, generation: generation)

        case .pause:
            if let generation = invalidateGeneration(taskID: taskID) {
                Task {
                    await removeActivity(taskID: taskID, generation: generation, reason: "paused")
                }
            }

        case .done:
            if let generation = invalidateGeneration(taskID: taskID) {
                Task {
                    await finishActivity(taskID: taskID, generation: generation, isGroup: false)
                }
            }

        case .error:
            let error = event.error ?? "Download failed"
            if let generation = invalidateGeneration(taskID: taskID) {
                Task {
                    await failActivity(taskID: taskID, generation: generation, error: error, isGroup: false)
                }
            }

        case .delete:
            if let generation = invalidateGeneration(taskID: taskID) {
                Task {
                    await removeActivity(taskID: taskID, generation: generation, reason: "removed")
                }
            }

        case .other:
            break
        }
    }

    @available(iOS 16.2, *)
    private func handleGroupedTaskEvent(_ event: GopeedTaskEvent, groupID: String) {
        guard !isTaskSuppressed(groupID) else {
            return
        }
        let memberID = event.taskID
        let title = (event.groupName?.isEmpty == false)
            ? event.effectiveGroupTitle
            : (groupNames[groupID] ?? event.effectiveGroupTitle)
        groupNames[groupID] = title

        if let incomingTotal = event.groupTotal, incomingTotal > 0 {
            let currentTotal = groupTotals[groupID] ?? 0
            if incomingTotal > currentTotal {
                groupTotals[groupID] = incomingTotal
            }
        }

        switch event.type {
        case .start:
            cancelGroupCloseTimer(groupID: groupID)
            memberToGroup[memberID] = groupID
            var active = groupActiveMembers[groupID] ?? []
            active.insert(memberID)
            groupActiveMembers[groupID] = active
            groupFailedMembers[groupID]?.remove(memberID)

            let generation = generationForProgress(taskID: groupID) ?? startGeneration(taskID: groupID)
            pushGroupState(groupID: groupID, name: title, generation: generation, status: "running", force: true)

        case .progress:
            if groupCompletedMembers[groupID]?.contains(memberID) == true {
                return
            }
            cancelGroupCloseTimer(groupID: groupID)
            memberToGroup[memberID] = groupID
            var active = groupActiveMembers[groupID] ?? []
            active.insert(memberID)
            groupActiveMembers[groupID] = active
            guard let generation = generationForProgress(taskID: groupID) else {
                return
            }
            pushGroupState(groupID: groupID, name: title, generation: generation, status: "running", force: false)

        case .done:
            groupActiveMembers[groupID]?.remove(memberID)
            var completed = groupCompletedMembers[groupID] ?? []
            completed.insert(memberID)
            groupCompletedMembers[groupID] = completed
            groupFailedMembers[groupID]?.remove(memberID)
            evaluateGroupCompletion(groupID: groupID, title: title, lastEvent: .done)

        case .error:
            groupActiveMembers[groupID]?.remove(memberID)
            var failed = groupFailedMembers[groupID] ?? []
            failed.insert(memberID)
            groupFailedMembers[groupID] = failed
            evaluateGroupCompletion(groupID: groupID, title: title, lastEvent: .error)

        case .pause:
            groupActiveMembers[groupID]?.remove(memberID)
            evaluateGroupCompletion(groupID: groupID, title: title, lastEvent: .pause)

        case .delete:
            groupActiveMembers[groupID]?.remove(memberID)
            evaluateGroupCompletion(groupID: groupID, title: title, lastEvent: .delete)

        case .other:
            break
        }
    }

    @available(iOS 16.2, *)
    private func pushGroupState(groupID: String, name: String, generation: UUID, status: String, force: Bool) {
        let now = Date()
        guard shouldHandleProgress(taskID: groupID, generation: generation, now: now, force: force) else {
            return
        }
        let completed = groupCompletedMembers[groupID]?.count ?? 0
        let failed = groupFailedMembers[groupID]?.count ?? 0
        let active = groupActiveMembers[groupID]?.count ?? 0
        let total = max(groupTotals[groupID] ?? 0, completed + failed + active, 1)
        let finished = min(completed + failed, total)
        let progress = min(max(Double(finished) / Double(total), 0), 1)
        let state = GopeedDownloadAttributes.ContentState(
            progress: progress,
            downloaded: Int64(finished),
            total: Int64(total),
            speed: 0,
            status: status,
            isGroup: true,
            estimatedStart: now,
            estimatedEnd: now.addingTimeInterval(1),
            usesEstimatedProgress: false
        )
        Task {
            await applyActivityState(
                taskID: groupID,
                name: name,
                generation: generation,
                state: state,
                allowStart: status == "running"
            )
        }
    }

    @available(iOS 16.2, *)
    private func evaluateGroupCompletion(groupID: String, title: String, lastEvent: GopeedTaskEventType) {
        if let generation = generationForProgress(taskID: groupID) {
            pushGroupState(groupID: groupID, name: title, generation: generation, status: "running", force: true)
        }

        let completedCount = groupCompletedMembers[groupID]?.count ?? 0
        let failedCount = groupFailedMembers[groupID]?.count ?? 0
        let activeCount = groupActiveMembers[groupID]?.count ?? 0
        let total = groupTotals[groupID] ?? 0

        if total > 0 && completedCount + failedCount >= total && activeCount == 0 {
            let success = failedCount == 0
            finishGroup(groupID: groupID, success: success, error: success ? nil : "Download failed", removeOnly: false)
            return
        }

        guard activeCount == 0 else { return }

        cancelGroupCloseTimer(groupID: groupID)
        let delay: TimeInterval
        switch lastEvent {
        case .done:
            delay = groupDoneGraceInterval
        case .error:
            delay = groupErrorGraceInterval
        default:
            delay = groupPauseGraceInterval
        }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.groupCloseWorkItems.removeValue(forKey: groupID)
            guard self.groupActiveMembers[groupID]?.isEmpty ?? true else { return }
            switch lastEvent {
            case .done:
                let ok = (self.groupFailedMembers[groupID]?.isEmpty ?? true)
                self.finishGroup(groupID: groupID, success: ok, error: ok ? nil : "Download failed", removeOnly: false)
            case .error:
                self.finishGroup(groupID: groupID, success: false, error: "Download failed", removeOnly: false)
            default:
                self.finishGroup(groupID: groupID, success: true, error: nil, removeOnly: true)
            }
        }
        groupCloseWorkItems[groupID] = workItem
        groupQueue.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    @available(iOS 16.2, *)
    private func finishGroup(groupID: String, success: Bool, error: String?, removeOnly: Bool) {
        clearGroupState(groupID: groupID)
        guard let generation = invalidateGeneration(taskID: groupID) else { return }
        Task {
            if removeOnly {
                await removeActivity(taskID: groupID, generation: generation, reason: "paused")
            } else if success {
                await finishActivity(taskID: groupID, generation: generation, isGroup: true)
            } else {
                await failActivity(taskID: groupID, generation: generation, error: error ?? "Download failed", isGroup: true)
            }
        }
    }

    // MARK: - Progress throttling

    @available(iOS 16.2, *)
    private func handleProgress(taskID: String, name: String, generation: UUID) {
        guard shouldHandleProgress(taskID: taskID, generation: generation, now: Date(), force: false) else {
            return
        }
        Task {
            await refreshActivity(
                taskID: taskID,
                name: name,
                generation: generation,
                allowStart: true
            )
        }
    }

    // MARK: - Async Gopeed invocation

    private func invokeGopeed(
        method: String,
        path: String,
        query: String = "",
        body: String = ""
    ) async -> String? {
        await withCheckedContinuation { continuation in
            GopeedInvokeAsyncNative(method, path, query, body) { success, payload in
                continuation.resume(returning: success ? payload : nil)
            }
        }
    }

    // MARK: - Gopeed runtime status

    private struct RuntimeStatus {
        let status: String
        let downloaded: Int64
        let total: Int64
        let speed: Int64
    }

    private func getRuntimeStatus(taskID: String) async -> RuntimeStatus? {
        guard let response = await invokeGopeed(method: "GET", path: "/api/v1/tasks/\(taskID)/status") else {
            print("LiveActivity: status request failed for \(taskID)")
            return nil
        }
        guard
            let data = response.data(using: .utf8),
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let code = (root["code"] as? NSNumber)?.intValue,
            code == 0,
            let body = root["data"] as? [String: Any]
        else {
            return nil
        }
        return RuntimeStatus(
            status: body["status"] as? String ?? "",
            downloaded: (body["downloaded"] as? NSNumber)?.int64Value ?? 0,
            total: (body["total"] as? NSNumber)?.int64Value ?? 0,
            speed: (body["speed"] as? NSNumber)?.int64Value ?? 0
        )
    }

    // MARK: - Build Live Activity state

    @available(iOS 16.2, *)
    private func makeState(from runtime: RuntimeStatus) -> GopeedDownloadAttributes.ContentState {
        let now = Date()
        let total = max(runtime.total, 0)
        let downloaded = total > 0 ? min(max(runtime.downloaded, 0), total) : max(runtime.downloaded, 0)
        let progress = total > 0 ? min(max(Double(downloaded) / Double(total), 0), 1) : 0

        guard
            runtime.status == "running",
            total > 0,
            runtime.speed > 0,
            downloaded < total,
            progress > 0,
            progress < 1
        else {
            return GopeedDownloadAttributes.ContentState(
                progress: progress,
                downloaded: downloaded,
                total: total,
                speed: runtime.speed,
                status: runtime.status,
                isGroup: false,
                estimatedStart: now,
                estimatedEnd: now.addingTimeInterval(1),
                usesEstimatedProgress: false
            )
        }

        let remainingBytes = Double(total - downloaded)
        let remainingSeconds = min(max(remainingBytes / Double(runtime.speed), 1), 86_400)
        let remainingFraction = max(1.0 - progress, 0.001)
        let estimatedTotalDuration = remainingSeconds / remainingFraction
        let elapsedEstimate = estimatedTotalDuration * progress
        let estimatedStart = now.addingTimeInterval(-elapsedEstimate)
        let estimatedEnd = now.addingTimeInterval(remainingSeconds)

        return GopeedDownloadAttributes.ContentState(
            progress: progress,
            downloaded: downloaded,
            total: total,
            speed: runtime.speed,
            status: runtime.status,
            isGroup: false,
            estimatedStart: estimatedStart,
            estimatedEnd: estimatedEnd,
            usesEstimatedProgress: true
        )
    }

    // MARK: - Find existing Activity

    @available(iOS 16.2, *)
    private func findActivities(taskID: String) -> [Activity<GopeedDownloadAttributes>] {
        Activity<GopeedDownloadAttributes>.activities.filter { $0.attributes.taskId == taskID }
    }

    @available(iOS 16.2, *)
    private func findActivities(taskID: String, generation: UUID) -> [Activity<GopeedDownloadAttributes>] {
        let generationID = generation.uuidString
        return findActivities(taskID: taskID).filter { $0.attributes.generation == generationID }
    }

    @available(iOS 16.2, *)
    private func collapseDuplicateActivities(
        _ activities: [Activity<GopeedDownloadAttributes>],
        content: ActivityContent<GopeedDownloadAttributes.ContentState>
    ) async {
        guard let primary = activities.first else { return }
        await primary.update(content)
        if activities.count > 1 {
            for duplicate in activities.dropFirst() {
                await duplicate.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    @available(iOS 16.2, *)
    private func removeStaleActivities(taskID: String, keeping generation: UUID) async {
        let generationID = generation.uuidString
        let stale = findActivities(taskID: taskID).filter { $0.attributes.generation != generationID }
        for activity in stale {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    // MARK: - Start / update Activity

    @available(iOS 16.2, *)
    private func refreshActivity(
        taskID: String,
        name: String,
        generation: UUID,
        allowStart: Bool
    ) async {
        guard !isTaskSuppressed(taskID), isCurrentGeneration(taskID: taskID, generation: generation) else {
            return
        }
        guard let runtime = await getRuntimeStatus(taskID: taskID) else {
            return
        }
        let state = makeState(from: runtime)
        await applyActivityState(
            taskID: taskID,
            name: name,
            generation: generation,
            state: state,
            allowStart: allowStart && runtime.status == "running"
        )
    }

    @available(iOS 16.2, *)
    private func applyActivityState(
        taskID: String,
        name: String,
        generation: UUID,
        state: GopeedDownloadAttributes.ContentState,
        allowStart: Bool
    ) async {
        guard !isTaskSuppressed(taskID), isCurrentGeneration(taskID: taskID, generation: generation) else {
            return
        }

        let content = ActivityContent(state: state, staleDate: nil)
        let existing = findActivities(taskID: taskID, generation: generation)
        if !existing.isEmpty {
            await collapseDuplicateActivities(existing, content: content)
            return
        }

        guard allowStart, ActivityAuthorizationInfo().areActivitiesEnabled else {
            return
        }

        let appIsActive = await MainActor.run {
            UIApplication.shared.applicationState == .active
        }
        guard appIsActive, !isTaskSuppressed(taskID), isCurrentGeneration(taskID: taskID, generation: generation) else {
            return
        }

        guard beginActivityCreation(taskID: taskID, generation: generation) else {
            return
        }
        defer {
            endActivityCreation(taskID: taskID, generation: generation)
        }

        guard !isTaskSuppressed(taskID), isCurrentGeneration(taskID: taskID, generation: generation) else {
            return
        }

        await removeStaleActivities(taskID: taskID, keeping: generation)

        guard !isTaskSuppressed(taskID), isCurrentGeneration(taskID: taskID, generation: generation) else {
            return
        }

        let recheck = findActivities(taskID: taskID, generation: generation)
        if !recheck.isEmpty {
            await collapseDuplicateActivities(recheck, content: content)
            return
        }

        let attributes = GopeedDownloadAttributes(
            taskId: taskID,
            fileName: name,
            generation: generation.uuidString
        )

        do {
            let activity = try Activity.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            if isTaskSuppressed(taskID) || !isCurrentGeneration(taskID: taskID, generation: generation) {
                await activity.end(nil, dismissalPolicy: .immediate)
                return
            }
            print("LiveActivity: started", activity.id, taskID)
        } catch {
            print("LiveActivity: start failed:", error)
        }
    }

    // MARK: - Complete / Fail / Remove Activity

    @available(iOS 16.2, *)
    private func finishActivity(taskID: String, generation: UUID, isGroup: Bool) async {
        let activities = findActivities(taskID: taskID, generation: generation)
        guard !activities.isEmpty else { return }
        let now = Date()
        for activity in activities {
            let oldState = activity.content.state
            let finalTotal = max(oldState.total, oldState.downloaded)
            let finalState = GopeedDownloadAttributes.ContentState(
                progress: 1.0,
                downloaded: finalTotal,
                total: finalTotal,
                speed: 0,
                status: "done",
                isGroup: isGroup || oldState.isGroup,
                estimatedStart: now,
                estimatedEnd: now.addingTimeInterval(1),
                usesEstimatedProgress: false
            )
            let finalContent = ActivityContent(state: finalState, staleDate: nil)
            await activity.end(finalContent, dismissalPolicy: .after(Date().addingTimeInterval(15)))
        }
    }

    @available(iOS 16.2, *)
    private func failActivity(taskID: String, generation: UUID, error: String, isGroup: Bool) async {
        let activities = findActivities(taskID: taskID, generation: generation)
        guard !activities.isEmpty else { return }
        let now = Date()
        for activity in activities {
            let old = activity.content.state
            let failedState = GopeedDownloadAttributes.ContentState(
                progress: old.progress,
                downloaded: old.downloaded,
                total: old.total,
                speed: 0,
                status: "error",
                isGroup: isGroup || old.isGroup,
                estimatedStart: now,
                estimatedEnd: now.addingTimeInterval(1),
                usesEstimatedProgress: false
            )
            let content = ActivityContent(state: failedState, staleDate: nil)
            await activity.end(content, dismissalPolicy: .after(Date().addingTimeInterval(30)))
        }
        print("LiveActivity: task failed:", taskID, error)
    }

    @available(iOS 16.2, *)
    private func removeActivity(taskID: String, generation: UUID, reason: String) async {
        let activities = findActivities(taskID: taskID, generation: generation)
        for activity in activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        if !activities.isEmpty {
            print("LiveActivity:", reason, taskID, "count:", activities.count)
        }
    }

    @available(iOS 16.2, *)
    private func removeAllActivities(taskID: String, reason: String) async {
        let activities = findActivities(taskID: taskID)
        for activity in activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        if !activities.isEmpty {
            print("LiveActivity:", reason, taskID, "count:", activities.count)
        }
    }
}
