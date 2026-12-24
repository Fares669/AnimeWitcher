import 'dart:async';

import '../../../support/widget_completion.dart';

import 'package:animewitcher/core/services/download_continued_processing_service.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:animewitcher/core/services/download_v2/download_continued_processing_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(
    'com.animewitcher.app/download_continued_processing',
  );

  // An actual initial foreground lifecycle is required to submit a system
  // request; tests intentionally exercising hidden/paused still transition
  // from this state themselves.
  setUp(() {
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('terminal observation clears an uncertain native start even without its ACK', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'start') return null;
          return true;
        });
    final observer = IosDownloadContinuedProcessingObserverV2(
      forceAvailableForTesting: true,
    );
    final record = _terminalProgressRecord();
    try {
      await observer.observe(record, DownloadTransportSnapshot(
        taskId: record.taskId,
        status: DownloadTransportStatus.running,
        progress: .25,
      ));
      await observer.observe(record, DownloadTransportSnapshot(
        taskId: record.taskId,
        status: DownloadTransportStatus.canceled,
        progress: .25,
      ));
      expect(calls.where((call) => call.method == 'stop'), hasLength(1),
        reason: 'a missing start ACK is not proof that iOS did not attach a lease');
    } finally {
      await observer.dispose();
    }
  });

  testWidgets('terminal cleanup coalesces queued progress behind a missing update ACK', (tester) async {
    final calls = <MethodCall>[];
    final lostUpdate = Completer<bool>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'start') return true;
          if (call.method == 'update') return lostUpdate.future;
          return true;
        });
    final observer = IosDownloadContinuedProcessingObserverV2(
      forceAvailableForTesting: true,
    );
    final record = _terminalProgressRecord();
    DownloadTransportSnapshot sample(double progress,
        [DownloadTransportStatus status = DownloadTransportStatus.running]) =>
        DownloadTransportSnapshot(taskId: record.taskId, status: status, progress: progress);
    final pending = <Future<void>>[];
    const updates = bool.fromEnvironment('AW_LANE_BENCH') ? 900 : 20;
    final order = <int>[];
    var boundedStop = false;
    try {
      await observer.observe(record, sample(.1));
      pending.add(observer.observe(record, sample(.2)));
      await tester.pump();
      for (var index = 0; index < updates; index++) {
        pending.add(observer.observe(record, sample(.3 + (index % 20) / 100))
            .then((_) => order.add(index)));
      }
      pending.add(observer.observe(record, sample(.5, DownloadTransportStatus.canceled)));
      await tester.pump(const Duration(seconds: 6));
      await tester.pump();
      boundedStop = calls.any((call) => call.method == 'stop');

    } finally {
      if (!lostUpdate.isCompleted) lostUpdate.complete(true);
      await Future.wait(pending);
      await observer.dispose();
    }
    expect(order, List<int>.generate(updates, (index) => index));
    if (const bool.fromEnvironment('AW_LANE_BENCH')) {
      // ignore: avoid_print
      print('0413 actual stalled native update coalesces $updates observers, repeated waiter-array whole-backlog copies ${updates * (updates - 1) ~/ 2} -> 0; all futures resolve in arrival order');
    }
    expect(boundedStop, isTrue,
      reason: 'terminal cleanup cannot wait one native timeout per stale progress sample');
    expect(calls.where((call) => call.method == 'update').length, lessThan(4));
  });

  testWidgets(
    'lost background lease waits for foreground before requesting another',
    (tester) async {
      final calls = <MethodCall>[];
      var allowUpdate = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'start') return true;
            if (call.method == 'update') return allowUpdate;
            return true;
          });
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final observer = IosDownloadContinuedProcessingObserverV2(
        service: DownloadContinuedProcessingService(
          onSystemCancel: (_) async {},
          forceAvailableForTesting: true,
        ),
      );
      final record = _terminalProgressRecord();
      DownloadTransportSnapshot running(double progress) =>
          DownloadTransportSnapshot(
            taskId: record.taskId,
            status: DownloadTransportStatus.running,
            progress: progress,
            totalBytes: 1000,
          );
      try {
        await observer.observe(record, running(.25));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await observer.observe(record, running(.35));
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        await observer.observe(record, running(.45));
        expect(calls.where((call) => call.method == 'update'), isNotEmpty);
        expect(calls.where((call) => call.method == 'start'), hasLength(1));
        expect(calls.where((call) => call.method == 'stop'), isEmpty);
        allowUpdate = true;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        await observer.observe(record, running(.55));
        expect(calls.where((call) => call.method == 'start'), hasLength(2));
      } finally {
        await observer.dispose();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      }
    },
  );

  test(
    'native chunk bridge preserves attempt token for the range coordinator',
    () async {
      final updates = <Map<String, Object?>>[];
      final observer = IosDownloadContinuedProcessingObserverV2(
        forceAvailableForTesting: true,
        onNativeChunkUpdate:
            ({
              required parentTaskId,
              required chunkTaskId,
              progress,
              statusOrdinal,
              writtenBytes,
              expectedBytes,
              attemptGeneration,
              speedBytesPerSecond,
              required completed,
            }) {
              updates.add({
                'parentTaskId': parentTaskId,
                'childTaskId': chunkTaskId,
                'attemptGeneration': attemptGeneration,
                'writtenBytes': writtenBytes,
                'status': statusOrdinal,
                'completed': completed,
              });
            },
      );
      try {
        final completer = Completer<void>();
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
              channel.name,
              const StandardMethodCodec().encodeMethodCall(
                const MethodCall('chunkUpdate', {
                  'parentTaskId': 'aw_v2_claim_g1',
                  'chunkTaskId': 'aw_v2_claim_g1.part.7',
                  'attemptGeneration': 3,
                  'writtenBytes': 42,
                  'status': 2,
                  'completed': true,
                }),
              ),
              (_) => completer.complete(),
            );
        await completer.future;
        expect(updates, [
          {
            'parentTaskId': 'aw_v2_claim_g1',
            'childTaskId': 'aw_v2_claim_g1.part.7',
            'attemptGeneration': 3,
            'writtenBytes': 42,
            'status': 2,
            'completed': true,
          },
        ]);
      } finally {
        await observer.dispose();
      }
    },
  );

  testWidgets('Manga page counts reach start, updates, checkpoint and verified finish', (tester) async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'persistNativeQueue') {
        return {'acceptedVersion': (call.arguments as Map)['snapshotVersion'], 'nativePromotionAvailable': true};
      }
      return true;
    });
    final observer = IosDownloadContinuedProcessingObserverV2(
      service: DownloadContinuedProcessingService(onSystemCancel: (_) async {}, forceAvailableForTesting: true),
      nativeBackgroundPlans: () => [],
    );
    final record = _terminalProgressRecord().copyWith(mediaKind: DownloadMediaKind.mangaChapter);
    try {
      await observer.observe(record, DownloadTransportSnapshot(
        taskId: record.taskId, status: DownloadTransportStatus.running, progress: .9,
        completedPages: 12, totalPages: 23, transferredBytes: 234500, totalBytes: 500000,
      ));
      final start = calls.singleWhere((call) => call.method == 'start').arguments as Map;
      expect(start['completedPages'], 12);
      expect(start['totalPages'], 23);
      expect(start['progress'], 12 / 23);
      expect(start['transferredBytes'], 234500);
      expect(start['totalBytes'], 500000);
      await observer.observe(record, DownloadTransportSnapshot(
        taskId: record.taskId, status: DownloadTransportStatus.running, progress: .9,
        completedPages: 13, totalPages: 23,
      ));
      final checkpoints = calls.where((call) => call.method == 'persistNativeQueue').toList();
      expect(checkpoints, hasLength(2), reason: 'page changes must invalidate the native checkpoint signature');
      expect((checkpoints.last.arguments as Map)['sessionCompletedPages'], 13);
      expect((checkpoints.last.arguments as Map)['sessionTotalPages'], 23);
      await observer.observe(record.copyWith(completedAtMillis: 1), DownloadTransportSnapshot(
        taskId: record.taskId, status: DownloadTransportStatus.complete, progress: 1,
        completedPages: 23, totalPages: 23,
      ));
      final updates = calls.where((call) => call.method == 'update').toList();
      final finalUpdate = updates.last.arguments as Map;
      expect(finalUpdate['completedPages'], 23);
      expect(finalUpdate['totalPages'], 23);
      expect(finalUpdate['progress'], 1);
      expect(calls.last.method, 'finish');
    } finally {
      await observer.dispose();
    }
  });

  test('native active ID memo does not hide changes or skip plan release', () async {
    final persisted = <List<Object?>>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method != 'persistNativeQueue') return true;
          final args = call.arguments as Map;
          persisted.add(List<Object?>.of(args['transferringTaskIds'] as List));
          return {'acceptedVersion': args['snapshotVersion'], 'nativePromotionAvailable': true};
        });
    var builds = 0, releases = 0;
    final observer = IosDownloadContinuedProcessingObserverV2(
      service: DownloadContinuedProcessingService(onSystemCancel: (_) async {}, forceAvailableForTesting: true),
      nativeBackgroundPlans: () { builds++; return const []; },
      releaseNativeBackgroundOffers: () => releases++,
    );
    final first = _terminalProgressRecord();
    final second = first.copyWith(logicalId: const DownloadLogicalId('second'), taskId: 'second');
    final replacement = first.copyWith(taskId: 'first-replacement', generation: 2);
    Future<void> run(LogicalDownloadRecordV2 row) => observer.observe(row, DownloadTransportSnapshot(
      taskId: row.taskId, status: DownloadTransportStatus.running, progress: .5,
    ));
    try {
      await run(first);
      await run(first);
      await run(second);
      await run(replacement);
      await run(replacement);
      expect(persisted, [
        [first.taskId],
        [first.taskId, second.taskId],
        [replacement.taskId, second.taskId],
      ]);
      expect(builds, 5);
      expect(releases, 5);
    } finally {
      await observer.dispose();
    }
  });

  test('native plan signature preserves singleton and ordered queue ACKs', () async {
    final persistedWaiters = <List<Object?>>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method != 'persistNativeQueue') return true;
          final args = call.arguments as Map;
          final plans = args['multipartPlans'] as List;
          final waiters = plans.isEmpty ? const [] : (plans.single as Map)['waiters'] as List;
          persistedWaiters.add(waiters.map((entry) => (entry as Map)['taskId']).toList());
          return {
            'acceptedVersion': args['snapshotVersion'],
            'nativePromotionAvailable': true,
          };
        });
    final record = _terminalProgressRecord();
    var offers = <String>[];
    var builds = 0;
    var releases = 0;
    final observer = IosDownloadContinuedProcessingObserverV2(
      forceAvailableForTesting: true,
      nativeBackgroundPlans: () {
        builds++;
        return offers.isEmpty
            ? []
            : [
                {
                  'parentTaskId': record.taskId,
                  'maxConcurrent': 2,
                  'waiters': [
                    for (final id in offers) {'taskId': id, 'generation': 1},
                  ],
                },
              ];
      },
      releaseNativeBackgroundOffers: () => releases++,
    );
    try {
      for (final next in [
        <String>[], ['a'], ['a'], ['b', 'a'], ['a', 'b'], ['a'], <String>[],
      ]) {
        offers = next;
        await observer.observe(record, DownloadTransportSnapshot(
          taskId: record.taskId,
          status: DownloadTransportStatus.running,
          progress: .4,
        ));
      }
      expect(persistedWaiters, [[], ['a'], ['b', 'a'], ['a'], []]);
      expect(builds, 7);
      expect(releases, 7);
    } finally {
      await observer.dispose();
    }
  });

  test('hard native capacity changes republish even with the same proven width and offers', () async {
    final persisted = <(int, int)>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method != 'persistNativeQueue') return true;
          final args = call.arguments as Map<Object?, Object?>;
          final plans = args['multipartPlans'] as List<Object?>;
          final plan = plans.single as Map<Object?, Object?>;
          persisted.add((
            plan['parentCapacity'] as int,
            plan['globalCapacity'] as int,
          ));
          return {
            'acceptedVersion': args['snapshotVersion'],
            'nativePromotionAvailable': true,
          };
        });
    final record = _terminalProgressRecord();
    var parentCapacity = 2, globalCapacity = 4;
    final observer = IosDownloadContinuedProcessingObserverV2(
      forceAvailableForTesting: true,
      nativeBackgroundPlans: () => [{
        'parentTaskId': record.taskId, 'maxConcurrent': 1,
        'parentCapacity': parentCapacity, 'globalCapacity': globalCapacity,
        'waiters': [{'taskId': 'same', 'generation': 1}],
      }],
    );
    try {
      for (final (parent, global) in [(2,4),(2,4),(1,4),(1,2),(1,2)]) {
        parentCapacity = parent; globalCapacity = global;
        await observer.observe(record, DownloadTransportSnapshot(
          taskId: record.taskId, status: DownloadTransportStatus.running, progress: .4,
        ));
      }
      expect(persisted, [(2,4),(1,4),(1,2)]);
    } finally {
      await observer.dispose();
    }
  });

  test('withdrawal invalidates an identical cached native plan after rejected pause', () async {
    final checkpoints = <Map<Object?, Object?>>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'persistNativeQueue') {
            final args = call.arguments as Map;
            checkpoints.add(args);
            return {'acceptedVersion': args['snapshotVersion'], 'nativePromotionAvailable': true};
          }
          return true;
        });
    final observer = IosDownloadContinuedProcessingObserverV2(
      service: DownloadContinuedProcessingService(onSystemCancel: (_) async {}, forceAvailableForTesting: true),
      nativeBackgroundPlans: () => const [],
    );
    final record = _terminalProgressRecord();
    final running = DownloadTransportSnapshot(
      taskId: record.taskId, status: DownloadTransportStatus.running, progress: .3,
    );
    try {
      await observer.observe(record, running);
      await observer.observe(record, running);
      expect(checkpoints, hasLength(1));
      final withdrawalTime = DateTime.now().microsecondsSinceEpoch;
      DownloadContinuedProcessingService.invalidateNativeQueueCheckpoint();
      await observer.observe(record, running);
      expect(checkpoints, hasLength(2), reason: 'running truth after a rejected pause must restore native authority');
      expect(checkpoints.last['snapshotCreatedAtMicros'] as int, greaterThanOrEqualTo(withdrawalTime));
    } finally {
      await observer.dispose();
    }
  });

  for (final chapterNumber in [357, 12.5]) {
    testWidgets('manga banner preserves server chapter name for $chapterNumber', (tester) async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      final observer = IosDownloadContinuedProcessingObserverV2(service: DownloadContinuedProcessingService(
        onSystemCancel: (_) async {}, forceAvailableForTesting: true,
      ));
      final record = LogicalDownloadRecordV2(
        schemaVersion: kLogicalDownloadSchemaVersionV2, logicalId: const DownloadLogicalId('manga-label'),
        mediaKind: DownloadMediaKind.mangaChapter, mediaId: 'm1', unitKey: 'c1', variantKey: 'pages', generation: 1,
        taskId: 'aw_v2_manga_label_g1', intent: DownloadUserIntent.active,
        destinationPath: 'Downloads/manga/Example/الفصل $chapterNumber-124733e7da94',
        sourceDescriptor: {'chapterNumber': chapterNumber, 'chapterName': '  Chapter $chapterNumber &amp; Special  '}, updatedAtMillis: 1,
      );
      try {
        await observer.observe(record, DownloadTransportSnapshot(
          taskId: record.taskId, status: DownloadTransportStatus.running, progress: .25,
        ));
        expect((calls.singleWhere((call) => call.method == 'start').arguments as Map)['displayName'], '  Chapter $chapterNumber &amp; Special  ');
        final arguments = calls.singleWhere((call) => call.method == 'start').arguments as Map;
        expect(arguments['completedPages'], 0);
        expect(arguments['totalPages'], -1, reason: 'unknown Manga totals must stay page-based');
      } finally {
        await observer.dispose();
      }
    });
  }

  testWidgets('successful terminal observer flushes final progress before native finish inside the sample window', (tester) async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    final service = DownloadContinuedProcessingService(onSystemCancel: (_) async {}, forceAvailableForTesting: true);
    final observer = IosDownloadContinuedProcessingObserverV2(service: service);
    try {
      final record = _terminalProgressRecord();
      await observer.observe(record, DownloadTransportSnapshot(
        taskId: record.taskId, status: DownloadTransportStatus.running,
        progress: .25, transferredBytes: 250, totalBytes: 1000,
      ));
      await observer.observe(record.copyWith(completedAtMillis: 1), DownloadTransportSnapshot(
        taskId: record.taskId, status: DownloadTransportStatus.complete,
        progress: 1, transferredBytes: 1000, totalBytes: 1000,
      ));
      expect(calls.map((call) => call.method), ['start', 'update', 'finish']);
      final finalUpdate = calls.singleWhere((call) => call.method == 'update').arguments as Map;
      expect(finalUpdate['taskId'], record.taskId);
      expect(finalUpdate['progress'], 1.0);
      expect(finalUpdate['totalBytes'], 1000);
      expect(finalUpdate['transferredBytes'], 1000);
      expect(finalUpdate['completedCount'], 0);
      expect(finalUpdate['batchTotal'], 1);
      expect(finalUpdate['currentIndex'], 1);
      await tester.pump(const Duration(seconds: 2));
      expect(calls.map((call) => call.method), ['start', 'update', 'finish']);
    } finally {
      await observer.dispose();
    }
  });

  testWidgets('successful finish awaits a timer-fired update then final pending data in order', (tester) async {
    final calls = <MethodCall>[];
    final started = Completer<void>();
    final release = Completer<void>();
    var updates = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'update' && ++updates == 1) {
        started.complete();
        await release.future;
      }
      return true;
    });
    final service = DownloadContinuedProcessingService(onSystemCancel: (_) async {}, forceAvailableForTesting: true);
    Future<void>? initialUpdate;
    Future<void>? finalUpdate;
    Future<void>? finish;
    try {
      await service.start(taskId: 'terminal-task', displayName: 'Saved episode');
      // Do not assume wall time stayed inside the sample window before this
      // call: an immediate native update can already be waiting at the gate.
      initialUpdate = service.update(taskId: 'terminal-task', progress: .25, totalBytes: 1000, transferredBytes: 250);
      await tester.pump(const Duration(milliseconds: 1100));
      await pumpUntilFuture(tester, started.future, 'timer-fired native update entry');
      finalUpdate = service.update(taskId: 'terminal-task', progress: 1, totalBytes: 1000, transferredBytes: 1000);
      finish = service.finish(taskId: 'terminal-task', success: true, status: 'completed', endSession: true);
      await tester.pump();
      expect(calls.where((call) => call.method == 'finish'), isEmpty,
        reason: 'finish must not overtake the already-issued update');
    } finally {
      release.complete();
      if (initialUpdate != null) await pumpUntilFuture(tester, initialUpdate, 'initial native update completion');
      if (finalUpdate != null) await pumpUntilFuture(tester, finalUpdate, 'final native update completion');
      if (finish != null) await pumpUntilFuture(tester, finish, 'ordered native terminal finish');
      await service.dispose();
    }
    expect(calls.map((call) => call.method), ['start', 'update', 'update', 'finish']);
    final finalArguments = calls.where((call) => call.method == 'update').last.arguments as Map;
    expect(finalArguments['progress'], 1.0);
    expect(finalArguments['transferredBytes'], 1000);
  });

  for (final status in [DownloadTransportStatus.complete, DownloadTransportStatus.failed]) {
    for (final replace in [false, true]) {
    testWidgets('dispose handles accepted $status behind start with replacement=$replace', (tester) async {
      final calls = <MethodCall>[];
      final entered = Completer<void>();
      final release = Completer<void>();
      final record = _terminalProgressRecord();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'start' && (call.arguments as Map)['taskId'] == record.taskId) {
          entered.complete();
          await release.future;
        }
        return true;
      });
      final service = DownloadContinuedProcessingService(onSystemCancel: (_) async {}, forceAvailableForTesting: true);
      final observer = IosDownloadContinuedProcessingObserverV2(service: service);
      IosDownloadContinuedProcessingObserverV2? replacement;
      Future<void>? active;
      Future<void>? terminal;
      Future<void>? disposal;
      try {
        active = observer.observe(record, DownloadTransportSnapshot(
          taskId: record.taskId, status: DownloadTransportStatus.running, progress: .25,
        ));
        await pumpUntilFuture(tester, entered.future, 'old observer start acknowledgement entry');
        terminal = observer.observe(record.copyWith(completedAtMillis: status == DownloadTransportStatus.complete ? 1 : null),
          DownloadTransportSnapshot(taskId: record.taskId, status: status, progress: 1, transferredBytes: 1000, totalBytes: 1000));
        disposal = observer.dispose();
        // New events after disposal remain rejected, even while accepted work drains.
        await observer.observe(record, DownloadTransportSnapshot(
          taskId: record.taskId, status: DownloadTransportStatus.running, progress: .9,
        ));
        if (replace) {
          replacement = IosDownloadContinuedProcessingObserverV2(service: DownloadContinuedProcessingService(
            onSystemCancel: (_) async {}, forceAvailableForTesting: true,
          ));
          final next = record.copyWith(taskId: 'aw_v2_queued_replacement_g1');
          await replacement.observe(next, DownloadTransportSnapshot(
            taskId: next.taskId, status: DownloadTransportStatus.running, progress: .1,
          ));
        }
      } finally {
        release.complete();
        if (active != null) await pumpUntilFuture(tester, active, 'old active observation completion');
        if (terminal != null) await pumpUntilFuture(tester, terminal, 'accepted terminal observation completion');
        if (disposal != null) await pumpUntilFuture(tester, disposal, 'terminal observer disposal');
        await observer.dispose();
        await replacement?.dispose();
      }
      expect(calls.map((call) => call.method), replace ? ['start', 'start']
        : status == DownloadTransportStatus.complete ? ['start', 'update', 'finish'] : ['start', 'stop']);
      if (!replace && status == DownloadTransportStatus.complete) {
        expect((calls.singleWhere((call) => call.method == 'update').arguments as Map)['transferredBytes'], 1000);
      }
    });
    }
  }

  testWidgets('obsolete terminal acknowledgement cannot finish a replacement system session', (tester) async {
    final calls = <MethodCall>[];
    final entered = Completer<void>();
    final release = Completer<void>();
    final record = _terminalProgressRecord();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'update' && (call.arguments as Map)['taskId'] == record.taskId) {
        entered.complete();
        await release.future;
      }
      return true;
    });
    final original = IosDownloadContinuedProcessingObserverV2(service: DownloadContinuedProcessingService(
      onSystemCancel: (_) async {}, forceAvailableForTesting: true,
    ));
    IosDownloadContinuedProcessingObserverV2? replacement;
    Future<void>? terminal;
    Future<void>? disposal;
    try {
      await original.observe(record, DownloadTransportSnapshot(
        taskId: record.taskId, status: DownloadTransportStatus.running, progress: .25,
      ));
      terminal = original.observe(record.copyWith(completedAtMillis: 1), DownloadTransportSnapshot(
        taskId: record.taskId, status: DownloadTransportStatus.complete, progress: 1, transferredBytes: 1000, totalBytes: 1000,
      ));
      await pumpUntilFuture(tester, entered.future, 'issued terminal update acknowledgement entry');
      disposal = original.dispose();
      replacement = IosDownloadContinuedProcessingObserverV2(service: DownloadContinuedProcessingService(
        onSystemCancel: (_) async {}, forceAvailableForTesting: true,
      ));
      final next = record.copyWith(taskId: 'aw_v2_replacement_g1');
      await replacement.observe(next, DownloadTransportSnapshot(
        taskId: next.taskId, status: DownloadTransportStatus.running, progress: .1,
      ));
    } finally {
      release.complete();
      if (terminal != null) await pumpUntilFuture(tester, terminal, 'obsolete terminal completion');
      if (disposal != null) await pumpUntilFuture(tester, disposal, 'obsolete observer disposal');
      await original.dispose();
      await replacement?.dispose();
    }
    expect(calls.map((call) => call.method), ['start', 'update', 'start'],
      reason: 'native finish/stop close the current overlay regardless of the old taskId');
  });

  testWidgets('an old finish awaiting its update cannot close a newly started service epoch', (tester) async {
    final calls = <MethodCall>[];
    final entered = Completer<void>();
    final release = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'update') {
        entered.complete();
        await release.future;
      }
      return true;
    });
    final service = DownloadContinuedProcessingService(onSystemCancel: (_) async {}, forceAvailableForTesting: true);
    Future<void>? terminal;
    try {
      await service.start(taskId: 'old-epoch', displayName: 'Previous');
      final pending = service.update(taskId: 'old-epoch', progress: 1, totalBytes: 1000);
      terminal = service.finish(taskId: 'old-epoch', success: true, status: 'completed', endSession: true);
      await pumpUntilFuture(tester, entered.future, 'old epoch final update entry');
      await service.start(taskId: 'new-epoch', displayName: 'Current');
      release.complete();
      await pumpUntilFuture(tester, pending, 'old epoch update completion');
      await pumpUntilFuture(tester, terminal, 'old epoch finish completion');
      expect(calls.map((call) => call.method), ['start', 'update', 'start']);
    } finally {
      if (!release.isCompleted) release.complete();
      if (terminal != null) await pumpUntilFuture(tester, terminal, 'old epoch terminal cleanup');
      await service.dispose();
    }
  });

  testWidgets('obsolete checkpoint acknowledgement cannot start over a replacement session', (tester) async {
    final calls = <MethodCall>[];
    final entered = Completer<void>();
    final release = Completer<void>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'persistNativeQueue') {
        entered.complete();
        await release.future;
        return {'acceptedVersion': (call.arguments as Map)['snapshotVersion'], 'nativePromotionAvailable': true};
      }
      return true;
    });
    final originalService = DownloadContinuedProcessingService(
      onSystemCancel: (_) async {}, forceAvailableForTesting: true,
    );
    final original = IosDownloadContinuedProcessingObserverV2(
      service: originalService,
      nativeBackgroundPlans: () => const [],
    );
    IosDownloadContinuedProcessingObserverV2? replacement;
    Future<void>? active;
    Future<void>? disposal;
    try {
      final record = _terminalProgressRecord();
      active = original.observe(record, DownloadTransportSnapshot(
        taskId: record.taskId, status: DownloadTransportStatus.running, progress: .25,
      ));
      await pumpUntilFuture(tester, entered.future, 'old checkpoint acknowledgement entry');
      // Legitimate first request is issued in foreground while the old
      // checkpoint ACK is held. The late ACK must not issue another request
      // or close the later replacement's session.
      expect(calls.map((call) => call.method), ['persistNativeQueue', 'start']);
      expect((calls.last.arguments as Map)['taskId'], record.taskId);
      expect(release.isCompleted, isFalse);
      expect(originalService.ownsCurrentHandler, isTrue);
      expect(tester.binding.lifecycleState, AppLifecycleState.resumed);
      disposal = original.dispose();
      final replacementService = DownloadContinuedProcessingService(
        onSystemCancel: (_) async {}, forceAvailableForTesting: true,
      );
      replacement = IosDownloadContinuedProcessingObserverV2(service: replacementService);
      expect(originalService.ownsCurrentHandler, isFalse);
      expect(replacementService.ownsCurrentHandler, isTrue);
      final next = record.copyWith(taskId: 'aw_v2_checkpoint_replacement_g1');
      await replacement.observe(next, DownloadTransportSnapshot(
        taskId: next.taskId, status: DownloadTransportStatus.running, progress: .1,
      ));
      expect(release.isCompleted, isFalse);
      expect(replacementService.ownsCurrentHandler, isTrue);
      expect(calls.map((call) => call.method), ['persistNativeQueue', 'start', 'start']);
      expect((calls.last.arguments as Map)['taskId'], next.taskId);
    } finally {
      release.complete();
      if (active != null) await pumpUntilFuture(tester, active, 'obsolete checkpoint completion');
      if (disposal != null) await pumpUntilFuture(tester, disposal, 'obsolete checkpoint observer disposal');
      await original.dispose();
      await replacement?.dispose();
    }
    expect(calls.map((call) => call.method), ['persistNativeQueue', 'start', 'start']);
    expect(calls.where((call) => call.method == 'start').map(
      (call) => (call.arguments as Map)['taskId'],
    ), [_terminalProgressRecord().taskId, 'aw_v2_checkpoint_replacement_g1']);
  });

  for (final terminal in ['failed', 'stop', 'dispose']) {
    testWidgets('$terminal discards throttled progress without a late native update', (tester) async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      final service = DownloadContinuedProcessingService(onSystemCancel: (_) async {}, forceAvailableForTesting: true);
      try {
        await service.start(taskId: 'discard-task', displayName: 'Saved');
        await service.update(taskId: 'discard-task', progress: .4, totalBytes: 1000);
        if (terminal == 'failed') {
          await service.finish(taskId: 'discard-task', success: false, status: 'failed', endSession: true);
        } else if (terminal == 'stop') {
          await service.stop(taskId: 'discard-task', endSession: true);
        } else {
          await service.dispose();
        }
        await tester.pump(const Duration(seconds: 2));
        expect(calls.where((call) => call.method == 'update'), isEmpty);
      } finally {
        await service.dispose();
      }
    });
  }

  testWidgets('stale successful finish never flushes another task pending data', (tester) async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    final service = DownloadContinuedProcessingService(onSystemCancel: (_) async {}, forceAvailableForTesting: true);
    try {
      await service.start(taskId: 'previous-task', displayName: 'Previous');
      await service.start(taskId: 'current-task', displayName: 'Current');
      await service.update(taskId: 'current-task', progress: 1, totalBytes: 1000, transferredBytes: 1000);
      await service.finish(taskId: 'previous-task', success: true, status: 'completed', endSession: true);
      expect(calls.where((call) => call.method == 'update'), isEmpty);
    } finally {
      await service.dispose();
    }
  });

  testWidgets('stop fences a queued timer update and obsolete session-loss reply', (tester) async {
    final calls = <MethodCall>[];
    final entered = Completer<void>();
    final release = Completer<void>();
    var losses = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'update') {
        if (!entered.isCompleted) entered.complete();
        await release.future;
        return false;
      }
      return true;
    });
    final service = DownloadContinuedProcessingService(
      onSystemCancel: (_) async {}, onSessionLost: () { losses++; }, forceAvailableForTesting: true,
    );
    Future<void>? first;
    Future<void>? queued;
    try {
      await service.start(taskId: 'stopped-task', displayName: 'Saved');
      first = service.update(taskId: 'stopped-task', progress: .25, totalBytes: 1000);
      await tester.pump(const Duration(milliseconds: 1100));
      await pumpUntilFuture(tester, entered.future, 'issued update before stop');
      queued = service.update(taskId: 'stopped-task', progress: .8, totalBytes: 1000);
      await tester.pump(const Duration(milliseconds: 1100));
      await service.stop(taskId: 'stopped-task', endSession: true);
    } finally {
      release.complete();
      if (first != null) await pumpUntilFuture(tester, first, 'stopped first update');
      if (queued != null) await pumpUntilFuture(tester, queued, 'stopped queued update');
      await tester.pump(const Duration(seconds: 2));
      await service.dispose();
    }
    expect(calls.map((call) => call.method), ['start', 'update', 'stop']);
    expect(losses, 0);
  });

  test('parallel native speed sums live child windows without zero spikes', () {
    final speeds = NativeParallelSpeedAccumulatorV2();

    expect(
      speeds.update(
        parentTaskId: 'aw_v2_dl_x_g1',
        childTaskId: 'child-1',
        speedBytesPerSecond: 4_000_000,
        completed: false,
      ),
      4_000_000,
    );
    expect(
      speeds.update(
        parentTaskId: 'aw_v2_dl_x_g1',
        childTaskId: 'child-2',
        speedBytesPerSecond: 6_000_000,
        completed: false,
      ),
      10_000_000,
    );

    // A throttled callback without a stable speed sample must not turn a live
    // transfer into a fake 0 MB/s reading.
    expect(
      speeds.update(
        parentTaskId: 'aw_v2_dl_x_g1',
        childTaskId: 'child-2',
        speedBytesPerSecond: null,
        completed: false,
      ),
      10_000_000,
    );

    // An explicit zero is different: native emits it only after the child has
    // produced no bytes for the stale window, so remove that child speed.
    expect(
      speeds.update(
        parentTaskId: 'aw_v2_dl_x_g1',
        childTaskId: 'child-1',
        speedBytesPerSecond: 0,
        completed: false,
      ),
      6_000_000,
    );

    expect(
      speeds.update(
        parentTaskId: 'aw_v2_dl_x_g1',
        childTaskId: 'child-2',
        completed: true,
      ),
      isNull,
      reason:
          'finishing the last immutable range is a handoff, not proof that '
          'the parent network speed became zero',
    );

    expect(
      speeds.update(
        parentTaskId: 'aw_v2_dl_y_g1',
        childTaskId: 'child',
        speedBytesPerSecond: 1_000_000,
        completed: false,
      ),
      1_000_000,
    );
    expect(
      speeds.update(
        parentTaskId: 'aw_v2_dl_y_g1',
        childTaskId: 'child',
        speedBytesPerSecond: 0,
        completed: false,
      ),
      0,
      reason: 'an explicit stale zero from a still-owned child remains real',
    );
    expect(
      speeds.update(
        parentTaskId: 'legacy-parent',
        childTaskId: 'child',
        speedBytesPerSecond: 99_000_000,
        completed: false,
      ),
      isNull,
    );
  });

  test(
    'parallel resume readiness accepts paused or already-complete children',
    () async {
      final readiness = NativeParallelPauseReadinessV2();
      var completed = false;

      final readyFuture = readiness
          .waitUntilReady(
            taskId: 'aw_v2_parent_g1',
            expectedChildren: 2,
            timeout: const Duration(seconds: 1),
          )
          .whenComplete(() {
            completed = true;
          });

      readiness.observe(
        parentTaskId: 'aw_v2_parent_g1',
        childTaskId: 'child-1',
        statusOrdinal: TaskStatus.paused.index,
      );
      await Future<void>.delayed(Duration.zero);
      expect(completed, isFalse);

      readiness.observe(
        parentTaskId: 'aw_v2_parent_g1',
        childTaskId: 'child-2',
        statusOrdinal: TaskStatus.complete.index,
      );

      expect(await readyFuture, isTrue);
      expect(completed, isTrue);
    },
  );


  test('a lost iOS system lease restarts for the same running generation', () async {
    final calls = <MethodCall>[];
    var allowUpdate = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'start') {
            return 'com.animewitcher.app.download.session';
          }
          if (call.method == 'update') return allowUpdate;
          return true;
        });
    final service = DownloadContinuedProcessingService(
      onSystemCancel: (_) async {},
      forceAvailableForTesting: true,
    );
    final observer = IosDownloadContinuedProcessingObserverV2(service: service);
    final record = LogicalDownloadRecordV2(
      schemaVersion: kLogicalDownloadSchemaVersionV2,
      logicalId: const DownloadLogicalId('recovered-episode'),
      mediaId: 'anime-1',
      unitKey: 'episode-1',
      variantKey: 'sub|480p',
      generation: 2,
      taskId: 'aw_v2_recovered_episode_g2',
      intent: DownloadUserIntent.active,
      destinationPath: 'downloads/Episode 1.mp4',
      sourceDescriptor: const <String, Object?>{'providerId': 'provider'},
      expectedBytes: 1000,
      updatedAtMillis: 1,
    );
    try {
      await observer.observe(
        record,
        const DownloadTransportSnapshot(
          taskId: 'aw_v2_recovered_episode_g2',
          status: DownloadTransportStatus.running,
          progress: .25,
          transferredBytes: 250,
          totalBytes: 1000,
        ),
      );
      expect(calls.where((c) => c.method == 'start'), hasLength(1));
      await observer.observe(
        record,
        const DownloadTransportSnapshot(
          taskId: 'aw_v2_recovered_episode_g2',
          status: DownloadTransportStatus.running,
          progress: .35,
          transferredBytes: 350,
          totalBytes: 1000,
        ),
      );
      // Swift reports false after the OS task expires while the native
      // URLSession writer continues. No manual pause/resume is required.
      for (var i = 0; i < 180 &&
          calls.where((c) => c.method == 'start').length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(calls.where((c) => c.method == 'update'), isNotEmpty,
          reason: 'the native update must have actually rejected the lease');
      expect(calls.where((c) => c.method == 'start'), hasLength(2));
      expect(calls.where((c) => c.method == 'stop'), isEmpty);
      allowUpdate = true;
    } finally {
      await observer.dispose();
    }
  });

  test(
    'package-owned queued V2 starts iOS session before first progress',
    () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'start') {
              return 'com.animewitcher.app.download.session';
            }
            return true;
          });

      final service = DownloadContinuedProcessingService(
        onSystemCancel: (_) async {},
        forceAvailableForTesting: true,
      );
      final observer = IosDownloadContinuedProcessingObserverV2(
        service: service,
      );
      final record = LogicalDownloadRecordV2(
        schemaVersion: kLogicalDownloadSchemaVersionV2,
        logicalId: const DownloadLogicalId('episode-queued'),
        mediaId: 'anime-1',
        unitKey: 'queued',
        variantKey: 'sub|1080p',
        generation: 1,
        taskId: 'aw_v2_episode_queued_g1',
        intent: DownloadUserIntent.active,
        destinationPath: 'downloads/Queued/Episode.mp4',
        sourceDescriptor: const <String, Object?>{'providerId': 'provider'},
        expectedBytes: 400,
        updatedAtMillis: 1,
      );

      try {
        await observer.observe(
          record,
          const DownloadTransportSnapshot(
            taskId: 'aw_v2_episode_queued_g1',
            status: DownloadTransportStatus.queued,
            progress: 0,
            transferredBytes: 0,
            totalBytes: 400,
          ),
        );

        final start = calls.singleWhere((call) => call.method == 'start');
        final args = Map<String, Object?>.from(start.arguments as Map);
        expect(args['progress'], 0.0);
        expect(args['totalBytes'], 400);
        expect(args['transferredBytes'], 0);
      } finally {
        await observer.dispose();
      }
    },
  );

  test(
    'admission-only queued V2 does not claim iOS continued processing',
    () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'start') {
              return 'com.animewitcher.app.download.session';
            }
            return true;
          });

      final service = DownloadContinuedProcessingService(
        onSystemCancel: (_) async {},
        forceAvailableForTesting: true,
      );
      final observer = IosDownloadContinuedProcessingObserverV2(
        service: service,
      );
      final record = LogicalDownloadRecordV2(
        schemaVersion: kLogicalDownloadSchemaVersionV2,
        logicalId: const DownloadLogicalId('episode-waiting'),
        mediaId: 'anime-1',
        unitKey: 'waiting',
        variantKey: 'sub|1080p',
        generation: 1,
        taskId: 'aw_v2_episode_waiting_g1',
        intent: DownloadUserIntent.active,
        destinationPath: 'downloads/Waiting/Episode.mp4',
        sourceDescriptor: const <String, Object?>{'providerId': 'provider'},
        expectedBytes: 400,
        awaitingAdmission: true,
        updatedAtMillis: 1,
      );

      try {
        await observer.observe(
          record,
          const DownloadTransportSnapshot(
            taskId: 'aw_v2_episode_waiting_g1',
            status: DownloadTransportStatus.queued,
            progress: 0,
            transferredBytes: 0,
            totalBytes: 400,
          ),
        );

        expect(calls.where((call) => call.method == 'start'), isEmpty);
      } finally {
        await observer.dispose();
      }
    },
  );

  test(
    'historical completion does not join a new iOS download session',
    () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'start') {
              return 'com.animewitcher.app.download.session';
            }
            return true;
          });

      final service = DownloadContinuedProcessingService(
        onSystemCancel: (_) async {},
        forceAvailableForTesting: true,
      );
      final observer = IosDownloadContinuedProcessingObserverV2(
        service: service,
      );
      final oldRecord = LogicalDownloadRecordV2(
        schemaVersion: kLogicalDownloadSchemaVersionV2,
        logicalId: const DownloadLogicalId('episode-old'),
        mediaId: 'anime-1',
        unitKey: 'old',
        variantKey: 'sub|1080p',
        generation: 1,
        taskId: 'aw_v2_episode_old_g1',
        intent: DownloadUserIntent.active,
        destinationPath: 'downloads/Old/Episode.mp4',
        sourceDescriptor: const <String, Object?>{'providerId': 'provider'},
        expectedBytes: 400,
        completedAtMillis: 1,
        updatedAtMillis: 1,
      );
      final currentRecord = LogicalDownloadRecordV2(
        schemaVersion: kLogicalDownloadSchemaVersionV2,
        logicalId: const DownloadLogicalId('episode-current'),
        mediaId: 'anime-1',
        unitKey: 'current',
        variantKey: 'sub|1080p',
        generation: 1,
        taskId: 'aw_v2_episode_current_g1',
        intent: DownloadUserIntent.active,
        destinationPath: 'downloads/Current/Episode.mp4',
        sourceDescriptor: const <String, Object?>{'providerId': 'provider'},
        expectedBytes: 400,
        updatedAtMillis: 2,
      );

      try {
        await observer.observe(
          oldRecord,
          const DownloadTransportSnapshot(
            taskId: 'aw_v2_episode_old_g1',
            status: DownloadTransportStatus.complete,
            progress: 1,
            transferredBytes: 400,
            totalBytes: 400,
          ),
        );
        await observer.observe(
          currentRecord,
          const DownloadTransportSnapshot(
            taskId: 'aw_v2_episode_current_g1',
            status: DownloadTransportStatus.running,
            progress: 0.25,
            transferredBytes: 100,
            totalBytes: 400,
            networkSpeedMBps: 2,
          ),
        );

        final start = calls.singleWhere((call) => call.method == 'start');
        final args = Map<String, Object?>.from(start.arguments as Map);
        expect(args['batchTotal'], 1);
        expect(args['completedCount'], 0);
        expect(args['currentIndex'], 1);
      } finally {
        await observer.dispose();
      }
    },
  );

  test(
    'V2 checkpoints native range refill before Flutter can suspend',
    () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'start') {
              return 'com.animewitcher.app.download.session';
            }
            if (call.method == 'persistNativeQueue') {
              final args = Map<Object?, Object?>.from(call.arguments as Map);
              return <String, Object>{
                'acceptedVersion': args['snapshotVersion']! as int,
                'nativePromotionAvailable': true,
              };
            }
            return true;
          });

      final service = DownloadContinuedProcessingService(
        onSystemCancel: (_) async {},
        forceAvailableForTesting: true,
      );
      final observer = IosDownloadContinuedProcessingObserverV2(
        service: service,
        nativeBackgroundPlans: () => <Map<String, Object>>[
          <String, Object>{
            'parentTaskId': 'aw_v2_episode_11_g1',
            'maxConcurrent': 1,
            'waiters': <Map<String, Object>>[
              <String, Object>{
                'taskId': 'aw_v2_episode_11_g1.part.8',
                'taskJson': '{"taskId":"aw_v2_episode_11_g1.part.8"}',
                'url': 'https://example.invalid/video.mp4',
                'filename': '8.part',
                'headers': <String, String>{'Range': 'bytes=800-899'},
                'directory': 'downloads/.parts',
                'httpRequestMethod': 'GET',
                'group': 'animewitcher_parts',
                'generation': 1,
                'claimId': 'claim-8',
                'claimLeaseMillis': 900000,
              },
            ],
          },
        ],
      );
      final record = LogicalDownloadRecordV2(
        schemaVersion: kLogicalDownloadSchemaVersionV2,
        logicalId: const DownloadLogicalId('episode-11'),
        mediaId: 'anime-1',
        unitKey: '11',
        variantKey: 'sub|1080p',
        generation: 1,
        taskId: 'aw_v2_episode_11_g1',
        intent: DownloadUserIntent.active,
        destinationPath: 'downloads/Yani Neko/Episode 11.mp4',
        sourceDescriptor: const <String, Object?>{'providerId': 'provider'},
        expectedBytes: 400,
        updatedAtMillis: 1,
      );

      try {
        await observer.observe(
          record,
          const DownloadTransportSnapshot(
            taskId: 'aw_v2_episode_11_g1',
            status: DownloadTransportStatus.running,
            progress: 0.25,
            transferredBytes: 100,
            totalBytes: 400,
            networkSpeedMBps: 2.5,
            timeRemaining: Duration(seconds: 30),
          ),
        );

        final start = calls.singleWhere((call) => call.method == 'start');
        final args = Map<String, Object?>.from(start.arguments as Map);
        expect(args['displayName'], 'Episode 11');
        expect(args['progress'], 0.25);
        expect(args['transferredBytes'], 100);
        expect(args['totalBytes'], 400);
        expect(args['speedBytesPerSecond'], 2500000.0);

        final checkpoint = calls.singleWhere(
          (call) => call.method == 'persistNativeQueue',
        );
        final checkpointArgs = Map<Object?, Object?>.from(
          checkpoint.arguments as Map,
        );
        expect(checkpointArgs['transferringTaskIds'], <String>[
          'aw_v2_episode_11_g1',
        ]);
        final plans = checkpointArgs['multipartPlans']! as List;
        expect(plans, hasLength(1));
        final plan = Map<Object?, Object?>.from(plans.single as Map);
        expect(plan['parentTaskId'], 'aw_v2_episode_11_g1');
        expect(plan['maxConcurrent'], 1);
        expect((plan['waiters']! as List), hasLength(1));

        await observer.observe(
          record,
          const DownloadTransportSnapshot(
            taskId: 'aw_v2_episode_11_g1',
            status: DownloadTransportStatus.paused,
            progress: 0.25,
            transferredBytes: 100,
            totalBytes: 400,
          ),
        );

        final stop = calls.lastWhere((call) => call.method == 'stop');
        final stopArgs = Map<String, Object?>.from(stop.arguments as Map);
        expect(stopArgs['endSession'], isTrue);
        final checkpoints = calls
            .where((call) => call.method == 'persistNativeQueue')
            .toList(growable: false);
        expect(checkpoints, hasLength(2));
        final cleared = Map<Object?, Object?>.from(
          checkpoints.last.arguments as Map,
        );
        expect(cleared['multipartPlans'], isEmpty);
        expect(cleared['pausedTaskIds'], <String>['aw_v2_episode_11_g1']);
      } finally {
        await observer.dispose();
      }
    },
  );

  test('episode label cache is exact across repeats and destination changes', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return true;
        });
    final observer = IosDownloadContinuedProcessingObserverV2(forceAvailableForTesting: true);
    final record = _terminalProgressRecord();
    Future<void> run(String path) => observer.observe(
      record.copyWith(destinationPath: path),
      DownloadTransportSnapshot(
        taskId: record.taskId, status: DownloadTransportStatus.running, progress: .5,
      ),
    );
    try {
      await run('/tmp/first episode.mkv');
      await run('/tmp/first episode.mkv');
      await run('/tmp/ثاني حلقة.mp4');
      final titles = [
        for (final call in calls)
          if (call.method == 'start' || call.method == 'update')
            (call.arguments as Map)['displayName'],
      ];
      expect(titles, ['first episode', 'first episode', 'ثاني حلقة']);
    } finally {
      await observer.dispose();
    }
  });

  testWidgets('manga sampler retains first package owner and exact episode speed', (tester) async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return true;
        });
    final observer = IosDownloadContinuedProcessingObserverV2(forceAvailableForTesting: true);
    final episode = _terminalProgressRecord();
    final manga = episode.copyWith(
      logicalId: const DownloadLogicalId('manga-sample'),
      taskId: 'manga-sample-g1',
      mediaKind: DownloadMediaKind.mangaChapter,
    );
    final waiting = episode.copyWith(
      logicalId: const DownloadLogicalId('waiting'),
      taskId: 'waiting-g1',
      awaitingAdmission: true,
    );
    Future<void> running(LogicalDownloadRecordV2 record, double speed) => observer.observe(
      record,
      DownloadTransportSnapshot(
        taskId: record.taskId, status: DownloadTransportStatus.running,
        progress: .5, transferredBytes: 500, totalBytes: 1000, networkSpeedMBps: speed,
      ),
    );
    try {
      await running(episode, 2.5);
      await running(manga, 111);
      await running(waiting, 999);
      calls.clear();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      final updates = calls.where((call) => call.method == 'update');
      expect(updates, isNotEmpty);
      final args = updates.last.arguments as Map;
      expect(args['taskId'], episode.taskId);
      expect(args['speedBytesPerSecond'], 2500000.0);
      expect(downloadSessionSummaryNotifier.value.totalSpeedBytesPerSecond, 2500000.0);
    } finally {
      await observer.dispose();
    }
  });

  testWidgets('iOS session speed is the total of all active downloads, and the summary notifier mirrors it', (tester) async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return true;
        });
    final observer = IosDownloadContinuedProcessingObserverV2(
      forceAvailableForTesting: true,
    );
    LogicalDownloadRecordV2 recordFor(String id, String taskId) =>
        LogicalDownloadRecordV2(
          schemaVersion: kLogicalDownloadSchemaVersionV2,
          logicalId: DownloadLogicalId(id),
          mediaId: 'anime-1',
          unitKey: id,
          variantKey: 'sub',
          generation: 1,
          taskId: taskId,
          intent: DownloadUserIntent.active,
          destinationPath: 'downloads/$id.mp4',
          sourceDescriptor: const <String, Object?>{'providerId': 'provider'},
          expectedBytes: 1000,
          updatedAtMillis: 1,
        );
    final recordA = recordFor('total-a', 'aw_v2_total_a_g1');
    final recordB = recordFor('total-b', 'aw_v2_total_b_g1');
    DownloadTransportSnapshot running(String taskId, double mbps) =>
        DownloadTransportSnapshot(
          taskId: taskId,
          status: DownloadTransportStatus.running,
          progress: 0.5,
          transferredBytes: 500,
          totalBytes: 1000,
          networkSpeedMBps: mbps,
        );
    try {
      await observer.observe(recordA, running(recordA.taskId, 2));
      await observer.observe(recordB, running(recordB.taskId, 3));
      // Metric updates coalesce into the service's one-second sample window.
      await tester.pump(const Duration(seconds: 1));

      final update = calls.lastWhere((call) => call.method == 'update');
      final args = Map<String, Object?>.from(update.arguments as Map);
      expect(
        args['speedBytesPerSecond'],
        5000000.0,
        reason: 'the iOS task shows the combined pull of every active download',
      );
      final summary = downloadSessionSummaryNotifier.value;
      expect(summary.isActive, isTrue);
      expect(summary.batchTotal, 2);
      expect(summary.currentIndex, 1);
      expect(summary.totalSpeedBytesPerSecond, 5000000.0);

      await observer.observe(
        recordA,
        const DownloadTransportSnapshot(
          taskId: 'aw_v2_total_a_g1',
          status: DownloadTransportStatus.complete,
          progress: 1,
          transferredBytes: 1000,
          totalBytes: 1000,
        ),
      );
      await observer.observe(
        recordB,
        const DownloadTransportSnapshot(
          taskId: 'aw_v2_total_b_g1',
          status: DownloadTransportStatus.complete,
          progress: 1,
          transferredBytes: 1000,
          totalBytes: 1000,
        ),
      );
      expect(
        downloadSessionSummaryNotifier.value.isActive,
        isFalse,
        reason: 'the strip disappears when every download finishes',
      );
    } finally {
      await observer.dispose();
      downloadSessionSummaryNotifier.value =
          const DownloadSessionSummaryV2.inactive();
    }
  });

  testWidgets('session lost during inactive is resubmitted immediately', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return true;
        });
    final service = DownloadContinuedProcessingService(
      onSystemCancel: (_) async {},
      forceAvailableForTesting: true,
    );
    final observer = IosDownloadContinuedProcessingObserverV2(service: service);
    final record = _terminalProgressRecord();
    try {
      await observer.observe(
        record,
        DownloadTransportSnapshot(
          taskId: record.taskId,
          status: DownloadTransportStatus.running,
          progress: .25,
          transferredBytes: 250,
          totalBytes: 1000,
        ),
      );
      expect(calls.where((call) => call.method == 'start'), hasLength(1));

      // The lease ended while the app sat in the transient inactive state
      // (still foreground). Recovery must not wait for a full resume, or
      // the download can idle in the background once in-flight work drains.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      service.onSessionLost!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(calls.where((call) => call.method == 'start'), hasLength(2));
    } finally {
      tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await observer.dispose();
    }
  });

  testWidgets('session lost while paused still waits for the foreground', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return true;
        });
    final service = DownloadContinuedProcessingService(
      onSystemCancel: (_) async {},
      forceAvailableForTesting: true,
    );
    final observer = IosDownloadContinuedProcessingObserverV2(service: service);
    final record = _terminalProgressRecord();
    try {
      await observer.observe(
        record,
        DownloadTransportSnapshot(
          taskId: record.taskId,
          status: DownloadTransportStatus.running,
          progress: .25,
          transferredBytes: 250,
          totalBytes: 1000,
        ),
      );
      expect(calls.where((call) => call.method == 'start'), hasLength(1));

      // From a real background state the system does not accept a new
      // continued-processing submission, so recovery stays deferred...
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      service.onSessionLost!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(calls.where((call) => call.method == 'start'), hasLength(1));

      // ...and returning to the foreground performs it.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(calls.where((call) => call.method == 'start'), hasLength(2));
    } finally {
      await observer.dispose();
    }
  });
}
LogicalDownloadRecordV2 _terminalProgressRecord() => const LogicalDownloadRecordV2(
  schemaVersion: kLogicalDownloadSchemaVersionV2, logicalId: DownloadLogicalId('terminal-progress'),
  mediaId: 'saved-show', unitKey: 'saved-episode', variantKey: 'original', generation: 1,
  taskId: 'aw_v2_terminal_progress_g1', intent: DownloadUserIntent.active,
  destinationPath: 'downloads/saved.mp4', sourceDescriptor: {}, expectedBytes: 1000, updatedAtMillis: 1,
);
