part of '../download_manager_v2_range_renewal_integration_test.dart';

void nativeCapacityGatewayCases() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(
    'com.animewitcher.app/download_continued_processing',
  );
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('capacity protocol uses exact identity, not request credentials; malformed ACK never grants', () async {
    final t = DownloadTask(
      taskId: 'aw_v2_capacity_g1.part.0',
      url: 'https://example.invalid/?secret=never-send',
      filename: '0.part',
      group: kPersistentDownloadChunkGroup,
      headers: {'Authorization': 'never-send', 'Range': 'bytes=0-7'},
      metaData: jsonEncode({
        'parentTaskId': 'aw_v2_capacity_g1',
        'attemptGeneration': 3,
      }),
    );
    final lease = NativeRangeCapacityLeaseV2(t, claimId: 'a' * 32);
    expect(lease.taggedTask.url, t.url);
    expect(lease.taggedTask.headers, t.headers);
    expect(jsonDecode(lease.taggedTask.metaData), {
      'parentTaskId': 'aw_v2_capacity_g1',
      'attemptGeneration': 3,
      'awCapacityClaimId': 'a' * 32,
    });
    final seen = <MethodCall>[];
    Object? claimReply = 'granted';
    messenger.setMockMethodCallHandler(channel, (call) async {
      seen.add(call);
      return switch (call.method) {
        'claimRangeForDartCapacity' => claimReply,
        'markDartRangeSubmitted' || 'releaseDartRangeCapacity' => true,
        'reconcileDartRangeCapacity' => <String>['b' * 32],
        _ => throw MissingPluginException(),
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<NativeRangeCapacityDecision> claim() => lease.claim(
      observedAtMillis: 100,
      liveRangeTaskIds: {'aw_v2_capacity_g1.part.1'},
      parentCapacity: 2,
      globalCapacity: 4,
    );
    for (final decision in NativeRangeCapacityDecision.values) {
      claimReply = decision.name;
      expect(await claim(), decision);
    }
    for (final bad in [null, true, 'ok']) {
      claimReply = bad;
      await expectLater(
        claim(),
        throwsA(anyOf(isA<StateError>(), isA<TypeError>())),
      );
    }
    expect(await lease.markSubmitted(), isTrue);
    expect(
      await lease.release(
        NativeRangeCapacityRelease.neverSubmitted,
        observedAtMillis: 200,
      ),
      isTrue,
    );
    expect(
      await NativeRangeCapacityLeaseV2.reconcile(
        observedAtMillis: 201,
        liveRangeTaskIds: {},
        protectedClaimIds: {'a' * 32},
        settledClaimIds: {'b' * 32},
      ),
      {'b' * 32},
    );
    expect(
      jsonEncode(seen.map((c) => (c.arguments)).toList()),
      isNot(contains('never-send')),
    );
    expect(seen.first.arguments, {
      'taskId': t.taskId,
      'parentTaskId': 'aw_v2_capacity_g1',
      'attemptGeneration': 3,
      'claimId': 'a' * 32,
      'nativeOwnerAbsent': true,
      'observedAtMillis': 100,
      'liveRangeTaskIds': ['aw_v2_capacity_g1.part.1'],
      'parentCapacity': 2,
      'globalCapacity': 4,
    });
    expect(seen.last.arguments, {
      'observedAtMillis': 201,
      'liveRangeTaskIds': <String>[],
      'protectedClaimIds': ['a' * 32],
      'settledClaimIds': ['b' * 32],
    });
    Future<NativeRangeCapacityDecision> observe() => lease.claim(
      observedAtMillis: 202,
      liveRangeTaskIds: {t.taskId},
      parentCapacity: 2,
      globalCapacity: 4,
    );
    claimReply = 'nativeOwned';
    expect(await observe(), NativeRangeCapacityDecision.nativeOwned);
    expect((seen.last.arguments as Map)['nativeOwnerAbsent'], isFalse);
    claimReply = 'capacityDeferred';
    expect(await observe(), NativeRangeCapacityDecision.capacityDeferred);
    claimReply = 'granted';
    await expectLater(observe(), throwsStateError);
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw MissingPluginException(),
    );
    await expectLater(claim(), throwsA(isA<MissingPluginException>()));
  });

  for (final mode in [
    'capacity',
    'ambiguous live ID',
    'exact native owner',
    'lost mark',
    'pause during mark',
    'uncertain enqueue',
    'false enqueue',
    'false resume settled',
    'false resume queued stale callback',
    'false resume hidden canceling',
    'uncertain resume',
  ]) {
    test('real capacity gateway / $mode', () async {
      final root = await Directory.systemTemp.createTemp(
        'aw-capacity-gateway-',
      );
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      final storage = _Storage();
      // Database singleton is backed by the same private storage as its fake.
      // No native HTTP is issued from this test.
      final downloader = _Downloader(storage, {}, []);
      final records = InMemoryLogicalDownloadStoreV2();
      const bytes = 8 * 1024 * 1024;
      final gateway = PackageBackgroundDownloaderGateway(
        downloader: downloader,
        diagnostics: InMemoryDownloadDiagnosticsV2(),
        initializePackage: () async {},
        notificationPreferences: () => DownloadNotificationPrefs.disabled,
        isIOS: () => true,
        forceNativeRangeCapacityForTesting: true,
        rangeCapabilityProbe: (_) async =>
            (supportsRanges: true, totalBytes: bytes),
        retireDurableResumeCheckpoint: (id) async {
          await storage.removeResumeData(id);
          await storage.removePausedTask(id);
        },
      );
      final manager = DownloadManagerV2(
        store: records,
        gateway: gateway,
        sourceResolver: _Resolver(
          () => ResolvedDownloadSourceV2(
            url: 'https://example.invalid/movie',
            expectedBytes: bytes,
          ),
        ),
        maxConcurrentDownloads: () => 1,
      );
      final request = DownloadStartRequestV2(
        logicalId: logicalDownloadIdFor(
          animeId: 'capacity',
          episodeKey: mode,
          variantKey: '1080p',
        ),
        mediaId: 'capacity',
        unitKey: mode,
        variantKey: '1080p',
        destinationPath: '${root.path}/out.mp4',
        sourceDescriptor: {'provider': 'test'},
        parallelChunks: 2,
        expectedBytes: bytes,
        allowPause: true,
        retries: 0,
      );
      final marks = <Map<Object?, Object?>>[],
          claims = <Map<Object?, Object?>>[],
          releases = <Map<Object?, Object?>>[];
      final firstMark = Completer<bool>(), firstClaim = Completer<void>();
      var firstPackageFailed = false, readyToGrant = false;
      final resumeCalls = <DownloadTask>[];
      final events = <(String, Object?)>[];
      var cancelingWriter = false;
      final resumeCase =
          mode.startsWith('false resume') || mode == 'uncertain resume';
      if (resumeCase) {
        downloader.resumeDecision = (task) async {
          resumeCalls.add(task);
          final token = (jsonDecode(
            task.metaData,
          ) as Map<String, dynamic>)['awCapacityClaimId'];
          events.add(('resume', token));
          if (mode == 'uncertain resume') {
            downloader.native[task.taskId] = task;
            throw StateError('resume ACK lost after package start');
          }
          if (mode == 'false resume hidden canceling') cancelingWriter = true;
          if (mode == 'false resume queued stale callback') {
            // Native can enqueue a terminal callback before its false ACK.
            // The coordinator must reject it at the later serialized boundary.
            downloader.updatesController.add(
              TaskStatusUpdate(task, TaskStatus.failed),
            );
            await Future<void>.delayed(Duration.zero);
          }
          return false;
        };
      }
      downloader.enqueueDecision = (task) async {
        final meta = jsonDecode(task.metaData) as Map<String, dynamic>;
        final token = meta['awCapacityClaimId'];
        events.add(('enqueue', token));
        expect(
          marks.where((x) => x['claimId'] == token),
          isNotEmpty,
          reason: 'no native dispatch before durable submission mark',
        );
        if (mode == 'uncertain enqueue' && !firstPackageFailed) {
          firstPackageFailed = true;
          downloader.native[task.taskId] = task;
          throw StateError('package ACK lost after actual enqueue');
        }
        if (mode == 'false enqueue' && !firstPackageFailed) {
          firstPackageFailed = true;
          return false;
        }
        return true;
      };
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments is Map
            ? Map<Object?, Object?>.from(call.arguments as Map)
            : <Object?, Object?>{};
        switch (call.method) {
          case 'claimRangeForDartCapacity':
            claims.add(args);
            events.add(('claim', args['claimId']));
            if (resumeCase && claims.length == 1) {
              final id = args['taskId']! as String;
              storage.resume[id] = ResumeData(
                DownloadTask(
                  taskId: id,
                  url: 'https://example.invalid/movie',
                  filename: 'old.part',
                  group: kPersistentDownloadChunkGroup,
                ),
                'opaque-native-checkpoint',
              );
            }
            if (!firstClaim.isCompleted) firstClaim.complete();
            if (mode == 'capacity' && !readyToGrant) return 'capacityDeferred';
            if ((mode == 'ambiguous live ID' || mode == 'exact native owner') &&
                !readyToGrant) {
              // A stale package generation becomes visible during the
              // reconciliation between the first and second capacity claims.
              // Its reused child ID must not be adopted as this attempt.
              if (claims.length == 1) {
                final staleId = args['taskId']! as String;
                downloader.native[staleId] = DownloadTask(
                  taskId: staleId,
                  url: 'https://example.invalid/old',
                  filename: 'stale.part',
                  group: kPersistentDownloadChunkGroup,
                  metaData: jsonEncode({
                    'parentTaskId': args['parentTaskId'],
                    'attemptGeneration': mode == 'exact native owner' ? 1 : 99,
                  }),
                );
              }
              if (mode == 'exact native owner' &&
                  args['nativeOwnerAbsent'] == false) {
                return 'nativeOwned';
              }
              return 'capacityDeferred';
            }
            return 'granted';
          case 'markDartRangeSubmitted':
            marks.add(args);
            if ((mode == 'lost mark' && marks.length == 1) ||
                (mode == 'pause during mark' && marks.length == 2))
              return firstMark.future;
            return true;
          case 'releaseDartRangeCapacity':
            releases.add(args);
            if (cancelingWriter && args['reason'] == 'settled') return false;
            events.add(('released', args['claimId']));
            return true;
          case 'reconcileDartRangeCapacity':
            return <String>[];
          case 'availableDiskBytes':
            return 1024 * 1024 * 1024;
          case 'beginNativeAssembly':
          case 'beginIncrementalNativeAssembly':
            return false; // integrity/control tests do not require assembly
          case 'retryMetadataForRange':
            return null;
          default:
            return true;
        }
      });
      addTearDown(() async {
        if (!firstMark.isCompleted) firstMark.complete(true);
        try {
          await manager.cancel(request.logicalId);
        } finally {
          await manager.dispose();
          await downloader.updatesController.close();
          downloader.database.destroy();
          messenger.setMockMethodCallHandler(channel, null);
          PathProviderPlatform.instance = previous;
          await root.delete(recursive: true);
        }
      });
      await manager.initialize();
      final starting = manager.start(request);
      await firstClaim.future.timeout(const Duration(seconds: 10));
      if (mode == 'capacity') {
        await until(
          () => claims.length >= 2,
          'definite capacity denial checked',
        );
        expect(downloader.enqueued, isEmpty);
        expect(marks, isEmpty);
        expect(
          (await records.get(request.logicalId))?.intent,
          DownloadUserIntent.active,
        );
        expect(
          manager.snapshotFor(request.logicalId)?.status,
          isNot(DownloadTransportStatus.paused),
        );
        readyToGrant = true;
      }
      if (mode == 'ambiguous live ID' || mode == 'exact native owner') {
        await until(
          () => claims.any((claim) => claim['nativeOwnerAbsent'] == false),
          'reused live ID is checked by exact native authority',
        );
        expect(downloader.enqueued, isEmpty);
        expect(marks, isEmpty);
        expect(
          claims.every((claim) => claim['attemptGeneration'] == 1),
          isTrue,
        );
        if (mode == 'exact native owner') {
          await starting;
          expect(downloader.enqueued, isEmpty);
          expect(downloader.native, hasLength(1));
          expect(marks, isEmpty);
          expect(
            (await records.get(request.logicalId))?.intent,
            DownloadUserIntent.active,
          );
          expect(
            manager.snapshotFor(request.logicalId)?.status,
            isNot(DownloadTransportStatus.paused),
          );
          return;
        }
        // The old physical owner settles; the same new attempt may now start.
        downloader.native.clear();
        readyToGrant = true;
      }
      if (mode == 'pause during mark') {
        // The manager's initial start command has returned. Pause can now
        // fence a later refill independently of its outstanding mark ACK.
        await starting;
        await until(
          () => downloader.native.length == 1,
          'first granted native writer',
        );
        final first = downloader.native.values.single as DownloadTask;
        downloader.updatesController.add(
          TaskStatusUpdate(first, TaskStatus.running),
        );
        downloader.updatesController.add(TaskProgressUpdate(first, .05, bytes));
        await until(() => marks.length == 2, 'second durable mark requested');
        final pausing = manager.pause(request.logicalId);
        await until(
          () async =>
              (await records.get(request.logicalId))?.intent ==
              DownloadUserIntent.paused,
          'pause intent fenced while refill mark ACK outstanding',
        );
        firstMark.complete(true);
        await pausing;
        expect(
          downloader.enqueued,
          hasLength(1),
          reason: 'no second writer after actual pause intent',
        );
        expect(
          releases
              .where((x) => x['claimId'] == marks.last['claimId'])
              .single['reason'],
          'neverSubmitted',
        );
        return;
      }
      if (mode == 'false resume hidden canceling') {
        // The package inventory deliberately hides the canceling writer. Only
        // the independent native DB/daemon settlement check can retire it.
        await starting;
        expect(resumeCalls, hasLength(1));
        expect(downloader.native, isEmpty);
        expect(
          downloader.enqueued,
          isEmpty,
          reason: 'no replacement while native settlement is denied',
        );
        expect(marks, hasLength(1));
        expect(releases, isNotEmpty);
        expect(
          releases.every(
            (r) =>
                r['claimId'] == marks.first['claimId'] &&
                r['reason'] == 'settled',
          ),
          isTrue,
        );
        expect(
          (await records.get(request.logicalId))?.intent,
          DownloadUserIntent.active,
        );
        cancelingWriter = false;
      }
      if (mode == 'lost mark') {
        await until(
          () => releases.isNotEmpty,
          'unsubmitted claim released after missed mark ACK',
          const Duration(seconds: 15),
        );
        expect(releases.first['reason'], 'neverSubmitted');
        expect(downloader.enqueued, isEmpty);
        firstMark.complete(true); // late acceptance cannot start original token
      }
      await starting;
      await until(
        () => downloader.native.isNotEmpty,
        'granted exact range starts',
      );
      final submitted = downloader.native.values.single;
      final meta = jsonDecode(submitted.metaData) as Map<String, dynamic>;
      final token = meta['awCapacityClaimId'];
      expect(token, isA<String>());
      expect(marks.any((x) => x['claimId'] == token), isTrue);
      expect(claims.first['parentCapacity'], 2);
      expect(claims.first['globalCapacity'], greaterThanOrEqualTo(2));
      if (mode == 'capacity' || mode == 'ambiguous live ID') {
        expect(claims.map((x) => x['attemptGeneration']).toSet(), {1});
        expect(downloader.enqueued, hasLength(1));
      }
      if (mode == 'lost mark') {
        expect(token, isNot(marks.first['claimId']));
        expect(downloader.enqueued, hasLength(1));
      }
      if (mode == 'uncertain enqueue') {
        expect(downloader.enqueued, hasLength(1));
        expect(
          releases.where((x) => x['claimId'] == token),
          isEmpty,
          reason:
              'thrown result after actual submission must retain its capacity',
        );
      }
      if (mode == 'false enqueue') {
        expect(releases.first['reason'], 'settled');
        expect(token, isNot(releases.first['claimId']));
      }
      if (mode.startsWith('false resume')) {
        expect(
          resumeCalls,
          hasLength(1),
          reason: 'do not reuse rejected resume within attempt',
        );
        expect(downloader.enqueued, hasLength(1));
        expect(marks, hasLength(2));
        final rejectedToken = (jsonDecode(
          resumeCalls.single.metaData,
        ) as Map<String, dynamic>)['awCapacityClaimId'];
        expect(token, isNot(rejectedToken));
        expect(
          events.indexOf(('released', rejectedToken)),
          greaterThan(events.indexOf(('resume', rejectedToken))),
        );
        expect(
          events.indexOf(('claim', token)),
          greaterThan(events.indexOf(('released', rejectedToken))),
        );
        expect(
          events.indexOf(('enqueue', token)),
          greaterThan(events.indexOf(('claim', token))),
        );
        expect(claims.map((x) => x['attemptGeneration']).toSet(), {1});
      }
      if (mode == 'false resume queued stale callback') {
        // Also exercise a late event after the replacement is actually live.
        downloader.updatesController.add(
          TaskStatusUpdate(resumeCalls.single, TaskStatus.failed),
        );
        downloader.updatesController.add(
          TaskStatusUpdate(submitted, TaskStatus.running),
        );
        downloader.updatesController.add(
          TaskProgressUpdate(submitted, .15, bytes ~/ 2),
        );
        await until(
          () async =>
              (manager.snapshotFor(request.logicalId)?.progress ?? 0) > 0 ||
              (await records.get(request.logicalId))?.intent !=
                  DownloadUserIntent.active,
          'current exact token progress or stale-callback regression',
        );
        expect(
          (manager.snapshotFor(request.logicalId)?.progress ?? 0),
          greaterThan(0),
        );
        expect(
          (await records.get(request.logicalId))?.intent,
          DownloadUserIntent.active,
        );
      }
      if (mode == 'uncertain resume') {
        expect(resumeCalls, hasLength(1));
        expect(downloader.enqueued, isEmpty);
        expect(marks, hasLength(1));
        expect(releases.where((x) => x['claimId'] == token), isEmpty);
      }
      expect(
        (await records.get(request.logicalId))?.intent,
        DownloadUserIntent.active,
      );
      expect(
        manager.snapshotFor(request.logicalId)?.status,
        isNot(DownloadTransportStatus.paused),
      );
    }, timeout: const Timeout(Duration(seconds: 45)));
  }
}
