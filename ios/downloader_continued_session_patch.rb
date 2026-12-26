# frozen_string_literal: true

# Keep 9.8.1's generation-fenced TaskStore/dispatcher in charge. The existing
# app lease only selects the physical transport for eligible manga page GETs.
def patch_background_downloader_continued_session(plugin_root)
  version = File.read(File.join(plugin_root, 'pubspec.yaml'))[/^version:\s*(\S+)/, 1]
  raise 'Continued download session patch requires background_downloader 9.8.1' unless version == '9.8.1'

  directory = File.join(plugin_root, 'ios/background_downloader/Sources/background_downloader')
  files = %w[TransferDispatcher.swift UrlSessionDelegate.swift ActiveTransferRegistry.swift TaskCoordinator+Lifecycle.swift TaskStore.swift]
  sources = files.to_h { |name| [name, File.read(File.join(directory, name))] }
  replace = lambda do |name, before, after, count|
    source = sources.fetch(name)
    next if source.scan(after).length == count
    unless source.scan(before).length == count
      raise "background_downloader #{name} continued session seam changed"
    end
    sources[name] = source.gsub(before, after)
  end

  replace.call('TransferDispatcher.swift',
    '            guard let urlSession = UrlSessionDelegate.urlSession else {
                return DispatchResult(success: false)
            }
            var request = baseRequest',
    '            guard UrlSessionDelegate.urlSession != nil else {
                return DispatchResult(success: false)
            }
            let urlSession = AnimeWitcherDownloadSessions.session(forTaskId: task.taskId)
            var request = baseRequest', 1)

  replace.call('TransferDispatcher.swift',
    'return await UrlSessionDelegate.urlSession?.allTasks ?? []',
    'return await AnimeWitcherDownloadSessions.allTasks() ?? []', 1)

  replace.call('TransferDispatcher.swift',
    'ActiveTransferRegistry.shared.registerUploader(uploader, forSessionTaskId: urlSessionUploadTask.taskIdentifier)',
    'ActiveTransferRegistry.shared.registerUploader(
            uploader, forSessionTaskKey: AnimeWitcherSessionTaskKey(
                session: urlSession, taskIdentifier: urlSessionUploadTask.taskIdentifier
            )
        )', 1)

  replace.call('UrlSessionDelegate.swift',
    'UrlSessionDelegate.urlSession?.allTasks',
    'AnimeWitcherDownloadSessions.allTasks()', 3)

  replace.call('UrlSessionDelegate.swift',
    '        if let uploader = ActiveTransferRegistry.shared.takeUploader(forSessionTaskId: task.taskIdentifier) {
            try? FileManager.default.removeItem(at: uploader.outputFileUrl())
        }
        ActiveTransferRegistry.shared.notifySessionTaskCompleted(taskIdentifier: task.taskIdentifier)',
    '        let sessionTaskKey = AnimeWitcherSessionTaskKey(session: session, taskIdentifier: task.taskIdentifier)
        if let uploader = ActiveTransferRegistry.shared.takeUploader(forSessionTaskKey: sessionTaskKey) {
            try? FileManager.default.removeItem(at: uploader.outputFileUrl())
        }
        ActiveTransferRegistry.shared.notifySessionTaskCompleted(sessionTaskKey: sessionTaskKey)', 1)

  replace.call('ActiveTransferRegistry.swift',
    'private var uploaderBySessionTaskId = [Int: Uploader]()',
    'private var uploaderBySessionTaskId = [AnimeWitcherSessionTaskKey: Uploader]()', 1)

  replace.call('ActiveTransferRegistry.swift',
    'private var sessionTaskCompletionCallbacks = [Int: [() -> Void]]()',
    'private var sessionTaskCompletionCallbacks = [AnimeWitcherSessionTaskKey: [() -> Void]]()', 1)

  replace.call('ActiveTransferRegistry.swift',
    'forSessionTaskId taskId: Int',
    'forSessionTaskKey taskId: AnimeWitcherSessionTaskKey', 2)

  replace.call('ActiveTransferRegistry.swift',
    'taskIdentifier: Int',
    'sessionTaskKey: AnimeWitcherSessionTaskKey', 2)

  replace.call('ActiveTransferRegistry.swift',
    'sessionTaskCompletionCallbacks.removeValue(forKey: taskIdentifier)',
    'sessionTaskCompletionCallbacks.removeValue(forKey: sessionTaskKey)', 2)

  replace.call('ActiveTransferRegistry.swift',
    'sessionTaskCompletionCallbacks[taskIdentifier, default: []]',
    'sessionTaskCompletionCallbacks[sessionTaskKey, default: []]', 1)

  replace.call('ActiveTransferRegistry.swift',
    'notifySessionTaskCompleted(taskIdentifier:)',
    'notifySessionTaskCompleted(sessionTaskKey:)', 1)

  replace.call('ActiveTransferRegistry.swift',
    'Registers a completion callback under [taskIdentifier]',
    'Registers a completion callback under [sessionTaskKey]', 1)

  replace.call('TaskCoordinator+Lifecycle.swift',
    '            } else {
                // Wait for upload\'s didCompleteWithError (up to 2s) so server connection closes
                // before any replacement upload starts (required for maxConcurrent server checks).
                let urlTaskId = candidate.urlSessionTask.taskIdentifier
                await registry.cancelAndWaitForSessionTaskCompletion(
                    taskIdentifier: urlTaskId,
                    timeoutSeconds: 2.0
                ) {
                    candidate.urlSessionTask.cancel()
                }
            }',
    '            } else if let backgroundSession = UrlSessionDelegate.urlSession {
                // Uploads are dispatched only on the daemon-owned session. Keep
                // their completion waiters separate from direct manga downloads.
                let key = AnimeWitcherSessionTaskKey(
                    session: backgroundSession, taskIdentifier: candidate.urlSessionTask.taskIdentifier
                )
                await registry.cancelAndWaitForSessionTaskCompletion(
                    sessionTaskKey: key,
                    timeoutSeconds: 2.0
                ) {
                    candidate.urlSessionTask.cancel()
                }
            } else {
                candidate.urlSessionTask.cancel()
            }', 1)

  replace.call('TaskStore.swift',
    '    func queryTasks(
        group: String? = nil,',
    '    /// A positive authorization is returned only after a successful SQLite
    /// step proving no row. Any prepare/bind/step/database error fails closed.
    func animeWitcherHasNoTask(taskId: String) -> Bool {
        guard !taskId.isEmpty, !taskId.utf8.contains(0) else { return false }
        return nativeStore.withDatabase { db in
            guard let db else { return false }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT 1 FROM tasks WHERE task_id = ? LIMIT 1;", -1,
                                     &statement, nil) == SQLITE_OK else { return false }
            defer { sqlite3_finalize(statement) }
            let bound = taskId.withCString {
                sqlite3_bind_text(statement, 1, $0, -1, taskStoreSqliteTransient)
            }
            guard bound == SQLITE_OK else { return false }
            return sqlite3_step(statement) == SQLITE_DONE
        }
    }

    func queryTasks(
        group: String? = nil,', 1)

  # Observe original task metadata before first resume. The package keeps
  # its compact description and remains the sole owner of the transfer.
  replace.call('TransferDispatcher.swift',
    '            urlSessionDownloadTask.taskDescription = taskDescription',
    '            urlSessionDownloadTask.taskDescription = taskDescription
            if task.group == "animewitcher_parts" {
                AnimeWitcherDownloadSessions.bindCapacity(urlSessionDownloadTask, id: task.taskId,
                    metadata: task.metaData, generation: generation)
            }', 1)

  # Separate anchor keeps an already patched 9.8.1 checkout upgradable
  # without duplicating the older fail-closed legacy preflight.
  replace.call('TaskStore.swift',
    '    func hasTask(taskId: String) -> Bool {',
    '    func animeWitcherCapacityRows() -> [(String, Int64, String, Bool)]? {
        nativeStore.withDatabase { db in
            guard let db else { return nil }
            var stmt: OpaquePointer?
            // Unknown/new states count; only these two documented states
            // need a fresh explicit resume and cannot schedule themselves.
            let sql = "SELECT task_id, generation, task_json, state FROM tasks WHERE task_group = ? AND state NOT IN (?, ?);"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            for (i, value) in ["animewitcher_parts", TaskState.paused.rawValue, TaskState.failedResumable.rawValue].enumerated() {
                guard value.withCString({ sqlite3_bind_text(stmt, Int32(i + 1), $0, -1, taskStoreSqliteTransient) }) == SQLITE_OK else { return nil }
            }
            var rows: [(String, Int64, String, Bool)] = []
            var step = sqlite3_step(stmt)
            while step == SQLITE_ROW {
                guard let id = sqlite3_column_text(stmt, 0), let json = sqlite3_column_text(stmt, 2),
                      let state = sqlite3_column_text(stmt, 3) else { return nil }
                rows.append((String(cString: id), sqlite3_column_int64(stmt, 1), String(cString: json),
                    String(cString: state) == TaskState.running.rawValue))
                step = sqlite3_step(stmt)
            }
            return step == SQLITE_DONE ? rows : nil
        }
    }

    func hasTask(taskId: String) -> Bool {', 1)

  helper = File.read(File.join(__dir__, 'downloader_continued_session.swift'))
  sources.each { |name, source| File.write(File.join(directory, name), source) }
  File.write(File.join(directory, 'AnimeWitcherDownloadSessions.swift'), helper)
end
