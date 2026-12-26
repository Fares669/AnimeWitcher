import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_source_resolver_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:flutter_test/flutter_test.dart';

import 'download_v2_test_support.dart';

void main() {
  for (final throws in [false, true]) {
    test(
      'startup ${throws ? "throwing" : "rejected"} pause keeps a live writer admitted until a late pause',
      () async {
        final f = await _startupFixture(
          intent: DownloadUserIntent.paused,
          hasExactHandle: true,
          maxConcurrentDownloads: 1,
        );
        addTearDown(f.manager.dispose);
        final handle = f.gateway.handleFor(f.record.taskId)!;
        handle.onPause = () async {
          if (throws) throw StateError('native pause rejected');
          return false;
        };
        await f.manager.initialize();
        expect(
          (await f.store.get(f.logicalId))?.intent,
          DownloadUserIntent.paused,
        );
        expect(
          f.manager.snapshotFor(f.logicalId)?.status,
          DownloadTransportStatus.running,
        );
        final waitingId = logicalDownloadIdFor(
          animeId: 'anilist:21',
          episodeKey: '13',
          variantKey: 'sub:1080p',
        );
        final waiting = await f.manager.start(
          DownloadStartRequestV2(
            logicalId: waitingId,
            mediaId: 'anilist:21',
            unitKey: '13',
            variantKey: 'sub:1080p',
            destinationPath: 'downloads/anime/episode-13.mp4',
            sourceDescriptor: f.record.sourceDescriptor,
            allowPause: true,
            retries: 2,
            parallelChunks: 1,
          ),
        );
        expect(waiting.status, DownloadTransportStatus.queued);
        expect(f.gateway.startedSpecs, isEmpty);
        expect(handle.cancelCalls, 0);

        handle.emitStatus(DownloadTransportStatus.paused);
        for (
          var attempt = 0;
          attempt < 100 && f.gateway.startedSpecs.isEmpty;
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(f.gateway.startedSpecs, hasLength(1));
        expect(f.gateway.startedSpecs.single.taskId, waiting.taskId);
        expect(
          (await f.store.get(f.logicalId))?.intent,
          DownloadUserIntent.paused,
        );
      },
    );
  }

  test('startup initialization can retry after one gateway failure', () async {
    final store = InMemoryLogicalDownloadStoreV2();
    final gateway = _StartupGateway()..initializeFailuresRemaining = 1;
    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: StaticSourceResolverV2(),
    );
    addTearDown(manager.dispose);

    await expectLater(manager.initialize(), throwsStateError);
    await manager.initialize();

    expect(gateway.initializeCalls, 2);
    expect(await store.all(), isEmpty);
  });

  test('startup never restarts paused intent without a handle', () async {
    final f = await _startupFixture(intent: DownloadUserIntent.paused);

    await f.manager.initialize();

    expect(f.gateway.startedSpecs, isEmpty);
    expect(f.resolver.calls, 0);
    expect(
      f.manager.snapshotFor(f.logicalId)?.status,
      DownloadTransportStatus.paused,
    );
  });

  test('explicit resume never recreates a missing paused generation', () async {
    final f = await _startupFixture(intent: DownloadUserIntent.paused);

    await f.manager.initialize();
    await expectLater(f.manager.resume(f.logicalId), throwsStateError);

    final stored = await f.store.get(f.logicalId);
    expect(f.gateway.startedSpecs, isEmpty);
    expect(f.resolver.calls, 0);
    expect(stored?.generation, 1);
    expect(stored?.taskId, f.record.taskId);
    expect(stored?.intent, DownloadUserIntent.paused);
    expect(
      f.manager.snapshotFor(f.logicalId)?.status,
      DownloadTransportStatus.paused,
    );
  });

  test(
    'startup waits for paused transport settlement before completing',
    () async {
      final f = await _startupFixture(
        intent: DownloadUserIntent.paused,
        hasExactHandle: true,
      );
      final handle = f.gateway.handleFor(f.record.taskId)!;
      final pauseEntered = Completer<void>();
      handle.onPause = () async {
        pauseEntered.complete();
        return true;
      };

      var initialized = false;
      final initializeFuture = f.manager.initialize().whenComplete(() {
        initialized = true;
      });
      try {
        await pauseEntered.future.timeout(const Duration(seconds: 5));
        expect(handle.pauseCalls, 1);
        expect(initialized, isFalse);
      } finally {
        handle.emitStatus(DownloadTransportStatus.paused);
        await initializeFuture;
      }

      expect(initialized, isTrue);
      expect(
        f.manager.snapshotFor(f.logicalId)?.status,
        DownloadTransportStatus.paused,
      );
    },
  );

  test('startup never recreates canceled intent', () async {
    final f = await _startupFixture(intent: DownloadUserIntent.canceled);

    await f.manager.initialize();

    expect(f.gateway.startedSpecs, isEmpty);
    expect(f.resolver.calls, 0);
    expect(
      f.manager.snapshotFor(f.logicalId)?.status,
      DownloadTransportStatus.canceled,
    );
  });

  for (final throws in [false, true]) {
    test('startup preserves a paused generation when automatic resume ${throws ? "throws" : "is rejected"}', () async {
      final fixture = await _startupFixture(
        intent: DownloadUserIntent.active,
        hasExactHandle: true,
        exactHandleStatus: DownloadTransportStatus.paused,
      );
      addTearDown(fixture.manager.dispose);
      final handle = fixture.gateway.handleFor(fixture.record.taskId)!;
      if (throws) {
        handle.resumeError = StateError('native resume unavailable');
      } else {
        handle.resumeResult = false;
      }

      await fixture.manager.initialize();

      expect(handle.resumeCalls, 1);
      expect(fixture.gateway.startedSpecs, isEmpty);
      final saved = await fixture.store.get(fixture.logicalId);
      expect(saved?.generation, fixture.record.generation);
      expect(saved?.taskId, fixture.record.taskId);
      expect(saved?.intent, DownloadUserIntent.paused);
      expect(
        fixture.manager.snapshotFor(fixture.logicalId)?.status,
        DownloadTransportStatus.paused,
      );
    });
  }

  test('startup rejected duplicate cancel keeps the live writer admitted', () async {
    final store = InMemoryLogicalDownloadStoreV2();
    final gateway = _StartupGateway();
    final ownerId = logicalDownloadIdFor(
      animeId: 'anilist:41',
      episodeKey: '1',
      variantKey: 'sub:1080p',
    );
    final duplicateId = logicalDownloadIdFor(
      animeId: 'anilist:42',
      episodeKey: '2',
      variantKey: 'sub:1080p',
    );
    LogicalDownloadRecordV2 record(DownloadLogicalId id, int timestamp) {
      return LogicalDownloadRecordV2(
        schemaVersion: kLogicalDownloadSchemaVersionV2,
        logicalId: id,
        mediaId: 'anilist:41',
        unitKey: id.value,
        variantKey: 'sub:1080p',
        generation: 1,
        taskId: taskIdForGeneration(id, 1),
        intent: DownloadUserIntent.active,
        destinationPath: 'downloads/anime/colliding.mp4',
        sourceDescriptor: const <String, Object?>{'providerId': 'provider.example'},
        expectedBytes: 100,
        updatedAtMillis: timestamp,
      );
    }

    final owner = record(ownerId, 1);
    final duplicate = record(duplicateId, 2);
    await store.put(owner);
    await store.put(duplicate);
    gateway.addRehydrated(owner.taskId, DownloadTransportStatus.running);
    gateway.addRehydrated(duplicate.taskId, DownloadTransportStatus.running);
    final handle = gateway.handleFor(duplicate.taskId)!
      ..onPause = (() async => false)
      ..cancelResult = false;
    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: StaticSourceResolverV2(expectedBytes: 100),
      maxConcurrentDownloads: () => 2,
    );
    addTearDown(manager.dispose);

    await manager.initialize();
    expect(handle.cancelCalls, 1);
    expect((await store.get(duplicateId))?.intent, DownloadUserIntent.paused);
    expect(manager.snapshotFor(duplicateId)?.status, DownloadTransportStatus.running);

    final thirdId = logicalDownloadIdFor(
      animeId: 'anilist:43',
      episodeKey: '3',
      variantKey: 'sub:1080p',
    );
    final third = await manager.start(
      DownloadStartRequestV2(
        logicalId: thirdId,
        mediaId: 'anilist:43',
        unitKey: '3',
        variantKey: 'sub:1080p',
        destinationPath: 'downloads/anime/third.mp4',
        sourceDescriptor: const <String, Object?>{'providerId': 'provider.example'},
        allowPause: true,
        retries: 2,
        parallelChunks: 1,
      ),
    );
    expect(third.status, DownloadTransportStatus.queued);
    expect(gateway.startedSpecs, isEmpty);
  });

  test('cold resume timeout reconciles a late published file and releases the next episode', () async {
    final directory = await Directory.systemTemp.createTemp('aw-late-cold-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/first.mp4');
    final f = await _startupFixture(
      intent: DownloadUserIntent.active,
      hasExactHandle: true,
      exactHandleStatus: DownloadTransportStatus.paused,
      maxConcurrentDownloads: 1,
      destinationPath: file.path,
    );
    addTearDown(f.manager.dispose);
    final handle = f.gateway.handleFor(f.record.taskId)!;
    final acknowledged = Completer<bool>();
    handle.onResume = () => acknowledged.future;
    await _initializeWithShortControlDeadline(f.manager);
    final waiting = await _queueNext(f, directory);
    expect(waiting.status, DownloadTransportStatus.queued);
    expect(f.gateway.startedSpecs, isEmpty);
    // Cold publication reports completion before its exact resume() returns.
    await file.writeAsBytes(List<int>.filled(100, 42), flush: true);
    handle.emitStatus(DownloadTransportStatus.complete);
    expect(
      f.manager.snapshotFor(f.logicalId)?.status,
      DownloadTransportStatus.held,
    );
    acknowledged.complete(true);
    for (var i = 0; i < 100 && f.gateway.startedSpecs.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(
      f.manager.snapshotFor(f.logicalId)?.status,
      DownloadTransportStatus.complete,
    );
    final saved = await f.store.get(f.logicalId);
    expect(saved?.taskId, f.record.taskId);
    expect(saved?.completedAtMillis, isNotNull);
    expect(handle.resumeCalls, 1);
    expect(f.gateway.startedSpecs.map((s) => s.taskId), [waiting.taskId]);
  });

  for (final terminal in [
    DownloadTransportStatus.failed,
    DownloadTransportStatus.canceled,
  ]) {
    test(
      'late accepted cold resume trusts a fresh ${terminal.name} without a running callback',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'aw-late-stop-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final f = await _coldQueueFixture(directory);
        final handle = f.gateway.handleFor(f.record.taskId)!;
        final acknowledgement = Completer<bool>();
        handle.onResume = () => acknowledgement.future;
        await _initializeWithShortControlDeadline(f.manager);
        final next = await _queueNext(f, directory);
        acknowledgement.complete(true);
        await Future<void>.delayed(Duration.zero);
        // A stale pre-resume paused snapshot does not release the admission.
        expect(
          f.manager.snapshotFor(f.logicalId)?.status,
          DownloadTransportStatus.held,
        );
        expect(f.gateway.startedSpecs, isEmpty);
        handle.emitStatus(terminal);
        await _waitUntil(() => f.gateway.startedSpecs.isNotEmpty);
        expect(f.manager.snapshotFor(f.logicalId)?.status, terminal);
        expect(f.gateway.startedSpecs.map((s) => s.taskId), [next.taskId]);
        expect(handle.resumeCalls, 1);
      },
    );
  }

  test('late refused cold resume preserves the live writer until it actually pauses', () async {
    final directory = await Directory.systemTemp.createTemp(
      'aw-late-negative-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final f = await _coldQueueFixture(directory);
    final handle = f.gateway.handleFor(f.record.taskId)!;
    final acknowledgement = Completer<bool>();
    handle.onResume = () => acknowledgement.future;
    await _initializeWithShortControlDeadline(f.manager);
    final next = await _queueNext(f, directory);
    handle.emitStatus(DownloadTransportStatus.running);
    acknowledgement.complete(false);
    await Future<void>.delayed(Duration.zero);
    expect((await f.store.get(f.logicalId))?.intent, DownloadUserIntent.paused);
    expect(
      f.manager.snapshotFor(f.logicalId)?.status,
      DownloadTransportStatus.running,
    );
    expect(f.gateway.startedSpecs, isEmpty);
    handle.emitStatus(DownloadTransportStatus.paused);
    await _waitUntil(() => f.gateway.startedSpecs.isNotEmpty);
    expect(f.gateway.startedSpecs.map((s) => s.taskId), [next.taskId]);
  });

  test(
    'explicit cancel owns cold resume settlement despite a late positive ACK',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'aw-cold-cancel-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final f = await _coldQueueFixture(directory);
      final handle = f.gateway.handleFor(f.record.taskId)!;
      final acknowledgement = Completer<bool>();
      handle.onResume = () => acknowledgement.future;
      await _initializeWithShortControlDeadline(f.manager);
      final cancel = f.manager.cancel(f.logicalId);
      await Future<void>.delayed(Duration.zero);
      expect(handle.cancelCalls, 0);
      handle.emitStatus(DownloadTransportStatus.complete);
      acknowledgement.complete(true);
      await cancel;
      expect(
        (await f.store.get(f.logicalId))?.intent,
        DownloadUserIntent.canceled,
      );
      expect((await f.store.get(f.logicalId))?.completedAtMillis, isNull);
      expect(
        f.manager.snapshotFor(f.logicalId)?.status,
        DownloadTransportStatus.canceled,
      );
      expect(handle.cancelCalls, 1);
      expect(handle.resumeCalls, 1);
    },
  );

  test('startup resumes an exact paused transfer for active intent', () async {
    final f = await _startupFixture(
      intent: DownloadUserIntent.active,
      hasExactHandle: true,
      exactHandleStatus: DownloadTransportStatus.paused,
    );
    final handle = f.gateway.handleFor(f.record.taskId)!;

    await f.manager.initialize();

    expect(handle.resumeCalls, 1);
    expect(f.gateway.startedSpecs, isEmpty);
    expect(f.resolver.calls, 0);
    expect(
      f.manager.snapshotFor(f.logicalId)?.status,
      DownloadTransportStatus.running,
    );
  });

  test(
    'startup binds exact active transfer without creating a writer',
    () async {
      final f = await _startupFixture(
        intent: DownloadUserIntent.active,
        hasExactHandle: true,
      );

      await f.manager.initialize();

      expect(f.gateway.startedSpecs, isEmpty);
      expect(f.resolver.calls, 0);
      expect(f.manager.snapshotFor(f.logicalId)?.taskId, f.record.taskId);
      expect(
        f.manager.snapshotFor(f.logicalId)?.status,
        DownloadTransportStatus.running,
      );
    },
  );

  test(
    'startup restarts active record with no recoverable exact transfer',
    () async {
      final f = await _startupFixture(intent: DownloadUserIntent.active);

      await f.manager.initialize();

      expect(f.gateway.startedSpecs, hasLength(1));
      expect(f.resolver.calls, 1);
      expect(f.gateway.startedSpecs.single.taskId, isNot(f.record.taskId));
      expect((await f.store.get(f.logicalId))?.generation, 2);
    },
  );

  test(
    'startup isolates one broken active record and recovers the rest',
    () async {
      final store = InMemoryLogicalDownloadStoreV2();
      final gateway = _StartupGateway();
      final resolver = _SelectiveStartupResolver();

      LogicalDownloadRecordV2 record({
        required int anime,
        required int episode,
        required String providerId,
      }) {
        final logicalId = logicalDownloadIdFor(
          animeId: 'anilist:$anime',
          episodeKey: '$episode',
          variantKey: 'sub:1080p',
        );
        return LogicalDownloadRecordV2(
          schemaVersion: kLogicalDownloadSchemaVersionV2,
          logicalId: logicalId,
          mediaId: 'anilist:$anime',
          unitKey: '$episode',
          variantKey: 'sub:1080p',
          generation: 1,
          taskId: taskIdForGeneration(logicalId, 1),
          intent: DownloadUserIntent.active,
          destinationPath: 'downloads/anime/episode-$episode.mp4',
          sourceDescriptor: <String, Object?>{
            'providerId': providerId,
            'trackingUrl': '/anime/$anime/$episode',
          },
          expectedBytes: 100,
          updatedAtMillis: episode,
        );
      }

      final broken = record(
        anime: 21,
        episode: 12,
        providerId: 'provider.broken',
      );
      final healthy = record(
        anime: 22,
        episode: 13,
        providerId: 'provider.healthy',
      );
      await store.put(broken);
      await store.put(healthy);

      final manager = DownloadManagerV2(
        store: store,
        gateway: gateway,
        sourceResolver: resolver,
      );
      addTearDown(manager.dispose);

      await manager.initialize();

      expect(resolver.calls, 2);
      expect(
        gateway.startedSpecs.map((spec) => spec.destinationPath),
        contains(healthy.destinationPath),
      );
      expect(
        gateway.startedSpecs.map((spec) => spec.destinationPath),
        isNot(contains(broken.destinationPath)),
      );
      expect(
        manager.snapshotFor(broken.logicalId)?.status,
        DownloadTransportStatus.failed,
      );
      expect(
        manager.snapshotFor(healthy.logicalId)?.status,
        DownloadTransportStatus.running,
      );
    },
  );

  test('startup keeps one canonical writer when duplicate active handles rehydrate', () async {
    final store = InMemoryLogicalDownloadStoreV2();
    final gateway = _StartupGateway();
    final resolver = StaticSourceResolverV2(expectedBytes: 100);
    const destination = 'downloads/anime/shared-episode.mp4';

    LogicalDownloadRecordV2 record({
      required int anime,
      required int episode,
      required int updatedAtMillis,
    }) {
      final logicalId = logicalDownloadIdFor(
        animeId: 'anilist:$anime',
        episodeKey: '$episode',
        variantKey: 'sub:1080p',
      );
      return LogicalDownloadRecordV2(
        schemaVersion: kLogicalDownloadSchemaVersionV2,
        logicalId: logicalId,
        mediaId: 'anilist:$anime',
        unitKey: '$episode',
        variantKey: 'sub:1080p',
        generation: 1,
        taskId: taskIdForGeneration(logicalId, 1),
        intent: DownloadUserIntent.active,
        destinationPath: destination,
        sourceDescriptor: const <String, Object?>{
          'providerId': 'provider.example',
        },
        expectedBytes: 100,
        updatedAtMillis: updatedAtMillis,
      );
    }

    final first = record(anime: 21, episode: 12, updatedAtMillis: 1);
    final second = record(anime: 22, episode: 13, updatedAtMillis: 2);
    await store.put(first);
    await store.put(second);
    gateway.addRehydrated(first.taskId, DownloadTransportStatus.running);
    gateway.addRehydrated(second.taskId, DownloadTransportStatus.running);

    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: resolver,
    );
    addTearDown(manager.dispose);

    await manager.initialize();

    expect(
      manager.snapshotFor(first.logicalId)?.status,
      DownloadTransportStatus.running,
    );
    expect(
      manager.snapshotFor(second.logicalId)?.status,
      DownloadTransportStatus.paused,
    );
    expect(
      (await store.get(first.logicalId))?.intent,
      DownloadUserIntent.active,
    );
    expect(
      (await store.get(second.logicalId))?.intent,
      DownloadUserIntent.paused,
    );
    expect(gateway.handleFor(first.taskId)?.pauseCalls, 0);
    expect(gateway.handleFor(second.taskId)?.pauseCalls, 1);
    expect(gateway.startedSpecs, isEmpty);
  });

  test('startup duplicate writer whose pause fails is canceled instead of fake-paused', () async {
    final store = InMemoryLogicalDownloadStoreV2();
    final gateway = _StartupGateway();
    final resolver = StaticSourceResolverV2(expectedBytes: 100);
    const destination = 'downloads/anime/shared-failed-pause.mp4';

    LogicalDownloadRecordV2 record({
      required int anime,
      required int episode,
      required int updatedAtMillis,
    }) {
      final logicalId = logicalDownloadIdFor(
        animeId: 'anilist:$anime',
        episodeKey: '$episode',
        variantKey: 'sub:1080p',
      );
      return LogicalDownloadRecordV2(
        schemaVersion: kLogicalDownloadSchemaVersionV2,
        logicalId: logicalId,
        mediaId: 'anilist:$anime',
        unitKey: '$episode',
        variantKey: 'sub:1080p',
        generation: 1,
        taskId: taskIdForGeneration(logicalId, 1),
        intent: DownloadUserIntent.active,
        destinationPath: destination,
        sourceDescriptor: const <String, Object?>{
          'providerId': 'provider.example',
        },
        expectedBytes: 100,
        updatedAtMillis: updatedAtMillis,
      );
    }

    final owner = record(anime: 31, episode: 1, updatedAtMillis: 1);
    final duplicate = record(anime: 32, episode: 1, updatedAtMillis: 2);
    await store.put(owner);
    await store.put(duplicate);
    gateway.addRehydrated(owner.taskId, DownloadTransportStatus.running);
    gateway.addRehydrated(duplicate.taskId, DownloadTransportStatus.running);
    final duplicateHandle = gateway.handleFor(duplicate.taskId)!
      ..onPause = () async => false;

    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: resolver,
    );
    addTearDown(manager.dispose);

    await manager.initialize();

    expect(
      manager.snapshotFor(owner.logicalId)?.status,
      DownloadTransportStatus.running,
    );
    expect(duplicateHandle.pauseCalls, 1);
    expect(
      duplicateHandle.cancelCalls,
      1,
      reason:
          'one canonical destination cannot retain two live writers when the '
          'duplicate cannot pause safely',
    );
    expect(
      manager.snapshotFor(duplicate.logicalId)?.status,
      DownloadTransportStatus.canceled,
      reason:
          'startup must expose transport truth instead of fabricating paused',
    );
    expect(
      (await store.get(duplicate.logicalId))?.intent,
      DownloadUserIntent.paused,
    );
  });

  test('startup never adopts a different task id even when transport looks related', () async {
    final f = await _startupFixture(
      intent: DownloadUserIntent.active,
      hasDifferentHandle: true,
    );

    await f.manager.initialize();

    expect(f.gateway.startedSpecs, hasLength(1));
    expect(f.resolver.calls, 1);
    expect(
      f.gateway.startedSpecs.single.taskId,
      isNot('unrelated_same_source'),
    );
    expect(f.gateway.attachCalls, isEmpty);
  });
}

