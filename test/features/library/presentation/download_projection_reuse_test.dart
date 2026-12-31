import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/download_transport_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../core/services/download_v2/download_v2_test_support.dart';
import '../../../support/memory_storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a live download only replaces the changed presentation row', () async {
    const rowCount = 200;
    const progressSamples = 12;
    final root = await Directory.systemTemp.createTemp('aw-download-order-');
    addTearDown(() => root.delete(recursive: true));
    final records = List.generate(rowCount, (i) => _record(i, root.path));
    final activeRecord = records.first;
    final store = InMemoryLogicalDownloadStoreV2();
    for (final record in records) {
      await store.put(record);
    }
    final transport = _Transport(activeRecord.taskId);
    var archiveAvailable = true;
    final manager = DownloadManagerV2(
      store: store,
      gateway: _Gateway(transport),
      sourceResolver: StaticSourceResolverV2(),
      sourceAllowed: (descriptor) =>
          archiveAvailable || descriptor['providerId'] != 'archive',
    );
    final storage = _Storage(records);
    final container = ProviderContainer(
      overrides: [
        downloadManagerV2Provider.overrideWithValue(manager),
        logicalDownloadStoreV2Provider.overrideWithValue(store),
        storageServiceProvider.overrideWithValue(storage),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await manager.dispose();
      await transport.updates.close();
    });
    await manager.initialize();

    // Wait for the first durable records-stream projection, not merely the
    // provider's initial build, to exclude startup metadata invalidation.
    final ready = Completer<void>();
    final subscription = container.listen(downloadsProvider, (_, next) {
      if (!ready.isCompleted && storage.metadataReads >= 2 && next.hasValue) {
        ready.complete();
      }
    });
    addTearDown(subscription.close);
    await ready.future;
    final metadataReads = storage.metadataReads;

    var previous = container.read(downloadsProvider).requireValue;
    expect(previous, hasLength(rowCount));
    final activeIndex = previous.indexWhere(
      (row) => row.id == transport.taskId,
    );
    expect(activeIndex, isNonNegative);
    expect(previous[activeIndex].status, TaskStatus.enqueued);
    final initialIds = previous.map((row) => row.id).toList();
    var replacedRows = 0;
    var replacedTasks = 0;
    for (var sample = 1; sample <= progressSamples; sample++) {
      final currentUpdated = Completer<List<DownloadItem>>();
      final next = container.listen(downloadsProvider, (_, value) {
        final rows = value.value;
        if (rows != null &&
            rows[activeIndex].transferredBytes == sample &&
            !currentUpdated.isCompleted) {
          currentUpdated.complete(rows);
        }
      });
      transport.report(sample);
      final current = await currentUpdated.future;
      next.close();
      expect(current.map((row) => row.id), initialIds);
      expect(previous[activeIndex].transferredBytes ?? 0, sample - 1);
      expect(current[activeIndex].progress, sample / 100);
      expect(current[activeIndex].activeConnections, sample % 2 + 1);
      expect(current[activeIndex].status, TaskStatus.running);
      for (var i = 0; i < current.length; i++) {
        if (!identical(current[i], previous[i])) replacedRows++;
        if (!identical(current[i].task, previous[i].task)) replacedTasks++;
      }
      previous = current;
    }
    expect((replacedRows, replacedTasks), (progressSamples, 0));
    expect(storage.metadataReads, metadataReads);

    // Source availability can change while an unrelated transfer is running.
    // The same progress callback must still re-project visibility and restore
    // the exact original ordering when inventory becomes available again.
    Future<List<DownloadItem>> sampleAfterVisibilityChange(
      int bytes, {
      required bool visible,
    }) async {
      final refresh = Completer<List<DownloadItem>>();
      final next = container.listen(downloadsProvider, (_, value) {
        final rows = value.value;
        if (rows != null &&
            rows.any(
              (row) =>
                  row.id == transport.taskId && row.transferredBytes == bytes,
            ) &&
            !refresh.isCompleted) {
          refresh.complete(rows);
        }
      });
      try {
        archiveAvailable = visible;
        transport.report(bytes);
        return await refresh.future;
      } finally {
        next.close();
      }
    }

    final hidden = await sampleAfterVisibilityChange(
      progressSamples + 1,
      visible: false,
    );
    expect(hidden.map((row) => row.id), [transport.taskId]);
    final restored = await sampleAfterVisibilityChange(
      progressSamples + 2,
      visible: true,
    );
    expect(restored.map((row) => row.id), initialIds);
    expect(storage.metadataReads, metadataReads);

    // Only verified logical completion moves the item behind active/failed
    // rows. Never mutate the already-emitted, tie-ordered running collection
    // as completion settles.
    final complete = Completer<List<DownloadItem>>();
    final completeSubscription = container.listen(downloadsProvider, (
      _,
      value,
    ) {
      final rows = value.value;
      if (rows != null &&
          rows.last.status == TaskStatus.complete &&
          !complete.isCompleted) {
        complete.complete(rows);
      }
    });
    try {
      await File(activeRecord.destinationPath)
          .writeAsBytes(List.filled(100, 0));
      transport.report(100, status: DownloadTransportStatus.complete);
      final verified = await complete.future.timeout(
        const Duration(seconds: 5),
      );
      expect(
        verified.take(verified.length - 1).map((row) => row.id),
        unorderedEquals(initialIds.where((id) => id != transport.taskId)),
      );
      expect(verified.last.id, transport.taskId);
      expect(verified.last.progress, 1);
      expect(restored[activeIndex].status, TaskStatus.running);
      expect(restored.map((row) => row.id), initialIds);
      expect(
        (await store.get(activeRecord.logicalId))?.completedAtMillis,
        isNotNull,
      );
    } finally {
      completeSubscription.close();
    }
  });

  test('C64 actual durable unique projection visibility misses', () async {
    const rowCount = 400;
    const steadySamples = 6;
    const visibilitySamples = 24;
    final root = await Directory.systemTemp.createTemp('aw-c64-projection-');
    addTearDown(() => root.delete(recursive: true));
    final records = [
      for (var i = 0; i < rowCount + 3; i++)
        _record(i, root.path).copyWith(sourceDescriptor: {
          'providerId': i == rowCount
              ? 'forbidden'
              : i.isOdd
              ? 'archive'
              : 'base',
        }),
    ];
    final store = InMemoryLogicalDownloadStoreV2();
    for (final record in records) {
      await store.put(record);
    }
    final active = records.first;
    final transport = _Transport(active.taskId);
    final resolver = StaticSourceResolverV2();
    var archiveAvailable = true;
    final manager = DownloadManagerV2(
      store: store,
      gateway: _Gateway(transport),
      sourceResolver: resolver,
      sourceAllowed: (descriptor) =>
          descriptor['providerId'] != 'forbidden' &&
          (archiveAvailable || descriptor['providerId'] != 'archive'),
    );
    final storage = _Storage(records, overrides: {
      // Wrong nested key type, and a direct explicit conflicting owner.
      records[rowCount + 1].logicalId.value: {
        'logicalId': records[rowCount + 1].logicalId.value,
        'item': <int, String>{10: 'not a media object'},
      },
      records[rowCount + 2].logicalId.value: {
        'logicalId': 'foreign-owner',
        'item': {'title': 'Must remain hidden', 'url': '/foreign-owner'},
      },
    });
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        downloadManagerV2Provider.overrideWithValue(manager),
        logicalDownloadStoreV2Provider.overrideWithValue(store),
        storageServiceProvider.overrideWithValue(storage),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await manager.dispose();
      await transport.updates.close();
    });
    await manager.initialize().timeout(const Duration(seconds: 30));
    final ready = Completer<void>();
    final subscription = container.listen(downloadsProvider, (_, value) {
      if (!ready.isCompleted && storage.metadataReads >= 2 && value.hasValue) {
        ready.complete();
      }
    });
    addTearDown(subscription.close);
    await ready.future.timeout(const Duration(seconds: 5));
    await Future<void>.delayed(Duration.zero);

    Future<List<DownloadItem>> sample(int bytes, bool visible) async {
      final result = Completer<List<DownloadItem>>();
      final subscription = container.listen(downloadsProvider, (_, value) {
        final rows = value.value;
        if (rows != null && !result.isCompleted && rows.any((row) =>
            row.id == transport.taskId && row.transferredBytes == bytes)) {
          result.complete(rows);
        }
      });
      try {
        archiveAvailable = visible;
        transport.report(bytes);
        return await result.future.timeout(const Duration(seconds: 5));
      } finally {
        subscription.close();
      }
    }

    // Establish running status before the measured steady projection phase.
    final initial = await sample(1, true);
    final initialRows = {for (final row in initial) row.id: row};
    final initialIds = [for (final row in initial) row.id];
    final expectedHidden = [
      for (var i = 0; i < rowCount; i += 2) records[i].taskId,
    ];
    final allIds = [for (final record in records.take(rowCount)) record.taskId];
    expect(initialIds, unorderedEquals(allIds));
    expect(initial, hasLength(rowCount));
    expect(initial.first.timestamp, 0);
    expect(initial.last.timestamp, (rowCount - 1) ~/ 2);
    final reads = storage.metadataReads;
    final wire = <Object?>[];
    var replacedRows = 0;
    var retainedTasks = 0;
    var previous = initial;
    void verify(List<DownloadItem> rows, int bytes, bool visible) {
      expect(rows.map((row) => row.id), visible ? initialIds : expectedHidden);
      expect(rows, hasLength(visible ? rowCount : rowCount ~/ 2));
      for (final row in rows) {
        final original = initialRows[row.id]!;
        expect(identical(row.task, original.task), isTrue);
        retainedTasks++;
        if (row.id == active.taskId) {
          expect(row.status, TaskStatus.running);
          expect(row.transferredBytes, bytes);
          expect(row.progress, bytes / 100);
          expect(row.activeConnections, bytes % 2 + 1);
        } else {
          expect(identical(row, original), isTrue);
          expect(row.status, TaskStatus.failed);
        }
      }
      expect(storage.metadataReads, reads);
      wire.add([bytes, visible, rows.map(_c64RowWire).toList()]);
    }

    // C64_STEADY_BEGIN
    for (var i = 0; i < steadySamples; i++) {
      final bytes = i + 2;
      final rows = await sample(bytes, true);
      verify(rows, bytes, true);
      for (var j = 0; j < rows.length; j++) {
        if (!identical(rows[j], previous[j])) replacedRows++;
      }
      previous = rows;
    }
    // C64_STEADY_END
    expect(replacedRows, steadySamples);

    // C64_UNIQUE_BEGIN
    for (var i = 0; i < visibilitySamples; i++) {
      final bytes = steadySamples + 2 + i;
      final visible = i.isOdd;
      final rows = await sample(bytes, visible);
      verify(rows, bytes, visible);
    }
    // C64_UNIQUE_END
    expect(retainedTasks, steadySamples * rowCount + 7200);
    expect(resolver.calls, 0);
    expect((await store.all()).map((r) => r.logicalId), records.map((r) => r.logicalId));
    expect(initial.map((row) => row.id), initialIds);
    expect(initialRows[active.taskId]!.transferredBytes, 1);
    debugPrintSynchronously(
      'C64_PROJECTION_UNIQUE_WIRE ${wire.length} $retainedTasks '
      '${sha256.convert(utf8.encode(jsonEncode(wire)))}',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('C64 actual durable duplicate identity and legacy projection controls', () async {
    const count = 400;
    // Exercise the pre-recovery local presentation, as with an unavailable
    // gateway. Corrupt durable alias keys must not start or acquire writers.
    final base = [
      for (var i = 0; i < count; i++)
        _record(i, 'fixture').copyWith(intent: DownloadUserIntent.failed),
    ];
    final logical = [
      ...base.take(count - 1),
      base.last.copyWith(
        logicalId: base[count - 2].logicalId,
        intent: DownloadUserIntent.paused,
      ),
    ];
    final task = [
      ...base.take(count - 1),
      base.last.copyWith(
        taskId: base[count - 2].taskId,
        intent: DownloadUserIntent.paused,
      ),
    ];
    InMemoryLogicalDownloadStoreV2 aliasStore(List<LogicalDownloadRecordV2> rows) =>
        InMemoryLogicalDownloadStoreV2({
          for (var i = 0; i < rows.length; i++) 'fixture-key-$i': rows[i].toJson(),
        });

    final logicalStore = aliasStore(logical);
    final logicalRecords = await logicalStore.all();
    expect(logicalRecords, hasLength(count));
    expect(logicalRecords.last.logicalId, logicalRecords[count - 2].logicalId);
    expect(logicalRecords.last.taskId, isNot(logicalRecords[count - 2].taskId));
    final logicalMetadata = _Storage(logicalRecords).metadata();
    final logicalReference = _c64Reference(logicalRecords, logicalMetadata);
    expect(logicalReference, hasLength(count - 1));
    expect(logicalReference.last.status, TaskStatus.paused);
    // C64_LOGICAL_BEGIN
    final logicalRows = await _c64OfflineProjection(logicalStore, logicalMetadata);
    // C64_LOGICAL_END
    expect(logicalRows.map(_c64OrderWire), logicalReference.map(_c64OrderWire));

    final taskStore = aliasStore(task);
    final taskRecords = await taskStore.all();
    expect(taskRecords, hasLength(count));
    expect(taskRecords.last.taskId, taskRecords[count - 2].taskId);
    expect(taskRecords.last.logicalId, isNot(taskRecords[count - 2].logicalId));
    final taskMetadata = _Storage(taskRecords).metadata();
    final taskReference = _c64Reference(taskRecords, taskMetadata);
    expect(taskReference, hasLength(count));
    expect(taskReference.where((r) => r.id == taskRecords.last.taskId), hasLength(2));
    // C64_TASK_BEGIN
    final taskRows = await _c64OfflineProjection(taskStore, taskMetadata);
    // C64_TASK_END
    expect(taskRows.map(_c64OrderWire), taskReference.map(_c64OrderWire));

    // The persisted decoder rejects a blank ID. The store interface can
    // still supply typed legacy rows, so prove the original graph fallback
    // (including URL aliases) using that exact public seam, without storage
    // mutation or allowing the recovery gate to start.
    final legacyRecords = [
      ...base.take(20),
      base[20].copyWith(logicalId: const DownloadLogicalId(' ')),
      base[21].copyWith(
        logicalId: const DownloadLogicalId('  '),
        intent: DownloadUserIntent.paused,
      ),
    ];
    final legacyMetadata = _Storage(legacyRecords.take(20).toList()).metadata();
    for (final record in legacyRecords.skip(20)) {
      legacyMetadata[record.taskId] = {
        'timestamp': record.updatedAtMillis ~/ 2,
        'trackingUrl': '/legacy-shared',
        'item': {'title': 'Legacy row', 'url': '/legacy'},
      };
      expect(LogicalDownloadRecordV2.fromJson(record.toJson()), isNull);
    }
    final legacyReference = _c64Reference(legacyRecords, legacyMetadata);
    expect(legacyReference, hasLength(21));
    expect(legacyReference.last.id, legacyRecords.last.taskId);
    // C64_LEGACY_BEGIN
    final legacyRows = await _c64OfflineProjection(
      _C64InitialStore(legacyRecords), legacyMetadata,
    );
    // C64_LEGACY_END
    expect(legacyRows.map(_c64OrderWire), legacyReference.map(_c64OrderWire));
    final wire = [
      for (final rows in [logicalRows, taskRows, legacyRows])
        rows.map(_c64RowWire).toList(),
    ];
    debugPrintSynchronously(
      'C64_PROJECTION_FALLBACK_WIRE ${logicalRows.length} ${taskRows.length} '
      '${legacyRows.length} ${sha256.convert(utf8.encode(jsonEncode(wire)))}',
    );
  }, timeout: const Timeout(Duration(seconds: 30)));
}

