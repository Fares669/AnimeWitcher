// Adapted from GopeedLab/gopeed
// (ui/flutter/ios/Runner/GopeedContinuedProcessingManager.swift,
// commit 663a74bfa0395396935bd264b2a0d6861c49db2f).
// Licensed under the GNU General Public License v3.0 (GPLv3).

import BackgroundTasks
import Foundation
import UIKit

@available(iOS 26.0, *)
@objcMembers
final class GopeedContinuedProcessingManager: NSObject {

    static let shared = GopeedContinuedProcessingManager()

    // MARK: - Worker / state synchronization

    private let workerQueue = DispatchQueue(
        label: "com.animewitcher.continued-processing",
        qos: .userInitiated
    )

    private let stateLock = NSLock()
    private var enabledSnapshot = false
    private var handledTaskIDs = Set<String>()
    private var handledMemberIDs = Set<String>()

    // MARK: - BGCPT state

    private var pendingTaskIDs = Set<String>()
    private var foregroundStartTokens: [String: UUID] = [:]
    private struct ExpiringTaskState {
        let identifier: String
        let generation: UUID
        var pendingMemberIDs: Set<String>
    }

    private var expiringTasks: [String: ExpiringTaskState] = [:]
    private var taskGenerations: [String: UUID] = [:]
    private var progressRecoveryTokens: [String: UUID] = [:]

    private var activeTasks: [String: BGContinuedProcessingTask] = [:]
    private var taskIdentifiers: [String: String] = [:]
    private var taskNames: [String: String] = [:]
    private var lastProgressUpdate: [String: Date] = [:]
    private var lastTitleUpdate: [String: Date] = [:]

    // Grouped download state (e.g., manga chapters share ONE Live Activity card).
    private var memberToGroup: [String: String] = [:]
    private var groupActiveMembers: [String: Set<String>] = [:]
    private var groupCompletedMembers: [String: Set<String>] = [:]
    private var groupFailedMembers: [String: Set<String>] = [:]
    private var groupTotals: [String: Int] = [:]
    private var groupCloseWorkItems: [String: DispatchWorkItem] = [:]

    private let minimumProgressUpdateInterval: TimeInterval = 1.0
    private let minimumTitleUpdateInterval: TimeInterval = 1.0
    private let groupDoneGraceInterval: TimeInterval = 2.5
    private let groupErrorGraceInterval: TimeInterval = 1.5
    private let groupPauseGraceInterval: TimeInterval = 0.5

    private override init() {
        super.init()
    }

    // MARK: - Synchronization helpers

    private func currentEnabledSnapshot() -> Bool {
        stateLock.lock()
        let value = enabledSnapshot
        stateLock.unlock()
        return value
    }

    private func setEnabledSnapshot(_ enabled: Bool) {
        stateLock.lock()
        enabledSnapshot = enabled
        stateLock.unlock()
    }

    private func setHandledSnapshot(taskID: String, handled: Bool) {
        stateLock.lock()
        if handled {
            handledTaskIDs.insert(taskID)
        } else {
            handledTaskIDs.remove(taskID)
        }
        stateLock.unlock()
    }

    private func setMemberOwnership(memberID: String, handled: Bool) {
        stateLock.lock()
        if handled {
            handledMemberIDs.insert(memberID)
        } else {
            handledMemberIDs.remove(memberID)
        }
        stateLock.unlock()
    }

    private func handledTaskIDsSnapshot() -> [String] {
        stateLock.lock()
        let ids = Array(handledTaskIDs.union(handledMemberIDs))
        stateLock.unlock()
        return ids
    }

    private func setTaskOwnership(taskID: String, handled: Bool) {
        setHandledSnapshot(taskID: taskID, handled: handled)
        GopeedLiveActivityManager.shared.setTaskSuppressed(handled, taskID: taskID)
    }

