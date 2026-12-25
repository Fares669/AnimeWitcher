# frozen_string_literal: true

# Keep vendored background_downloader 9.8.1 iOS sources pristine and apply the
# AW paused-range compare-and-consume and transport witness only to CocoaPods'
# disposable build copy under ios/.symlinks/generated/background_downloader.
# Read and validate every anchor before writing any Swift source.
def patch_background_downloader_range_resume(plugin_root)
  version = File.read(File.join(plugin_root, 'pubspec.yaml'))[/^version:\s*(\S+)/, 1]
  raise 'Range resume checkpoint patch requires background_downloader 9.8.1' unless version == '9.8.1'

  directory = File.join(plugin_root, 'ios/background_downloader/Sources/background_downloader')
  files = %w[BDPlugin.swift NativeStore.swift TaskCoordinator+Controls.swift
             TaskCoordinator.swift TaskStore.swift TransferDispatcher.swift UrlSessionDelegate.swift]
  sources = files.to_h { |name| [name, File.read(File.join(directory, name))] }
  replace = lambda do |name, before, after, count|
    source = sources.fetch(name)
    next if source.scan(after).length == count
    unless source.scan(before).length == count
      raise "background_downloader #{name} range resume checkpoint seam changed"
    end
    sources[name] = source.gsub(before) { after }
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
        let priorRangeProof = taskStore.awRangeProof(for: paused)
        let originProof = AnimeWitcherRangeResumeProvenance.carry(oldJSON: priorRangeProof,
            paused: paused, previous: previous, active: active, next: task, opaque: opaque)
        guard let committed = taskStore.consumeRangeResume(expected: paused, replacement: active,
                                                          priorProof: priorRangeProof, nextProof: originProof)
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
            let activeProof = taskStore.awRangeProof(for: active)
            let restoredProof = AnimeWitcherRangeResumeProvenance.rebasedPause(priorRangeProof,
                                                                            from: paused, to: restored)
            guard taskStore.consumeRangeResume(expected: active, replacement: restored,
                priorProof: activeProof, nextProof: activeProof == originProof ? restoredProof : nil) == true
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

    private func sameAWProofRow(_ row: StoredTaskRow, _ expected: StoredTaskRow) -> Bool {
        row.taskId == expected.taskId && row.state == expected.state &&
            row.generation == expected.generation && row.group == expected.group &&
            row.taskType == expected.taskType && row.parentTaskId == expected.parentTaskId &&
            row.taskJson.utf8.elementsEqual(expected.taskJson.utf8) &&
            row.resumeDataJson == expected.resumeDataJson && row.canResume == expected.canResume
    }

    /// Reading or writing an optional sidecar never substitutes for task-row
    /// ownership. Every use is checked against the exact current row.
    func observeAWRangeProof(for row: StoredTaskRow) -> (available: Bool, json: String?) {
        guard row.group == AnimeWitcherRangeResumeFence.group else { return (false, nil) }
        return nativeStore.withDatabase { db in
            guard let db, let current = getTaskLocked(db: db, taskId: row.taskId),
                  sameAWProofRow(current, row) else { return (false, nil) }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, """
                SELECT proof_json FROM aw_range_resume_proofs WHERE task_id = ? AND generation = ?;
                """, -1, &stmt, nil) == SQLITE_OK else { return (false, nil) }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: row.taskId)
            sqlite3_bind_int64(stmt, 2, row.generation)
            let result = sqlite3_step(stmt)
            if result == SQLITE_DONE { return (true, nil) }
            guard result == SQLITE_ROW, sqlite3_column_bytes(stmt, 0) <= 4096,
                  let text = sqlite3_column_text(stmt, 0),
                  let json = String(bytes: UnsafeBufferPointer(start: text, count: Int(sqlite3_column_bytes(stmt, 0))),
                                    encoding: .utf8) else { return (false, nil) }
            return (true, json)
        }
    }

    func awRangeProof(for row: StoredTaskRow) -> String? { observeAWRangeProof(for: row).json }

    private func writeAWRangeProof(_ proof: String?, for row: StoredTaskRow) -> Bool {
        guard row.group == AnimeWitcherRangeResumeFence.group,
              (proof?.utf8.count ?? 0) <= 4096 else { return false }
        return nativeStore.withDatabase { db in
            guard let db, let current = getTaskLocked(db: db, taskId: row.taskId),
                  sameAWProofRow(current, row) else { return false }
            let sql = proof == nil
                ? "DELETE FROM aw_range_resume_proofs WHERE task_id = ?;"
                : "INSERT OR REPLACE INTO aw_range_resume_proofs(task_id,generation,proof_json) VALUES(?,?,?);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: row.taskId)
            if let proof {
                sqlite3_bind_int64(stmt, 2, row.generation)
                bindText(stmt, index: 3, value: proof)
            }
            return sqlite3_step(stmt) == SQLITE_DONE
        }
    }

    func setAWRangeProof(_ proof: String?, for row: StoredTaskRow, replacing previous: String?) -> Bool {
        runTransactionOrLog(context: "awRangeProof", defaultValue: false) {
            let old = observeAWRangeProof(for: row)
            guard old.available, old.json == previous else { return false }
            return writeAWRangeProof(proof, for: row)
        }
    }

    // Final negative evidence for this exact current writer. A concurrent
    // optimistic offset write cannot displace the revocation.
    func revokeAWRangeProof(_ proof: String, for row: StoredTaskRow) -> Bool {
        runTransactionOrLog(context: "awRangeProofRevocation", defaultValue: false) {
            writeAWRangeProof(proof, for: row)
        }
    }

    /// Snapshot old sidecar together with the existing native cancellation
    /// fence. Late callbacks cannot add evidence to this retired generation.
    func fenceRangePause(_ row: StoredTaskRow, now: Int64) -> (StoredTaskRow, String?)? {
        let bump: () -> StoredTaskRow? = {
            self.transitionTask(taskId: row.taskId, expectedState: .running,
                                expectedGeneration: row.generation, transform: { old in
                var next = old; next.generation += 1; next.updatedAtMs = now; return next
            })
        }
        if row.group != AnimeWitcherRangeResumeFence.group {
            return bump().map { ($0, Optional<String>.none) }
        }
        return runTransactionOrLog(context: "awRangePauseFence", defaultValue: nil) {
            let proof = awRangeProof(for: row)
            guard let bumped = bump(), let actual = getTask(taskId: row.taskId),
                  sameAWProofRow(actual, bumped) else { return nil }
            return (actual, proof)
        }
    }

    /// Commit optional historical provenance with the actual paused row and
    /// its opaque checkpoint. A missing old/new proof does not prevent pause.
    func settleRangePause(taskId: String, generation: Int64, group: String, proof: String?,
                          transform: (StoredTaskRow) -> StoredTaskRow) -> StoredTaskRow? {
        if group != AnimeWitcherRangeResumeFence.group {
            return transitionTask(taskId: taskId, expectedState: .running,
                                  expectedGeneration: generation, transform: transform)
        }
        return runTransactionOrLog(context: "awRangePauseCommit", defaultValue: nil) {
            guard let row = transitionTask(taskId: taskId, expectedState: .running,
                expectedGeneration: generation, transform: transform),
                  let actual = getTask(taskId: taskId), sameAWProofRow(actual, row) else { return nil }
            _ = writeAWRangeProof(proof, for: actual)
            return actual
        }
    }

    /// Exchange proof and ownership in one native SQLite transaction.
    /// A changed/missing sidecar never confers suffix receipt authority; it
    /// does not invalidate an otherwise legitimate ordinary OS resume.
    func consumeRangeResume(expected: StoredTaskRow, replacement: StoredTaskRow,
                            priorProof: String?, nextProof: String?) -> Bool? {
        runTransactionOrLog(context: "awRangeResume", defaultValue: nil) {
            let observed = observeAWRangeProof(for: expected)
            let priorMatches = observed.available && observed.json == priorProof
            guard let changed = compareAndReplaceRangeRow(expected: expected, replacement: replacement)
            else { return nil }
            guard changed else { return false }
            _ = writeAWRangeProof(priorMatches ? nextProof : nil, for: replacement)
            return true
        }
    }

    func queryTasksByIds(_ taskIds: [String]) -> [StoredTaskRow] {
SWIFT
    1
  )

  replace.call(
    'NativeStore.swift',
    <<'SWIFT',
        exec("CREATE INDEX IF NOT EXISTS idx_tasks_state_order ON tasks (state, priority ASC, creation_time ASC, task_id ASC);")
        exec("CREATE INDEX IF NOT EXISTS idx_tasks_group ON tasks (task_group);")
        exec("CREATE INDEX IF NOT EXISTS idx_tasks_parent ON tasks (parent_task_id);")

        exec("""
            CREATE TABLE IF NOT EXISTS task_dependencies (
SWIFT
    <<'SWIFT',
        exec("CREATE INDEX IF NOT EXISTS idx_tasks_state_order ON tasks (state, priority ASC, creation_time ASC, task_id ASC);")
        exec("CREATE INDEX IF NOT EXISTS idx_tasks_group ON tasks (task_group);")
        exec("CREATE INDEX IF NOT EXISTS idx_tasks_parent ON tasks (parent_task_id);")
        // Additive sidecar: an absent/unavailable table declines the optional
        // historical origin attestation without changing ordinary task queries.
        exec("""
            CREATE TABLE IF NOT EXISTS aw_range_resume_proofs (
                task_id TEXT PRIMARY KEY NOT NULL,
                generation INTEGER NOT NULL,
                proof_json TEXT NOT NULL
            );
            """)
        exec("""
            DELETE FROM aw_range_resume_proofs
            WHERE NOT EXISTS (SELECT 1 FROM tasks WHERE tasks.task_id = aw_range_resume_proofs.task_id);
            """)


        exec("""
            CREATE TABLE IF NOT EXISTS task_dependencies (
SWIFT
    1
  )

  replace.call(
    'TaskCoordinator+Controls.swift',
    <<'SWIFT',

                // Bump generation BEFORE cancelByProducingResumeData so URLSession's NSURLErrorCancelled
                // delegate callback is fenced cleanly without suppressor sets.
                let bumped = taskStore.transitionTask(
                    taskId: taskId,
                    expectedState: .running,
                    expectedGeneration: row.generation
                ) { existing in
                    var copy = existing
                    copy.generation += 1
                    copy.updatedAtMs = Self.nowMs()
                    return copy
                }
                guard let pausedFenceRow = bumped else {
                    return false
                }
                let newGen = pausedFenceRow.generation
SWIFT
    <<'SWIFT',

                // Bump generation BEFORE cancelByProducingResumeData so URLSession's NSURLErrorCancelled
                // delegate callback is fenced cleanly without suppressor sets.
                guard let (pausedFenceRow, oldRangeProof) = taskStore.fenceRangePause(row, now: Self.nowMs()) else {
                    return false
                }
                let newGen = pausedFenceRow.generation
SWIFT
    1
  )

  replace.call(
    'TaskCoordinator+Controls.swift',
    <<'SWIFT',
                }

                let resumeJson = encodeResumeDataJson(task: task, base64: resumeData.base64EncodedString())
                let updatedToPaused = taskStore.transitionTask(
                    taskId: taskId,
                    expectedState: .running,
                    expectedGeneration: newGen
                ) { existing in
                    var copy = existing
                    copy.state = .paused
                    copy.resumeDataJson = resumeJson
SWIFT
    <<'SWIFT',
                }

                let resumeJson = encodeResumeDataJson(task: task, base64: resumeData.base64EncodedString())
                let originProof = AnimeWitcherRangeResumeProvenance.pauseProof(oldJSON: oldRangeProof,
                    task: urlSessionTask, model: task, oldGeneration: row.generation,
                    pausedGeneration: newGen, resumeData: resumeData)
                let updatedToPaused = taskStore.settleRangePause(taskId: taskId, generation: newGen,
                                                               group: task.group, proof: originProof) { existing in
                    var copy = existing
                    copy.state = .paused
                    copy.resumeDataJson = resumeJson
SWIFT
    1
  )

  replace.call(
    'TaskStore.swift',
    <<'SWIFT',
                }
                sqlite3_finalize(stmt)
            }
            idx = end
        }
    }