List<Object?> _c64OrderWire(DownloadItem row) => [
  row.logicalId, row.id, row.status.name, row.timestamp, row.trackingUrl,
  row.destinationPath.split('/').last,
];

List<Object?> _c64RowWire(DownloadItem row) => [
  ..._c64OrderWire(row), row.progress, row.transferredBytes, row.totalBytes,
  row.parallelChunks, row.activeConnections, row.item.title, row.task.metaData,
  row.artworkMetadataVerified,
];

// Actual stock public grouping stays unchanged on both trees. Form an
// independent input in durable order, using its same metadata selection and
// timestamp comparator to protect tie ordering, choosing no private shortcut.
List<DownloadItem> _c64Reference(
  List<LogicalDownloadRecordV2> records,
  Map<String, Map<String, dynamic>> metadata,
) {
  final input = [
    for (final record in records)
      DownloadItem(
        task: DownloadTaskPresentation(taskId: record.taskId, url: ''),
        status: record.intent == DownloadUserIntent.paused
            ? TaskStatus.paused
            : TaskStatus.failed,
        progress: 0,
        item: MultimediaItem.fromJson(Map<String, dynamic>.from(
          (metadata[record.logicalId.value] ?? metadata[record.taskId]!)['item'] as Map,
        )),
        logicalId: record.logicalId.value,
        timestamp: (metadata[record.logicalId.value] ?? metadata[record.taskId]!)['timestamp'] as int,
        trackingUrl: (metadata[record.logicalId.value] ?? metadata[record.taskId]!)['trackingUrl'] as String,
        destinationPath: record.destinationPath,
      ),
  ]..sort((a, b) => a.timestamp.compareTo(b.timestamp));
  // This fixture has only active-category statuses (failed/paused).
  return List<DownloadItem>.of(collapseDuplicateDownloads(input).visible)
    ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
}

