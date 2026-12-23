part of '../download_manager_v2_range_renewal_integration_test.dart';

/// The manager, slot allocator, package gateway, range coordinator and the two
/// filesystem/publication integrity gates are real. Only package transport and
/// the iOS file-operation channel are simulated; no physical-device claim.
void nativeAssemblyQueueCases() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  const bridge = MethodChannel(
    'com.animewitcher.app/download_continued_processing',
  );
  const bytes = [1, 2, 3, 4, 5, 6, 7, 8];
  late HttpServer server;
  late Directory appRoot;
  late PathProviderPlatform oldPaths;
  setUpAll(() async {
    appRoot = await Directory.systemTemp.createTemp('ios-native-queue-');
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(appRoot.path);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final match = RegExp(r'^bytes=(\d+)-(\d+)$')
          .firstMatch(request.headers.value('range') ?? '');
      if (match == null) {
        request.response.statusCode = 400;
      } else {
        final from = int.parse(match[1]!), to = int.parse(match[2]!);
        request.response.statusCode = HttpStatus.partialContent;
        request.response.headers.set(
          'Content-Range',
          'bytes $from-$to/${bytes.length}',
        );
        request.response.headers.set('ETag', '"same-resource"');
        request.response.add(bytes.sublist(from, to + 1));
      }
      await request.response.close();
    });
  });
  tearDownAll(() async {
    await server.close(force: true);
    PathProviderPlatform.instance = oldPaths;
    debugDefaultTargetPlatformOverride = null;
    await appRoot.delete(recursive: true);
  });
  for (final (claim, publication) in [
    ('complete', 'ok'),
    ('partial', 'ok'),
    ('lost-claim', 'ok'),
    ('timeout', 'ok'),
    ('complete', 'busy-before-move'),
    ('partial', 'lost-after-move'),
    ('complete', 'lost-after-move'),
    ('pause', 'ok'),
  ]) {
    test('two queued iOS episodes: $claim/$publication', () async {
      final destination = await appRoot.createTemp('episode-');
      final storage = _Storage();
      final pkg = _Downloader(storage, {}, []);
      final diagnostics = InMemoryDownloadDiagnosticsV2();
      final gateway = PackageBackgroundDownloaderGateway(
        downloader: pkg,
        diagnostics: diagnostics,
        retireDurableResumeCheckpoint: (id) async {
          await storage.removeResumeData(id);
          await storage.removePausedTask(id);
        },
        initializePackage: () async {},
        isIOS: () => true,
        rangeCapabilityProbe: (_) async =>
            (supportsRanges: true, totalBytes: bytes.length),
        notificationPreferences: () => DownloadNotificationPrefs.disabled,
      );
      addTearDown(() async {
        await pkg.updatesController.close();
        pkg.database.destroy();
        await Future<void>.delayed(Duration.zero);
        await destination.delete(recursive: true);
      });
      final firstKey = '$claim-$publication';
      DownloadStartRequestV2 episode(String key) => DownloadStartRequestV2(
        logicalId: logicalDownloadIdFor(
          animeId: 'native-finalize',
          episodeKey: key,
          variantKey: '1080p',
        ),
        mediaId: 'native-finalize',
        unitKey: key,
        variantKey: '1080p',
        destinationPath: '${destination.path}/$key.mp4',
        sourceDescriptor: {'provider': 'native-queue-fixture', 'episode': key},
        expectedBytes: bytes.length,
        parallelChunks: 2,
        allowPause: true,
        retries: 0,
      );
      final first = episode(firstKey);
      final second = episode('$firstKey-next');
      final parent = taskIdForGeneration(first.logicalId, 1);
      final nextParent = taskIdForGeneration(second.logicalId, 1);
      List<Task> admitted(String parent) => pkg.enqueued
          .where((t) => t.taskId.startsWith('$parent.part.'))
          .toList();
      final store = InMemoryLogicalDownloadStoreV2();
      final manager = DownloadManagerV2(
        store: store,
        gateway: gateway,
        sourceResolver: _Resolver(
          () => ResolvedDownloadSourceV2(
            url: 'http://${server.address.address}:${server.port}/episode',
            expectedBytes: bytes.length,
          ),
        ),
        maxConcurrentDownloads: () => 1,
        diagnostics: diagnostics,
      );
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final lostReply = Completer<Object?>();
      var claims = 0, promotions = 0;
      bool? firstSettledAtNextAdmission;
      final enrolled = <String, String>{};
      final staged = <String, File>{};
      final firstTarget = File(first.destinationPath);
      messenger.setMockMethodCallHandler(bridge, (call) async {
        final Object? payload = call.arguments;
        final args = payload is Map<Object?, Object?>
            ? payload
            : const <Object?, Object?>{};
        switch (call.method) {
          case 'beginNativeAssembly':
            enrolled[args['parentTaskId'] as String] = args['id'] as String;
            if (args['parentTaskId'] == nextParent) {
              final row = await store.get(first.logicalId);
              firstSettledAtNextAdmission = claim == 'pause'
                  ? row?.intent == DownloadUserIntent.paused
                  : row?.completedAtMillis != null;
            }
            return true;
          case 'claimNativeAssembly':
            expect(args['parentTaskId'], parent);
            expect(args['id'], enrolled[parent]);
            expect(
              admitted(nextParent),
              isEmpty,
              reason: 'second episode must not steal the slot during handoff',
            );
            claims++;
            if (claim == 'partial') return null;
            if (claim == 'timeout') return lostReply.future;
            final stage = File(
              '${args['directory']}/.settled-${args['id']}.stage',
            );
            staged[args['id'] as String] = stage;
            await stage.writeAsBytes(bytes, flush: true);
            if (claim == 'lost-claim') throw PlatformException(code: 'ackLost');
            return {
              'id': args['id'],
              'digests': [
                for (final part
                    in (args['ranges'] as List<Object?>)
                        .cast<Map<Object?, Object?>>())
                  sha256
                      .convert(
                        bytes.sublist(
                          part['from'] as int,
                          (part['to'] as int) + 1,
                        ),
                      )
                      .toString(),
              ],
            };
          case 'retireNativeAssembly':
            final ourFile = staged[args['id']];
            if (ourFile != null &&
                args['discardUnadoptedClaim'] == true &&
                await ourFile.exists()) {
              await ourFile.delete();
            }
            return null;
          case 'promoteCompletedFile':
            promotions++;
            final source = File(args['sourcePath'] as String),
                target = File(args['targetPath'] as String);
            expect(await source.readAsBytes(), bytes);
            expect(target.path, firstTarget.path);
            expect(await target.exists(), isFalse);
            if (promotions == 1 && publication == 'busy-before-move') {
              throw PlatformException(code: 'busy', details: {'errno': 16});
            }
            await source.rename(target.path);
            if (promotions == 1 && publication == 'lost-after-move') {
              throw PlatformException(code: 'lostAck', details: {'errno': 5});
            }
            return true;
          case 'availableDiskBytes':
            return 1000000000;
          case 'retryMetadataForRange':
            return null;
          default:
            return true;
        }
      });
      addTearDown(() async {
        if (!lostReply.isCompleted) lostReply.complete(null);
        try {
          await manager.cancel(second.logicalId);
          await manager.cancel(first.logicalId);
        } finally {
          await manager.dispose();
          messenger.setMockMethodCallHandler(bridge, null);
        }
      });
      final statuses = <DownloadTransportStatus>[];
      final watch = manager.presentationChanges.listen((_) {
        final status = manager.snapshotFor(first.logicalId)?.status;
        if (status != null && (statuses.isEmpty || statuses.last != status)) {
          statuses.add(status);
        }
      });
      addTearDown(watch.cancel);
      await manager.initialize();
      await manager.start(first);
      final queued = await manager.start(second);
      expect(queued.status, DownloadTransportStatus.queued);
      expect((await store.get(second.logicalId))?.awaitingAdmission, isTrue);
      expect(admitted(nextParent), isEmpty);
      await until(() => admitted(parent).isNotEmpty, 'first native range');
      if (claim == 'pause') {
        await manager.pause(first.logicalId);
        await until(
          () => admitted(nextParent).isNotEmpty,
          'genuine pause freed slot',
        );
        expect(
          (await store.get(first.logicalId))?.intent,
          DownloadUserIntent.paused,
        );
        expect(
          manager.snapshotFor(first.logicalId)?.status,
          DownloadTransportStatus.paused,
        );
        expect((await store.get(first.logicalId))?.completedAtMillis, isNull);
        expect(await firstTarget.exists(), isFalse);
        expect(claims, 0);
        expect(firstSettledAtNextAdmission, isTrue);
        return;
      }
      // A host may initially admit only one range. Deliver each genuine package
      // callback as it comes; do not make admission wait for test-side traffic.
      final settledIds = <String>{};
      for (var index = 0; index < 2; index++) {
        await until(
          () => admitted(parent).any((t) => !settledIds.contains(t.taskId)),
          'next distinct range',
        );
        final task = admitted(
          parent,
        ).lastWhere((t) => !settledIds.contains(t.taskId)) as DownloadTask;
        settledIds.add(task.taskId);
        pkg.updatesController.add(TaskStatusUpdate(task, TaskStatus.running));
        final bounds = RegExp(r'^bytes=(\d+)-(\d+)$')
            .firstMatch(task.headers['Range']!)!;
        final from = int.parse(bounds[1]!), to = int.parse(bounds[2]!);
        final numbered = File(await task.filePath());
        await numbered.parent.create(recursive: true);
        await numbered.writeAsBytes(bytes.sublist(from, to + 1), flush: true);
        pkg.native.remove(task.taskId);
        pkg.updatesController.add(
          TaskStatusUpdate(task, TaskStatus.complete).copyWith(
            responseStatusCode: 206,
            responseHeaders: {
              'content-range': 'bytes $from-$to/${bytes.length}',
              'etag': '"same-resource"',
            },
          ),
        );
      }
      await until(() => claims > 0, 'first native claim');
      // Exercise the real package-gateway deadline, not a Flutter test fake of
      // TimeoutException; later acknowledgement cannot enqueue either row twice.
      final deadline = DateTime.now().add(const Duration(seconds: 12));
      while ((await store.get(first.logicalId))?.completedAtMillis == null ||
          admitted(nextParent).isEmpty) {
        if (statuses.contains(DownloadTransportStatus.paused) ||
            DateTime.now().isAfter(deadline)) {
          fail(
            'No automatic completion/next admission; statuses=$statuses, claims=$claims, promotions=$promotions, '
            'secondRanges=${admitted(nextParent).length}, targetExists=${await firstTarget.exists()}; '
            'events=${diagnostics.transportEvents.reversed.take(8).toList()}',
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      if (!lostReply.isCompleted) lostReply.complete(null);
      expect(statuses, isNot(contains(DownloadTransportStatus.paused)));
      expect(
        manager.snapshotFor(first.logicalId)?.status,
        DownloadTransportStatus.complete,
      );
      expect((await store.get(first.logicalId))?.generation, 1);
      expect(await firstTarget.readAsBytes(), bytes);
      expect(
        admitted(parent).map((t) => t.taskId),
        hasLength(2),
        reason: 'no network replay during local finalization',
      );
      expect(
        admitted(nextParent).map((t) => t.taskId).toSet().length,
        admitted(nextParent).length,
      );
      expect((await store.get(second.logicalId))?.awaitingAdmission, isFalse);
      expect(claims, 1);
      expect(
        firstSettledAtNextAdmission,
        isTrue,
        reason: 'episode two started only after verified completion',
      );
      expect(
        diagnostics.transportEvents.any(
          (event) =>
              event['event'] == 'assembly.nativeStageAdopted' &&
              event['parentTaskId'] == parent,
        ),
        claim == 'complete',
      );
      expect(
        promotions,
        publication == 'busy-before-move' ? 2 : 1,
        reason: 'lost ACK of completed move must not issue a second rename',
      );
    });
  }
}
