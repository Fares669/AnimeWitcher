# frozen_string_literal: true

# Keep vendored background_downloader 9.8.1 iOS sources pristine and apply the
# guarded AW paused-range compare-and-consume seam only to CocoaPods' disposable
# build copy under ios/.symlinks/generated/background_downloader.
def patch_background_downloader_range_resume(plugin_root)
  version = File.read(File.join(plugin_root, 'pubspec.yaml'))[/^version:\s*(\S+)/, 1]
  raise 'Range resume checkpoint patch requires background_downloader 9.8.1' unless version == '9.8.1'

  directory = File.join(plugin_root, 'ios/background_downloader/Sources/background_downloader')
  files = %w[BDPlugin.swift TaskCoordinator.swift TaskStore.swift]
  sources = files.to_h { |name| [name, File.read(File.join(directory, name))] }
  replace = lambda do |name, before, after, count|
    source = sources.fetch(name)
    next if source.scan(after).length == count
    unless source.scan(before).length == count
      raise "background_downloader #{name} range resume checkpoint seam changed"
    end
    sources[name] = source.gsub(before, after)
  end

  replace.call(
    'BDPlugin.swift',
    <<'SWIFT',
            case "resume":
                await methodResume(call: call, result: result)
            case "taskCanResume":
SWIFT
    <<'SWIFT',
            case "resume":
                await methodResume(call: call, result: result)
            case "resumeAnimeWitcherRangeCheckpoint":
                await methodResumeAnimeWitcherRangeCheckpoint(call: call, result: result)
            case "taskCanResume":
SWIFT
    1
  )

  replace.call(
    'BDPlugin.swift',
    <<'SWIFT',
        postResult(result: result, value: ok)
    }

    private func methodTaskCanResume(call: FlutterMethodCall, result: @escaping FlutterResult) async {
SWIFT
    <<'SWIFT',
        postResult(result: result, value: ok)
    }

    private func methodResumeAnimeWitcherRangeCheckpoint(call: FlutterMethodCall, result: @escaping FlutterResult) async {
        guard let args = call.arguments as? [Any], args.count == 4,
              let json = args[0] as? String, let next = taskFrom(jsonString: json),
              let previousJson = args[1] as? String, let previous = taskFrom(jsonString: previousJson),
              let digest = args[2] as? String else {
            postResult(result: result, value: AnimeWitcherRangeResumeResult.checkpointChanged.rawValue)
            return
        }
        let confirmed = await TaskCoordinator.shared.resumeAnimeWitcherRange(
            task: next, taskJsonString: json, previous: previous, checkpointDigest: digest,
            notificationConfigJsonString: args[3] as? String
        )
        postResult(result: result, value: confirmed.rawValue)
    }

    private func methodTaskCanResume(call: FlutterMethodCall, result: @escaping FlutterResult) async {
SWIFT
    1
  )

  replace.call(
    'TaskCoordinator.swift',
    <<'SWIFT',
    // MARK: - Holding Queue Configuration & Drain

    func configureHoldingQueue(
SWIFT
    <<'SWIFT',
    /// Native compare-and-consume for the exact Dart-approved paused range.
    /// Its row and opaque token are fenced together, before the new task owns
    /// either the native generation or the URLSession writer.
    func resumeAnimeWitcherRange(task: Task, taskJsonString: String, previous: Task,
                                checkpointDigest: String, notificationConfigJsonString: String?)
        async -> AnimeWitcherRangeResumeResult {
        // V2 configures its shared native admission governor in place of the
        // package holding queue. Never bypass a differently configured queue.
        guard !holdingQueueConfig.isActive else { return .unavailable }
        guard validateUrl(task) != nil,
              AnimeWitcherRangeResumeFence.lineage(previous: previous, next: task) else { return .checkpointChanged }

        // Include old compact descriptions even when their generation has
        // already been fenced, and do not treat a canceling daemon as absent.
        let workers = await dispatcher.allSessionTasks()
        guard !workers.contains(where: { worker in
            guard worker.state != .completed else { return false }
            switch TaskDescriptionCodec.parse(worker.taskDescription) {
            case .v2(let id, _, _), .legacySentinel(let id): return id == task.taskId
            case .legacyTask(let model, _): return model.taskId == task.taskId
            case nil: return false
            }
        }), !holdingQueueConfig.isActive else { return .unavailable }
        guard let paused = taskStore.getTask(taskId: task.taskId),
              let opaque = AnimeWitcherRangeResumeFence.checkpoint(
                from: paused, expected: previous, next: task, expectedDigest: checkpointDigest
              ) else { return .checkpointChanged }

        let generation = paused.generation + 1
        let active = StoredTaskRow(
            taskId: task.taskId, group: task.group, host: getHost(task), taskType: task.taskType,
            priority: task.priority, creationTime: task.creationTime, state: .running,
            generation: generation, taskJson: taskJsonString,
            notificationConfigJson: notificationConfigJsonString,
            retryHighWaterBytes: paused.retryHighWaterBytes, retryTotalUsed: paused.retryTotalUsed,
            createdAtMs: paused.createdAtMs, updatedAtMs: Self.nowMs()
        )
        guard let committed = taskStore.compareAndReplaceRangeRow(expected: paused, replacement: active)
        else { return .unavailable }
        guard committed else { return .checkpointChanged }

        registry.clearCanResume(taskId: task.taskId, completeWaitersWith: false)
        let result = await dispatcher.dispatch(
            task: task, generation: generation, notificationConfigJsonString: notificationConfigJsonString,
            resumeDataAsBase64String: opaque, earliestBeginDate: nil, skipEnqueuedStatusUpdate: false
        )
        guard let current = taskStore.getTask(taskId: task.taskId), current.state == .running,
              current.generation == generation else {
            if result.success {
                await cancelMatchingSessionTasks(taskIds: [task.taskId], expectedGeneration: generation)
            }
            // Cancellation, completion, or a failed read won the race. This
            // outcome cannot authorize another writer or rollback a newer row.
            return .unavailable
        }
        guard result.success else {
            var restored = paused
            restored.generation = generation + 1
            restored.updatedAtMs = Self.nowMs()
            guard taskStore.compareAndReplaceRangeRow(expected: active, replacement: restored) == true
            else { return .unavailable }
            registry.setCanResume(taskId: task.taskId, canResume: true)
            return .dispatchRejected
        }
        if let updatedTask = result.updatedTask {
            updateModifiedTaskSync(updatedTask, generation: generation)
        }
        emitEnqueuedStatus(task: task, notificationConfigJsonString: notificationConfigJsonString, notifyGroup: false)
        await registerEnqueue(task: task, notificationConfigJsonString: notificationConfigJsonString, success: true)
        return .started
    }

    // MARK: - Holding Queue Configuration & Drain

    func configureHoldingQueue(
SWIFT
    1
  )

  replace.call(
    'TaskStore.swift',
    <<'SWIFT',
    func queryTasksByIds(_ taskIds: [String]) -> [StoredTaskRow] {
SWIFT
    <<'SWIFT',
    /// Replace precisely the guarded checkpoint or running generation; any
    /// row/opaque-data mismatch or unverifiable commit forbids dispatch.
    func compareAndReplaceRangeRow(expected: StoredTaskRow, replacement: StoredTaskRow) -> Bool? {
        guard expected.taskId == replacement.taskId,
              expected.group == AnimeWitcherRangeResumeFence.group,
              replacement.group == expected.group,
              replacement.generation > expected.generation else { return false }
        return runTransactionOrLog(context: "replaceRangeResume", defaultValue: nil) {
            nativeStore.withDatabase { db in
                guard let db else { return nil }
                guard let current = getTaskLocked(db: db, taskId: expected.taskId),
                      current.generation == expected.generation, current.state == expected.state,
                      current.group == expected.group, current.taskType == expected.taskType,
                      current.parentTaskId == expected.parentTaskId,
                      current.taskJson.utf8.elementsEqual(expected.taskJson.utf8),
                      current.resumeDataJson == expected.resumeDataJson,
                      current.canResume == expected.canResume else { return false }
                upsertTaskLocked(db: db, row: replacement)
                guard let stored = getTaskLocked(db: db, taskId: replacement.taskId),
                      stored.generation == replacement.generation, stored.state == replacement.state,
                      stored.taskJson.utf8.elementsEqual(replacement.taskJson.utf8),
                      stored.resumeDataJson == replacement.resumeDataJson,
                      stored.canResume == replacement.canResume else { return nil }
                return true
            }
        }
    }

    func queryTasksByIds(_ taskIds: [String]) -> [StoredTaskRow] {
SWIFT
    1
  )

  helper = File.read(File.join(__dir__, 'downloader_range_resume_fence.swift'))
  sources.each { |name, source| File.write(File.join(directory, name), source) }
  File.write(File.join(directory, 'AnimeWitcherRangeResumeFence.swift'), helper)
end
