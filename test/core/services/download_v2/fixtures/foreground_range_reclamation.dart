part of '../download_manager_v2_range_renewal_integration_test.dart';

// A v1 private checkpoint represents a previously enrolled download, not a
// fresh v2 plan. Keep the existing lost-ACK/publication queue coverage honest.
Future<void> _seedV1RangeEnrollment(
  DownloadStartRequestV2 job,
  String taskId,
  String url,
  List<int> media,
) async {
  final size = media.length;
  final filename = job.destinationPath.split(Platform.pathSeparator).last;
  final target = File(job.destinationPath);
  final parent = ParallelDownloadTask(
    taskId: taskId,
    url: url,
    filename: filename,
    baseDirectory: BaseDirectory.root,
    directory: target.parent.path,
    group: kDownloadV2DurableParallelGroup,
    chunks: 2,
    allowPause: true,
  );
  final file = await privateParallelManifestFileV2(parent);
  final parts = [
    for (var i = 0; i < 2; i++)
      DownloadTask(
        taskId: '$taskId.part.$i',
        url: url,
        filename: '$i.part',
        directory: '${target.path}.parts',
        baseDirectory: BaseDirectory.root,
        group: kPersistentDownloadChunkGroup,
        allowPause: true,
        updates: Updates.statusAndProgress,
        headers: {
          'Range': 'bytes=${i * size ~/ 2}-${(i + 1) * size ~/ 2 - 1}',
          'Accept-Encoding': 'identity',
          'If-Range': '"same-resource"',
        },
        metaData: jsonEncode({'parentTaskId': taskId}),
      ),
  ];
  for (var i = 0; i < 2; i++) {
    final numbered = File(await parts[i].filePath());
    await numbered.parent.create(recursive: true);
    await numbered.writeAsBytes(
      media.sublist(i * size ~/ 2, (i + 1) * size ~/ 2),
      flush: true,
    );
  }
  await file.parent.create(recursive: true);
  await file.writeAsString(
    jsonEncode({
      'schemaVersion': 7,
      'parentTaskId': taskId,
      'parentTask': parent.toJson(),
      'generation': 1,
      'checkpointSequence': 1,
      'expectedBytes': size,
      'totalBytes': size,
      'resourceValidator': '"same-resource"',
      'resourceValidatorQualified': true,
      'nativeAssemblyId': sha256
          .convert(utf8.encode(taskId))
          .toString()
          .substring(0, 32),
      'parts': [
        for (var i = 0; i < 2; i++)
          {
            'task': parts[i].toJson(),
            'from': i * size ~/ 2,
            'to': (i + 1) * size ~/ 2 - 1,
            'progress': 1.0,
            'credibleProgress': 1.0,
            'durableBytes': size ~/ 2,
            'complete': true,
            'attemptGeneration': 1,
          },
      ],
    }),
    flush: true,
  );
}