final class _C64OfflineGateway extends Fake implements BackgroundDownloaderGateway {
  @override
  Future<void> initialize() => Completer<void>().future;
}

final class _C64InitialStore extends Fake implements LogicalDownloadStoreV2 {
  _C64InitialStore(this.records);
  final List<LogicalDownloadRecordV2> records;

  @override
  Future<List<LogicalDownloadRecordV2>> all() async => List.of(records);
}

final class _C64FixedMetadata extends MemoryStorageService {
  _C64FixedMetadata(this.rows);
  final Map<String, Map<String, dynamic>> rows;

  @override
  Future<Map<String, Map<String, dynamic>>> getAllDownloadMetadata() async => rows;
}

Future<List<DownloadItem>> _c64OfflineProjection(
  LogicalDownloadStoreV2 store,
  Map<String, Map<String, dynamic>> metadata,
) async {
  final resolver = StaticSourceResolverV2();
  final manager = DownloadManagerV2(
    store: store,
    gateway: _C64OfflineGateway(),
    sourceResolver: resolver,
  );
  final container = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      downloadManagerV2Provider.overrideWithValue(manager),
      logicalDownloadStoreV2Provider.overrideWithValue(store),
      storageServiceProvider.overrideWithValue(_C64FixedMetadata(metadata)),
    ],
  );
  try {
    return await container.read(downloadsProvider.future).timeout(const Duration(seconds: 5));
  } finally {
    container.dispose();
    await manager.dispose();
    expect(resolver.calls, 0);
  }
}

