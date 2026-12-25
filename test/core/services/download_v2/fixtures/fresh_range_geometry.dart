part of '../download_manager_v2_range_renewal_integration_test.dart';

/// Production V2 gateway and real on-disk coordinator. Only package/native
/// channel are modeled; the 0–0 probe uses a real loopback origin.
void freshRangeGeometryCases() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  const bridge = MethodChannel(
    'com.animewitcher.app/download_continued_processing',
  );
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const mib = 1024 * 1024;
  for (final (width, bytes, expected, capability) in [
    (1, 4 * mib, 1, 'absent'),
    (2, 8 * mib, 2, 'absent'),
    (4, 16 * mib + 1, 4, 'absent'),
    (8, 32 * mib, 8, 'absent'),
    (16, 64 * mib, 16, 'absent'),
    (32, 128 * mib + 1, 32, 'absent'),
    (16, 3, 3, 'absent'),
    (2, 16 * mib, 2, 'absent'), // inclusive existing 8 MiB proof bound
    (2, 16 * mib + 1, 2, 'absent'), // non-snapshot max-width plan; no 1x collapse
    (1, 1024 * mib, 1, 'qualified'),
    (2, 1024 * mib, 2, 'qualified'),
    (32, 1024 * mib, 32, 'qualified'),
    (2, 1024 * mib, -1, 'plain-bool'),
    (2, 1024 * mib, -1, 'wrong-id'),
    (2, 1024 * mib, -1, 'wrong-version'),
    (2, 1024 * mib, 2, 'absent'),
    (2, 1024 * mib, 2, 'missing-etag'),
    (2, 1024 * mib, 2, 'weak-etag'),
    (2, 1024 * mib, 2, 'date-not-etag'),
    (2, 1024 * mib, 0, 'wrong-size'),
    (2, 1024 * mib, 0, 'encoded'),
    (2, 1024 * mib, 0, 'overlong'),
    (2, 1024 * mib, 0, 'ignored'),
    (2, 1024 * mib, -2, 'orphan-part'),
    (2, 1024 * mib, -3, 'corrupt-manifest'),
    (2, 1024 * mib, -2, 'orphan-owner'),
    (2, 12 * mib, 3, 'cold-legacy-layout'),
  ]) {
    test('V2 fresh iOS layout: $width connections, $bytes bytes, $capability', () async {
      final root = await Directory.systemTemp.createTemp('aw-fresh-layout-');
      final oldPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      final storage = _Storage();
      final downloader = _Downloader(storage, {}, []);
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final probes = <String?>[];
      origin.listen((req) async {
        probes.add(req.headers.value('range'));
        final res = req.response;
        res.statusCode = capability == 'ignored' ? 200 : 206;
        res.headers.set('content-range', 'bytes 0-0/${capability == 'wrong-size' ? bytes + 1 : bytes}');
        if (capability == 'date-not-etag') {
          res.headers.set('Last-Modified', 'Tue, 01 Jul 2025 12:30:00 GMT');
          res.headers.set('Date', 'Tue, 01 Jul 2025 14:00:00 GMT');
        } else if (capability != 'missing-etag') {
          res.headers.set('etag', capability == 'weak-etag' ? 'W/"r1"' : '"r1"');
        }
        if (capability == 'encoded') res.headers.set('content-encoding', 'gzip');
        res.add(capability == 'overlong' ? [3, 4] : [3]);
        await res.close();
      });
      final largeBegins = <String>[];
      var normalBegins = 0;
      messenger.setMockMethodCallHandler(bridge, (call) async {
        if (call.method == 'beginLargeRangeSnapshotAssemblyV1') {
          final id = (call.arguments as Map)['id'] as String;
          largeBegins.add(id);
          return switch (capability) {
            'qualified' => {'id': id, 'largeRangeSnapshotsVersion': 1, 'ready': true},
            'wrong-id' => {'id': 'other', 'largeRangeSnapshotsVersion': 1, 'ready': true},
            'wrong-version' => {'id': id, 'largeRangeSnapshotsVersion': 2, 'ready': true},
            'plain-bool' => true, _ => null,
          };
        }
        if (call.method == 'beginIncrementalNativeAssembly') normalBegins++;
        return switch (call.method) {
          'availableDiskBytes' => 2 * 1024 * mib,
          'beginNativeAssembly' || 'beginIncrementalNativeAssembly' => false,
          'retryMetadataForRange' => null,
          _ => true,
        };
      });
      final gateway = PackageBackgroundDownloaderGateway(
        downloader: downloader,
        initializePackage: () async {},
        notificationPreferences: () => DownloadNotificationPrefs.disabled,
        isIOS: () => true,
        retireDurableResumeCheckpoint: (id) async {
          await storage.removeResumeData(id);
          await storage.removePausedTask(id);
        },
      );
      final request = DownloadTaskSpecV2(
        taskId: 'aw_v2_fresh_geometry',
        url: 'http://127.0.0.1:${origin.port}/movie',
        destinationPath: '${root.path}/episode.mp4',
        headers: const {},
        allowPause: true,
        retries: 0,
        parallelChunks: width,
        expectedBytes: bytes,
      );
      DownloadTransportHandle? handle;
      addTearDown(() async {
        try {
          if (expected > 0) await handle?.cancel();
          if (handle != null) await gateway.removeTracking(handle!.taskId);
        } finally {
          await origin.close(force: true);
          await downloader.updatesController.close();
          downloader.database.destroy();
          messenger.setMockMethodCallHandler(bridge, null);
          PathProviderPlatform.instance = oldPaths;
          await root.delete(recursive: true);
        }
      });
      final probeParent = await packageTaskForV2(request, isIOS: true,
          group: kDownloadV2DurableParallelGroup);
      final checkpoint = await privateParallelManifestFileV2(probeParent);
      final orphan = File('${request.destinationPath}.parts/0.part');
      if (capability == 'cold-legacy-layout') {
        // A previously saved three-slot plan is authoritative even though the
        // current configured choice is two. No fresh GET or volume probe.
        await checkpoint.parent.create(recursive: true);
        await checkpoint.writeAsString(jsonEncode({
          'schemaVersion': 8,
          'parentTaskId': probeParent.taskId,
          'parentTask': probeParent.toJson(),
          'generation': 1,
          'checkpointSequence': 1,
          'expectedBytes': bytes,
          'totalBytes': bytes,
          'resourceValidator': '"old-entity"',
          'parts': [for (var i = 0; i < 3; i++) {
            'task': DownloadTask(
              taskId: '${probeParent.taskId}.part.$i',
              url: request.url,
              filename: '$i.part',
              directory: probeParent.directory.isEmpty ? '${probeParent.filename}.parts'
                  : '${probeParent.directory}/${probeParent.filename}.parts',
              baseDirectory: probeParent.baseDirectory,
              headers: {'Range': 'bytes=${i * (bytes ~/ 3)}-${(i+1) * (bytes ~/ 3)-1}',
                'Accept-Encoding': 'identity', 'If-Range': '"old-entity"'},
              group: kPersistentDownloadChunkGroup,
              metaData: jsonEncode({'parentTaskId': probeParent.taskId}),
            ).toJson(),
            'from': i * (bytes ~/ 3),
            'to': (i + 1) * (bytes ~/ 3) - 1,
            'complete': false, 'progress': 0.0, 'credibleProgress': 0.0,
            'durableBytes': 0, 'attemptGeneration': 0,
          }],
        }), flush: true);
      } else if (capability == 'orphan-part') {
        await orphan.parent.create(recursive: true);
        await orphan.writeAsBytes([17, 18], flush: true);
      } else if (capability == 'corrupt-manifest') {
        await checkpoint.parent.create(recursive: true);
        await checkpoint.writeAsString('not-a-manifest', flush: true);
      } else if (capability == 'orphan-owner') {
        final old = DownloadTask(taskId: '${request.taskId}.part.1',
            url: request.url, group: kPersistentDownloadChunkGroup);
        downloader.native[old.taskId] = old;
      }
      if (expected == -2) {
        await expectLater(gateway.start(request), throwsStateError);
        expect(downloader.enqueued, isEmpty);
        expect(probes, isEmpty);
        expect(largeBegins, isEmpty);
        if (capability == 'orphan-part') expect(await orphan.readAsBytes(), [17, 18]);
        if (capability == 'orphan-owner') expect(downloader.native, hasLength(1));
        return;
      }
      final simultaneous = await Future.wait([gateway.start(request), gateway.start(request)]);
      handle = simultaneous.first;
      expect(identical(handle, simultaneous.last), isTrue);
      if (expected > 0) {
        final restored = await gateway.start(request);
        expect(identical(restored, handle), isTrue);
      }
      expect(probes, capability == 'corrupt-manifest' || capability == 'cold-legacy-layout'
          ? isEmpty : ['bytes=0-0']);
      if (expected <= 0) {
        if (expected == 0) {
          final single = downloader.enqueued.single;
          expect(single.taskId, request.taskId);
          expect(single.runtimeType, DownloadTask);
          expect(single.headers.keys.map((k) => k.toLowerCase()), isNot(contains('range')));
        } else {
          expect(handle.current.status, DownloadTransportStatus.failed);
          expect(downloader.enqueued, isEmpty);
        }
        expect(normalBegins, 0);
        if (capability == 'corrupt-manifest') {
          expect(await checkpoint.readAsString(), 'not-a-manifest');
        } else {
          expect(await checkpoint.exists(), isFalse);
        }
        return;
      }
      final parent = await downloader.database.recordForId(request.taskId);
      expect(parent?.task, isA<ParallelDownloadTask>());
      final manifest = await privateParallelManifestFileV2(
        parent!.task as DownloadTask,
      );
      final decoded = jsonDecode(await manifest.readAsString()) as Map;
      final parts = decoded['parts'] as List;
      if (bytes > width * kDownloadIOSHistoricalRangeProofBytes) {
        if (capability == 'missing-etag' ||
            capability == 'weak-etag' ||
            capability == 'date-not-etag') {
          expect(largeBegins, isEmpty);
          expect(decoded.containsKey('nativeLargeSnapshotAssembly'), isFalse);
          expect(decoded.containsKey('nativeAssemblyId'), isFalse);
          expect(normalBegins, 0);
          expect(decoded['schemaVersion'], 7);
          final firstChild = Task.createFromJson(
            Map<String, dynamic>.from((parts.first as Map)['task'] as Map),
          ) as DownloadTask;
          if (capability == 'date-not-etag') {
            expect(
              firstChild.headers['If-Range'],
              'Tue, 01 Jul 2025 12:30:00 GMT',
            );
          } else {
            expect(
              firstChild.headers.keys.map((k) => k.toLowerCase()),
              isNot(contains('if-range')),
            );
          }
        } else {
          expect(largeBegins, hasLength(1));
          if (capability == 'qualified') {
            expect(decoded['nativeAssemblyId'], largeBegins.single);
            expect(decoded['nativeLargeSnapshotAssembly'], isTrue);
            expect(decoded['schemaVersion'], 11);
            expect(normalBegins, 0, reason: 'no second enrollment for the same logical download');
          } else {
            expect(decoded['nativeAssemblyId'], isNot(largeBegins.single));
            expect(decoded.containsKey('nativeLargeSnapshotAssembly'), isFalse);
            expect(normalBegins, 0);
            expect(decoded['schemaVersion'], 7);
          }
        }
      } else {
        expect(largeBegins, isEmpty);
      }
      expect(parts, hasLength(expected));
      // Immutable contiguous byte geometry and exact package Range headers.
      var offset = 0;
      for (final raw in parts) {
        final part = raw as Map;
        final from = part['from'] as int;
        final to = part['to'] as int;
        expect(from, offset);
        expect(to, greaterThanOrEqualTo(from));
        final child = Task.createFromJson(
          Map<String, dynamic>.from(part['task'] as Map),
        ) as DownloadTask;
        expect(child.headers['Range'], 'bytes=$from-$to');
        expect(child.headers['Accept-Encoding'], 'identity');
        offset = to + 1;
      }
      expect(offset, bytes);
      expect((parent.task as ParallelDownloadTask).chunks, width);
      expect(downloader.native.length, lessThanOrEqualTo(width));
    });
  }
}