Future<_StartupFixture> _coldQueueFixture(Directory directory) async {
  final f = await _startupFixture(
    intent: DownloadUserIntent.active,
    hasExactHandle: true,
    exactHandleStatus: DownloadTransportStatus.paused,
    maxConcurrentDownloads: 1,
    destinationPath: '${directory.path}/first.mp4',
  );
  addTearDown(f.manager.dispose);
  return f;
}

Future<void> _waitUntil(bool Function() finished) async {
  for (var i = 0; i < 100 && !finished(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<void> _initializeWithShortControlDeadline(
  DownloadManagerV2 manager,
) async {
  // Only advance the control deadline; perform all real filesystem operations
  // and manager callbacks on their normal asynchronous event loop.
  await runZoned(
    manager.initialize,
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, delay, callback) => parent.createTimer(
        zone,
        delay == const Duration(seconds: 30)
            ? const Duration(milliseconds: 25)
            : delay,
        callback,
      ),
    ),
  );
}

Future<DownloadTransportSnapshot> _queueNext(
  _StartupFixture f,
  Directory directory,
) async {
  return f.manager.start(
    DownloadStartRequestV2(
      logicalId: logicalDownloadIdFor(
        animeId: 'anilist:21',
        episodeKey: '13',
        variantKey: 'sub:1080p',
      ),
      mediaId: 'anilist:21',
      unitKey: '13',
      variantKey: 'sub:1080p',
      destinationPath: '${directory.path}/second.mp4',
      sourceDescriptor: f.record.sourceDescriptor,
      allowPause: true,
      retries: 2,
      parallelChunks: 1,
    ),
  );
}

Future<_StartupFixture> _startupFixture({
  required DownloadUserIntent intent,
  bool hasExactHandle = false,
  bool hasDifferentHandle = false,
  DownloadTransportStatus exactHandleStatus = DownloadTransportStatus.running,
  int? maxConcurrentDownloads,
  String destinationPath = 'downloads/anime/episode-12.mp4',
}) async {
  final logicalId = logicalDownloadIdFor(
    animeId: 'anilist:21',
    episodeKey: '12',
    variantKey: 'sub:1080p',
  );
  final record = LogicalDownloadRecordV2(
    schemaVersion: kLogicalDownloadSchemaVersionV2,
    logicalId: logicalId,
    mediaId: 'anilist:21',
    unitKey: '12',
    variantKey: 'sub:1080p',
    generation: 1,
    taskId: taskIdForGeneration(logicalId, 1),
    intent: intent,
    destinationPath: destinationPath,
    sourceDescriptor: const <String, Object?>{
      'providerId': 'provider.example',
      'trackingUrl': '/anime/21/12',
    },
    expectedBytes: 100,
    updatedAtMillis: 1,
  );
  final store = InMemoryLogicalDownloadStoreV2();
  await store.put(record);
  final gateway = _StartupGateway();
  if (hasExactHandle) {
    gateway.addRehydrated(record.taskId, exactHandleStatus);
  }
  if (hasDifferentHandle) {
    gateway.addRehydrated(
      'unrelated_same_source',
      DownloadTransportStatus.running,
    );
  }
  final resolver = StaticSourceResolverV2(expectedBytes: 100);
  final manager = DownloadManagerV2(
    store: store,
    gateway: gateway,
    sourceResolver: resolver,
    maxConcurrentDownloads: maxConcurrentDownloads == null
        ? null
        : () => maxConcurrentDownloads,
  );
  return _StartupFixture(
    logicalId: logicalId,
    record: record,
    store: store,
    gateway: gateway,
    resolver: resolver,
    manager: manager,
  );
}

final class _StartupFixture {
  const _StartupFixture({
    required this.logicalId,
    required this.record,
    required this.store,
    required this.gateway,
    required this.resolver,
    required this.manager,
  });

  final DownloadLogicalId logicalId;
  final LogicalDownloadRecordV2 record;
  final InMemoryLogicalDownloadStoreV2 store;
  final _StartupGateway gateway;
  final StaticSourceResolverV2 resolver;
  final DownloadManagerV2 manager;
}

final class _StartupGateway implements BackgroundDownloaderGateway {
  final List<DownloadTaskSpecV2> startedSpecs = <DownloadTaskSpecV2>[];
  int initializeFailuresRemaining = 0;
  int initializeCalls = 0;
  final List<String> attachCalls = <String>[];
  final Map<String, _StartupHandle> _rehydrated = <String, _StartupHandle>{};

  _StartupHandle? handleFor(String taskId) => _rehydrated[taskId];

  void addRehydrated(String taskId, DownloadTransportStatus status) {
    _rehydrated[taskId] = _StartupHandle(
      DownloadTransportSnapshot(taskId: taskId, status: status, progress: 0.5),
    );
  }

  @override
  Future<void> initialize() async {
    initializeCalls++;
    if (initializeFailuresRemaining > 0) {
      initializeFailuresRemaining--;
      throw StateError('transient gateway initialization failure');
    }
  }

  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) async {
    startedSpecs.add(spec);
    final handle = _StartupHandle(
      DownloadTransportSnapshot(
        taskId: spec.taskId,
        status: DownloadTransportStatus.running,
        progress: 0,
      ),
    );
    _rehydrated[spec.taskId] = handle;
    return handle;
  }

  @override
  Future<DownloadTransportHandle?> attach(String taskId) async {
    attachCalls.add(taskId);
    return _rehydrated[taskId];
  }

  @override
  Future<List<DownloadTransportHandle>> rehydrate() async =>
      _rehydrated.values.toList(growable: false);

  @override
  Future<void> removeTracking(String taskId) async {
    _rehydrated.remove(taskId);
  }
}

