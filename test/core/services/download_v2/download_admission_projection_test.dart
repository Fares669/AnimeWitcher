import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_source_resolver_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/download_persistence_worker.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'Hive admission projection preserves decode, box order and errors',
    () async {
      final fixture = await _openHive();
      final hive = fixture.hive;
      final valid = _row(fixture.dir, 'active');
      await hive.put(valid);
      await hive.put(
        _row(fixture.dir, 'paused', intent: DownloadUserIntent.paused),
      );
      await hive.put(_row(fixture.dir, 'no-wait', waiting: false));
      final archived = _row(
        fixture.dir,
        'archive',
        waiting: false,
        complete: true,
      );
      await hive.put(archived);
      final legacy = _row(fixture.dir, 'legacy', stamp: 0).toJson()
        ..['schemaVersion'] = 1
        ..['animeId'] = 'anilist:21'
        ..remove('mediaId')
        ..['episodeKey'] = 'legacy'
        ..remove('unitKey')
        ..remove('allowPause')
        ..remove('enqueuedAtMillis');
      final invalid = _row(fixture.dir, 'invalid').toJson()
        ..['schemaVersion'] = 0;
      await fixture.worker.run('hive.put', [hive.boxName, 'legacy', legacy]);
      await fixture.worker.run('hive.put', [hive.boxName, 'invalid', invalid]);

      final original = (await hive.all()).where(_waits);
      final projected = await hive.admissionRecords();
      expect(projected.map((r) => r.toJson()), original.map((r) => r.toJson()));
      expect(projected, hasLength(2));
      expect(projected.any((row) => row.logicalId == valid.logicalId), isTrue);
      final restoredLegacy = projected.singleWhere(
        (row) => row.unitKey == 'legacy',
      );
      expect(restoredLegacy.queueOrderMillis, 100);

      final unfinished = (await hive.all()).where(
        (row) => row.completedAtMillis == null,
      );
      final capacity = await hive.capacityRecords();
      expect(capacity.map((r) => r.toJson()), unfinished.map((r) => r.toJson()));
      expect(capacity, hasLength(4));
      await hive.put(
        _row(fixture.dir, 'no-wait', waiting: false, complete: true),
      );
      expect(await hive.capacityRecords(), hasLength(3));
      await hive.put(_row(fixture.dir, 'archive', waiting: false));
      expect(
        (await hive.capacityRecords()).map((r) => r.logicalId),
        contains(archived.logicalId),
      );

      // Non-string map keys make the original decoder throw. An invalid
      // non-queue row must not be excluded before attempting the same decode.
      await fixture.worker.run('hive.put', [
        hive.boxName,
        'malformed',
        {1: 'bad key', 'intent': 'canceled', 'completedAtMillis': 101},
      ]);
      await expectLater(hive.all(), throwsA(isA<TypeError>()));
      await expectLater(hive.admissionRecords(), throwsA(isA<TypeError>()));
      await expectLater(hive.capacityRecords(), throwsA(isA<TypeError>()));
    },
  );

  for (final (label, projected, capacity) in [
    ('legacy full read', false, false),
    ('projected queue', true, false),
    ('projected queue and capacity', true, true),
  ]) {
    test(
      'real Hive promotion keeps fresh head, ties and blocked rows ($label)',
      () async {
        final fixture = await _openHive();
        final hive = fixture.hive;
        final store = capacity
            ? _CapacityStore(hive)
            : projected
            ? _ProjectedStore(hive)
            : _TrackingStore(hive);
        final gateway = _ConcurrencyGateway();
        final resolver = _Resolver();
        final manager = DownloadManagerV2(
          store: store,
          gateway: gateway,
          sourceResolver: resolver,
          maxConcurrentDownloads: () => 1,
          sourceAllowed: (descriptor) => descriptor['disabled'] != true,
        );
        addTearDown(manager.dispose);
        await manager.reconcileAdmission();

        final owner = _request(
          episode: 'owner',
          chunks: 1,
          destinationPath: '${fixture.dir}/owner.mp4',
        );
        await manager.start(owner);
        await manager.reconcileAdmission();
        expect(gateway.startedSpecs, hasLength(1));

        for (var i = 0; i < 180; i++) {
          final row = _row(
            fixture.dir,
            'parked-$i',
            intent: i % 4 == 2
                ? DownloadUserIntent.paused
                : i % 4 == 3
                ? DownloadUserIntent.canceled
                : DownloadUserIntent.active,
            waiting: false,
            complete: i % 4 == 0,
            disabled: i % 4 == 1,
          );
          await hive.put(row);
        }
        store.clearReads();
        await manager.stageQueuedDownloadsForBackground();
        expect(store.queueReads, [projected ? 0 : 181]);

        final legacy = _row(fixture.dir, 'legacy-tie', stamp: 0, updated: 9);
        final tied = _row(fixture.dir, 'explicit-tie', stamp: 9, updated: 9000);
        final expected =
            legacy.logicalId.value.compareTo(tied.logicalId.value) < 0
            ? legacy
            : tied;
        final later = identical(expected, legacy) ? tied : legacy;
        final conflict = _row(
          fixture.dir,
          'conflict',
          stamp: 2,
          destination: owner.destinationPath,
        );
        final foreign = _row(fixture.dir, 'foreign', stamp: 3, disabled: true);
        final paused = _row(
          fixture.dir,
          'paused-waiter',
          stamp: 1,
          intent: DownloadUserIntent.paused,
        );
        await hive.put(legacy);
        await hive.put(tied);
        await hive.put(conflict);
        await hive.put(foreign);
        await hive.put(paused);
        store.clearReads();
        await manager.stageQueuedDownloadsForBackground();
        final allLengths = List<int>.from(store.allReads);
        final narrowedLengths = List<int>.from(store.projectedReads);
        // The two path conflict checks still read exact ownership. The slot
        // check never transfers completed rows when capacity is projected.
        expect(allLengths, List.filled(capacity ? 2 : (projected ? 3 : 5), 186));
        expect(narrowedLengths, projected ? [4, 4] : isEmpty);
        expect(store.capacityReads, capacity ? [141] : isEmpty);
        expect(gateway.startedSpecs, hasLength(1));

        // Put a new, older true head after the earlier head's awaited conflict
        // snapshot. The second queue read must see the actual durable insert.
        final newHead = _row(fixture.dir, 'new-head', stamp: 5);
        store.clearReads();
        store.afterAll = (index) async {
          if (index == (projected ? 2 : 3)) {
            await hive.put(newHead);
          }
        };
        await manager.reconcileAdmission();
        store.afterAll = null;
        expect((await hive.get(newHead.logicalId))?.awaitingAdmission, isTrue);
        expect(gateway.startedSpecs, hasLength(1));
        if (projected) {
          expect(store.projectedReads, [4, 5]);
        } else {
          expect(store.allReads, [186, 186, 186, 187]);
        }

        final payload = List<int>.generate(100, (i) => i);
        await File(owner.destinationPath).writeAsBytes(payload);
        gateway.emit(
          gateway.startedSpecs.first.taskId,
          DownloadTransportStatus.complete,
        );
        await gateway.waitForStarts(2, timeout: const Duration(seconds: 18));
        await manager.reconcileAdmission();
        expect(gateway.startedSpecs[1].taskId, newHead.taskId);
        expect(await File(owner.destinationPath).readAsBytes(), payload);
        expect((await hive.get(expected.logicalId))?.awaitingAdmission, isTrue);
        expect((await hive.get(conflict.logicalId))?.awaitingAdmission, isTrue);

        gateway.emit(newHead.taskId, DownloadTransportStatus.failed);
        await gateway.waitForStarts(3, timeout: const Duration(seconds: 18));
        await manager.reconcileAdmission();
        expect(gateway.startedSpecs[2].taskId, expected.taskId);
        expect((await hive.get(later.logicalId))?.awaitingAdmission, isTrue);
        expect((await hive.get(foreign.logicalId))?.awaitingAdmission, isTrue);
        expect(
          (await hive.get(paused.logicalId))?.intent,
          DownloadUserIntent.paused,
        );
        expect(resolver.calls, 3);

        print(
          'DL07_ADMISSION label=$label no_wait=181:${projected ? 0 : 181} '
          'full_reads=$allLengths projected_reads=$narrowedLengths',
        );
      },
      timeout: const Timeout(Duration(seconds: 90)),
    );
  }
}

