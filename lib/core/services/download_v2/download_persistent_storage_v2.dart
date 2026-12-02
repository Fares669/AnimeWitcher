import 'package:background_downloader/background_downloader.dart';

import '../../storage/download_persistence_worker.dart';

FileDownloader? _configuredFileDownloader;
final _configuredPersistentStorage = DownloadPersistentStorageV2();

/// Installs the worker-backed store on the first use of the package singleton.
FileDownloader configuredFileDownloaderV2() => _configuredFileDownloader ??=
    FileDownloader(persistentStorage: _configuredPersistentStorage);

/// Retires only the obsolete source checkpoint in the store supplied to the
/// production package instance. It never interprets opaque native resume data.
Future<void> retireConfiguredResumeCheckpointV2(String taskId) async {
  await _configuredPersistentStorage.removeResumeData(taskId);
  await _configuredPersistentStorage.removePausedTask(taskId);
}

/// Fence late native checkpoint callbacks after confirmed cancellation.
Future<void> discardConfiguredResumeCheckpointV2(String taskId) =>
    _configuredPersistentStorage.discardTask(taskId);

/// Keeps the package's Localstore v1 layout while sharing the download worker.
///
/// Data reads and writes await initialization. File operations and JSON encoding
/// run on the worker, and failures reach callers instead of being swallowed.
final class DownloadPersistentStorageV2 implements PersistentStorage {
  DownloadPersistentStorageV2({DownloadPersistenceWorker? worker})
    : _worker = worker == null ? null : Future.value(worker);

  static const taskRecordsPath = LocalStorePersistentStorage.taskRecordsPath;
  static const resumeDataPath = LocalStorePersistentStorage.resumeDataPath;
  static const pausedTasksPath = LocalStorePersistentStorage.pausedTasksPath;
  static final _illegalPathCharacters = RegExp(r'[\\/:*?"<>|]');

  final _discardedTasks = <String>{};

  Future<void> discardTask(String taskId) async {
    _discardedTasks.add(taskId);
    await removeResumeData(taskId);
    await removePausedTask(taskId);
    await removeTaskRecord(taskId);
  }

  Future<DownloadPersistenceWorker>? _worker;
  Future<void>? _initialization;

  Future<DownloadPersistenceWorker> _getWorker() =>
      _worker ??= DownloadPersistenceWorker.application();

  @override
  (String, int) get currentDatabaseVersion => ('Localstore', 1);

  @override
  Future<(String, int)> get storedDatabaseVersion async => (
    'Localstore',
    await (await _getWorker()).run('local.version', []) as int,
  );

  @override
  Future<void> initialize() => _initialization ??= _initialize();

  Future<void> _initialize() async {
    try {
      final worker = await _getWorker();
      await worker.run('local.initialize', [
        [resumeDataPath, pausedTasksPath, taskRecordsPath],
      ]);
    } catch (_) {
      _initialization = null;
      rethrow;
    }
  }

  Future<dynamic> _run(String operation, List<Object?> arguments) async {
    await initialize();
    return (await _getWorker()).run(operation, arguments);
  }

  String _safeId(String id) => id.replaceAll(_illegalPathCharacters, '_');

  Future<void> _store(
    String collection,
    String taskId,
    Map<String, dynamic> json,
  ) async {
    if (_discardedTasks.contains(taskId)) return;
    await _run('local.put', [collection, _safeId(taskId), json]);
  }

  // The worker has already decoded and transferred its own typed map.
  // Keep the defensive conversion for any older/dynamic reply shape.
  Map<String, dynamic> _workerRow(Object? row) =>
      row is Map<String, dynamic> ? row : Map<String, dynamic>.from(row as Map);

  Future<T?> _retrieve<T>(
    String collection,
    String taskId,
    T Function(Map<String, dynamic>) fromJson,
  ) async {
    final json = await _run('local.get', [collection, _safeId(taskId)]);
    return json == null ? null : fromJson(_workerRow(json));
  }

  Future<List<T>> _retrieveAll<T>(
    String collection,
    T Function(Map<String, dynamic>) fromJson,
  ) async {
    final rows = await _run('local.all', [collection]) as List;
    return rows.map((row) => fromJson(_workerRow(row))).toList();
  }

  Future<void> _remove(String collection, String? taskId) async {
    await _run('local.remove', [
      collection,
      taskId == null ? null : _safeId(taskId),
    ]);
  }

  @override
  Future<void> storeTaskRecord(TaskRecord record) =>
      _store(taskRecordsPath, record.taskId, record.toJson());

  @override
  Future<TaskRecord?> retrieveTaskRecord(String taskId) =>
      _retrieve(taskRecordsPath, taskId, TaskRecord.fromJson);

  @override
  Future<List<TaskRecord>> retrieveAllTaskRecords() =>
      _retrieveAll(taskRecordsPath, TaskRecord.fromJson);

