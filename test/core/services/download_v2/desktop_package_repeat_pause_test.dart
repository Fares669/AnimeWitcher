import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/services/download_concurrency.dart';
import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_persistent_storage_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_source_resolver_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/download_persistence_worker.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

final class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getTemporaryPath() async => path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

final class _Resolver implements DownloadSourceResolverV2 {
  _Resolver(this.origin, this.size);
  final String origin;
  final int size;
  @override
  Future<ResolvedDownloadSourceV2> resolve(
    Map<String, Object?> descriptor,
  ) async => ResolvedDownloadSourceV2(
    url: '$origin/${descriptor['file']}',
    expectedBytes: size,
  );
}

final class _WireRequest {
  _WireRequest(this.path, this.start, this.end, this.validator);
  final String path;
  final int start;
  final int end;
  final String? validator;
  int sent = 0;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  final desktop = Platform.isLinux || Platform.isMacOS || Platform.isWindows;
  test(
    'real V2 desktop pause preserves active and queued resumed range offsets',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'aw-real-desktop-pause-',
      );
      final previousPlatform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = Platform.isMacOS
          ? TargetPlatform.macOS
          : Platform.isWindows
          ? TargetPlatform.windows
          : TargetPlatform.linux;
      final originalPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(dir.path);
      const size = 2 * 1024 * 1024;
      final payload = Uint8List.fromList(
        List.generate(size, (i) => (i * 29 + (i >> 13)) & 255),
      );
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final calls = <_WireRequest>[];
      final blocked = Completer<void>();
      final finishFirst = Completer<void>();
      var releaseAll = false;
      const bytesPerCycle = 96 * 1024;
      const etag = '"isolated-desktop-fixture"';
      origin.listen((request) async {
        try {
          final response = request.response..bufferOutput = false;
          response.headers
            ..set('accept-ranges', 'bytes')
            ..set('etag', etag);
          if (request.method == 'HEAD') {
            response.contentLength = size;
            await response.close();
            return;
          }
          final range = RegExp(r'^bytes=(\d+)-(\d+)$')
              .firstMatch(request.headers.value('range') ?? '');
          if (range == null) {
            response.statusCode = 416;
            await response.close();
            return;
          }
          final start = int.parse(range[1]!);
          final end = int.parse(range[2]!);
          if (start == 0 && end == 0) {
            response.statusCode = 206;
            response.contentLength = 1;
            response.headers.set('content-range', 'bytes 0-0/$size');
            response.add([payload.first]);
            await response.close();
            return;
          }
          final log = _WireRequest(
            request.uri.path,
            start,
            end,
            request.headers.value('if-range'),
          );
          calls.add(log);
          response.statusCode = 206;
          response.contentLength = end - start + 1;
          response.headers.set('content-range', 'bytes $start-$end/$size');
          final give = releaseAll ? end - start + 1 : bytesPerCycle;
          if (releaseAll && request.uri.path == '/first')
            await finishFirst.future;
          response.add(Uint8List.sublistView(payload, start, start + give));
          await response.flush();
          log.sent = give;
          if (!releaseAll) await blocked.future;
          await response.close();
        } on HttpException {
          // The genuine pause intentionally disconnects in the middle of a body.
        } on SocketException {
          // The same expected disconnect can surface as a socket error.
        } on StateError {
          // The fixture deliberately closes incomplete response bodies.
        }
      });
      final worker = DownloadPersistenceWorker.forDirectory(
        p.join(dir.path, 'store'),
        documentsDirectory: dir.path,
      );
      final storage = DownloadPersistentStorageV2(worker: worker);
      final pkg = FileDownloader(persistentStorage: storage);
      await pkg.ready;
      await pkg.configure(
        desktopConfig: [
          (Config.tempFilePath, p.join(dir.path, 'native-prefix')),
          (Config.requestTimeout, const Duration(seconds: 20)),
        ],
      );
      final logical = HiveLogicalDownloadStoreV2(worker: worker);
      final resolver = _Resolver('http://127.0.0.1:${origin.port}', size);
      final gateway = PackageBackgroundDownloaderGateway(
        downloader: pkg,
        isIOS: () => false,
        notificationPreferences: () => DownloadNotificationPrefs.disabled,
      );
      DownloadManagerV2 openManager() => DownloadManagerV2(
        store: logical,
        gateway: gateway,
        sourceResolver: resolver,
        maxConcurrentDownloads: () => 1,
      );
      var manager = openManager();
      final first = logicalDownloadIdFor(
        animeId: 'desktop',
        episodeKey: 'a',
        variantKey: 'v1',
      );
      final second = logicalDownloadIdFor(
        animeId: 'desktop',
        episodeKey: 'b',
        variantKey: 'v1',
      );
      DownloadStartRequestV2 job(DownloadLogicalId id, String file) =>
          DownloadStartRequestV2(
            logicalId: id,
            mediaId: 'desktop',
            unitKey: file,
            variantKey: 'v1',
            destinationPath: p.join(dir.path, '$file.mp4'),
            sourceDescriptor: {'file': file},
            parallelChunks: 2,
            retries: 0,
            allowPause: true,
            expectedBytes: size,
          );
      Future<void> until(bool Function() check, String detail) async {
        for (var i = 0; i < 300; i++) {
          if (check()) return;
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        fail(
          'Timed out: $detail (snapshot ${manager.snapshotFor(first)?.status}, ${manager.snapshotFor(first)?.failureMessage}, wire ${calls.length})',
        );
      }

      try {
        await manager.initialize();
        await manager.start(job(first, 'first'));
        final task = taskIdForGeneration(first, 1);
        var requests = 0;
        int bytesForSlot(int end) => calls
            .where((r) => r.path == '/first' && r.end == end)
            .fold(0, (sum, r) => sum + r.sent);
        for (var cycle = 0; cycle < 3; cycle++) {
          requests += cycle == 1 ? 1 : 2;
          await until(
            () =>
                calls.length == requests &&
                calls.every((request) => request.sent == bytesPerCycle),
            'blocked range writes',
          );
          final expected = [bytesForSlot(size ~/ 2 - 1), bytesForSlot(size - 1)]
            ..sort();
          await until(() {
            final prefixes = Directory(p.join(dir.path, 'native-prefix'));
            if (!prefixes.existsSync()) return false;
            final files = prefixes.listSync().whereType<File>().toList();
            final lengths = files.map((f) => f.lengthSync()).toList()..sort();
            return lengths.length == 2 &&
                lengths[0] == expected[0] &&
                lengths[1] == expected[1];
          }, 'both prefixes reached disk before the stop');
          final pause = await manager
              .pause(first)
              .timeout(const Duration(seconds: 3));
          expect(pause?.status, DownloadTransportStatus.paused);
          expect(pause?.transferredBytes, expected[0] + expected[1]);
          final parent = await storage.retrieveResumeData(task);
          expect(parent, isNotNull);
          final ranges = (jsonDecode(parent!.data) as List)
              .cast<Map<String, dynamic>>();
          expect(ranges, hasLength(2));
          for (final range in ranges) {
            final childId = range['task']['taskId'] as String;
            final checkpoint = await storage.retrieveResumeData(childId);
            expect(checkpoint, isNotNull);
            expect(
              checkpoint!.requiredStartByte,
              bytesForSlot(range['toByte'] as int),
            );
            expect(
              await File(checkpoint.tempFilepath).length(),
              checkpoint.requiredStartByte,
            );
            final saved = await File(checkpoint.tempFilepath).readAsBytes();
            final start = range['fromByte'] as int;
            expect(
              sha256.convert(saved),
              sha256.convert(
                Uint8List.sublistView(payload, start, start + saved.length),
              ),
            );
          }
          final requestCount = calls.length;
          // No release or send of a new packet while either writer settles.
          await Future<void>.delayed(const Duration(milliseconds: 100));
          expect(calls, hasLength(requestCount));
          expect(
            (await pkg.allTasks(
              allGroups: true,
            )).where((t) => ranges.any((r) => r['task']['taskId'] == t.taskId)),
            isEmpty,
          );
          if (cycle == 1) {
            await manager.dispose();
            manager = openManager();
            await manager.initialize();
            expect(
              manager.snapshotFor(first)?.status,
              DownloadTransportStatus.paused,
            );
          }
          if (cycle == 0) {
            // The parent itself uses one slot. One child will be queued with
            // previously downloaded bytes on the next Pause command.
            await pkg.configure(
              desktopConfig: (Config.holdingQueue, (2, null, null)),
            );
          }
          if (cycle == 1) {
            await pkg.configure(desktopConfig: (Config.holdingQueue, false));
          }
          if (cycle == 2) {
            releaseAll = true;
          }
          await manager.resume(first);
          if (cycle == 2) {
            await until(
              () => calls.length == requests + 2,
              'final two suffix requests',
            );
            await manager.start(job(second, 'second'), enqueueOnly: true);
            expect(
              calls.where((request) => request.path == '/second'),
              isEmpty,
            );
            expect((await logical.get(second))?.awaitingAdmission, isTrue);
            finishFirst.complete();
          }
        }
        await until(
          () =>
              manager.snapshotFor(first)?.status ==
              DownloadTransportStatus.complete,
          'first exact publication',
        );
        await until(
          () =>
              manager.snapshotFor(second)?.status ==
              DownloadTransportStatus.complete,
          'second automatic queue publication',
        );
        for (final file in ['first', 'second']) {
          final destination = File(p.join(dir.path, '$file.mp4'));
          expect(
            sha256.convert(await destination.readAsBytes()),
            sha256.convert(payload),
          );
        }
        for (final start in [0, size ~/ 2]) {
          final end = start + size ~/ 2 - 1;
          final slot = calls
              .where((r) => r.path == '/first' && r.end == end)
              .toList();
          var offset = start;
          for (final request in slot) {
            expect(
              request.start,
              offset,
              reason: 'no gap or refetch in the wire coverage',
            );
            offset += request.sent;
          }
          expect(offset, end + 1);
          expect(slot.skip(1).map((r) => r.validator), everyElement(etag));
        }
      } finally {
        if (!blocked.isCompleted) blocked.complete();
        if (!finishFirst.isCompleted) finishFirst.complete();
        await origin.close(force: true);
        await manager.dispose();
        pkg.destroy();
        pkg.database.destroy();
        await worker.close();
        debugDefaultTargetPlatformOverride = previousPlatform;
        PathProviderPlatform.instance = originalPaths;
        await dir.delete(recursive: true);
      }
    },
    skip: !desktop,
    timeout: const Timeout(Duration(seconds: 55)),
  );
}