bool _waits(LogicalDownloadRecordV2 row) =>
    row.intent == DownloadUserIntent.active && row.awaitingAdmission;

Future<
  ({
    String dir,
    DownloadPersistenceWorker worker,
    HiveLogicalDownloadStoreV2 hive,
  })
>
_openHive() async {
  final dir = await Directory.systemTemp.createTemp('aw-dl07-');
  final worker = DownloadPersistenceWorker.forDirectory(dir.path);
  addTearDown(() async {
    await worker.close();
    await dir.delete(recursive: true);
  });
  return (
    dir: dir.path,
    worker: worker,
    hive: HiveLogicalDownloadStoreV2(worker: worker),
  );
}

LogicalDownloadRecordV2 _row(
  String directory,
  String key, {
  int stamp = 100,
  int updated = 100,
  DownloadUserIntent intent = DownloadUserIntent.active,
  bool waiting = true,
  bool complete = false,
  bool disabled = false,
  String? destination,
}) {
  final request = _request(
    episode: key,
    chunks: 1,
    destinationPath: destination ?? '$directory/$key.mp4',
  );
  return LogicalDownloadRecordV2(
    schemaVersion: kLogicalDownloadSchemaVersionV2,
    logicalId: request.logicalId,
    mediaId: request.mediaId,
    unitKey: request.unitKey,
    variantKey: request.variantKey,
    generation: 1,
    taskId: taskIdForGeneration(request.logicalId, 1),
    destinationPath: request.destinationPath,
    sourceDescriptor: {
      ...request.sourceDescriptor,
      if (disabled) 'disabled': true,
      'additionalContext': {
        'scope': ['reader', 'offline'],
      },
    },
    intent: intent,
    awaitingAdmission: waiting,
    enqueuedAtMillis: stamp,
    updatedAtMillis: updated,
    completedAtMillis: complete ? 101 : null,
    expectedBytes: 100,
  );
}