  /// Keeps unrelated package rows and their decoding off the Flutter isolate.
  Future<List<TaskRecord>> retrieveMangaChildCandidates(String parentTaskId) async =>
      await _run('local.mangaChildCandidates', [
        taskRecordsPath,
        parentTaskId,
      ]) as List<TaskRecord>;

  /// Scoped read over the worker's locally owned package task files.
  Future<List<TaskRecord>> retrieveDurableChildRecords(
    String parentTaskId,
  ) async {
    final rows = await _run('local.durableChildren', [
      taskRecordsPath,
      parentTaskId,
    ]) as List;
    return rows.map((row) => TaskRecord.fromJson(_workerRow(row))).toList();
  }

  /// Revalidate the scoped durable rows but return no raw task credentials
  /// across the worker port when the caller only needs a presence decision.
  Future<bool> hasDurableChildRecord(String parentTaskId) async =>
      await _run('local.hasDurableChildRecord', [taskRecordsPath, parentTaskId])
          as bool;

  @override
  Future<void> removeTaskRecord(String? taskId) =>
      _remove(taskRecordsPath, taskId);

  @override
  Future<void> storePausedTask(Task task) =>
      _store(pausedTasksPath, task.taskId, task.toJson());

  @override
  Future<Task?> retrievePausedTask(String taskId) =>
      _retrieve(pausedTasksPath, taskId, Task.createFromJson);

  @override
  Future<List<Task>> retrieveAllPausedTasks() =>
      _retrieveAll(pausedTasksPath, Task.createFromJson);

  @override
  Future<void> removePausedTask(String? taskId) =>
      _remove(pausedTasksPath, taskId);

  @override
  Future<void> storeResumeData(ResumeData resumeData) =>
      _store(resumeDataPath, resumeData.taskId, resumeData.toJson());

  @override
  Future<ResumeData?> retrieveResumeData(String taskId) =>
      _retrieve(resumeDataPath, taskId, ResumeData.fromJson);

  /// Decode the same local checkpoints used by these reads without sending
  /// their complete package JSON or credential-bearing resume blob to the UI
  /// isolate just to report diagnostic presence. This is not ownership proof.
  Future<bool> hasResumeData(String taskId) =>
      _hasDecodedCheckpoint(resumeDataPath, taskId);

  Future<bool> hasPausedTask(String taskId) =>
      _hasDecodedCheckpoint(pausedTasksPath, taskId);

  Future<bool> _hasDecodedCheckpoint(String collection, String taskId) async =>
      await _run('local.hasDecodedCheckpoint', [collection, _safeId(taskId)])
          as bool;

  /// Reads the two package-owned rows together, without returning their
  /// parsed task, headers, or opaque resume payload to the main isolate.
  Future<bool> matchesNativePauseCheckpoint(String taskId, String metadata) async =>
      await _run('local.matchesNativePauseCheckpoint', [
        resumeDataPath,
        _safeId(taskId),
        taskId,
        metadata,
      ]) as bool;

  /// Counts checkpoints for the supplied paused-task IDs in bounded
  /// worker requests. Keeps duplicates without returning their payloads.
  Future<int> countResumeDataForTasks(Iterable<String> taskIds) async {
    const batchSize = 32;
    final ids = <String>[];
    var count = 0;
    for (final taskId in taskIds) {
      ids.add(_safeId(taskId));
      if (ids.length != batchSize) continue;
      count += await _run('local.countResumeData', [resumeDataPath, ids]) as int;
      ids.clear();
    }
    if (ids.isNotEmpty) {
      count += await _run('local.countResumeData', [resumeDataPath, ids]) as int;
    }
    return count;
  }

  @override
  Future<List<ResumeData>> retrieveAllResumeData() =>
      _retrieveAll(resumeDataPath, ResumeData.fromJson);

  /// Retire the paused and resume checkpoints of already-settled children.
  /// Submit all batches in collection order just as individual deletes were
  /// submitted; a failed deletion must not prevent the remaining batches.
  Future<void> removeSettledChildCheckpoints(Iterable<String> taskIds) async {
    const batchSize = DownloadPersistenceWorker.maxChildCheckpointCleanupBatch;
    final batches = <List<String>>[];
    var batch = <String>[];
    for (final id in taskIds) {
      batch.add(_safeId(id));
      if (batch.length == batchSize) {
        batches.add(batch);
        batch = <String>[];
      }
    }
    if (batch.isNotEmpty) batches.add(batch);
    await Future.wait([
      for (final collection in [resumeDataPath, pausedTasksPath])
        for (final ids in batches)
          _run('local.removeChildCheckpoints', [collection, ids]),
    ]);
  }

  @override
  Future<void> removeResumeData(String? taskId) =>
      _remove(resumeDataPath, taskId);
}