SWIFT
    <<'SWIFT',
                }
                sqlite3_finalize(stmt)
            }
            // Optional attestation storage must never be a dependency of
            // generic task deletion. Remove metadata only for absent owners.
            let ranges = chunk.filter { $0.hasPrefix("aw_v2_") && $0.contains(".part.") }
            if !ranges.isEmpty {
                let marks = Array(repeating: "?", count: ranges.count).joined(separator: ",")
                let sql = """
                    DELETE FROM aw_range_resume_proofs WHERE task_id IN (\(marks))
                    AND NOT EXISTS (SELECT 1 FROM tasks WHERE tasks.task_id = aw_range_resume_proofs.task_id);
                    """
                var proofStmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &proofStmt, nil) == SQLITE_OK {
                    for (i, id) in ranges.enumerated() { bindText(proofStmt, index: Int32(i + 1), value: id) }
                    _ = sqlite3_step(proofStmt)
                    sqlite3_finalize(proofStmt)
                }
            }
            idx = end
        }
    }
SWIFT
    1
  )

  replace.call(
    'TransferDispatcher.swift',
    <<'SWIFT',
                task.options?.auth != nil {
                urlSessionDownloadTask.earliestBeginDate = Date()
            }
            urlSessionDownloadTask.resume()
            return DispatchResult(success: true)
        }
