import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:animewitcher/core/services/download_v2/download_transport_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_source_resolver_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/download_persistence_worker.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final (first, second) in [
    (32, 32), (32, 1), (16, 16), (16, 32),
  ]) {
    test('admission allows concurrent $first + $second connections up to maxConcurrentDownloads', () async {
      final dir = await Directory.systemTemp.createTemp('aw-weighted-cap-');
      addTearDown(() => dir.delete(recursive:true));
      final store = InMemoryLogicalDownloadStoreV2();
      final gateway = _ConcurrencyGateway();
      final selected = Completer<void>(), release = Completer<void>();
      final resolver = _Resolver()..beforeResolve = (d) async {
        if (d['episode']=='a') { selected.complete(); await release.future; }
      };
      final manager = DownloadManagerV2(store:store,gateway:gateway,sourceResolver:resolver,maxConcurrentDownloads:()=>2);
      addTearDown(manager.dispose);
      final a = _request(episode:'a',chunks:first,destinationPath:'${dir.path}/a.mp4');
      final b = _request(episode:'b',chunks:second,destinationPath:'${dir.path}/b.mp4');
      final c = _request(episode:'c',chunks:second,destinationPath:'${dir.path}/c.mp4');
      final aStart=manager.start(a); await selected.future.timeout(const Duration(seconds:5));
      try {
        await manager.start(b);
        expect(gateway.startedSpecs.map((x)=>x.parallelChunks), [second]);
        expect((await store.get(b.logicalId))!.awaitingAdmission, isFalse);
        await manager.start(c);
        expect((await store.get(c.logicalId))!.awaitingAdmission, isTrue);
      } finally { release.complete(); await aStart; }
      final pausing = manager.pause(a.logicalId);
      await Future<void>.delayed(Duration.zero);
      gateway.emit(taskIdForGeneration(a.logicalId, 1), DownloadTransportStatus.paused);
      await pausing;
      await gateway.waitForStarts(3);
      await manager.reconcileAdmission();
      expect(gateway.startedSpecs.map((x)=>x.parallelChunks), [second,first,second]);
    });
  }
  test('held admission reservations skip worker reads and preserve FIFO', () async {
    final directory = await Directory.systemTemp.createTemp('aw-held-slot-');
    addTearDown(() => directory.delete(recursive: true));
    final worker = DownloadPersistenceWorker.forDirectory(directory.path);
    addTearDown(worker.close);
    final store = _AdmissionReadStore(
      HiveLogicalDownloadStoreV2(worker: worker),
    );
    final gateway = _ConcurrencyGateway();
    final arrived = Completer<void>();
    final allowSource = Completer<void>();
    final resolver = _Resolver()
      ..beforeResolve = (descriptor) async {
        if (descriptor['episode'] != 'owner') return;
        arrived.complete();
        await allowSource.future;
      };
    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: resolver,
      maxConcurrentDownloads: () => 1,
    );
    addTearDown(manager.dispose);
    await manager.initialize();

    for (var index = 0; index < 180; index++) {
      final label = 'paused-$index';
      final request = _request(episode: label, chunks: 1);
      await store.put(
        LogicalDownloadRecordV2(
          schemaVersion: kLogicalDownloadSchemaVersionV2,
          logicalId: request.logicalId,
          mediaId: request.mediaId,
          unitKey: request.unitKey,
          variantKey: request.variantKey,
          generation: 1,
          taskId: taskIdForGeneration(request.logicalId, 1),
          destinationPath: '${directory.path}/$label.mp4',
          sourceDescriptor: request.sourceDescriptor,
          intent: DownloadUserIntent.paused,
          updatedAtMillis: 100,
        ),
      );
    }
    DownloadStartRequestV2 episode(String key) => _request(
      episode: key,
      chunks: 1,
      destinationPath: '${directory.path}/$key.mp4',
    );
    final owner = episode('owner');
    final queued = [
      for (var index = 0; index < 4; index++) episode('wait-$index'),
    ];
    final starting = manager.start(owner);
    addTearDown(() async {
      if (!allowSource.isCompleted) allowSource.complete();
      await starting;
    });
    await arrived.future.timeout(const Duration(seconds: 8));
    store.measuring = true;
    final startWatch = Stopwatch()..start();
    for (final request in queued) {
      final result = await manager.start(request);
      final durable = await store.get(request.logicalId);
      expect(result.status, DownloadTransportStatus.queued);
      expect(durable?.awaitingAdmission, isTrue);
      expect(result.taskId, taskIdForGeneration(request.logicalId, 1));
    }
    await manager.reconcileAdmission();
    startWatch.stop();
    store.measuring = false;
    expect(gateway.startedSpecs, isEmpty);
    expect(resolver.calls, 1);
    print(
      'DL06_ADMISSION reads=${store.admissionReads} rows=${store.admissionRows} '
      'elapsed_us=${startWatch.elapsedMicroseconds}',
    );
    const baseline = bool.fromEnvironment('DL06_STOCK');
    if (baseline) {
      expect(store.admissionReads, greaterThanOrEqualTo(4));
      expect(store.admissionRows, greaterThanOrEqualTo(720));
    } else {
      expect(store.admissionReads, 0);
      expect(store.admissionRows, 0);
    }

    allowSource.complete();
    await starting;
    await manager.reconcileAdmission();
    expect(gateway.startedSpecs.map((item) => item.taskId), [
      taskIdForGeneration(owner.logicalId, 1),
    ]);
    for (final (index, request) in queued.indexed) {
      gateway.emit(
        gateway.startedSpecs.last.taskId,
        DownloadTransportStatus.failed,
      );
      await gateway.waitForStarts(
        index + 2,
        timeout: const Duration(seconds: 12),
      );
      await manager.reconcileAdmission();
      expect(
        gateway.startedSpecs.last.taskId,
        taskIdForGeneration(request.logicalId, 1),
      );
      expect(await store.get(request.logicalId), isNotNull);
      expect((await store.get(request.logicalId))?.awaitingAdmission, isFalse);
    }
    expect(resolver.calls, 5);
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('a saturated admission pass does not scan parked owners', () async {
    final directory = await Directory.systemTemp.createTemp('aw-v2-full-slot-');
    addTearDown(() => directory.delete(recursive: true));
    final store = InMemoryLogicalDownloadStoreV2();
    final gateway = _ConcurrencyGateway();
    var parkedAccessChecks = 0;
    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: _Resolver(),
      maxConcurrentDownloads: () => 1,
      sourceAllowed: (descriptor) {
        if (descriptor['parked'] == true) parkedAccessChecks++;
        return true;
      },
    );
    addTearDown(manager.dispose);
    final owner = _request(
      episode: 'owner',
      chunks: 1,
      destinationPath: '${directory.path}/owner.mp4',
    );
    await manager.start(owner);
    await manager.reconcileAdmission();

    Future<void> put(String name, {required bool parked}) async {
      final request = _request(episode: name, chunks: 1);
      await store.put(LogicalDownloadRecordV2(
        schemaVersion: kLogicalDownloadSchemaVersionV2,
        logicalId: request.logicalId,
        mediaId: request.mediaId,
        unitKey: request.unitKey,
        variantKey: request.variantKey,
        generation: 1,
        taskId: taskIdForGeneration(request.logicalId, 1),
        destinationPath: '${directory.path}/$name.mp4',
        sourceDescriptor: {
          ...request.sourceDescriptor,
          if (parked) 'parked': true,
        },
        intent: parked ? DownloadUserIntent.paused : DownloadUserIntent.active,
        awaitingAdmission: !parked,
        updatedAtMillis: 100,
      ));
    }

    for (var index = 0; index < 150; index++) {
      await put('parked-$index', parked: true);
    }
    await put('next-waiter', parked: false);
    await manager.stageQueuedDownloadsForBackground();

    expect(gateway.startedSpecs, hasLength(1));
    expect(parkedAccessChecks, 0);
  });

  test('background admission ignores completed active rows before entitlement', () async {
    final directory = await Directory.systemTemp.createTemp('aw-v2-no-admit-');
    addTearDown(() => directory.delete(recursive: true));
    final store = InMemoryLogicalDownloadStoreV2();
    final gateway = _ConcurrencyGateway();
    var completedChecks = 0;
    var waitingChecks = 0;
    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: _Resolver(),
      maxConcurrentDownloads: () => 1,
      sourceAllowed: (descriptor) {
        if (descriptor['auditCompleted'] == true) completedChecks++;
        if (descriptor['auditWaiter'] == true) waitingChecks++;
        return true;
      },
    );
    addTearDown(manager.dispose);
    final owner = _request(
      episode: 'owner',
      chunks: 1,
      destinationPath: '${directory.path}/owner.mp4',
    );
    await manager.start(owner);
    await manager.reconcileAdmission();

    Future<LogicalDownloadRecordV2> put(
      String name, {
      required bool done,
    }) async {
      final request = _request(episode: name, chunks: 1);
      final record = LogicalDownloadRecordV2(
        schemaVersion: kLogicalDownloadSchemaVersionV2,
        logicalId: request.logicalId,
        mediaId: request.mediaId,
        unitKey: request.unitKey,
        variantKey: request.variantKey,
        generation: 1,
        taskId: taskIdForGeneration(request.logicalId, 1),
        destinationPath: '${directory.path}/$name.mp4',
        sourceDescriptor: {
          ...request.sourceDescriptor,
          if (done) 'auditCompleted': true else 'auditWaiter': true,
        },
        intent: DownloadUserIntent.active,
        awaitingAdmission: !done,
        completedAtMillis: done ? 1 : null,
        updatedAtMillis: 100,
      );
      await store.put(record);
      return record;
    }

    for (var index = 0; index < 150; index++) {
      await put('completed-$index', done: true);
    }
    final waiter = await put('waiter', done: false);
    await manager.stageQueuedDownloadsForBackground();

    const baseline = bool.fromEnvironment('DOWNLOAD_MEASURE_0448_BASELINE');
    print(
      'DOWNLOAD0448 completed_checks=$completedChecks waiting_checks=$waitingChecks',
    );
    if (baseline) {
      expect(completedChecks, greaterThanOrEqualTo(150));
    } else {
      expect(completedChecks, 0);
    }
    expect(waitingChecks, greaterThan(0));
    expect((await store.get(waiter.logicalId))?.awaitingAdmission, isTrue);
    expect(gateway.startedSpecs.map((spec) => spec.taskId), [
      taskIdForGeneration(owner.logicalId, 1),
    ]);
  });

  test(
    'deep persisted queue preserves fresh head, legacy ties and blocked rows',
    () async {
      final dir = await Directory.systemTemp.createTemp('aw-admission-head-');
      addTearDown(() => dir.delete(recursive: true));
      final originalPath = '${dir.path}/owner.mp4';
      final firstRequest = _request(
        episode: 'owner',
        chunks: 1,
        destinationPath: originalPath,
      );
      final store = InMemoryLogicalDownloadStoreV2();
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
      await manager.start(firstRequest);
      await manager.reconcileAdmission();
      expect(gateway.startedSpecs, hasLength(1));
      final payload = List<int>.generate(100, (i) => i);
      await File(originalPath).writeAsBytes(payload);

      LogicalDownloadRecordV2 row(
        String label,
        int enqueue, {
        int updated = 77,
        bool disabled = false,
        bool conflict = false,
        bool paused = false,
      }) {
        final request = _request(episode: label, chunks: 1);
        return LogicalDownloadRecordV2(
          schemaVersion: kLogicalDownloadSchemaVersionV2,
          logicalId: request.logicalId,
          mediaId: request.mediaId,
          unitKey: request.unitKey,
          variantKey: request.variantKey,
          generation: 1,
          taskId: taskIdForGeneration(request.logicalId, 1),
          destinationPath: conflict ? originalPath : '${dir.path}/$label.mp4',
          sourceDescriptor: {
            ...request.sourceDescriptor,
            if (disabled) 'disabled': true,
          },
          intent: paused
              ? DownloadUserIntent.paused
              : DownloadUserIntent.active,
          awaitingAdmission: true,
          enqueuedAtMillis: enqueue,
          updatedAtMillis: updated,
          expectedBytes: 100,
        );
      }

      final legacy = row('legacy-a', 0, updated: 9);
      final tie = row('explicit-b', 9, updated: 9000);
      final expected = legacy.logicalId.value.compareTo(tie.logicalId.value) < 0
          ? legacy
          : tie;
      final next = identical(expected, legacy) ? tie : legacy;
      final conflict = row('owned-destination', 1, conflict: true);
      final disabled = row('disabled', 2, disabled: true);
      final paused = row('paused', 3, paused: true);
      final seeded = [
        legacy,
        tie,
        conflict,
        disabled,
        paused,
        for (var i = 0; i < 512; i++) row('filler-$i', 10 + i * 2),
      ]..shuffle(Random(140282));
      for (final item in seeded) {
        await store.put(item);
      }

      // Real foreground and iOS background staging share current head
      // validation, but neither is allowed to start another owner yet.
      await manager.stageQueuedDownloadsForBackground();
      expect(gateway.startedSpecs, hasLength(1));
      expect(resolver.calls, 1);

      gateway.emit(
        gateway.startedSpecs.single.taskId,
        DownloadTransportStatus.complete,
      );
      await gateway.waitForStarts(2, timeout: const Duration(seconds: 18));
      await manager.reconcileAdmission();
      expect(gateway.startedSpecs.map((spec) => spec.taskId), [
        taskIdForGeneration(firstRequest.logicalId, 1),
        expected.taskId,
      ]);
      expect(resolver.calls, 2);
      expect(
        (await store.get(firstRequest.logicalId))?.completedAtMillis,
        isNotNull,
      );
      expect(await File(originalPath).readAsBytes(), payload);
      expect((await store.get(expected.logicalId))?.awaitingAdmission, isFalse);
      expect((await store.get(next.logicalId))?.awaitingAdmission, isTrue);
      expect((await store.get(conflict.logicalId))?.awaitingAdmission, isTrue);
      expect((await store.get(disabled.logicalId))?.awaitingAdmission, isTrue);
      expect(
        (await store.get(paused.logicalId))?.intent,
        DownloadUserIntent.paused,
      );
    },
    timeout: const Timeout(Duration(seconds: 55)),
  );

  test(
    'verified completion promotes a waiter after an earlier full-slot pump',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'aw-v2-complete-slot-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final file = File('${temp.path}/first.mp4');
      await file.writeAsBytes(List.filled(100, 1));
      final store = _CompletionBlockedStore();
      final gateway = _ConcurrencyGateway();
      final manager = DownloadManagerV2(
        store: store,
        gateway: gateway,
        sourceResolver: _Resolver(),
        maxConcurrentDownloads: () => 1,
      );
      addTearDown(manager.dispose);
      final original = _request(episode: '1', chunks: 1);
      final first = DownloadStartRequestV2(
        logicalId: original.logicalId,
        mediaId: original.mediaId,
        unitKey: original.unitKey,
        variantKey: original.variantKey,
        destinationPath: file.path,
        sourceDescriptor: original.sourceDescriptor,
        allowPause: true,
        retries: 2,
        parallelChunks: 1,
      );
      await manager.start(first);
      await manager.start(_request(episode: '2', chunks: 1));
      gateway.emit(
        gateway.startedSpecs.single.taskId,
        DownloadTransportStatus.complete,
      );
      await store.entered.future;
      try {
        await manager.reconcileAdmission();
        expect(gateway.startedSpecs, hasLength(1));
      } finally {
        store.release.complete();
      }
      await gateway.waitForStarts(2);
      expect((await store.get(first.logicalId))?.completedAtMillis, isNotNull);
    },
  );

  test('slow source resolution reserves a slot without blocking independent starts', () async {
    final store = InMemoryLogicalDownloadStoreV2();
    final gateway = _ConcurrencyGateway();
    final resolver = _Resolver();
    final blocked = Completer<void>();
    final entered = Completer<void>();
    resolver.beforeResolve = (descriptor) async {
      if (descriptor['episode'] == 'slow') {
        entered.complete();
        await blocked.future;
      }
    };
    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: resolver,
      maxConcurrentDownloads: () => 2,
    );
    addTearDown(manager.dispose);
    final slow = manager.start(_request(episode: 'slow', chunks: 1));
    await entered.future;
    try {
      final fast = await manager
          .start(_request(episode: 'fast', chunks: 1))
          .timeout(const Duration(seconds: 1));
      expect(fast.status, DownloadTransportStatus.running);
      final waiting = await manager
          .start(_request(episode: 'waiting', chunks: 1))
          .timeout(const Duration(seconds: 1));
      expect(waiting.status, DownloadTransportStatus.queued);
      expect(gateway.startedSpecs, hasLength(1));
    } finally {
      blocked.complete();
      await slow;
    }
  });

  test(
    'logical concurrency caps episodes without counting package chunks',
    () async {
      final store = InMemoryLogicalDownloadStoreV2();
      final gateway = _ConcurrencyGateway();
      final resolver = _Resolver();
      final manager = DownloadManagerV2(
        store: store,
        gateway: gateway,
        sourceResolver: resolver,
        maxConcurrentDownloads: () => 1,
      );
      addTearDown(manager.dispose);

      final first = _request(episode: '1', chunks: 16);
      final second = _request(episode: '2', chunks: 16);

      final firstSnapshot = await manager.start(first);
      expect(firstSnapshot.status, DownloadTransportStatus.running);
      expect(gateway.startedSpecs, hasLength(1));
      expect(gateway.startedSpecs.single.parallelChunks, 16);
      expect(resolver.calls, 1);

      final secondSnapshot = await manager.start(second);
      expect(secondSnapshot.status, DownloadTransportStatus.queued);
      expect(gateway.startedSpecs, hasLength(1));
      expect(resolver.calls, 1);

      final queuedRecord = await store.get(second.logicalId);
      expect(queuedRecord, isNotNull);
      expect(queuedRecord!.awaitingAdmission, isTrue);
      expect(queuedRecord.intent, DownloadUserIntent.active);

      gateway.emit(
        gateway.startedSpecs.first.taskId,
        DownloadTransportStatus.failed,
      );
      await gateway.waitForStarts(2);

      expect(resolver.calls, 2);
      expect(gateway.startedSpecs, hasLength(2));
      expect(gateway.startedSpecs.last.parallelChunks, 16);
      expect(gateway.startedSpecs.last.taskId, queuedRecord.taskId);
      expect((await store.get(second.logicalId))?.awaitingAdmission, isFalse);
    },
  );

  test(
    'resume waits for an episode slot and keeps the exact paused handle',
    () async {
      final store = InMemoryLogicalDownloadStoreV2();
      final gateway = _ConcurrencyGateway();
      final resolver = _Resolver();
      final manager = DownloadManagerV2(
        store: store,
        gateway: gateway,
        sourceResolver: resolver,
        maxConcurrentDownloads: () => 1,
      );
      addTearDown(manager.dispose);

      final first = _request(episode: '1', chunks: 4);
      final second = _request(episode: '2', chunks: 4);

      await manager.start(first);
      final firstTaskId = gateway.startedSpecs.single.taskId;
      final firstHandle = gateway.handleFor(firstTaskId)!;

      final pauseFuture = manager.pause(first.logicalId);
      await Future<void>.delayed(Duration.zero);
      gateway.emit(firstTaskId, DownloadTransportStatus.paused);
      await pauseFuture;

      await manager.start(second);
      final secondTaskId = gateway.startedSpecs.last.taskId;
      expect(gateway.startedSpecs, hasLength(2));

      final queuedResume = await manager.resume(first.logicalId);
      expect(queuedResume.status, DownloadTransportStatus.queued);
      expect(firstHandle.resumeCalls, 0);
      expect((await store.get(first.logicalId))?.taskId, firstTaskId);
      expect((await store.get(first.logicalId))?.generation, 1);
      expect((await store.get(first.logicalId))?.awaitingAdmission, isTrue);

      gateway.emit(secondTaskId, DownloadTransportStatus.failed);
      await firstHandle.waitForResume();

      expect(firstHandle.resumeCalls, 1);
      expect(gateway.startedSpecs, hasLength(2));
      expect((await store.get(first.logicalId))?.taskId, firstTaskId);
      expect((await store.get(first.logicalId))?.generation, 1);
      expect((await store.get(first.logicalId))?.awaitingAdmission, isFalse);
    },
  );

  test(
    'queued resume failure preserves paused generation without fresh start',
    () async {
      final store = InMemoryLogicalDownloadStoreV2();
      final gateway = _ConcurrencyGateway();
      final resolver = _Resolver();
      final manager = DownloadManagerV2(
        store: store,
        gateway: gateway,
        sourceResolver: resolver,
        maxConcurrentDownloads: () => 1,
      );
      addTearDown(manager.dispose);

      final first = _request(episode: '1', chunks: 4);
      final second = _request(episode: '2', chunks: 4);

      await manager.start(first);
      final firstTaskId = gateway.startedSpecs.single.taskId;
      final firstHandle = gateway.handleFor(firstTaskId)!;

      final pauseFuture = manager.pause(first.logicalId);
      await Future<void>.delayed(Duration.zero);
      gateway.emit(firstTaskId, DownloadTransportStatus.paused);
      await pauseFuture;

      await manager.start(second);
      final secondTaskId = gateway.startedSpecs.last.taskId;
      firstHandle.onResume = () async => false;

      final queued = await manager.resume(first.logicalId);
      expect(queued.status, DownloadTransportStatus.queued);

      gateway.emit(secondTaskId, DownloadTransportStatus.failed);
      await firstHandle.waitForResume();
      await Future<void>.delayed(Duration.zero);

      expect(firstHandle.resumeCalls, 1);
      expect(gateway.startedSpecs, hasLength(2));
      expect((await store.get(first.logicalId))?.generation, 1);
      expect((await store.get(first.logicalId))?.taskId, firstTaskId);
      expect(
        (await store.get(first.logicalId))?.intent,
        DownloadUserIntent.paused,
      );
    },
  );

  test(
    'paused queued episode resumes with the same reserved generation',
    () async {
      final store = InMemoryLogicalDownloadStoreV2();
      final gateway = _ConcurrencyGateway();
      final resolver = _Resolver();
      final manager = DownloadManagerV2(
        store: store,
        gateway: gateway,
        sourceResolver: resolver,
        maxConcurrentDownloads: () => 1,
      );
      addTearDown(manager.dispose);

      final first = _request(episode: '1', chunks: 8);
      final second = _request(episode: '2', chunks: 8);

      await manager.start(first);
      final queued = await manager.start(second);
      final queuedRecord = await store.get(second.logicalId);
      expect(queued.status, DownloadTransportStatus.queued);
      expect(queuedRecord?.generation, 1);
      expect(queuedRecord?.awaitingAdmission, isTrue);
      expect(resolver.calls, 1);

      await manager.pause(second.logicalId);
      final pausedRecord = await store.get(second.logicalId);
      expect(pausedRecord?.intent, DownloadUserIntent.paused);
      expect(pausedRecord?.awaitingAdmission, isTrue);

      final resumed = await manager.resume(second.logicalId);
      final resumedRecord = await store.get(second.logicalId);
      expect(resumed.status, DownloadTransportStatus.queued);
      expect(resumedRecord?.intent, DownloadUserIntent.active);
      expect(resumedRecord?.awaitingAdmission, isTrue);
      expect(resumedRecord?.generation, 1);
      expect(resumedRecord?.taskId, queuedRecord?.taskId);
      expect(gateway.startedSpecs, hasLength(1));
      expect(resolver.calls, 1);
    },
  );

  test(
    'background staging never exceeds the configured concurrency cap',
    () async {
      final store = InMemoryLogicalDownloadStoreV2();
      final gateway = _ConcurrencyGateway();
      final manager = DownloadManagerV2(
        store: store,
        gateway: gateway,
        sourceResolver: _Resolver(),
        maxConcurrentDownloads: () => 1,
      );
      addTearDown(manager.dispose);
      await manager.start(_request(episode: '1', chunks: 1));
      await manager.start(_request(episode: '2', chunks: 1));
      await manager.start(_request(episode: '3', chunks: 1));
      await gateway.waitForStarts(1);
      expect(gateway.startedSpecs, hasLength(1));
      // Staging may only fill a free slot; with the cap reached it must not
      // start another download (the user-visible bug: cap 2 showed 3 running
      // after the app had been backgrounded).
      await manager.stageQueuedDownloadsForBackground();
      await Future<void>.delayed(Duration.zero);
      expect(gateway.startedSpecs, hasLength(1));
      await manager.reconcileAdmission();
      expect(gateway.startedSpecs, hasLength(1));
    },
  );

  test('promotion follows enqueue order after a queued download is paused and resumed', () async {
    final store = InMemoryLogicalDownloadStoreV2();
    final gateway = _ConcurrencyGateway();
    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: _Resolver(),
      maxConcurrentDownloads: () => 1,
    );
    addTearDown(manager.dispose);

    final first = _request(episode: '1', chunks: 1);
    final second = _request(episode: '2', chunks: 1);
    final third = _request(episode: '3', chunks: 1);
    await manager.start(first);
    await manager.start(second);
    await manager.start(third);
    await gateway.waitForStarts(1);

    // Pausing and resuming a queued download rewrites its record; that must
    // not cost it its place in the queue (device bug: a later chapter
    // started before an earlier one).
    await manager.pause(second.logicalId);
    final resumed = await manager.resume(second.logicalId);
    expect(resumed.status, DownloadTransportStatus.queued);

    gateway.emit(
      gateway.startedSpecs.single.taskId,
      DownloadTransportStatus.failed,
    );
    await gateway.waitForStarts(2);
    expect(
      gateway.startedSpecs.last.taskId,
      (await store.get(second.logicalId))!.taskId,
    );
    expect((await store.get(third.logicalId))!.awaitingAdmission, isTrue);
  });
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

