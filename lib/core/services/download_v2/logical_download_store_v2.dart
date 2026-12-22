import '../../storage/download_persistence_worker.dart';

import 'download_v2_identity.dart';
import 'download_v2_models.dart';

const String kLogicalDownloadStoreV2Box = 'logical_download_store_v2';

abstract interface class LogicalDownloadStoreV2 {
  Future<LogicalDownloadRecordV2?> get(DownloadLogicalId id);

  Future<List<LogicalDownloadRecordV2>> all();

  Future<void> put(LogicalDownloadRecordV2 record);

  Future<void> remove(DownloadLogicalId id);

  /// Atomically applies an application-owned metadata mutation for one logical
  /// download. Returning null removes the record.
  Future<LogicalDownloadRecordV2?> mutate(
    DownloadLogicalId id,
    LogicalDownloadRecordV2? Function(LogicalDownloadRecordV2? current) change,
  );
}

/// Optional fresh projection for admission scans. Only persisted intent
/// and admission state are filtered; live ownership and source checks stay
/// with the manager. Preserve the same record decoding and read errors as all().
abstract interface class LogicalDownloadAdmissionReaderV2 {
  Future<List<LogicalDownloadRecordV2>> admissionRecords();
}

/// Fresh capacity projection. A durable completed row never reserves an
/// admission slot, even if a stale transport still reports it as running.
/// All other intents stay visible for the manager's live ownership check.
abstract interface class LogicalDownloadCapacityReaderV2 {
  Future<List<LogicalDownloadRecordV2>> capacityRecords();
}

typedef BatchTitleVideoReadV2 = ({
  List<LogicalDownloadRecordV2> records,
  bool titleFiltered,
});

/// Fresh inventory for the episode batch precheck. A filtered result contains
/// only video rows for the given title; provider and status checks stay with
/// the launcher. Store implementations without this projection use
/// [LogicalDownloadStoreV2.all].
abstract interface class LogicalDownloadBatchTitleReaderV2 {
  Future<BatchTitleVideoReadV2> batchTitleVideos(String mediaId);
}

/// Test store that persists the same serialized payload shape used by Hive.
///
/// Supplying a shared [backend] lets tests model manager/store recreation
/// without bypassing serialization by retaining record objects directly.
final class InMemoryLogicalDownloadStoreV2 implements LogicalDownloadStoreV2 {
  InMemoryLogicalDownloadStoreV2([Map<String, Object?>? backend])
    : _backend = backend ?? <String, Object?>{};

  final Map<String, Object?> _backend;
  final _mutations = _LogicalMutationQueue();

  @override
  Future<LogicalDownloadRecordV2?> get(DownloadLogicalId id) async {
    return LogicalDownloadRecordV2.fromJson(_backend[id.value]);
  }

  @override
  Future<List<LogicalDownloadRecordV2>> all() async {
    final records = <LogicalDownloadRecordV2>[];
    for (final raw in _backend.values) {
      final record = LogicalDownloadRecordV2.fromJson(raw);
      if (record != null) records.add(record);
    }
    return records;
  }

  @override
  Future<void> put(LogicalDownloadRecordV2 record) async {
    _backend[record.logicalId.value] = Map<String, Object?>.from(
      record.toJson(),
    );
  }

  @override
  Future<void> remove(DownloadLogicalId id) async {
    _backend.remove(id.value);
  }

  @override
  Future<LogicalDownloadRecordV2?> mutate(
    DownloadLogicalId id,
    LogicalDownloadRecordV2? Function(LogicalDownloadRecordV2? current) change,
  ) {
    return _mutations.run(id.value, () async {
      final current = await get(id);
      final next = change(current);
      if (next == null) {
        await remove(id);
        return null;
      }
      _requireSameLogicalId(id, next);
      await put(next);
      return next;
    });
  }
}

/// Durable AnimeWitcher-owned metadata store for V2 downloads.
///
/// This box is intentionally independent from transport persistence and
/// from background_downloader's database. Values contain only
/// [LogicalDownloadRecordV2.toJson] application metadata.
final class HiveLogicalDownloadStoreV2
    implements
        LogicalDownloadStoreV2,
        LogicalDownloadAdmissionReaderV2,
        LogicalDownloadCapacityReaderV2,
        LogicalDownloadBatchTitleReaderV2 {
  HiveLogicalDownloadStoreV2({
    this.boxName = kLogicalDownloadStoreV2Box,
    DownloadPersistenceWorker? worker,
  }) : _worker = worker == null ? null : Future.value(worker);

  final String boxName;
  final _mutations = _LogicalMutationQueue();

  Future<DownloadPersistenceWorker>? _worker;

  Future<dynamic> _run(String operation, List<Object?> arguments) async {
    final worker = await (_worker ??= DownloadPersistenceWorker.application());
    return worker.run(operation, <Object?>[boxName, ...arguments]);
  }

  @override
  Future<LogicalDownloadRecordV2?> get(DownloadLogicalId id) async {
    final raw = await _run('hive.get', [id.value]);
    return LogicalDownloadRecordV2.fromJson(raw);
  }

  @override
  Future<List<LogicalDownloadRecordV2>> all() async {
    return await _run('hive.logicalRecords', [])
        as List<LogicalDownloadRecordV2>;
  }

  @override
  Future<List<LogicalDownloadRecordV2>> admissionRecords() async {
    return await _run('hive.admissionRecords', [])
        as List<LogicalDownloadRecordV2>;
  }

  @override
  Future<List<LogicalDownloadRecordV2>> capacityRecords() async {
    return await _run('hive.capacityRecords', [])
        as List<LogicalDownloadRecordV2>;
  }

  @override
  Future<BatchTitleVideoReadV2> batchTitleVideos(String mediaId) async =>
      await _run('hive.batchTitleVideos', [mediaId]) as BatchTitleVideoReadV2;

  @override
  Future<void> put(LogicalDownloadRecordV2 record) async {
    await _run('hive.put', [record.logicalId.value, record.toJson()]);
  }

  @override
  Future<void> remove(DownloadLogicalId id) async {
    await _run('hive.delete', [id.value]);
  }

  @override
  Future<LogicalDownloadRecordV2?> mutate(
    DownloadLogicalId id,
    LogicalDownloadRecordV2? Function(LogicalDownloadRecordV2? current) change,
  ) {
    return _mutations.run(id.value, () async {
      final current = await get(id);
      final next = change(current);
      if (next == null) {
        await remove(id);
        return null;
      }
      _requireSameLogicalId(id, next);
      await put(next);
      return next;
    });
  }
}

void _requireSameLogicalId(
  DownloadLogicalId requested,
  LogicalDownloadRecordV2 next,
) {
  if (next.logicalId != requested) {
    throw ArgumentError.value(
      next.logicalId.value,
      'next.logicalId',
      'A store mutation cannot move a record to another logical ID',
    );
  }
}

final class _LogicalMutationQueue {
  final Map<String, Future<void>> _tails = <String, Future<void>>{};

  Future<T> run<T>(String key, Future<T> Function() action) {
    final previous = _tails[key] ?? Future<void>.value();
    final result = previous.catchError((_) {}).then((_) => action());
    final barrier = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _tails[key] = barrier;
    return result.whenComplete(() {
      if (identical(_tails[key], barrier)) {
        _tails.remove(key);
      }
    });
  }
}
