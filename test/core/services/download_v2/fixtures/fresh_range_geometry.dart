part of '../download_manager_v2_range_renewal_integration_test.dart';

/// Production V2 gateway and real on-disk coordinator. Only package/native
/// channel and Range-capability probe are modeled; no iOS network claim.
void freshRangeGeometryCases() {
  TestWidgetsFlutterBinding.ensureInitialized();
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
    (2, 16 * mib + 1, 5, 'absent'), // defer larger exact ranges; retain old safe layout
    (1, 1024 * mib, 1, 'qualified'),
    (2, 1024 * mib, 2, 'qualified'),
    (32, 1024 * mib, 32, 'qualified'),
    (2, 1024 * mib, 128, 'plain-bool'),
    (2, 1024 * mib, 128, 'wrong-id'),
    (2, 1024 * mib, 128, 'wrong-version'),
    (2, 1024 * mib, 128, 'absent'), // existing large-file fallback geometry
  ]) {
    test('V2 fresh iOS layout: $width connections, $bytes bytes, $capability', () async {
      final root = await Directory.systemTemp.createTemp('aw-fresh-layout-');
      final oldPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      final storage = _Storage();
      final downloader = _Downloader(storage, {}, []);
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
        rangeCapabilityProbe: (_) async =>
            (supportsRanges: true, totalBytes: bytes),
        retireDurableResumeCheckpoint: (id) async {
          await storage.removeResumeData(id);
          await storage.removePausedTask(id);
        },
      );
      final request = DownloadTaskSpecV2(
        taskId: 'aw_v2_fresh_geometry',
        url: 'https://fixture.invalid/movie',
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
          await handle?.cancel();
          if (handle != null) await gateway.removeTracking(handle!.taskId);
        } finally {
          await downloader.updatesController.close();
          downloader.database.destroy();
          messenger.setMockMethodCallHandler(bridge, null);
          PathProviderPlatform.instance = oldPaths;
          await root.delete(recursive: true);
        }
      });
      handle = await gateway.start(request);
      final parent = await downloader.database.recordForId(request.taskId);
      expect(parent?.task, isA<ParallelDownloadTask>());
      final manifest = await privateParallelManifestFileV2(
        parent!.task as DownloadTask,
      );
      final decoded = jsonDecode(await manifest.readAsString()) as Map;
      final parts = decoded['parts'] as List;
      if (bytes > width * kDownloadIOSHistoricalRangeProofBytes) {
        expect(largeBegins, hasLength(1));
        if (capability == 'qualified') {
          expect(decoded['nativeAssemblyId'], largeBegins.single);
          expect(decoded['nativeLargeSnapshotAssembly'], isTrue);
          expect(decoded['schemaVersion'], 10);
          expect(normalBegins, 0, reason: 'no second enrollment for the same logical download');
        } else {
          expect(decoded['nativeAssemblyId'], isNot(largeBegins.single));
          expect(decoded.containsKey('nativeLargeSnapshotAssembly'), isFalse);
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