final class _AdmissionReadStore implements LogicalDownloadStoreV2 {
  _AdmissionReadStore(this.inner);
  final LogicalDownloadStoreV2 inner;
  bool measuring = false;
  int admissionReads = 0;
  int admissionRows = 0;

  @override
  Future<LogicalDownloadRecordV2?> get(DownloadLogicalId id) => inner.get(id);

  @override
  Future<List<LogicalDownloadRecordV2>> all() async {
    final fromAdmission =
        measuring &&
        StackTrace.current.toString().contains(
          'DownloadManagerV2._hasAdmissionSlot',
        );
    final rows = await inner.all();
    if (fromAdmission) {
      admissionReads++;
      admissionRows += rows.length;
    }
    return rows;
  }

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

final class _CompletionBlockedStore implements LogicalDownloadStoreV2 {
  final inner = InMemoryLogicalDownloadStoreV2();
  final entered = Completer<void>();
  final release = Completer<void>();
  @override
  Future<LogicalDownloadRecordV2?> get(DownloadLogicalId id) => inner.get(id);
  @override
  Future<List<LogicalDownloadRecordV2>> all() => inner.all();
  @override
  Future<void> put(LogicalDownloadRecordV2 record) => inner.put(record);
  @override
  Future<void> remove(DownloadLogicalId id) => inner.remove(id);
  @override
  Future<LogicalDownloadRecordV2?> mutate(
    DownloadLogicalId id,
    LogicalDownloadRecordV2? Function(LogicalDownloadRecordV2?) change,
  ) async {
    entered.complete();
    await release.future;
    return inner.mutate(id, change);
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