    private func cancelGroupCloseTimer(groupID: String) {
        groupCloseWorkItems.removeValue(forKey: groupID)?.cancel()
    }

    private func clearGroupState(groupID: String) {
        cancelGroupCloseTimer(groupID: groupID)
        let active = groupActiveMembers.removeValue(forKey: groupID) ?? []
        let completed = groupCompletedMembers.removeValue(forKey: groupID) ?? []
        let failed = groupFailedMembers.removeValue(forKey: groupID) ?? []
        groupTotals.removeValue(forKey: groupID)

        let knownMembers = active.union(completed).union(failed)
        for memberID in knownMembers {
            if memberToGroup[memberID] == groupID {
                memberToGroup.removeValue(forKey: memberID)
            }
            setMemberOwnership(memberID: memberID, handled: false)
        }

        let staleEntries = memberToGroup.filter { $0.value == groupID }
        for (memberID, _) in staleEntries {
            memberToGroup.removeValue(forKey: memberID)
            setMemberOwnership(memberID: memberID, handled: false)
        }
    }

    // MARK: - Setting

    func setEnabled(_ enabled: Bool, completion: @escaping (Bool) -> Void) {
        workerQueue.async { [weak self] in
            guard let self else {
                DispatchQueue.main.async {
                    completion(false)
                }
                return
            }

            self.setEnabledSnapshot(enabled)

            if !enabled {
                self.stopAllContinuedTasks()
            }

            print("ContinuedProcessing: enabled =", enabled)

            DispatchQueue.main.async {
                completion(true)
            }
        }
    }

    // MARK: - Event entry point

    @objc(handleTaskEventPayload:)
    func handleTaskEventPayload(_ payload: String) {
        guard currentEnabledSnapshot() else {
            return
        }

        // Reuse the immutable decoded event when the worker drains the queue.
        // Start ownership still has to be established synchronously.
        let event = GopeedTaskEvent.decode(payload)
        if let event, event.type == .start {
            let cardKey = event.groupID ?? event.taskID
            setTaskOwnership(taskID: cardKey, handled: true)
            if event.groupID != nil {
                setMemberOwnership(memberID: event.taskID, handled: true)
            }
        }

        // IMPORTANT: asynchronous, so Gopeed's event thread is never blocked
        // by BGCPT bookkeeping.
        workerQueue.async { [weak self] in
            self?.handleTaskEventPayloadOnWorker(event)
        }
    }

    private func handleTaskEventPayloadOnWorker(_ event: GopeedTaskEvent?) {
        guard currentEnabledSnapshot() else {
            return
        }

        guard let event else {
            print("ContinuedProcessing: invalid event")
            return
        }

        if let groupID = event.groupID {
            handleGroupedTaskEvent(event, groupID: groupID)
            return
        }
        if let mappedGroupID = memberToGroup[event.taskID] {
            handleGroupedTaskEvent(event, groupID: mappedGroupID)
            return
        }

        let taskID = event.taskID
        let title = event.displayTitle

        switch event.type {
        case .start:
            progressRecoveryTokens.removeValue(forKey: taskID)
            beginTask(taskID: taskID, name: title)

        case .progress:
            if let generation = taskGenerations[taskID] {
                updateProgress(taskID: taskID, generation: generation, force: false)
            } else {
                recoverTaskFromProgress(taskID: taskID, name: title)
            }

        case .pause:
            if let expiring = expiringTasks[taskID] {
                finishExpirationCleanup(
                    taskID: taskID,
                    memberID: taskID,
                    identifier: expiring.identifier,
                    generation: expiring.generation
                )
            } else {
                finishTask(taskID: taskID, success: true, finalSubtitle: "Paused")
            }

        case .done:
            finishTask(taskID: taskID, success: true, finalSubtitle: "Download complete")

        case .error:
            finishTask(taskID: taskID, success: false, finalSubtitle: "Download failed")

        case .delete:
            finishTask(taskID: taskID, success: true, finalSubtitle: "Download removed")

        case .other:
            break
        }
    }

