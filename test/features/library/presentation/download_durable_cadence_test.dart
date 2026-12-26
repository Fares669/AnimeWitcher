import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../core/services/download_v2/download_v2_test_support.dart';
import '../../../support/memory_storage_service.dart';

const _park = bool.fromEnvironment('AW_DURABLE_PARK', defaultValue: true);
const _bytes = 8;
const _history = 192;

final class _Trace {
  final due = <Duration>[];
  final failure = StateError('synthetic durable read failure');
  int errors = 0;
  int inspected = 0;
  int connectionTicks = 0;
  bool inDurableCallback = false;
  late Stopwatch stopwatch;

  void recordDurableCallback(void Function() callback) {
    due.add(stopwatch.elapsed);
    final before = inDurableCallback;
    inDurableCallback = true;
    try {
      callback();
    } finally {
      inDurableCallback = before;
    }
  }

  Future<void> watch(Future<void> Function() action) => runZoned(
    () async {
      stopwatch = clock.stopwatch()..start();
      await action();
    },
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, delay, callback) {
        if (!StackTrace.current.toString().contains(
          '_DurableRefreshCadence._arm',
        )) {
          return parent.createTimer(zone, delay, callback);
        }
        return parent.createTimer(
          zone,
          delay,
          () => recordDurableCallback(callback),
        );
      },
      createPeriodicTimer: (self, parent, zone, period, callback) {
        if (!StackTrace.current.toString().contains(
          'DownloadsNotifier.build',
        )) {
          return parent.createPeriodicTimer(zone, period, callback);
        }
        if (period == const Duration(seconds: 2)) {
          return parent.createPeriodicTimer(zone, period, (timer) {
            connectionTicks++;
            callback(timer);
          });
        }
        if (period != const Duration(seconds: 30)) {
          return parent.createPeriodicTimer(zone, period, callback);
        }
        return parent.createPeriodicTimer(
          zone,
          period,
          (timer) => recordDurableCallback(() => callback(timer)),
        );
      },
      handleUncaughtError: (self, parent, zone, error, stack) {
        if (identical(error, failure)) {
          errors++;
        } else {
          parent.handleUncaughtError(zone, error, stack);
        }
      },
    ),
  );
}

final class _CountedRows extends ListBase<LogicalDownloadRecordV2> {
  _CountedRows(this.rows, this.trace);
  final List<LogicalDownloadRecordV2> rows;
  final _Trace trace;
  @override
  int get length => rows.length;
  @override
  set length(int value) => rows.length = value;
  @override
  LogicalDownloadRecordV2 operator [](int index) {
    if (trace.inDurableCallback) trace.inspected++;
    return rows[index];
  }

  @override
  void operator []=(int index, LogicalDownloadRecordV2 value) =>
      rows[index] = value;
}

