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
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/core/utils/download_progress_data.dart';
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
  test('C65 actual live durable progress maps retain immutable snapshots', () async {
    const rowCount = 400;
    const samples = 80;
    final root = await Directory.systemTemp.createTemp('aw-c65-progress-');
    addTearDown(() => root.delete(recursive: true));
    final records = List.generate(rowCount, (i) => _record(i, root.path));
    final store = InMemoryLogicalDownloadStoreV2();
    for (final record in records) {
      await store.put(record);
    }
    final active = records.first;
    final activeId = active.logicalId.value;
    final transport = _Transport(active.taskId);
    var archiveAvailable = true;
    final resolver = StaticSourceResolverV2();
    final manager = DownloadManagerV2(
      store: store,
      gateway: _Gateway(transport),
      sourceResolver: resolver,
      sourceAllowed: (descriptor) =>
          archiveAvailable || descriptor['providerId'] != 'archive',
    );
    final storage = _Storage(records);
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
    final downloadSubscription = container.listen(downloadsProvider, (_, value) {
      if (!ready.isCompleted && storage.metadataReads >= 2 && value.hasValue) {
        ready.complete();
      }
    });
    addTearDown(downloadSubscription.close);
    await ready.future.timeout(const Duration(seconds: 5));
    // Use the actual watched provider (as the queue and episode controls do).
    final progressSubscription = container.listen(downloadProgressProvider, (_, _) {});
    addTearDown(progressSubscription.close);
    await Future<void>.delayed(Duration.zero);

    Future<Map<String, DownloadProgressData>> sample(int bytes) async {
      final next = Completer<Map<String, DownloadProgressData>>();
      final subscription = container.listen(downloadProgressProvider, (_, value) {
        if (!next.isCompleted && value[activeId]?.transferredBytes == bytes) {
          next.complete(value);
        }
      });
      try {
        transport.report(bytes);
        return await next.future.timeout(const Duration(seconds: 5));
      } finally {
        subscription.close();
      }
    }

    final initial = await sample(1);
    final displayRows = container.read(downloadsProvider).requireValue;
    final keys = [
      for (final row in displayRows) row.logicalId!,
      for (final row in displayRows) row.trackingUrl,
    ];
    expect(initial.keys, keys);
    expect(initial, hasLength(rowCount * 2));
    final archiveIds = [for (final record in records.skip(1)) record.logicalId.value];
    final reads = storage.metadataReads;
    _c65ReadOnly(initial);
    final initialWire = _c65ProgressWire(initial);
    final wire = <Object?>[];
    var identicalArchiveValues = 0;
    var identicalAliases = 0;
    var prior = initial;

    // C65_LIVE_BEGIN
    for (var i = 0; i < samples; i++) {
      final bytes = i + 2;
      final current = await sample(bytes);
      expect(current, isNot(same(prior)));
      expect(current.keys, keys);
      expect(current[activeId]!.taskId, active.taskId);
      expect(current[activeId]!.transferredBytes, bytes);
      expect(current[activeId]!.progress, bytes / 100);
      expect(current[activeId]!.status, TaskStatus.running);
      expect(current[activeId]!.totalSize, 100);
      expect(prior[activeId]!.transferredBytes, bytes - 1);
      for (final id in archiveIds) {
        expect(current[id], same(initial[id]));
        expect(current[id]!.status, TaskStatus.failed);
        identicalArchiveValues++;
      }
      for (final row in displayRows) {
        expect(current[row.trackingUrl], same(current[row.logicalId]));
        identicalAliases++;
      }
      expect(storage.metadataReads, reads);
      wire.add([bytes, _c65ProgressWire(current)]);
      prior = current;
    }
    // C65_LIVE_END
    expect(identicalArchiveValues, (rowCount - 1) * samples);
    expect(identicalAliases, rowCount * samples);
    expect(_c65ProgressWire(initial), initialWire);
    _c65ReadOnly(prior);

    // Revoking a source must not leave old aliases in the current map, but
    // already-published maps are independent snapshots, as before.
    // C65_AUTHORITY_BEGIN
    archiveAvailable = false;
    final hidden = await sample(samples + 2);
    expect(hidden.keys, [activeId, '/episode/0']);
    expect(hidden[activeId], same(hidden['/episode/0']));
    expect(hidden[activeId]!.transferredBytes, samples + 2);
    expect(prior.keys, keys);
    expect(prior[activeId]!.transferredBytes, samples + 1);
    archiveAvailable = true;
    final restored = await sample(samples + 3);
    // C65_AUTHORITY_END
    expect(restored.keys, keys);
    expect(restored[activeId]!.transferredBytes, samples + 3);
    expect(hidden.keys, [activeId, '/episode/0']);
    expect(hidden[activeId]!.transferredBytes, samples + 2);
    for (final id in archiveIds) {
      expect(restored[id], same(initial[id]));
    }
    expect(storage.metadataReads, reads);
    expect(resolver.calls, 0);
    expect(_c65ProgressWire(initial), initialWire);
    wire.add([_c65ProgressWire(hidden), _c65ProgressWire(restored), initialWire]);
    debugPrintSynchronously(
      'C65_PROGRESS_LIVE_WIRE $samples $identicalArchiveValues $identicalAliases '
      '${sha256.convert(utf8.encode(jsonEncode(wire)))}',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('C65 actual progress alias, custom getter and map API controls', () async {
    final trace = <String>[];
    _C65ObservedRow row(String label, String? logicalId, String tracking) =>
        _C65ObservedRow(label, trace, logicalId, tracking);
    final a1 = row('a1', ' a ', '/same');
    final b = row('b', 'b', ' /same ');
    final a2 = row('a2', 'a', 'b');
    final c1 = row('c1', 'c', '/c-link');
    final d = row('d', 'd', ' c ');
    final c2 = row('c2', ' c ', ' /c-link ');
    final e = row('e', 'e', '  ');
    final blank = row('blank', ' ', '/ignored');
    final legacy = row('legacy', null, '/ignored');
    final input = [a1, b, a2, c1, d, c2, e, blank, legacy];
    final notifier = _C65FixedNotifier(input);
    final manager = DownloadManagerV2(
      store: InMemoryLogicalDownloadStoreV2(),
      gateway: _C64OfflineGateway(),
      sourceResolver: StaticSourceResolverV2(),
    );
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        downloadsProvider.overrideWith(() => notifier),
        downloadManagerV2Provider.overrideWithValue(manager),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await manager.dispose();
    });
    await container.read(downloadsProvider.future);
    final wire = <Object?>[];
    // C65_CUSTOM_BEGIN
    final original = container.read(downloadProgressProvider);
    final originalTrace = List<String>.of(trace);
    expect(originalTrace, [
      for (final label in ['a1', 'b', 'a2', 'c1', 'd', 'c2', 'e']) ...[
        '$label:logical', '$label:id', '$label:view:null', '$label:tracking',
      ],
      'blank:logical', 'legacy:logical',
    ]);
    expect(original.keys, ['a', 'b', 'c', 'd', 'e', '/c-link']);
    expect(original['a'], same(a2.data));
    expect(original['b'], same(b.data));
    expect(original['c'], same(c2.data));
    expect(original['/c-link'], same(original['c']));
    expect(original.containsKey('/same'), isFalse);
    final retained = _c65ProgressWire(original);
    final retainedValue = original['c'];
    final mutationTrace = _c65ReadOnly(original);
    wire.add([retained, originalTrace, mutationTrace]);

    // Retarget public/custom rows and mutate their original input collection.
    // The previously returned map and its value references cannot change.
    c2.logical = 'new';
    c2.tracking = '/new';
    c2.data = const DownloadProgressData(
      taskId: 'new-task', progress: 0.75, status: TaskStatus.running,
    );
    input
      ..clear()
      ..add(c2);
    trace.clear();
    notifier.publish(List<DownloadItem>.of(input));
    final replacement = container.read(downloadProgressProvider);
    // C65_CUSTOM_END
    expect(replacement.keys, ['new', '/new']);
    expect(replacement['new'], same(c2.data));
    expect(replacement['/new'], same(c2.data));
    expect(trace, ['c2:logical', 'c2:id', 'c2:view:null', 'c2:tracking']);
    expect(original['c'], same(retainedValue));
    expect(_c65ProgressWire(original), retained);
    wire.add([_c65ProgressWire(replacement), trace.toList(), _c65ReadOnly(replacement)]);

    // A throwing virtual getter must not reach the final-map factory, nor
    // change any old map or read a later row.
    final broken = row('broken', 'bad', '/bad')
      ..trackingFailure = StateError('C65 fixture getter failure');
    trace.clear();
    // C65_ERROR_BEGIN
    notifier.publish([broken, a1]);
    Object? failure;
    try {
      container.read(downloadProgressProvider);
    } catch (error) {
      failure = error;
    }
    // C65_ERROR_END
    expect(failure, isNotNull);
    expect(failure.toString(), contains('C65 fixture getter failure'));
    expect(trace, ['broken:logical', 'broken:id', 'broken:view:null', 'broken:tracking']);
    expect(_c65ProgressWire(original), retained);
    expect(replacement.keys, ['new', '/new']);
    wire.add([failure!.runtimeType.toString(), trace.toList()]);

    // Blank/legacy IDs still cannot initialize the manager.
    final emptyContainer = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        downloadsProvider.overrideWith(() => _C65FixedNotifier([blank, legacy])),
        downloadManagerV2Provider.overrideWith((_) =>
            throw StateError('Legacy fixture must not read V2')),
      ],
    );
    addTearDown(emptyContainer.dispose);
    await emptyContainer.read(downloadsProvider.future);
    trace.clear();
    // C65_EMPTY_BEGIN
    final empty = emptyContainer.read(downloadProgressProvider);
    // C65_EMPTY_END
    expect(empty, isEmpty);
    expect(trace, ['blank:logical', 'legacy:logical']);
    wire.add([_c65ProgressWire(empty), trace.toList(), _c65ReadOnly(empty)]);
    debugPrintSynchronously(
      'C65_PROGRESS_CONTROLS_WIRE ${wire.length} '
      '${sha256.convert(utf8.encode(jsonEncode(wire)))}',
    );
  });
}