    private func handleGroupedTaskEvent(_ event: GopeedTaskEvent, groupID: String) {
        let memberID = event.taskID
        let title = (event.groupName?.isEmpty == false)
            ? event.effectiveGroupTitle
            : (taskNames[groupID] ?? event.effectiveGroupTitle)

        if let incomingTotal = event.groupTotal, incomingTotal > 0 {
            let currentTotal = groupTotals[groupID] ?? 0
            if incomingTotal > currentTotal {
                groupTotals[groupID] = incomingTotal
            }
        }

        switch event.type {
        case .start:
            cancelGroupCloseTimer(groupID: groupID)
            progressRecoveryTokens.removeValue(forKey: groupID)
            memberToGroup[memberID] = groupID
            var active = groupActiveMembers[groupID] ?? []
            active.insert(memberID)
            groupActiveMembers[groupID] = active
            groupFailedMembers[groupID]?.remove(memberID)
            setMemberOwnership(memberID: memberID, handled: true)
            setTaskOwnership(taskID: groupID, handled: true)
            taskNames[groupID] = title

            if taskGenerations[groupID] == nil {
                beginTask(taskID: groupID, name: title)
            } else if let generation = taskGenerations[groupID] {
                updateGroupProgress(groupID: groupID, generation: generation, force: true)
            }

        case .progress:
            if groupCompletedMembers[groupID]?.contains(memberID) == true {
                return
            }
            cancelGroupCloseTimer(groupID: groupID)
            memberToGroup[memberID] = groupID
            var active = groupActiveMembers[groupID] ?? []
            active.insert(memberID)
            groupActiveMembers[groupID] = active
            setMemberOwnership(memberID: memberID, handled: true)
            taskNames[groupID] = title

            if let generation = taskGenerations[groupID] {
                updateGroupProgress(groupID: groupID, generation: generation, force: false)
            } else if expiringTasks[groupID] == nil {
                recoverTaskFromProgress(taskID: groupID, name: title, probeTaskID: memberID)
            }

        case .done:
            groupActiveMembers[groupID]?.remove(memberID)
            var completed = groupCompletedMembers[groupID] ?? []
            completed.insert(memberID)
            groupCompletedMembers[groupID] = completed
            groupFailedMembers[groupID]?.remove(memberID)
            setMemberOwnership(memberID: memberID, handled: false)
            evaluateGroupCompletion(groupID: groupID, lastEvent: .done)

        case .error:
            groupActiveMembers[groupID]?.remove(memberID)
            var failed = groupFailedMembers[groupID] ?? []
            failed.insert(memberID)
            groupFailedMembers[groupID] = failed
            setMemberOwnership(memberID: memberID, handled: false)
            evaluateGroupCompletion(groupID: groupID, lastEvent: .error)

        case .pause:
            groupActiveMembers[groupID]?.remove(memberID)
            setMemberOwnership(memberID: memberID, handled: false)
            if let expiring = expiringTasks[groupID] {
                finishExpirationCleanup(
                    taskID: groupID,
                    memberID: memberID,
                    identifier: expiring.identifier,
                    generation: expiring.generation
                )
            } else {
                evaluateGroupCompletion(groupID: groupID, lastEvent: .pause)
            }

        case .delete:
            groupActiveMembers[groupID]?.remove(memberID)
            setMemberOwnership(memberID: memberID, handled: false)
            evaluateGroupCompletion(groupID: groupID, lastEvent: .delete)

        case .other:
            break
        }
    }

