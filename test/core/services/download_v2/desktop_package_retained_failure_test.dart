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
    'rejected suffix stops and retains an advancing sibling, then retries exact generation',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'aw-desktop-rejected-suffix-',
      );
      final originalPaths = PathProviderPlatform.instance;
      final previousPlatform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = Platform.isMacOS
          ? TargetPlatform.macOS
          : Platform.isWindows
          ? TargetPlatform.windows
          : TargetPlatform.linux;
      PathProviderPlatform.instance = _Paths(dir.path);
      const size = 1024 * 1024, step = 96 * 1024;
      const etag = '"retained-suffix-fixture"';
      final payload = Uint8List.fromList(
        List.generate(size, (i) => (i * 29 + (i >> 13)) & 255),
      );
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final calls = <_WireRequest>[];
      final blocked = Completer<void>();
      final badResponse = Completer<void>();
      var phase = 0;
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
          final start = int.parse(range[1]!), end = int.parse(range[2]!);
          final run = phase;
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
          if (run == 1 && end == size - 1) {
            // The other exact suffix advances before this rejection is delivered.
            await badResponse.future;
            response.statusCode = 200;
            response.contentLength = 0;
            await response.close();
            return;
          }
          response.statusCode = 206;
          response.headers.set('content-range', 'bytes $start-$end/$size');
          response.contentLength = end - start + 1;
          final count = run == 2 ? end - start + 1 : step;
          response.add(Uint8List.sublistView(payload, start, start + count));
          await response.flush();
          log.sent = count;
          if (run != 2) await blocked.future;
          await response.close();
        } on HttpException {
        } on SocketException {
        } on StateError {}
      });
      final worker = DownloadPersistenceWorker.forDirectory(
        p.join(dir.path, 'store'),
        documentsDirectory: dir.path,
      );
      final storage = DownloadPersistentStorageV2(worker: worker);
      final pkg = FileDownloader(persistentStorage: storage);
      await pkg.ready;
      final temp = p.join(dir.path, 'native-prefix');
      await pkg.configure(
        desktopConfig: [
          (Config.tempFilePath, temp),
          (Config.requestTimeout, const Duration(seconds: 20)),
        ],
      );
      final logical = HiveLogicalDownloadStoreV2(worker: worker);
      PackageBackgroundDownloaderGateway openGateway() =>
          PackageBackgroundDownloaderGateway(
            downloader: pkg,
            isIOS: () => false,
            notificationPreferences: () => DownloadNotificationPrefs.disabled,
          );
      var gateway = openGateway();
      DownloadManagerV2 open() => DownloadManagerV2(
        store: logical,
        gateway: gateway,
        sourceResolver: _Resolver('http://127.0.0.1:${origin.port}', size),
        maxConcurrentDownloads: () => 1,
      );
      var manager = open();
      final id = logicalDownloadIdFor(
        animeId: 'retained',
        episodeKey: 'a',
        variantKey: 'v1',
      );
      final task = taskIdForGeneration(id, 1);
      final destination = p.join(dir.path, 'first.mp4');
      Future<void> until(bool Function() predicate, String context) async {
        for (var i = 0; i < 500; i++) {
          if (predicate()) return;
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        fail(
          'Timed out $context status ${manager.snapshotFor(id)?.status} calls ${calls.length}',
        );
      }

      List<int> lengths() {
        final d = Directory(temp);
        if (!d.existsSync()) return [];
        return d
            .listSync()
            .whereType<File>()
            .map((f) => f.lengthSync())
            .toList()
          ..sort();
      }

      try {
        await manager.initialize();
        await manager.start(
          DownloadStartRequestV2(
            logicalId: id,
            mediaId: 'retained',
            unitKey: 'a',
            variantKey: 'v1',
            destinationPath: destination,
            sourceDescriptor: {'file': 'first'},
            parallelChunks: 2,
            retries: 0,
            allowPause: true,
            expectedBytes: size,
          ),
        );
        await until(
          () => calls.length == 2 && lengths().join(',') == '$step,$step',
          'initial prefixes',
        );
        final paused = await manager
            .pause(id)
            .timeout(const Duration(seconds: 4));
        expect(paused?.status, DownloadTransportStatus.paused);
        expect(paused?.transferredBytes, 2 * step);
        phase = 1;
        await manager.resume(id);
        await until(
          () => calls.length == 4 && lengths().join(',') == '$step,${2 * step}',
          'one sibling advanced',
        );
        badResponse.complete();
        await until(
          () =>
              manager.snapshotFor(id)?.status == DownloadTransportStatus.failed,
          'retained failure settled',
        );
        for (
          var i = 0;
          i < 200 &&
              (await logical.get(id))?.intent != DownloadUserIntent.failed;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(manager.snapshotFor(id)?.transferredBytes, 3 * step);
        final saved = await storage.retrieveResumeData(task);
        expect(
          saved,
          isNotNull,
          reason: 'failed parent must retain exact immutable range plan',
        );
        expect(
          (await logical.get(id))?.failureCategory,
          DownloadFailureCategory.retainedCheckpoint,
        );
        final layout = (jsonDecode(saved!.data) as List).cast<Map>();
        final offsets = <int, int>{};
        for (final part in layout) {
          final row = await storage.retrieveResumeData(
            part['task']['taskId'] as String,
          );
          expect(row, isNotNull);
          final from = part['fromByte'] as int;
          final expected = from == 0 ? 2 * step : step;
          expect(row!.requiredStartByte, expected);
          final bytes = await File(row.tempFilepath).readAsBytes();
          expect(
            sha256.convert(bytes),
            sha256.convert(payload.sublist(from, from + expected)),
          );
          offsets[from] = expected;
        }
        expect(offsets, {0: 2 * step, size ~/ 2: step});
        expect(lengths(), [step, 2 * step]);
        await manager.dispose();
        // Rebuild the package Transfer registry and callbacks from its durable
        // terminal record, as a cold launch with no active same-group task.
        await pkg.transfers.clear();
        await pkg.resetUpdates();
        gateway = openGateway();
        manager = open();
        await manager.initialize();
        expect(manager.snapshotFor(id)?.status, DownloadTransportStatus.failed);
        expect(manager.snapshotFor(id)?.transferredBytes, 3 * step);
        phase = 2;
        await manager.retry(id);
        expect((await logical.get(id))?.taskId, task);
        await until(
          () =>
              manager.snapshotFor(id)?.status ==
              DownloadTransportStatus.complete,
          'same-generation completion',
        );
        expect(
          sha256.convert(await File(destination).readAsBytes()),
          sha256.convert(payload),
        );
        expect(calls.where((c) => c.end == size ~/ 2 - 1).map((c) => c.start), [
          0,
          step,
          2 * step,
        ]);
        expect(calls.where((c) => c.end == size - 1).map((c) => c.start), [
          size ~/ 2,
          size ~/ 2 + step,
          size ~/ 2 + step,
        ]);
        expect(
          calls
              .where((c) => c.end == size - 1)
              .map((c) => c.sent)
              .skip(1)
              .first,
          0,
        );
      } finally {
        if (!blocked.isCompleted) blocked.complete();
        if (!badResponse.isCompleted) badResponse.complete();
        await origin.close(force: true);
        await manager.dispose();
        pkg.destroy();
        pkg.database.destroy();
        await worker.close();
        PathProviderPlatform.instance = originalPaths;
        debugDefaultTargetPlatformOverride = previousPlatform;
        await dir.delete(recursive: true);
      }
    },
    skip: !desktop,
    timeout: const Timeout(Duration(seconds: 45)),
  );
}