List<Object?> _c65ProgressWire(Map<String, DownloadProgressData> map) => [
  for (final entry in map.entries) [
    entry.key, entry.value.taskId, entry.value.progress, entry.value.status.name,
    entry.value.totalSize, entry.value.transferredBytes,
    entry.value.completedPages, entry.value.totalPages,
    entry.value.networkSpeedMBps, entry.value.timeRemaining.inMicroseconds,
  ],
];

List<String> _c65ReadOnly(Map<String, DownloadProgressData> map) {
  // The pinned native factory already returns this same MapView class.
  final stock = Map<String, DownloadProgressData>.unmodifiable(map);
  expect(map.runtimeType, stock.runtimeType);
  final entries = _c65ProgressWire(map);
  final keys = map.keys.toList();
  final iterated = <String>[];
  map.forEach((key, value) {
    iterated.add(key);
    expect(value, same(map[key]));
  });
  expect(iterated, keys);
  expect(map.values, orderedEquals(keys.map((key) => map[key])));
  const value = DownloadProgressData(
    taskId: 'mutation', progress: 0, status: TaskStatus.paused,
  );
  var callbacks = 0;
  final errors = <String>[];
  void reject(void Function() action) {
    try {
      action();
    } on UnsupportedError catch (error) {
      errors.add(error.toString());
      return;
    }
    fail('Unmodifiable progress map accepted a mutation');
  }
  reject(() => map['mutation'] = value);
  reject(() => map.addAll({'mutation': value}));
  reject(() => map.addEntries([const MapEntry('mutation', value)]));
  reject(() => map.remove('mutation'));
  reject(map.clear);
  reject(() => map.putIfAbsent('mutation', () {
    callbacks++;
    return value;
  }));
  reject(() => map.update('mutation', (old) {
    callbacks++;
    return old;
  }, ifAbsent: () {
    callbacks++;
    return value;
  }));
  reject(() => map.updateAll((_, old) {
    callbacks++;
    return old;
  }));
  reject(() => map.removeWhere((_, __) {
    callbacks++;
    return true;
  }));
  final cast = map.cast<Object?, Object?>();
  expect(cast.runtimeType, stock.cast<Object?, Object?>().runtimeType);
  expect(cast.keys, keys);
  reject(() => cast['mutation'] = value);
  reject(cast.clear);
  expect(callbacks, 0);
  expect(errors, hasLength(11));
  expect(errors.toSet(), hasLength(1));
  final clone = map.map((key, value) => MapEntry(key, value));
  clone['mutation'] = value;
  expect(map.containsKey('mutation'), isFalse);
  expect(_c65ProgressWire(map), entries);
  return errors;
}