    private func evaluateGroupCompletion(groupID: String, lastEvent: GopeedTaskEventType) {
        if let generation = taskGenerations[groupID] {
            updateGroupProgress(groupID: groupID, generation: generation, force: true)
        }

        let completedCount = groupCompletedMembers[groupID]?.count ?? 0
        let failedCount = groupFailedMembers[groupID]?.count ?? 0
        let activeCount = groupActiveMembers[groupID]?.count ?? 0
        let total = groupTotals[groupID] ?? 0

        if total > 0 && completedCount + failedCount >= total && activeCount == 0 {
            let success = failedCount == 0
            let subtitle = success ? "Download complete" : "Download failed"
            finishTask(taskID: groupID, success: success, finalSubtitle: subtitle)
            return
        }

        guard activeCount == 0 else {
            return
        }

        cancelGroupCloseTimer(groupID: groupID)
        let delay: TimeInterval
        let success: Bool
        let subtitle: String
        switch lastEvent {
        case .done:
            delay = groupDoneGraceInterval
            success = failedCount == 0
            subtitle = success ? "Download complete" : "Download failed"
        case .error:
            delay = groupErrorGraceInterval
            success = false
            subtitle = "Download failed"
        case .delete:
            delay = groupPauseGraceInterval
            success = true
            subtitle = "Download removed"
        default:
            delay = groupPauseGraceInterval
            success = true
            subtitle = "Paused"
        }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.groupCloseWorkItems.removeValue(forKey: groupID)
            guard (self.groupActiveMembers[groupID]?.isEmpty ?? true) else {
                return
            }
            self.finishTask(taskID: groupID, success: success, finalSubtitle: subtitle)
        }
        groupCloseWorkItems[groupID] = workItem
        workerQueue.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    // MARK: - Recover active task after setting changes

    private func recoverTaskFromProgress(taskID: String, name: String, probeTaskID: String? = nil) {
        guard
            currentEnabledSnapshot(),
            taskGenerations[taskID] == nil,
            !pendingTaskIDs.contains(taskID),
            activeTasks[taskID] == nil,
            expiringTasks[taskID] == nil,
            foregroundStartTokens[taskID] == nil,
            progressRecoveryTokens[taskID] == nil
        else {
            return
        }

        let recoveryToken = UUID()
        progressRecoveryTokens[taskID] = recoveryToken

        getRuntimeStatus(taskID: probeTaskID ?? taskID) { [weak self] runtime in
            guard
                let self,
                self.progressRecoveryTokens[taskID] == recoveryToken
            else {
                return
            }

            // The status request has completed. Remove the token so another
            // progress event may retry if recovery is still necessary.
            self.progressRecoveryTokens.removeValue(forKey: taskID)

            guard
                self.currentEnabledSnapshot(),
                let runtime,
                runtime.status == "running",
                self.taskGenerations[taskID] == nil,
                !self.pendingTaskIDs.contains(taskID),
                self.activeTasks[taskID] == nil,
                self.expiringTasks[taskID] == nil
            else {
                return
            }

            print("ContinuedProcessing: recovering active task:", taskID)
            self.beginTask(taskID: taskID, name: name)
        }
    }

    // MARK: - Ownership inspection

    @objc(isHandlingTaskId:)
    func isHandlingTaskId(_ taskID: String) -> Bool {
        // Do not wait for workerQueue here. Callers may query this on frequent
        // progress events.
        stateLock.lock()
        let handled = handledTaskIDs.contains(taskID) || handledMemberIDs.contains(taskID)
        stateLock.unlock()
        return handled
    }

    // MARK: - Start BGCPT

    private func beginTask(taskID: String, name: String) {
        guard currentEnabledSnapshot() else {
            setTaskOwnership(taskID: taskID, handled: false)
            return
        }

        guard
            !pendingTaskIDs.contains(taskID),
            activeTasks[taskID] == nil,
            foregroundStartTokens[taskID] == nil
        else {
            setTaskOwnership(taskID: taskID, handled: true)
            return
        }

        // BGCPT must originate from a foreground user action. Never
        // synchronously hop from workerQueue to the main queue: doing so can
        // deadlock if the main thread is waiting on work that eventually needs
        // workerQueue.
        let foregroundToken = UUID()
        foregroundStartTokens[taskID] = foregroundToken

        DispatchQueue.main.async { [weak self] in
            let appIsActive = UIApplication.shared.applicationState == .active
            guard let self else {
                return
            }
            self.workerQueue.async {
                self.continueBeginTaskAfterForegroundCheck(
                    taskID: taskID,
                    name: name,
                    foregroundToken: foregroundToken,
                    appIsActive: appIsActive
                )
            }
        }
    }