class _TrackingStore implements LogicalDownloadStoreV2 {
  _TrackingStore(this.inner);
  final HiveLogicalDownloadStoreV2 inner;
  final allReads = <int>[];
  final projectedReads = <int>[];
  final capacityReads = <int>[];
  Future<void> Function(int)? afterAll;

  List<int> get queueReads => [...allReads, ...projectedReads];

  void clearReads() {
    allReads.clear();
    projectedReads.clear();
    capacityReads.clear();
  }

  @override
  Future<List<LogicalDownloadRecordV2>> all() async {
    final rows = await inner.all();
    allReads.add(rows.length);
    await afterAll?.call(allReads.length);
    return rows;
  }

  @override
  Future<LogicalDownloadRecordV2?> get(DownloadLogicalId id) => inner.get(id);
  @override
  Future<void> put(LogicalDownloadRecordV2 record) => inner.put(record);
  @override
  Future<void> remove(DownloadLogicalId id) => inner.remove(id);
  @override
  Future<LogicalDownloadRecordV2?> mutate(
    DownloadLogicalId id,
    LogicalDownloadRecordV2? Function(LogicalDownloadRecordV2?) change,
  ) => inner.mutate(id, change);
}

final class _ProjectedStore extends _TrackingStore
    implements LogicalDownloadAdmissionReaderV2 {
  _ProjectedStore(super.inner);

  @override
  Future<List<LogicalDownloadRecordV2>> admissionRecords() async {
    final rows = await inner.admissionRecords();
    projectedReads.add(rows.length);
    return rows;
  }
}

final class _CapacityStore extends _ProjectedStore
    implements LogicalDownloadCapacityReaderV2 {
  _CapacityStore(super.inner);

  @override
  Future<List<LogicalDownloadRecordV2>> capacityRecords() async {
    final rows = await inner.capacityRecords();
    capacityReads.add(rows.length);
    return rows;
  }
}