// Real public manager -> production gateway -> Dart manifest/IO/slot admission.
// This process substitutes only the package transport and iOS channel: the
// native test suite separately executes the real Swift writer and ledger.
void _registerForegroundRangeCase(Directory Function() root) {
  for (final (pauseMidway, deadlineCase) in [
    (false, 'none'), (true, 'none'), (false, 'missing'),
    (false, 'budget'), (false, 'reentry'), (false, 'inactive'),
    if (!Platform.isWindows) ...[(false, 'historical'), (false, 'bareDigest')],
  ]) {
    final historical = deadlineCase == 'historical' || deadlineCase == 'bareDigest';
    final backgroundExpiry = deadlineCase != 'none' && !historical;
    final nativeDeferral = deadlineCase == 'budget';
    final inactiveOnly = deadlineCase == 'inactive';
    final crossedReturn = deadlineCase == 'reentry' || inactiveOnly;
    test(
      switch (deadlineCase) {
        'historical' => 'gateway reattests a changed range only through the historical receipt channel',
        'bareDigest' => 'gateway never credits a bare digest for a changed range',
        'missing' => 'background channel expires twice during final assembly; foreground completes queue without Resume',
        'budget' => 'native iOS work-budget signal defers seal without losing the queued episode',
        'reentry' => 'two lost positive seal ACKs across foreground-background-foreground never park the queue',
        'inactive' => 'inactive-only foreground inventory cannot extend a native timeout indefinitely',
        _ => 'foreground reclaims two 4 MiB ranges while a slower sibling is still downloading (user pause: $pauseMidway)',
      },
      () async {
        const partCount = 8, width = 2560 * 1024, count = partCount * width;
        final media = Uint8List(count);
        for (var i = 0; i < count; i++) {
          media[i] = (i * 31 + (i >> 13) + (i ~/ width) * 27) & 255;
        }
        final expectedDigests = [
          for (var i = 0; i < partCount; i++)
            sha256
                .convert(
                  Uint8List.sublistView(media, i * width, (i + 1) * width),
                )
                .toString(),
        ];
        final dir = await root().createTemp('open-app-');
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final origin =
            'http://${server.address.address}:${server.port}/file.mp4';
        server.listen((req) async {
          final m = RegExp(r'^bytes=(\d+)-(\d+)$')
              .firstMatch(req.headers.value('range') ?? '');
          if (m == null) {
            req.response.statusCode = 400;
          } else {
            final a = int.parse(m[1]!), b = int.parse(m[2]!);
            req.response.statusCode = 206;
            req.response.headers.set('Content-Range', 'bytes $a-$b/$count');
            req.response.headers.set('ETag', '"staggered-v1"');
            req.response.add(Uint8List.sublistView(media, a, b + 1));
          }
          await req.response.close();
        });
        addTearDown(() => server.close(force: true));
        final storage = _Storage(), records = InMemoryLogicalDownloadStoreV2();
        final pkg = _Downloader(storage, {}, []);
        final diagnostics = InMemoryDownloadDiagnosticsV2();
        final gateway = PackageBackgroundDownloaderGateway(
          downloader: pkg,
          diagnostics: diagnostics,
          retireDurableResumeCheckpoint: (taskId) async {
            await storage.removeResumeData(taskId);
            await storage.removePausedTask(taskId);
          },
          isIOS: () => true,
          initializePackage: () async {},
          notificationPreferences: () => DownloadNotificationPrefs.disabled,
          rangeCapabilityProbe: (_) async =>
              (supportsRanges: true, totalBytes: count),
        );
        final manager = DownloadManagerV2(
          store: records,
          gateway: gateway,
          sourceResolver: _Resolver(
            () => ResolvedDownloadSourceV2(url: origin, expectedBytes: count),
          ),
          maxConcurrentDownloads: () => 1,
        );
        DownloadStartRequestV2 job(String key) => DownloadStartRequestV2(
          logicalId: logicalDownloadIdFor(
            animeId: 'open-app-$pauseMidway',
            episodeKey: key,
            variantKey: '1080p',
          ),
          mediaId: 'open-app-$pauseMidway',
          unitKey: key,
          variantKey: '1080p',
          destinationPath: '${dir.path}/$key.mp4',
          sourceDescriptor: {'provider': 'test', 'episode': key},
          parallelChunks: partCount,
          expectedBytes: count,
          allowPause: true,
          retries: 0,
        );
        final first = job('one'), second = job('two');
        final firstId = taskIdForGeneration(first.logicalId, 1),
            nextId = taskIdForGeneration(second.logicalId, 1);
        List<DownloadTask> admissions(String parent) => pkg.enqueued
            .whereType<DownloadTask>()
            .where((t) => t.taskId.startsWith('$parent.part.'))
            .toList();
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const channel = MethodChannel(
          'com.animewitcher.app/download_continued_processing',
        );
        final firstAck = Completer<void>(), allowAck = Completer<void>();
        RandomAccessFile? writer;
        File? stage;
        String? id, changedTask, privateDigest;
        var historicalCalls = 0, ordinaryChangedCalls = 0, boundFallbacks = 0;
        final seen = <String>{};
        final nativeReceipts = <Map<String, Object?>>[];
        List<Object?>? sealedAdopted;
        var rootSealed = false;
        // Hold the real Dart platform ACK past its five-second deadline twice.
        // On return only the third, independently confirmed seal may publish.
        var blockSeal = false, missedSeals = 0;
        final unansweredSeal = Completer<bool>();
        final secondMiss = Completer<void>();
        bool secondEnrolledAfterComplete = false;
        messenger.setMockMethodCallHandler(channel, (call) async {
          final Object? data = call.arguments;
          final args = data is Map<Object?, Object?>
              ? data
              : const <Object?, Object?>{};
          switch (call.method) {
            case 'retryMetadataForRange':
              return null;
            case 'availableDiskBytes':
              return 1024 * 1024 * 1024;
            case 'beginLargeRangeSnapshotAssemblyV1':
              return null;
            case 'beginNativeAssembly':
              return true; // previous release, used by red run
            case 'beginIncrementalNativeAssembly':
              if (args['parentTaskId'] == nextId) {
                secondEnrolledAfterComplete =
                    (await records.get(first.logicalId))?.completedAtMillis !=
                    null;
                return true;
              }
              id = args['id'] as String;
              stage = File('${args['directory']}/.settled-$id.stage');
              return true;
            case 'verifyCommittedNativeAssemblyRange':
              final r = args['range'] as Map<Object?, Object?>;
              expect(r['taskId'], changedTask);
              expect(r['sourceDigest'], privateDigest);
              expect(r['requireCommittedReceipt'], isTrue);
              expect(args['id'], id);
              expect(r['attemptGeneration'], 1);
              historicalCalls++;
              return {
                'id': id, 'digest': privateDigest,
                if (deadlineCase != 'bareDigest') 'committedReceiptVerified': true,
              };
            case 'commitNativeAssemblyRange':
              final range = args['range'] as Map<Object?, Object?>;
              final taskId = range['taskId'] as String,
                  from = range['from'] as int,
                  to = range['to'] as int;
              if (taskId == changedTask) ordinaryChangedCalls++;
              if (args['id'] != id ||
                  seen.contains(taskId) ||
                  args['total'] != count ||
                  rootSealed) {
                throw StateError('unexpected plan or duplicate commit');
              }
              final numbered = File(
                '${args['directory']}/${taskId.split('.').last}.part',
              );
              final source = await numbered.readAsBytes();
              if (source.length != to - from + 1) {
                throw StateError('bad numbered length');
              }
              final output = writer ??= await stage!.open(mode: FileMode.write);
              await output.setPosition(from);
              await output.writeFrom(source);
              await output.flush();
              final digest = sha256.convert(source).toString();
              if (!firstAck.isCompleted) {
                firstAck.complete();
                await allowAck.future;
              }
              seen.add(taskId);
              nativeReceipts.add({
                'taskId': taskId,
                'attemptGeneration': range['attemptGeneration'],
                'from': from,
                'to': to,
                'digest': digest,
              });
              return {'id': id, 'digest': digest};
            case 'sealIncrementalNativeAssembly':
              if (args['range'] != null) boundFallbacks++;
              if (args['stopOnly'] == true) return !args.containsKey('adopted');
              if (blockSeal && !crossedReturn) {
                missedSeals++;
                if (missedSeals == 2) secondMiss.complete();
                if (nativeDeferral) return {'id': id, 'deferred': true};
                return unansweredSeal.future;
              }
              final adopted = args['adopted'];
              if (args['id'] != id ||
                  args['parentTaskId'] != firstId ||
                  args['total'] != count ||
                  args['directory'] != stage?.parent.path ||
                  seen.length != partCount ||
                  adopted is! List<Object?> ||
                  adopted.length != seen.length) {
                return false;
              }
              await writer?.close();
              writer = null;
              sealedAdopted = adopted;
              rootSealed = true;
              if (blockSeal && crossedReturn && missedSeals < 2) {
                // Commit the physical handoff, but lose two ACKs. The next
                // exact seal is idempotent and can still attest publication.
                missedSeals++;
                if (missedSeals == 2) {
                  secondMiss.complete();
                  if (!inactiveOnly) {
                    // Duplicate foreground inventory during the second wait:
                    // the earlier real background marker must be spent.
                    unawaited(Future<void>(() => gateway.reconcileNativeBackgroundTransfersV2()));
                  }
                } else {
                  // The first request started foreground and times out after
                  // this entire away/back roundtrip, i.e. both snapshots say
                  // resumed. Use the same entry points as the app observer.
                  unawaited(Future<void>(() async {
                    final binding = TestWidgetsFlutterBinding.ensureInitialized();
                    if (inactiveOnly) {
                      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
                    } else {
                      // Production can receive both: this is one departure.
                      for (final state in [AppLifecycleState.hidden, AppLifecycleState.paused]) {
                        binding.handleAppLifecycleStateChanged(state);
                        gateway.noteApplicationBackgroundV2();
                      }
                      await manager.stageQueuedDownloadsForBackground();
                    }
                    await Future<void>.delayed(const Duration(milliseconds: 100));
                    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
                    await gateway.reconcileNativeBackgroundTransfersV2();
                  }));
                }
                return unansweredSeal.future;
              }
              return true;
            case 'promoteCompletedFile':
              final target = File(args['targetPath'] as String);
              if (await target.exists()) return false;
              await File(args['sourcePath'] as String).rename(target.path);
              return true;
            case 'claimNativeAssembly':
              return null;
            case 'retireNativeAssembly':
              return null;
            default:
              return true;
          }
        });
        addTearDown(() async {
          if (!allowAck.isCompleted) allowAck.complete();
          blockSeal = false;
          if (!unansweredSeal.isCompleted) unansweredSeal.complete(false);
          if (backgroundExpiry) {
            TestWidgetsFlutterBinding.ensureInitialized().handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          }
          try {
            await manager.cancel(second.logicalId);
            await manager.cancel(first.logicalId);
          } finally {
            await writer?.close();
            await manager.dispose();
            await pkg.updatesController.close();
            pkg.database.destroy();
            messenger.setMockMethodCallHandler(channel, null);
            await dir.delete(recursive: true);
          }
        });
        final manifest = await privateParallelManifestFileV2(
          DownloadTask(taskId: firstId, url: origin),
        );
        Future<Map<String, dynamic>> checkpoint() async =>
            jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
        int slot(DownloadTask t) => int.parse(t.taskId.split('.').last);
        final finished = <String>{};
        Future<File> finish(DownloadTask t) async {
          final i = slot(t), from = i * width, to = (i + 1) * width - 1;
          expect(t.headers['Range'], 'bytes=$from-$to');
          final path = File(await t.filePath());
          await path.parent.create(recursive: true);
          await path.writeAsBytes(
            Uint8List.sublistView(media, from, to + 1),
            flush: true,
          );
          if (historical && changedTask == null) {
            // The native transport double held a committed proof BEFORE any
            // metadata edit; it cannot create proof from a later Dart digest.
            changedTask = t.taskId;
            privateDigest = expectedDigests[i];
            final output = writer ??= await stage!.open(mode: FileMode.write);
            await output.setPosition(from);
            await output.writeFrom(media, from, to + 1);
            await output.flush();
            seen.add(t.taskId);
            nativeReceipts.add({
              'taskId': t.taskId, 'attemptGeneration': 1,
              'from': from, 'to': to, 'digest': privateDigest,
            });
            storage.afterStore = (record) async {
              if (record.taskId != changedTask || record.status != TaskStatus.complete) return;
              storage.afterStore = null;
              final accepted = await path.stat();
              await Future<void>.delayed(const Duration(milliseconds: 30));
              expect((await Process.run('chmod', ['u+x', path.path])).exitCode, 0);
              final edited = await path.stat();
              expect(edited.changed, isNot(accepted.changed));
              expect(edited.modified, accepted.modified);
            };
          }
          pkg.native.remove(t.taskId);
          finished.add(t.taskId);
          pkg.updatesController.add(
            TaskStatusUpdate(t, TaskStatus.complete).copyWith(
              responseStatusCode: 206,
              responseHeaders: {
                'content-range': 'bytes $from-$to/$count',
                'etag': '"staggered-v1"',
              },
            ),
          );
          return path;
        }

        await manager.initialize();
        await manager.start(first);
        if (!pauseMidway) await manager.start(second);
        try {
          await until(
            () => admissions(firstId).isNotEmpty,
            'first slow native child',
          );
        } on TimeoutException {
          fail(
            'No child: all=${pkg.enqueued.map((t) => t.taskId).toList()} first=$firstId '
            'snap=${manager.snapshotFor(first.logicalId)?.status} row=${(await records.get(first.logicalId))?.failureMessage} '
            'events=${diagnostics.transportEvents.reversed.take(12).toList()}',
          );
        }
        var held = admissions(firstId).first;
        pkg.updatesController.add(TaskStatusUpdate(held, TaskStatus.running));
        pkg.updatesController.add(TaskProgressUpdate(held, .02, width));
        for (var n = 0; n < 2; n++) {
          bool candidate(DownloadTask t) =>
              t.taskId != held.taskId && !finished.contains(t.taskId);
          await until(
            () => admissions(firstId).any(candidate),
            'another child while first is live',
          );
          final fast = admissions(firstId).firstWhere(candidate);
          pkg.updatesController.add(TaskStatusUpdate(fast, TaskStatus.running));
          final source = await finish(fast);
          if (n == 0 && historical) {
            allowAck.complete(); // ordinary siblings need no artificial ACK delay
            if (deadlineCase == 'bareDigest') {
              await until(() => manager.snapshotFor(first.logicalId)?.status ==
                  DownloadTransportStatus.paused, 'unattested response rejected');
              expect(historicalCalls, 1);
              expect(ordinaryChangedCalls, 0);
              expect(boundFallbacks, 0);
              expect(source.existsSync(), isTrue);
              expect(await File(first.destinationPath).exists(), isFalse);
              return;
            }
          } else if (n == 0) {
            await firstAck.future.timeout(
              const Duration(seconds: 5),
              onTimeout: () => fail(
                'native never offered a closed range before its slower sibling completed; numbered=${source.existsSync()}',
              ),
            );
            expect(
              await source.exists(),
              isTrue,
              reason: 'no unlink while native proof ACK is withheld',
            );
            final proof = await checkpoint();
            final slotRecord = (proof['parts'] as List<Object?>)
                .cast<Map<String, dynamic>>()
                .singleWhere((p) => p['from'] == slot(fast) * width);
            expect(slotRecord['settledDigest'], isNull);
            allowAck.complete();
          }
          await until(
            () async => !await source.exists(),
            'numbered source retired while held sibling remains alive',
          );
          final proof = await checkpoint();
          expect(proof['schemaVersion'], 9);
          expect(proof['nativeIncrementalAssembly'], isTrue);
          expect(proof['nativeAssemblyId'], id);
          expect(proof['settledStoreId'], id);
          expect(
            slot(fast),
            greaterThan(slot(held)),
            reason: 'the earlier range is still live while a later range is retired',
          );
          final i = slot(fast),
              entry = (proof['parts'] as List<Object?>)
                  .cast<Map<String, dynamic>>()
                  .singleWhere((p) => p['from'] == i * width);
          expect(entry['settledDigest'], expectedDigests[i]);
          expect(
            (await sha256
                    .bind(stage!.openRead(i * width, (i + 1) * width))
                    .first)
                .toString(),
            expectedDigests[i],
          );
          expect(pkg.native.containsKey(held.taskId), isTrue);
          expect(admissions(nextId), isEmpty);
          expect(await File(first.destinationPath).exists(), isFalse);
        }
        final packedBeforePause = Set<String>.of(finished);
        if (pauseMidway) {
          await manager.pause(first.logicalId);
          expect(
            (await records.get(first.logicalId))?.intent,
            DownloadUserIntent.paused,
          );
          expect(await File(first.destinationPath).exists(), isFalse);
          await manager.resume(first.logicalId);
          await until(
            () => pkg.native.containsKey(held.taskId),
            'previous unfinished peer resumed',
          );
          held = pkg.native[held.taskId]! as DownloadTask;
          // Package's file transport normally consumes the stored PAUSED marker
          // when the resumed native writer becomes running.
          await storage.removePausedTask(held.taskId);
          pkg.updatesController.add(TaskStatusUpdate(held, TaskStatus.running));
          final parked = await manager.start(second);
          expect(parked.status, DownloadTransportStatus.queued);
        }
        // Release the slow peer only AFTER all midpoint assertions have passed.
        if (backgroundExpiry) {
          if (!crossedReturn) {
            TestWidgetsFlutterBinding.ensureInitialized().handleAppLifecycleStateChanged(AppLifecycleState.paused);
            gateway.noteApplicationBackgroundV2();
            await manager.stageQueuedDownloadsForBackground();
          }
          blockSeal = true;
        }
        await finish(held);
        while (finished.length < partCount) {
          await until(
            () => admissions(firstId).any((t) => !finished.contains(t.taskId)),
            'remaining range',
          );
          final remaining = admissions(firstId)
              .firstWhere((t) => !finished.contains(t.taskId));
          await until(
            () => pkg.native.containsKey(remaining.taskId),
            'remaining live range',
          );
          final last = pkg.native[remaining.taskId]! as DownloadTask;
          await storage.removePausedTask(last.taskId);
          pkg.updatesController.add(TaskStatusUpdate(last, TaskStatus.running));
          await finish(last);
        }
        if (backgroundExpiry) {
          await secondMiss.future.timeout(const Duration(seconds: 18));
          if (!nativeDeferral) {
            await Future<void>.delayed(const Duration(milliseconds: 5250));
          }
          final deferredCount = diagnostics.transportEvents.where(
            (event) => event['event'] == 'assembly.nativeDeadlineDeferred',
          ).length;
          if (inactiveOnly) {
            expect(manager.snapshotFor(first.logicalId)?.status, DownloadTransportStatus.paused);
            expect(deferredCount, 0, reason: 'no true departure, no retry extension');
            expect(await File(first.destinationPath).exists(), isFalse);
            expect(admissions(nextId), isEmpty);
            expect((await checkpoint())['nativeIncrementalAssembly'], isTrue);
            return;
          }
          if (crossedReturn) {
            expect(deferredCount, 1, reason: 'two background callbacks and duplicate polls are one transition');
          }
          expect(manager.snapshotFor(first.logicalId)?.status, isNot(DownloadTransportStatus.paused),
              reason: 'suspended/late ownership replies are not a user pause');
          expect(missedSeals, lessThanOrEqualTo(3), reason: 'no polling loop');
          if (crossedReturn) {
            expect(rootSealed, isTrue);
            expect(missedSeals, 2);
            // No second foreground transition, no manual Resume or retry.
          } else {
            expect((await records.get(first.logicalId))?.completedAtMillis, isNull);
            expect(await File(first.destinationPath).exists(), isFalse);
            expect(admissions(nextId), isEmpty);
            expect((await checkpoint())['nativeIncrementalAssembly'], isTrue);
            blockSeal = false;
            unansweredSeal.complete(false); // stale negative is not an ACK
            TestWidgetsFlutterBinding.ensureInitialized().handleAppLifecycleStateChanged(AppLifecycleState.resumed);
            // The app observer calls this exact gateway entry point on foreground.
            await gateway.reconcileNativeBackgroundTransfersV2();
          }
        }
        await until(
          () async =>
              (await records.get(first.logicalId))?.completedAtMillis != null &&
              admissions(nextId).isNotEmpty,
          'verified completion then next admission',
        );
        expect(rootSealed, isTrue);
        if (historical) {
          expect(historicalCalls, 1);
          expect(ordinaryChangedCalls, 0);
          expect(boundFallbacks, 0);
        }
        expect(
          sealedAdopted,
          unorderedEquals(nativeReceipts),
          reason: 'seal must attest each exact committed range and digest',
        );
        expect(secondEnrolledAfterComplete, isTrue);
        expect(seen, hasLength(partCount));
        if (!pauseMidway) expect(admissions(firstId), hasLength(partCount));
        for (final packed in packedBeforePause) {
          expect(
            admissions(firstId).where((t) => t.taskId == packed),
            hasLength(1),
            reason:
                'a reclaimed range must never be refetched after pause/resume',
          );
        }
        expect(
          (await sha256.bind(File(first.destinationPath).openRead()).first)
              .toString(),
          sha256.convert(media).toString(),
        );
      },
      timeout: const Timeout(Duration(seconds: 45)),
    );
  }
}