    private func continueBeginTaskAfterForegroundCheck(
        taskID: String,
        name: String,
        foregroundToken: UUID,
        appIsActive: Bool
    ) {
        guard foregroundStartTokens[taskID] == foregroundToken else {
            return
        }

        foregroundStartTokens.removeValue(forKey: taskID)

        guard currentEnabledSnapshot() else {
            setTaskOwnership(taskID: taskID, handled: false)
            return
        }

        guard appIsActive else {
            print("ContinuedProcessing: ignored non-foreground start", taskID)
            setTaskOwnership(taskID: taskID, handled: false)
            return
        }

        // Re-check after the asynchronous main-thread hop. A terminal event,
        // disable, or another valid start may have changed the lifecycle while
        // the foreground state was being read.
        guard
            !pendingTaskIDs.contains(taskID),
            activeTasks[taskID] == nil
        else {
            setTaskOwnership(taskID: taskID, handled: true)
            return
        }

        let generation = UUID()
        taskGenerations[taskID] = generation

        let identifier = makeIdentifier(taskID: taskID, generation: generation)
        taskIdentifiers[taskID] = identifier
        taskNames[taskID] = name

        let registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier,
            using: nil
        ) { [weak self] task in
            guard
                let self,
                let continuedTask = task as? BGContinuedProcessingTask
            else {
                task.setTaskCompleted(success: false)
                return
            }

            self.workerQueue.async {
                self.activateTask(
                    continuedTask,
                    taskID: taskID,
                    name: name,
                    identifier: identifier,
                    generation: generation
                )
            }
        }