SWIFT
    <<'SWIFT',
                task.options?.auth != nil {
                urlSessionDownloadTask.earliestBeginDate = Date()
            }
            AnimeWitcherRangeResumeProvenance.didCreate(session: urlSession, task: urlSessionDownloadTask,
                model: task, generation: generation, resumeData: resumeDataAsBase64String)
            urlSessionDownloadTask.resume()
            return DispatchResult(success: true)
        }
SWIFT
    1
  )

  replace.call(
    'UrlSessionDelegate.swift',
    <<'SWIFT',
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextUrl = request.url,
              let nextScheme = nextUrl.scheme?.lowercased(),
              (nextScheme == "http" || nextScheme == "https"),
SWIFT
    <<'SWIFT',
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard AnimeWitcherRangeResumeProvenance.revokeForRedirect(task: task) else {
            completionHandler(nil)
            return
        }
        guard let nextUrl = request.url,
              let nextScheme = nextUrl.scheme?.lowercased(),
              (nextScheme == "http" || nextScheme == "https"),
SWIFT
    1
  )

  replace.call(
    'UrlSessionDelegate.swift',
    <<'SWIFT',
    /// Process taskdelegate progress update for download task
    ///
    /// If the task requires progress updates, provides these at a reasonable interval
    /// If this is the first update for this file, also emits a 'running' status update
    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
SWIFT
    <<'SWIFT',
    /// Process taskdelegate progress update for download task
    ///
    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                           didResumeAtOffset fileOffset: Int64, expectedTotalBytes: Int64) {
        AnimeWitcherRangeResumeProvenance.observeOffset(session: session, task: downloadTask,
            offset: fileOffset, expected: expectedTotalBytes)
    }

    /// If the task requires progress updates, provides these at a reasonable interval
    /// If this is the first update for this file, also emits a 'running' status update
    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
SWIFT
    1
  )

  helper = File.read(File.join(__dir__, 'downloader_range_resume_fence.swift'))
  provenance = File.read(File.join(__dir__, 'downloader_range_resume_provenance.swift'))
  sources.each { |name, source| File.write(File.join(directory, name), source) }
  File.write(File.join(directory, 'AnimeWitcherRangeResumeFence.swift'), helper)
  File.write(File.join(directory, 'AnimeWitcherRangeResumeProvenance.swift'), provenance)
end