DownloadStartRequestV2 _request({
  required String episode,
  required int chunks,
  String? destinationPath,
}) {
  final logicalId = logicalDownloadIdFor(
    animeId: 'anilist:21',
    episodeKey: episode,
    variantKey: 'sub:1080p',
  );
  return DownloadStartRequestV2(
    logicalId: logicalId,
    mediaId: 'anilist:21',
    unitKey: episode,
    variantKey: 'sub:1080p',
    destinationPath: destinationPath ?? 'downloads/anime/episode-$episode.mp4',
    sourceDescriptor: <String, Object?>{
      'providerId': 'provider.example',
      'episode': episode,
    },
    allowPause: true,
    retries: 2,
    parallelChunks: chunks,
  );
}

final class _Resolver implements DownloadSourceResolverV2 {
  int calls = 0;
  Future<void> Function(Map<String, Object?> descriptor)? beforeResolve;

  @override
  Future<ResolvedDownloadSourceV2> resolve(
    Map<String, Object?> descriptor,
  ) async {
    calls++;
    await beforeResolve?.call(descriptor);
    return ResolvedDownloadSourceV2(
      url: 'https://example.invalid/${descriptor['episode']}.mp4',
      headers: const <String, String>{},
      expectedBytes: 100,
    );
  }
}

final class _ConcurrencyGateway implements BackgroundDownloaderGateway {
  final List<DownloadTaskSpecV2> startedSpecs = <DownloadTaskSpecV2>[];
  final Map<String, _ConcurrencyHandle> _handles =
      <String, _ConcurrencyHandle>{};
  final List<Completer<void>> _waiters = <Completer<void>>[];

  @override
  Future<void> initialize() async {}

  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) async {
    startedSpecs.add(spec);
    final handle = _ConcurrencyHandle(
      DownloadTransportSnapshot(
        taskId: spec.taskId,
        status: DownloadTransportStatus.running,
        progress: 0,
        totalBytes: 100,
        transferredBytes: 0,
      ),
    );
    _handles[spec.taskId] = handle;
    for (final waiter in List<Completer<void>>.from(_waiters)) {
      if (!waiter.isCompleted) waiter.complete();
    }
    _waiters.clear();
    return handle;
  }

  @override
  Future<DownloadTransportHandle?> attach(String taskId) async =>
      _handles[taskId];

  @override
  Future<List<DownloadTransportHandle>> rehydrate() async =>
      _handles.values.toList(growable: false);

  @override
  Future<void> removeTracking(String taskId) async {}

  _ConcurrencyHandle? handleFor(String taskId) => _handles[taskId];

  void emit(String taskId, DownloadTransportStatus status) {
    _handles[taskId]?.emit(status);
  }

  Future<void> waitForStarts(
    int count, {
    Duration timeout = const Duration(seconds: 2),
  }) async {
    while (startedSpecs.length < count) {
      final waiter = Completer<void>();
      _waiters.add(waiter);
      await waiter.future.timeout(timeout);
    }
  }
}

final class _ConcurrencyHandle implements DownloadTransportHandle {
  _ConcurrencyHandle(this._current);

  DownloadTransportSnapshot _current;
  final StreamController<DownloadTransportSnapshot> _controller =
      StreamController<DownloadTransportSnapshot>.broadcast(sync: true);
  final Completer<void> _resumeSignal = Completer<void>();
  Future<bool> Function()? onResume;
  int resumeCalls = 0;

  @override
  String get taskId => _current.taskId;

  @override
  DownloadTransportSnapshot get current => _current;

  @override
  Stream<DownloadTransportSnapshot> get snapshots => _controller.stream;

  @override
  Future<bool> pause() async => true;

  @override
  Future<bool> resume() async {
    resumeCalls++;
    if (!_resumeSignal.isCompleted) _resumeSignal.complete();
    return onResume?.call() ?? true;
  }

  @override
  Future<bool> cancel() async => true;

  Future<void> waitForResume() =>
      _resumeSignal.future.timeout(const Duration(seconds: 2));

  void emit(DownloadTransportStatus status) {
    _current = DownloadTransportSnapshot(
      taskId: taskId,
      status: status,
      progress: status == DownloadTransportStatus.complete ? 1 : 0.5,
      totalBytes: 100,
      transferredBytes: status == DownloadTransportStatus.complete ? 100 : 50,
      failureCategory: status == DownloadTransportStatus.failed
          ? DownloadFailureCategory.transport
          : null,
    );
    _controller.add(_current);
  }
}