final class _C65FixedNotifier extends DownloadsNotifier {
  _C65FixedNotifier(this.rows);
  final List<DownloadItem> rows;

  @override
  Future<List<DownloadItem>> build() async => rows;

  void publish(List<DownloadItem> updated) => state = AsyncData(updated);
}

final class _C65ObservedRow extends DownloadItem {
  _C65ObservedRow(this.label, this.trace, this.logical, this.tracking)
    : data = DownloadProgressData(taskId: label, progress: 0.5, status: TaskStatus.running),
      super(
        task: DownloadTaskPresentation(taskId: label, url: '/fixture'),
        status: TaskStatus.running,
        progress: 0.5,
        item: MultimediaItem(title: label, url: '/fixture', posterUrl: ''),
        timestamp: 0,
      );

  final String label;
  final List<String> trace;
  String? logical;
  String tracking;
  DownloadProgressData data;
  StateError? trackingFailure;

  @override
  String? get logicalId {
    trace.add('$label:logical');
    return logical;
  }

  @override
  String get id {
    trace.add('$label:id');
    return data.taskId;
  }

  @override
  String get trackingUrl {
    trace.add('$label:tracking');
    if (trackingFailure case final StateError failure) throw failure;
    return tracking;
  }

  @override
  DownloadProgressData progressViewFor(DownloadTransportSnapshot? snapshot) {
    trace.add('$label:view:${snapshot?.taskId}');
    return data;
  }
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