final class _Store implements LogicalDownloadStoreV2 {
  _Store(this.trace);
  final _Trace trace;
  final inner = InMemoryLogicalDownloadStoreV2();
  bool failNextPoll = false;
  int reads = 0;
  int durableReads = 0;
  @override
  Future<List<LogicalDownloadRecordV2>> all() async {
    reads++;
    if (trace.inDurableCallback) {
      durableReads++;
      if (failNextPoll) {
        failNextPoll = false;
        throw trace.failure;
      }
    }
    return _CountedRows(await inner.all(), trace);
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

final class _Storage extends MemoryStorageService {
  final rows = <String, Map<String, dynamic>>{};
  var durableReads = 0;
  Completer<void>? hold;
  void remember(DownloadLogicalId id, String title) {
    rows[id.value] = {
      'logicalId': id.value,
      'timestamp': 1,
      'item': MultimediaItem(
        title: title,
        url: '/fixture/download',
        posterUrl: '',
      ).toJson(),
    };
  }

  @override
  Future<Map<String, Map<String, dynamic>>> getAllDownloadMetadata() async {
    final snapshot = Map<String, Map<String, dynamic>>.of(rows);
    if (StackTrace.current.toString().contains(
      'DownloadsNotifier._reloadDurableState',
    )) {
      durableReads++;
      await hold?.future;
    }
    return snapshot;
  }
}

final class _Handle implements DownloadTransportHandle {
  _Handle(this.taskId);
  @override
  final String taskId;
  final stream = StreamController<DownloadTransportSnapshot>.broadcast(
    sync: true,
  );
  DownloadTransportStatus status = DownloadTransportStatus.running;
  int connections = 3;
  @override
  DownloadTransportSnapshot get current => DownloadTransportSnapshot(
    taskId: taskId,
    status: status,
    progress: 0.5,
    transferredBytes: 4,
    totalBytes: _bytes,
    activeConnections: connections,
  );
  @override
  Stream<DownloadTransportSnapshot> get snapshots => stream.stream;
  void emit() => stream.add(current);
  @override
  Future<bool> pause() async {
    status = DownloadTransportStatus.paused;
    connections = 0;
    emit();
    return true;
  }

  @override
  Future<bool> resume() async {
    status = DownloadTransportStatus.running;
    connections = 3;
    emit();
    return true;
  }

  @override
  Future<bool> cancel() async {
    status = DownloadTransportStatus.canceled;
    connections = 0;
    emit();
    return true;
  }
}

final class _Gateway implements BackgroundDownloaderGateway {
  _Gateway({this.opening});
  final Completer<void>? opening;
  final handles = <String, _Handle>{};
  int started = 0;
  @override
  Future<void> initialize() async => await opening?.future;
  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) async {
    started++;
    return handles[spec.taskId] = _Handle(spec.taskId);
  }

  @override
  Future<DownloadTransportHandle?> attach(String taskId) async =>
      handles[taskId];
  @override
  Future<List<DownloadTransportHandle>> rehydrate() async =>
      handles.values.toList();
  @override
  Future<void> removeTracking(String taskId) async {}
}

DownloadLogicalId _id(String item) => logicalDownloadIdFor(
  animeId: 'fixture',
  episodeKey: item,
  variantKey: 'benchmark',
);

LogicalDownloadRecordV2 _record(int n, String folder, {bool canceled = false}) {
  final id = _id('archive-$n');
  return LogicalDownloadRecordV2(
    schemaVersion: kLogicalDownloadSchemaVersionV2,
    logicalId: id,
    mediaId: 'fixture',
    unitKey: 'archive-$n',
    variantKey: 'benchmark',
    generation: 1,
    taskId: taskIdForGeneration(id, 1),
    intent: canceled ? DownloadUserIntent.canceled : DownloadUserIntent.active,
    destinationPath: '$folder/archive-$n.mp4',
    sourceDescriptor: const {},
    expectedBytes: _bytes,
    updatedAtMillis: n + 1,
    completedAtMillis: canceled ? null : n + 1,
  );
}

void main() {
  testWidgets(
    'no periodic durable scans for retained archive while transport startup is offline',
    (tester) async {
      final trace = _Trace();
      final store = _Store(trace);
      final storage = _Storage();
      final offline = Completer<void>();
      final gateway = _Gateway(opening: offline);
      final manager = DownloadManagerV2(
        store: store,
        gateway: gateway,
        sourceResolver: StaticSourceResolverV2(),
      );
      final container = ProviderContainer(
        overrides: [
          downloadManagerV2Provider.overrideWithValue(manager),
          logicalDownloadStoreV2Provider.overrideWithValue(store),
          storageServiceProvider.overrideWithValue(storage),
        ],
      );
      try {
        await trace.watch(() async {
          for (var i = 0; i < _history + 8; i++) {
            final r = _record(i, '/fake', canceled: i >= _history);
            await store.put(r);
            storage.remember(r.logicalId, 'Archive $i');
          }
          final subscription = container.listen(downloadsProvider, (_, __) {});
          addTearDown(subscription.close);
          for (var i = 0; i < 5; i++) {
            await tester.pump();
          }
          expect(
            container.read(downloadsProvider).requireValue,
            hasLength(_history),
          );
          expect(offline.isCompleted, isFalse);
          final before = store.reads;
          await tester.pump(const Duration(minutes: 5));
          expect(
            container.read(downloadsProvider).requireValue,
            hasLength(_history),
          );
          expect(store.reads, before);
          expect(trace.due, hasLength(_park ? 0 : 10));
          expect(trace.inspected, _park ? 0 : 2000);
          expect(trace.connectionTicks, 150);
          expect(gateway.started, 0);
          print(
            'DURABLE_POLL_ARCHIVE seconds=300 rows=200 callbacks=${trace.due.length} scanned=${trace.inspected} stores=${store.durableReads} connections=${trace.connectionTicks}',
          );
          container.dispose();
          final late = trace.due.length;
          await tester.pump(const Duration(minutes: 1));
          expect(trace.due, hasLength(late));
        });
      } finally {
        container.dispose();
        unawaited(manager.dispose());
        await tester.pump();
      }
    },
  );

  testWidgets(
    'idle-to-pending rejoins original phase and retries failed and overlapping reads',
    (tester) async {
      final folder = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('aw-durable-clock-'),
      ))!;
      final trace = _Trace();
      final store = _Store(trace);
      final storage = _Storage();
      final gateway = _Gateway();
      final manager = DownloadManagerV2(
        store: store,
        gateway: gateway,
        sourceResolver: StaticSourceResolverV2(expectedBytes: _bytes),
      );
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
        for (final handle in gateway.handles.values) {
          await handle.stream.close();
        }
        await folder.delete(recursive: true);
      });
      await tester.runAsync(() async {
        await manager.initialize();
      });
      await trace.watch(() async {
        final subscription = container.listen(downloadsProvider, (_, __) {});
        addTearDown(subscription.close);
        for (var i = 0; i < 5; i++) {
          await tester.pump();
        }
        expect(container.read(downloadsProvider).requireValue, isEmpty);
        await tester.pump(const Duration(seconds: 17));
        final id = _id('live');
        storage.remember(id, 'Live chapter');
        final started = (await tester.runAsync(
          () => manager.start(
            DownloadStartRequestV2(
              logicalId: id,
              mediaId: 'fixture',
              unitKey: 'live',
              variantKey: 'benchmark',
              destinationPath: '${folder.path}/live.mp4',
              sourceDescriptor: const {},
              expectedBytes: _bytes,
              allowPause: true,
              retries: 1,
              parallelChunks: 1,
            ),
          ),
        ))!;
        await tester.pump();
        final handle = gateway.handles[started.taskId]!;
        expect(
          container.read(downloadsProvider).requireValue.single.status,
          TaskStatus.running,
        );
        expect(
          container
              .read(downloadsProvider)
              .requireValue
              .single
              .activeConnections,
          3,
        );
        handle.connections = 5;
        handle.emit();
        await tester.pump();
        expect(
          container
              .read(downloadsProvider)
              .requireValue
              .single
              .activeConnections,
          5,
        );
        await tester.pump(const Duration(seconds: 12, milliseconds: 999));
        expect(store.durableReads, 0);
        store.failNextPoll = true;
        await tester.pump(const Duration(milliseconds: 1));
        expect(store.durableReads, 1);
        expect(trace.errors, 1);
        expect(trace.due.single, const Duration(seconds: 30));

        // The provider must keep the stock phase after a real pending→paused publication.
        await tester.runAsync(
          () => manager.pause(id, expectedTaskId: started.taskId),
        );
        await tester.pump();
        expect(
          container.read(downloadsProvider).requireValue.single.status,
          TaskStatus.paused,
        );
        await tester.pump(const Duration(seconds: 29, milliseconds: 999));
        expect(store.durableReads, 1);
        // Store-only orphan replacement: there is no transport signal to announce it.
        final old = (await store.get(id))!;
        final next = old.copyWith(
          taskId: taskIdForGeneration(id, 2),
          generation: 2,
          intent: DownloadUserIntent.failed,
          updatedAtMillis: old.updatedAtMillis + 1,
          failureCategory: DownloadFailureCategory.unknown,
          failureMessage: 'fixture',
        );
        await store.put(next);
        storage.remember(id, 'Durable orphan');
        storage.hold = Completer<void>();
        await tester.pump(const Duration(milliseconds: 1));
        expect(store.durableReads, 2);
        expect(storage.durableReads, 1);
        expect(
          container.read(downloadsProvider).requireValue.single.id,
          started.taskId,
        );
        // The next due-time sees the existing read, not a duplicate I/O.
        await tester.pump(const Duration(seconds: 30));
        expect(store.durableReads, 2);
        expect(trace.due, const [
          Duration(seconds: 30),
          Duration(seconds: 60),
          Duration(seconds: 90),
        ]);
        storage.hold!.complete();
        storage.hold = null;
        await tester.pump();
        final recovered = container.read(downloadsProvider).requireValue.single;
        expect(recovered.id, next.taskId);
        expect(recovered.status, TaskStatus.failed);
        expect(recovered.item.title, 'Durable orphan');

        // A real manager stream publication wins over an older async read.
        // The stock race can briefly put the earlier rows back; the candidate
        // must not let that stale result make a fresh timer decision.
        storage.hold = Completer<void>();
        await tester.pump(const Duration(seconds: 30));
        expect(store.durableReads, 3);
        expect(trace.due.last, const Duration(seconds: 120));
        final secondId = _id('newer');
        storage.remember(secondId, 'New manager publication');
        await tester.runAsync(
          () => manager.start(
            DownloadStartRequestV2(
              logicalId: secondId,
              mediaId: 'fixture',
              unitKey: 'newer',
              variantKey: 'benchmark',
              destinationPath: '${folder.path}/newer.mp4',
              sourceDescriptor: const {},
              expectedBytes: _bytes,
              allowPause: true,
              retries: 1,
              parallelChunks: 1,
            ),
          ),
        );
        await tester.pump();
        expect(container.read(downloadsProvider).requireValue, hasLength(2));
        storage.hold!.complete();
        storage.hold = null;
        await tester.pump();
        final overlapRows = container.read(downloadsProvider).requireValue;
        if (_park) expect(overlapRows, hasLength(2));

        // Hold one more durable sample, rebuild the provider on the actual
        // account revision, then complete the stale epoch out of order.
        storage.hold = Completer<void>();
        await tester.pump(const Duration(seconds: 30));
        expect(store.durableReads, 4);
        expect(trace.due.last, const Duration(seconds: 150));
        await store.remove(id);
        await store.remove(secondId);
        final preRebuildReads = store.reads;
        container.read(accountDataRevisionProvider.notifier).bump();
        // Standalone Riverpod container schedules refresh via Timer.zero;
        // a no-duration widget pump only flushes microtasks.
        await tester.pump(const Duration(milliseconds: 1));
        for (var i = 0; i < 5; i++) {
          await tester.pump();
        }
        expect(store.reads, greaterThan(preRebuildReads));
        expect(container.read(downloadsProvider).requireValue, isEmpty);
        storage.hold!.complete();
        storage.hold = null;
        await tester.pump();
        final latest = container.read(downloadsProvider).requireValue;
        if (_park) expect(latest, isEmpty);
        print(
          'DURABLE_POLL_ACTIVE phase=${trace.due.map((d) => d.inSeconds).join(',')} store=${store.durableReads} metadata=${storage.durableReads} errors=${trace.errors}',
        );
        print(
          'DURABLE_POLL_GENERATION overlap=${overlapRows.length} final=${latest.length} gateway=${gateway.started}',
        );
        container.dispose();
        final settled = trace.due.length;
        await tester.pump(const Duration(minutes: 1));
        expect(trace.due, hasLength(settled));
      });
    },
  );
}