LogicalDownloadRecordV2 _record(int i, String directory) {
  final id = logicalDownloadIdFor(
    animeId: 'local-fixture',
    episodeKey: '$i',
    variantKey: 'test',
  );
  return LogicalDownloadRecordV2(
    schemaVersion: kLogicalDownloadSchemaVersionV2,
    logicalId: id,
    mediaId: 'local-fixture',
    unitKey: '$i',
    variantKey: 'test',
    generation: 1,
    taskId: taskIdForGeneration(id, 1),
    intent: i == 0 ? DownloadUserIntent.active : DownloadUserIntent.failed,
    destinationPath: '$directory/row-reuse-test-$i.mp4',
    sourceDescriptor: {'providerId': i == 0 ? 'test' : 'archive'},
    expectedBytes: 100,
    updatedAtMillis: i,
  );
}

final class _Storage extends MemoryStorageService {
  _Storage(this.records, {this.overrides = const {}});
  final List<LogicalDownloadRecordV2> records;
  final Map<String, Map<String, dynamic>> overrides;
  int metadataReads = 0;

  @override
  Future<Map<String, Map<String, dynamic>>> getAllDownloadMetadata() async {
    metadataReads++;
    return metadata();
  }

  Map<String, Map<String, dynamic>> metadata() => {
      for (final record in records)
        record.logicalId.value: {
          'logicalId': record.logicalId.value,
          'timestamp': record.updatedAtMillis ~/ 2,
          'trackingUrl': '/episode/${record.unitKey}',
          'item': MultimediaItem(
            title: 'Local fixture',
            url: '/local-fixture',
            posterUrl: '',
          ).toJson(),
        },
      ...overrides,
    };
}