final class _StartupHandle implements DownloadTransportHandle {
  _StartupHandle(this._current);

  DownloadTransportSnapshot _current;
  final StreamController<DownloadTransportSnapshot> _controller =
      StreamController<DownloadTransportSnapshot>.broadcast(sync: true);
  Future<bool> Function()? onPause;
  Future<bool> Function()? onResume;
  int pauseCalls = 0;
  int resumeCalls = 0;
  int cancelCalls = 0;
  bool resumeResult = true;
  Object? resumeError;
  bool cancelResult = true;

  @override
  String get taskId => _current.taskId;

  @override
  DownloadTransportSnapshot get current => _current;

  @override
  Stream<DownloadTransportSnapshot> get snapshots => _controller.stream;

  @override
  Future<bool> pause() async {
    pauseCalls++;
    final override = onPause;
    if (override != null) return override();
    emitStatus(DownloadTransportStatus.paused);
    return true;
  }

  void emitStatus(DownloadTransportStatus status) {
    _current = DownloadTransportSnapshot(
      taskId: taskId,
      status: status,
      progress: _current.progress,
    );
    _controller.add(_current);
  }

  @override
  Future<bool> resume() async {
    resumeCalls++;
    final override = onResume;
    if (override != null) return override();
    if (resumeError != null) throw resumeError!;
    if (!resumeResult) return false;
    emitStatus(DownloadTransportStatus.running);
    return true;
  }

  @override
  Future<bool> cancel() async {
    cancelCalls++;
    if (!cancelResult) return false;
    emitStatus(DownloadTransportStatus.canceled);
    return true;
  }
}

final class _SelectiveStartupResolver implements DownloadSourceResolverV2 {
  int calls = 0;

  @override
  Future<ResolvedDownloadSourceV2> resolve(
    Map<String, Object?> descriptor,
  ) async {
    calls++;
    if (descriptor['providerId'] == 'provider.broken') {
      throw StateError('broken startup source');
    }
    return const ResolvedDownloadSourceV2(
      url: 'https://example.invalid/video.mp4',
      headers: <String, String>{},
      expectedBytes: 100,
    );
  }
}
