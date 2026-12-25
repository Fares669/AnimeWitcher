part of '../download_manager_v2_range_renewal_integration_test.dart';

void repeatedNativePauseCases() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  const channel = MethodChannel(
    'com.animewitcher.app/download_continued_processing',
  );
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final (coldReopen, renewal) in [(false, false), (true, false), (false, true)]) {
    test(
      'tagged native task preserves repeated paused prefixes and promotes queued file (cold reopen: $coldReopen; renewed: $renewal)',
      () async {
        final root = await Directory.systemTemp.createTemp('aw-repeat-pause-');
        final previous = PathProviderPlatform.instance;
        PathProviderPlatform.instance = _Paths(root.path);
        const size = 4 * 1024 * 1024;
        final payload = Uint8List(size);
        for (var i = 0; i < size; i++) {
          payload[i] = (i * 31 + (i >> 11)) & 255;
        }
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final origin = 'http://${server.address.address}:${server.port}/video';
        final requested = <(int, int)>[];
        var originProbes = 0;
        server.listen((request) async {
          final bounds = RegExp(r'^bytes=(\d+)-(\d+)$')
              .firstMatch(request.headers.value('Range') ?? '');
          if (bounds == null) {
            request.response.statusCode = 416;
          } else {
            final a = int.parse(bounds[1]!), b = int.parse(bounds[2]!);
            if (a == 0 && b == 0) {
              originProbes++;
            } else {
              requested.add((a, b));
            }
            request.response.statusCode = 206;
            request.response.headers.set('Content-Range', 'bytes $a-$b/$size');
            request.response.headers.set('ETag', '"same-file"');
            request.response.add(Uint8List.sublistView(payload, a, b + 1));
          }
          await request.response.close();
        });
        final native = _Storage();
        final worker = DownloadPersistenceWorker.forDirectory(
          '${root.path}/support',
          documentsDirectory: root.path,
        );
        final persistent = DownloadPersistentStorageV2(
          worker: worker,
          nativeCheckpoints: native,
        );
        var pkg = _Downloader(native, {}, [], databaseStorage: persistent);
        final records = InMemoryLogicalDownloadStoreV2();
        final diagnostics = InMemoryDownloadDiagnosticsV2();
        var simulateChanged = false, rejectedComparisons = 0;
        PackageBackgroundDownloaderGateway makeGateway() =>
            PackageBackgroundDownloaderGateway(
              downloader: pkg,
              diagnostics: diagnostics,
              initializePackage: () async {},
              notificationPreferences: () => DownloadNotificationPrefs.disabled,
              isIOS: () => true,
              forceNativeRangeCapacityForTesting: true,
              resumeNativeRangeCheckpoint: (next, previous, fingerprint) async {
                if (simulateChanged) {
                  // An external native row revision between the preview and
                  // atomic submission. The valid bytes still exist. No fresh
                  // enqueue may replace the slot before it can be re-observed.
                  simulateChanged = false;
                  rejectedComparisons++;
                  return NativeRangeCheckpointResumeResult.checkpointChanged;
                }
                final row = await native.retrievePausedTask(next.taskId);
                final blob = await native.retrieveResumeData(next.taskId);
                if (row == null || blob == null || blob.data.isEmpty ||
                    row.metaData != previous.metaData || blob.task.metaData != previous.metaData ||
                    sha256.convert(utf8.encode(blob.data)).toString() != fingerprint) {
                  return NativeRangeCheckpointResumeResult.checkpointChanged;
                }
                return await pkg.resume(next) ? NativeRangeCheckpointResumeResult.started
                    : NativeRangeCheckpointResumeResult.dispatchRejected;
              },
              retireDurableResumeCheckpoint: (id) async {
                await native.removeResumeData(id);
                await native.removePausedTask(id);
              },
            );
        late PackageBackgroundDownloaderGateway currentGateway;
        DownloadManagerV2 makeManager() => DownloadManagerV2(
          store: records,
          gateway: currentGateway = makeGateway(),
          sourceResolver: _Resolver(
            () => ResolvedDownloadSourceV2(url: origin, expectedBytes: size),
          ),
          maxConcurrentDownloads: () => 1,
        );
        var manager = makeManager();
        DownloadStartRequestV2 job(String key) => DownloadStartRequestV2(
          logicalId: logicalDownloadIdFor(
            animeId: 'native-repeat',
            episodeKey: key,
            variantKey: '1080p',
          ),
          mediaId: 'native-repeat',
          unitKey: key,
          variantKey: '1080p',
          destinationPath: '${root.path}/$key.mp4',
          sourceDescriptor: {'provider': 'loopback'},
          parallelChunks: 2,
          expectedBytes: size,
          allowPause: true,
          retries: 0,
        );
        final first = job('first'), second = job('second');
        final p1 = taskIdForGeneration(first.logicalId, 1);
        final p2 = taskIdForGeneration(second.logicalId, 1);
        final marked = <String>{};
        final owners = <String, String>{};
        final orphanedClaims = <String>{};
        final partials = <String, File>{};
        final resumptions = <(DownloadTask, DownloadTask, int)>[];
        var duplicateOwner = false;
        String? heldSibling;
        String token(Task task) =>
            (jsonDecode(task.metaData) as Map)['awCapacityClaimId'] as String;
        (int, int) bounds(Task task) {
          final header = task.headers.entries
              .singleWhere((e) => e.key.toLowerCase() == 'range')
              .value;
          final m = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(header)!;
          return (int.parse(m[1]!), int.parse(m[2]!));
        }

        List<DownloadTask> live(String parent) =>
            pkg.native.values
                .whereType<DownloadTask>()
                .where((t) => t.taskId.startsWith('$parent.part.'))
                .toList()
              ..sort((a, b) => bounds(a).$1.compareTo(bounds(b).$1));
        messenger.setMockMethodCallHandler(channel, (call) async {
          final args = call.arguments is Map ? call.arguments as Map : const {};
          switch (call.method) {
            case 'claimRangeForDartCapacity':
              final id = args['taskId'] as String,
                  claim = args['claimId'] as String;
              if (id == heldSibling) return 'capacityDeferred';
              if (owners.containsValue(id) || pkg.native.containsKey(id))
                return 'capacityDeferred';
              if (owners.length >= (args['globalCapacity'] as int))
                return 'capacityDeferred';
              owners[claim] = id;
              return 'granted';
            case 'markDartRangeSubmitted':
              marked.add(args['claimId'] as String);
              return true;
            case 'releaseDartRangeCapacity':
              final claim = args['claimId'] as String;
              if (pkg.native.containsKey(owners[claim])) return false;
              owners.remove(claim);
              return true;
            case 'reconcileDartRangeCapacity':
              final settled =
                  (args['settledClaimIds'] as List?)?.cast<String>() ?? [];
              final protected =
                  (args['protectedClaimIds'] as List?)?.cast<String>() ?? [];
              final release = {...settled, ...orphanedClaims}
                  .where(
                    (claim) =>
                        !protected.contains(claim) &&
                        !pkg.native.containsKey(owners[claim]),
                  )
                  .toList();
              for (final claim in release) {
                owners.remove(claim);
                orphanedClaims.remove(claim);
              }
              return release;
            case 'availableDiskBytes':
              return 1024 * 1024 * 1024;
            case 'retryMetadataForRange':
              return null;
            case 'beginNativeAssembly':
            case 'beginIncrementalNativeAssembly':
              return false;
            case 'promoteCompletedFile':
              // Emulate only the native exclusive move on our controlled fixture
              // filesystem, never report an ACK without performing the move.
              final source = File(args['sourcePath'] as String);
              final target = File(args['targetPath'] as String);
              expect(await source.length(), size);
              expect(
                pkg.native.values.where(
                  (t) => t.taskId.startsWith(
                    target.path == first.destinationPath ? p1 : p2,
                  ),
                ),
                isEmpty,
              );
              if (await target.exists()) return false;
              await source.rename(target.path);
              return true;
            case 'claimNativeAssembly':
            case 'retireNativeAssembly':
              return null;
            default:
              return true;
          }
        });
        // NSURLSession's private unfinished range is intentionally not visible in
        // AnimeWitcher's .parts. No application progress floor can pass this test:
        // only the modeled native owner can retrieve the pre-pause bytes.
        void bindNativeCallbacks() {
          pkg.enqueueDecision = (task) async {
            expect(marked, contains(token(task)));
            duplicateOwner |= pkg.native.containsKey(task.taskId);
            final file = partials.putIfAbsent(
              task.taskId,
              () => File('${root.path}/native-${task.taskId}'),
            );
            await file.writeAsBytes([], flush: true);
            return true;
          };
          pkg.pauseDecision = (caller) async {
            final actual = pkg.native.remove(caller.taskId) as DownloadTask?;
            if (actual == null) return false;
            final offset = await partials[actual.taskId]!.length();
            await native.storePausedTask(actual);
            await native.storeResumeData(
              ResumeData(actual, 'opaque-$offset-${token(actual)}'),
            );
            // Store the actual submitted range metadata, not the caller's template.
            return true;
          };
          pkg.resumeDecision = (task) async {
            expect(marked, contains(token(task)));
            duplicateOwner |= pkg.native.containsKey(task.taskId);
            final before = native.resume[task.taskId];
            if (before == null || before.task is! DownloadTask) return false;
            final old = before.task as DownloadTask;
            final offset = await partials[task.taskId]!.length();
            if (native.paused[task.taskId]?.metaData != old.metaData ||
                bounds(task) != bounds(old) ||
                task.url != old.url ||
                before.data != 'opaque-$offset-${token(old)}') {
              return false;
            }
            expect(
              token(task),
              isNot(token(old)),
              reason: 'fresh native capacity token on resume',
            );
            resumptions.add((old, task, offset));
            native.resume.remove(task.taskId);
            native.paused.remove(task.taskId);
            pkg.native[task.taskId] = task;
            return true;
          };
        }

        bindNativeCallbacks();
        final client = HttpClient();
        Future<void> downloadMore(DownloadTask task, int n) async {
          final (start, end) = bounds(task);
          final file = partials[task.taskId]!;
          final offset = await file.length();
          final from = start + offset, to = from + n - 1;
          expect(to, lessThanOrEqualTo(end));
          expect(pkg.native[task.taskId]?.metaData, task.metaData);
          pkg.updatesController.add(TaskStatusUpdate(task, TaskStatus.running));
          final req = await client.getUrl(Uri.parse(task.url));
          for (final entry in task.headers.entries) {
            req.headers.set(entry.key, entry.value);
          }
          req.headers.set('Range', 'bytes=$from-$to');
          expect(
            req.headers.value('If-Range'),
            '"same-file"',
            reason:
                'initial range probe pins validator for every native attempt',
          );
          final response = await req.close();
          expect(response.statusCode, 206);
          expect(
            response.headers.value('Content-Range'),
            'bytes $from-$to/$size',
          );
          final received = await consolidateHttpClientResponseBytes(response);
          expect(received.length, n);
          await file.writeAsBytes(received, mode: FileMode.append, flush: true);
          final length = await file.length();
          pkg.updatesController.add(
            TaskProgressUpdate(
              task,
              length / (end - start + 1),
              end - start + 1,
            ),
          );
          if (length != end - start + 1) return;
          final destination = File(await task.filePath());
          await destination.parent.create(recursive: true);
          await file.rename(destination.path);
          pkg.native.remove(task.taskId);
          pkg.updatesController.add(
            TaskStatusUpdate(task, TaskStatus.complete).copyWith(
              responseStatusCode: 206,
              responseHeaders: {
                'content-range': 'bytes $start-$end/$size',
                'etag': '"same-file"',
              },
            ),
          );
        }

        addTearDown(() async {
          client.close(force: true);
          try {
            await manager.dispose();
          } finally {
            await pkg.updatesController.close();
            pkg.database.destroy();
            await worker.close();
            await server.close(force: true);
            messenger.setMockMethodCallHandler(channel, null);
            PathProviderPlatform.instance = previous;
            await root.delete(recursive: true);
          }
        });
        await manager.initialize();
        await manager.start(first);
        await until(() => live(p1).isNotEmpty, 'first range');
        if (renewal) {
          // A zero-body old signed URL was retired before a fresh writer starts.
          // All bytes attributed below belong to the verified replacement URL.
          await manager.pause(first.logicalId);
          final handle = await currentGateway.attach(p1);
          expect(await (handle as SourceRenewingDownloadTransportHandleV2).replaceSource(
            url: '$origin?rev=2', headers: {}, expectedBytes: size), isTrue);
          await manager.resume(first.logicalId);
          await until(() => live(p1).isNotEmpty, 'first replacement range');
          expect(live(p1).every((t) => t.url.endsWith('?rev=2')), isTrue);
        }
        await downloadMore(live(p1).first, 128 * 1024);
        await until(() => live(p1).length >= 2, 'ramped second range');
        // Both siblings have independently received byte prefixes.
        await downloadMore(live(p1).last, 96 * 1024);
        var total = 224 * 1024;
        for (var cycle = 0; cycle < 3; cycle++) {
          await until(
            () =>
                (manager.snapshotFor(first.logicalId)?.transferredBytes ?? 0) >=
                total,
            'observed prefixes',
          );
          final before = live(p1);
          final lengths = {
            for (final t in before)
              t.taskId: await partials[t.taskId]!.length(),
          };
          await manager.pause(first.logicalId);
          expect(
            manager.snapshotFor(first.logicalId)?.status,
            DownloadTransportStatus.paused,
          );
          expect(live(p1), isEmpty);
          expect(
            manager.snapshotFor(first.logicalId)?.transferredBytes,
            total,
            reason: 'acknowledged pause keeps exact received byte count',
          );
          expect(await File(first.destinationPath).exists(), isFalse);
          for (final t in before) {
            expect(native.resume[t.taskId]?.task.metaData, t.metaData);
            expect(await partials[t.taskId]!.length(), lengths[t.taskId]);
          }
          final count = resumptions.length;
          final requestsAtPause = requested.length;
          await Future<void>.delayed(const Duration(milliseconds: 200));
          expect(
            requested.length,
            requestsAtPause,
            reason: 'no transfer while paused',
          );
          expect(live(p1), isEmpty);
          if (coldReopen && cycle == 1) {
            // Simulated process boundary: durable manifest/private package files and
            // native TaskStore survive, but no gateway or Dart capacity map does.
            // No open transport, old manager subscription or in-memory manifest is
            // reused. Native reaper independently knows prior process ownership.
            await manager.dispose();
            await pkg.updatesController.close();
            pkg.database.destroy();
            expect(pkg.native, isEmpty);
            orphanedClaims.addAll(owners.keys);
            pkg = _Downloader(native, {}, [], databaseStorage: persistent);
            bindNativeCallbacks();
            manager = makeManager();
            await manager.initialize();
            expect(
              (await records.get(first.logicalId))?.intent,
              DownloadUserIntent.paused,
            );
            expect(live(p1), isEmpty);
          }
          if (coldReopen && cycle == 2) simulateChanged = true;
          final rapidPause = !coldReopen && cycle == 0;
          if (rapidPause) heldSibling = before.last.taskId;
          await manager.resume(first.logicalId);
          await until(() => live(p1).isNotEmpty, 'first resumed range');
          expect(
            resumptions.length,
            greaterThan(count),
            reason: 'must use real tagged checkpoint, never fresh range',
          );
          if (rapidPause) {
            // The first native writer was genuinely resumed; its sibling's
            // previously acknowledged blob is still waiting for capacity.
            expect(live(p1).length, 1);
            expect(native.resume[heldSibling], isNotNull);
            final oldBlob = native.resume[heldSibling]!.data;
            await manager.pause(first.logicalId);
            expect(live(p1), isEmpty);
            expect(native.resume[heldSibling]!.data, oldBlob);
            expect(manager.snapshotFor(first.logicalId)?.transferredBytes, total);
            heldSibling = null;
            await manager.resume(first.logicalId);
            await until(() => live(p1).isNotEmpty, 'first range after immediate re-pause');
          }
          final resumed = live(p1).first;
          expect(
            manager.snapshotFor(first.logicalId)?.transferredBytes,
            total,
            reason: 'resume neither regresses nor credits unreceived bytes',
          );
          expect(
            await partials[resumed.taskId]!.length(),
            lengths[resumed.taskId],
          );
          final obsolete = resumptions.last.$1;
          final (obsoleteStart, obsoleteEnd) = bounds(obsolete);
          pkg.updatesController.add(
            TaskProgressUpdate(obsolete, .99, obsoleteEnd - obsoleteStart + 1),
          );
          await Future<void>.delayed(const Duration(milliseconds: 150));
          expect(
            manager.snapshotFor(first.logicalId)?.transferredBytes,
            total,
            reason:
                'stale prior-token progress cannot inflate the current attempt',
          );
          await downloadMore(resumed, 64 * 1024);
          total += 64 * 1024;
          await until(() => live(p1).length >= 2, 'second resumed range');
          final sibling = live(p1).last;
          expect(
            await partials[sibling.taskId]!.length(),
            lengths[sibling.taskId],
          );
          await downloadMore(sibling, 32 * 1024);
          total += 32 * 1024;
          expect(resumptions.length - count, before.length + (rapidPause ? 1 : 0));
        }
        expect(rejectedComparisons, coldReopen ? 1 : 0);
        await manager.start(second);
        expect(
          live(p2),
          isEmpty,
          reason: 'first must settle before next logical admission',
        );
        final done = <String>{};
        while ((await records.get(first.logicalId))?.completedAtMillis ==
            null) {
          await until(
            () =>
                live(p1).any((t) => !done.contains(t.taskId)) ||
                live(p2).isNotEmpty,
            'remaining exact ranges',
          );
          for (final t in live(p1).where((t) => !done.contains(t.taskId))) {
            final (a, b) = bounds(t);
            final left = b - a + 1 - await partials[t.taskId]!.length();
            await downloadMore(t, left);
            done.add(t.taskId);
          }
          if (live(p2).isNotEmpty) break;
          if (live(p1).isEmpty) {
            await until(
              () async =>
                  live(p1).isNotEmpty ||
                  (await records.get(first.logicalId))?.completedAtMillis !=
                      null,
              'assembly or new range',
            );
          }
        }
        final result = File(first.destinationPath);
        expect(
          sha256.convert(await result.readAsBytes()),
          sha256.convert(payload),
        );
        final firstRequests = requested.toList()
          ..sort((a, b) => a.$1.compareTo(b.$1));
        var cursor = 0;
        for (final (a, b) in firstRequests) {
          expect(
            a,
            cursor,
            reason: 'independent origin observations: no repeated or missing payload byte',
          );
          cursor = b + 1;
        }
        expect(cursor, size);
        await until(
          () => live(p2).isNotEmpty,
          'next queued file starts automatically',
        );
        final firstCount = requested.length;
        final nextDone = <String>{};
        // The new file uses the same controlled source but a distinct immutable
        // parent identity. It, too, must finalize automatically with exact bytes.
        while ((await records.get(second.logicalId))?.completedAtMillis ==
            null) {
          await until(
            () async =>
                live(p2).any((t) => !nextDone.contains(t.taskId)) ||
                (await records.get(second.logicalId))?.completedAtMillis !=
                    null,
            'remaining second-file ranges or verified completion',
          );
          for (final t in live(p2).where((t) => !nextDone.contains(t.taskId))) {
            final (a, b) = bounds(t);
            final left = b - a + 1 - await partials[t.taskId]!.length();
            await downloadMore(t, left);
            nextDone.add(t.taskId);
          }
        }
        expect(
          sha256.convert(await File(second.destinationPath).readAsBytes()),
          sha256.convert(payload),
        );
        final secondRequests = requested.skip(firstCount).toList()
          ..sort((a, b) => a.$1.compareTo(b.$1));
        cursor = 0;
        for (final (a, b) in secondRequests) {
          expect(a, cursor);
          cursor = b + 1;
        }
        expect(cursor, size);
        expect(
          originProbes,
          2,
          reason: 'exact one admission probe per logical file; no additional resume probes',
        );
        expect(duplicateOwner, isFalse);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }
}