        guard registered else {
            print("ContinuedProcessing: registration failed:", identifier)
            if taskGenerations[taskID] == generation {
                taskGenerations.removeValue(forKey: taskID)
                taskIdentifiers.removeValue(forKey: taskID)
                taskNames.removeValue(forKey: taskID)
                setTaskOwnership(taskID: taskID, handled: false)
            }
            return
        }

        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier,
            title: name,
            subtitle: "Preparing download…"
        )
        request.strategy = .fail

        pendingTaskIDs.insert(taskID)
        setTaskOwnership(taskID: taskID, handled: true)

        do {
            try BGTaskScheduler.shared.submit(request)
            print("ContinuedProcessing: submitted:", identifier)
        } catch {
            if taskGenerations[taskID] == generation {
                pendingTaskIDs.remove(taskID)
                taskGenerations.removeValue(forKey: taskID)
                if taskIdentifiers[taskID] == identifier {
                    taskIdentifiers.removeValue(forKey: taskID)
                }
                taskNames.removeValue(forKey: taskID)
                setTaskOwnership(taskID: taskID, handled: false)
            }
            print("ContinuedProcessing: submission failed:", error)
        }
    }

    // MARK: - System launched task

    private func activateTask(
        _ task: BGContinuedProcessingTask,
        taskID: String,
        name: String,
        identifier: String,
        generation: UUID
    ) {
        guard
            currentEnabledSnapshot(),
            taskGenerations[taskID] == generation,
            pendingTaskIDs.contains(taskID),
            taskIdentifiers[taskID] == identifier
        else {
            task.setTaskCompleted(success: false)
            return
        }

        pendingTaskIDs.remove(taskID)
        activeTasks[taskID] = task
        taskNames[taskID] = name
        setTaskOwnership(taskID: taskID, handled: true)

        task.progress.totalUnitCount = 100
        task.progress.completedUnitCount = 0

        task.expirationHandler = { [weak self, weak task] in
            guard let self, let task else {
                return
            }
            self.workerQueue.async {
                self.handleExpiration(
                    task,
                    taskID: taskID,
                    identifier: identifier,
                    generation: generation
                )
            }
        }

        print("ContinuedProcessing: started:", taskID)
        if groupActiveMembers[taskID] != nil || groupTotals[taskID] != nil {
            updateGroupProgress(groupID: taskID, generation: generation, force: true)
        } else {
            updateProgress(taskID: taskID, generation: generation, force: true)
        }
    }

    // MARK: - Async Gopeed invocation

    private func invokeGopeed(
        method: String,
        path: String,
        query: String = "",
        body: String = "",
        completion: @escaping (String?) -> Void
    ) {
        GopeedInvokeAsyncNative(method, path, query, body) { [weak self] success, payload in
            guard let self else {
                return
            }
            self.workerQueue.async {
                completion(success ? payload : nil)
            }
        }
    }

    // MARK: - Progress

    private struct RuntimeStatus {
        let status: String
        let downloaded: Int64
        let total: Int64
        let speed: Int64
    }

    private func getRuntimeStatus(
        taskID: String,
        completion: @escaping (RuntimeStatus?) -> Void
    ) {
        invokeGopeed(method: "GET", path: "/api/v1/tasks/\(taskID)/status") { response in
            guard
                let response,
                let data = response.data(using: .utf8),
                let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let code = (root["code"] as? NSNumber)?.intValue,
                code == 0,
                let body = root["data"] as? [String: Any]
            else {
                completion(nil)
                return
            }

            completion(
                RuntimeStatus(
                    status: body["status"] as? String ?? "",
                    downloaded: (body["downloaded"] as? NSNumber)?.int64Value ?? 0,
                    total: (body["total"] as? NSNumber)?.int64Value ?? 0,
                    speed: (body["speed"] as? NSNumber)?.int64Value ?? 0
                )
            )
        }
    }

    private func updateProgress(taskID: String, generation: UUID, force: Bool) {
        guard
            taskGenerations[taskID] == generation,
            activeTasks[taskID] != nil
        else {
            return
        }

        let requestTime = Date()
        if !force,
           let previous = lastProgressUpdate[taskID],
           requestTime.timeIntervalSince(previous) < minimumProgressUpdateInterval {
            return
        }

        // Mark before starting the async request so frequent task.progress
        // events cannot create overlapping status requests.
        lastProgressUpdate[taskID] = requestTime

        getRuntimeStatus(taskID: taskID) { [weak self] runtime in
            guard
                let self,
                let runtime,
                self.taskGenerations[taskID] == generation,
                let task = self.activeTasks[taskID]
            else {
                return
            }

            let now = Date()
            let shouldUpdateTitle: Bool
            if force {
                shouldUpdateTitle = true
            } else if let previous = self.lastTitleUpdate[taskID] {
                shouldUpdateTitle = now.timeIntervalSince(previous) >= self.minimumTitleUpdateInterval
            } else {
                shouldUpdateTitle = true
            }

            let downloaded = max(runtime.downloaded, 0)
            let name = self.taskNames[taskID] ?? "Download"

            if runtime.total > 0 {
                let total = max(runtime.total, 1)
                let completed = min(downloaded, total)
                task.progress.totalUnitCount = total
                task.progress.completedUnitCount = completed

                if shouldUpdateTitle {
                    let percent = Int((Double(completed) / Double(total) * 100.0).rounded())
                    var subtitle =
                        "\(percent)% • \(self.formatBytes(completed)) / \(self.formatBytes(total))"
                    if runtime.speed > 0 {
                        subtitle += " • \(self.formatBytes(runtime.speed))/s"
                    }
                    task.updateTitle(name, subtitle: subtitle)
                    self.lastTitleUpdate[taskID] = now
                }
            } else {
                task.progress.totalUnitCount = 100
                task.progress.completedUnitCount = 0

                if shouldUpdateTitle {
                    var subtitle = self.formatBytes(downloaded)
                    if runtime.speed > 0 {
                        subtitle += " • \(self.formatBytes(runtime.speed))/s"
                    }
                    task.updateTitle(name, subtitle: subtitle)
                    self.lastTitleUpdate[taskID] = now
                }
            }
        }
    }

    private func updateGroupProgress(groupID: String, generation: UUID, force: Bool) {
        guard
            taskGenerations[groupID] == generation,
            let task = activeTasks[groupID]
        else {
            return
        }

        let now = Date()
        if !force,
           let previous = lastTitleUpdate[groupID],
           now.timeIntervalSince(previous) < minimumTitleUpdateInterval {
            return
        }

        let completed = groupCompletedMembers[groupID]?.count ?? 0
        let failed = groupFailedMembers[groupID]?.count ?? 0
        let active = groupActiveMembers[groupID]?.count ?? 0
        let total = max(groupTotals[groupID] ?? 0, completed + failed + active, 1)
        let finished = min(completed + failed, total)

        task.progress.totalUnitCount = Int64(total)
        task.progress.completedUnitCount = Int64(finished)

        let percent = Int((Double(finished) / Double(total) * 100.0).rounded())
        let subtitle = "\(percent)% • \(finished) / \(total) pages"
        task.updateTitle(taskNames[groupID] ?? "Chapter", subtitle: subtitle)
        lastTitleUpdate[groupID] = now
    }

    // MARK: - Completion

    private func finishTask(taskID: String, success: Bool, finalSubtitle: String) {
        foregroundStartTokens.removeValue(forKey: taskID)
        progressRecoveryTokens.removeValue(forKey: taskID)
        taskGenerations.removeValue(forKey: taskID)
        expiringTasks.removeValue(forKey: taskID)

        if let identifier = taskIdentifiers[taskID] {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }

        pendingTaskIDs.remove(taskID)

        if let task = activeTasks.removeValue(forKey: taskID) {
            if success,
               finalSubtitle == "Download complete",
               task.progress.totalUnitCount > 0 {
                task.progress.completedUnitCount = task.progress.totalUnitCount
            }
            task.updateTitle(taskNames[taskID] ?? "Download", subtitle: finalSubtitle)
            task.setTaskCompleted(success: success)
        }

        taskIdentifiers.removeValue(forKey: taskID)
        taskNames.removeValue(forKey: taskID)
        lastProgressUpdate.removeValue(forKey: taskID)
        lastTitleUpdate.removeValue(forKey: taskID)
        clearGroupState(groupID: taskID)
        setTaskOwnership(taskID: taskID, handled: false)

        print("ContinuedProcessing: finished:", taskID, "success:", success)
    }

    // MARK: - Expiration / system cancellation

    private func handleExpiration(
        _ task: BGContinuedProcessingTask,
        taskID: String,
        identifier: String,
        generation: UUID
    ) {
        guard
            taskGenerations[taskID] == generation,
            taskIdentifiers[taskID] == identifier
        else {
            task.setTaskCompleted(success: false)
            return
        }

        cancelGroupCloseTimer(groupID: taskID)
        let activeMembers = groupActiveMembers[taskID] ?? []
        let membersToPause: Set<String> = activeMembers.isEmpty ? [taskID] : activeMembers

        taskGenerations.removeValue(forKey: taskID)
        activeTasks.removeValue(forKey: taskID)
        pendingTaskIDs.remove(taskID)
        expiringTasks[taskID] = ExpiringTaskState(
            identifier: identifier,
            generation: generation,
            pendingMemberIDs: membersToPause
        )
        lastProgressUpdate.removeValue(forKey: taskID)
        lastTitleUpdate.removeValue(forKey: taskID)

        // Keep ownership active until pause requests have been delivered.
        setTaskOwnership(taskID: taskID, handled: true)

        print("ContinuedProcessing: expired/cancelled:", taskID, "members:", membersToPause.count)
        task.setTaskCompleted(success: false)

        for memberID in membersToPause {
            invokeGopeed(method: "PUT", path: "/api/v1/tasks/\(memberID)/pause") { [weak self] _ in
                self?.finishExpirationCleanup(
                    taskID: taskID,
                    memberID: memberID,
                    identifier: identifier,
                    generation: generation,
                    force: false
                )
            }
        }

        // Defensive fallback in case the async bridge never calls back because
        // the process is being suspended.
        workerQueue.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.finishExpirationCleanup(
                taskID: taskID,
                memberID: nil,
                identifier: identifier,
                generation: generation,
                force: true
            )
        }
    }

    private func finishExpirationCleanup(
        taskID: String,
        memberID: String?,
        identifier: String,
        generation: UUID,
        force: Bool = false
    ) {
        guard
            var expiring = expiringTasks[taskID],
            expiring.generation == generation,
            expiring.identifier == identifier
        else {
            return
        }

        if let memberID {
            expiring.pendingMemberIDs.remove(memberID)
            setMemberOwnership(memberID: memberID, handled: false)
        }
        if !force && !expiring.pendingMemberIDs.isEmpty {
            expiringTasks[taskID] = expiring
            return
        }

        expiringTasks.removeValue(forKey: taskID)

        if taskIdentifiers[taskID] == identifier {
            taskIdentifiers.removeValue(forKey: taskID)
            if taskGenerations[taskID] == nil {
                taskNames.removeValue(forKey: taskID)
            }
        }

        // Never clear ownership for a newer start of the same task/group ID.
        if taskGenerations[taskID] == nil {
            clearGroupState(groupID: taskID)
            setTaskOwnership(taskID: taskID, handled: false)
        }
    }

    // MARK: - Disable all BGCPT tasks

    private func stopAllContinuedTasks() {
        let ownedTaskIDs = Set(
            handledTaskIDsSnapshot()
            + Array(taskIdentifiers.keys)
            + Array(foregroundStartTokens.keys)
            + Array(pendingTaskIDs)
            + Array(activeTasks.keys)
            + Array(expiringTasks.keys)
        )

        for workItem in groupCloseWorkItems.values {
            workItem.cancel()
        }
        groupCloseWorkItems.removeAll()

        for (taskID, identifier) in taskIdentifiers {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            if let task = activeTasks[taskID] {
                task.setTaskCompleted(success: true)
            }
        }

        activeTasks.removeAll()
        foregroundStartTokens.removeAll()
        pendingTaskIDs.removeAll()
        expiringTasks.removeAll()
        taskGenerations.removeAll()
        progressRecoveryTokens.removeAll()
        taskIdentifiers.removeAll()
        taskNames.removeAll()
        lastProgressUpdate.removeAll()
        lastTitleUpdate.removeAll()
        memberToGroup.removeAll()
        groupActiveMembers.removeAll()
        groupCompletedMembers.removeAll()
        groupFailedMembers.removeAll()
        groupTotals.removeAll()

        for taskID in ownedTaskIDs {
            setTaskOwnership(taskID: taskID, handled: false)
            setMemberOwnership(memberID: taskID, handled: false)
        }
    }

    // MARK: - Helpers

    private func makeIdentifier(taskID: String, generation: UUID) -> String {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.animewitcher.app"
        let safeID = taskID.replacingOccurrences(
            of: "[^A-Za-z0-9_-]",
            with: "-",
            options: .regularExpression
        )
        return "\(bundleID).continuedDownload.\(safeID).\(generation.uuidString.lowercased())"
    }

    private func formatBytes(_ bytes: Int64) -> String {
        return ByteCountFormatter.string(fromByteCount: max(bytes, 0), countStyle: .file)
    }
}