final class _Gateway implements BackgroundDownloaderGateway {
  _Gateway(this.transport);
  final _Transport transport;

  @override
  Future<void> initialize() async {}

  @override
  Future<DownloadTransportHandle?> attach(String taskId) async =>
      taskId == transport.taskId ? transport : null;

  @override
  Future<List<DownloadTransportHandle>> rehydrate() async => [transport];

  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) async =>
      throw StateError('Fixture only attaches the existing active transport');

  @override
  Future<void> removeTracking(String taskId) async {}
}

final class _Transport implements DownloadTransportHandle {
  _Transport(this.taskId);
  @override
  final String taskId;

  final updates = StreamController<DownloadTransportSnapshot>.broadcast();
  int _sent = 0;
  var _status = DownloadTransportStatus.queued;

  @override
  DownloadTransportSnapshot get current => DownloadTransportSnapshot(
    taskId: taskId,
    status: _status,
    progress: _sent / 100,
    transferredBytes: _sent,
    totalBytes: 100,
    activeConnections: _sent % 2 + 1,
  );

  void report(
    int bytes, {
    DownloadTransportStatus status = DownloadTransportStatus.running,
  }) {
    _status = status;
    _sent = bytes;
    updates.add(current);
  }

  @override
  Stream<DownloadTransportSnapshot> get snapshots => updates.stream;

  @override
  Future<bool> cancel() async => true;

  @override
  Future<bool> pause() async => true;

  @override
  Future<bool> resume() async => true;
}
