import 'dart:async';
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
  Future<String?> getLibraryPath() async => path;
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  final desktop = Platform.isLinux || Platform.isWindows || Platform.isMacOS;
  test(
    'single-file pause and failed cold reattach project exact verified prefix, not throttled progress',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'aw-single-checkpoint-',
      );
      final priorPlatform = debugDefaultTargetPlatformOverride;
      final priorPaths = PathProviderPlatform.instance;
      debugDefaultTargetPlatformOverride = Platform.isMacOS
          ? TargetPlatform.macOS
          : Platform.isWindows
          ? TargetPlatform.windows
          : TargetPlatform.linux;
      // Force the desktop destination to BaseDirectory.root rather than a
      // Flutter-test-only path-provider call inside the native worker isolate.
      // Actual installed ELF uses its real desktop platform provider.
      final appPaths = await Directory(p.join(root.path,'app-paths')).create();
      PathProviderPlatform.instance = _Paths(appPaths.path);
      const total = 1024 * 1024 + 17, prefix = 96 * 1024;
      final payload = Uint8List.fromList(
        List.generate(total, (i) => (i * 31 + (i >> 11)) & 255),
      );
      const etag = '"single-owned-prefix"';
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final calls = <int>[];
      final stopped = Completer<void>();
      var phase = 0;
      origin.listen((request) async {
        try {
          final res = request.response..bufferOutput = false;
          res.headers
            ..set('accept-ranges', 'bytes')
            ..set('etag', etag);
          if (request.method == 'HEAD') {
            res.contentLength = total;
            await res.close();
            return;
          }
          final range = request.headers.value('range');
          final start = range == null
              ? 0
              : int.parse(RegExp(r'^bytes=(\d+)-').firstMatch(range)![1]!);
          calls.add(start);
          if (phase == 1) {
            res.statusCode = 200;
            res.contentLength = 0;
            await res.close();
            return;
          }
          res.statusCode = range == null ? 200 : 206;
          if (range != null)
            res.headers.set(
              'content-range',
              'bytes $start-${total - 1}/$total',
            );
          res.contentLength = total - start;
          final end = phase == 0 ? prefix : total;
          for (var offset = start; offset < end; offset += 16 * 1024) {
            final last = offset + 16 * 1024 < end ? offset + 16 * 1024 : end;
            res.add(Uint8List.sublistView(payload, offset, last));
            await res.flush();
            if (phase == 0)
              await Future<void>.delayed(const Duration(milliseconds: 12));
          }
          if (phase == 0) await stopped.future;
          await res.close();
        } on HttpException {
        } on SocketException {
        } on StateError {}
      });
      final worker = DownloadPersistenceWorker.forDirectory(
        p.join(root.path, 'store'),
        documentsDirectory: root.path,
      );
      final persistence = DownloadPersistentStorageV2(worker: worker);
      final pkg = FileDownloader(persistentStorage: persistence);
      await pkg.ready;
      final nativeRoot = p.join(root.path, 'native-prefix');
      await pkg.configure(
        desktopConfig: [
          (Config.tempFilePath, nativeRoot),
          (Config.requestTimeout, const Duration(seconds: 15)),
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
        sourceResolver: _Resolver('http://127.0.0.1:${origin.port}', total),
        maxConcurrentDownloads: () => 1,
      );
      var manager = open();
      final id = logicalDownloadIdFor(
        animeId: 'single',
        episodeKey: 'a',
        variantKey: 'v1',
      );
      final taskId = taskIdForGeneration(id, 1);
      final destination = p.join(root.path, 'out.mp4');
      Future<void> until(
        FutureOr<bool> Function() predicate,
        String context,
      ) async {
        for (var i = 0; i < 500; i++) {
          if (await predicate()) return;
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        fail('Timed out $context: ${manager.snapshotFor(id)?.status} error=${manager.snapshotFor(id)?.failureMessage} calls=$calls');
      }

      try {
        await manager.initialize();
        await manager.start(
          DownloadStartRequestV2(
            logicalId: id,
            mediaId: 'single',
            unitKey: 'a',
            variantKey: 'v1',
            destinationPath: destination,
            sourceDescriptor: {'file': 'first'},
            parallelChunks: 1,
            retries: 0,
            allowPause: true,
            expectedBytes: total,
          ),
        );
        await until(() {
          final d = Directory(nativeRoot);
          return d.existsSync() &&
              d.listSync().whereType<File>().any(
                (f) => f.lengthSync() == prefix,
              );
        }, 'native prefix on disk');
        final paused = await manager.pause(id);
        expect(paused?.status, DownloadTransportStatus.paused);
        expect(paused?.transferredBytes, prefix);
        final saved = await persistence.retrieveResumeData(taskId);
        expect(saved?.requiredStartByte, prefix);
        expect(
          sha256.convert(await File(saved!.tempFilepath).readAsBytes()),
          sha256.convert(payload.sublist(0, prefix)),
        );
        phase = 1;
        await manager.resume(id);
        await until(
          () async =>
              (await logical.get(id))?.intent == DownloadUserIntent.failed,
          'failed exact suffix',
        );
        expect(manager.snapshotFor(id)?.transferredBytes, prefix);
        final retained = await persistence.retrieveResumeData(taskId);
        expect(retained?.requiredStartByte, prefix);
        await manager.dispose();
        await pkg.transfers.clear();
        await pkg.resetUpdates();
        gateway = openGateway();
        manager = open();
        // Before a new callback, the persisted package size and stale
        // percentage are not byte authority. A cold gateway may use that
        // size only as the ceiling of its exact owned-prefix verification.
        final coldHandle = (await gateway.attach(taskId))!;
        expect(pkg.transfers.forId(taskId)?.expectedFileSize, total);
        expect(coldHandle.current.totalBytes, isNull);
        expect(coldHandle.current.transferredBytes, isNull);
        final coldVerifier =
            coldHandle as SettledCheckpointProgressTransportV2;
        expect(
          (await coldVerifier.verifySettledCheckpointProgress())
              ?.transferredBytes,
          prefix,
        );
        expect(coldHandle.current.totalBytes, total);
        await manager.initialize();
        expect(manager.snapshotFor(id)?.status, DownloadTransportStatus.failed);
        expect(manager.snapshotFor(id)?.transferredBytes, prefix);
        // A different request cannot gain positive credit from the same file.
        final owner = await gateway.attach(
          taskId,
        ) as SettledCheckpointProgressTransportV2;
        await persistence.storeResumeData(
          ResumeData(
            retained!.task.copyWith(url: 'http://127.0.0.1:1/bad'),
            retained.data,
            prefix,
            etag,
          ),
        );
        expect(
          await owner.verifySettledCheckpointProgress(expectedBytes: total),
          isNull,
        );
        // A rejected recheck cannot reclassify the old verified ceiling as
        // an ordinary live observation or issue guessed percentage bytes.
        final unverified = (owner as DownloadTransportHandle).current;
        expect(unverified.transferredBytes, isNull);
        expect(unverified.totalBytes, isNull);
        await persistence.storeResumeData(retained);
        expect(
          (await owner.verifySettledCheckpointProgress(expectedBytes: total))
              ?.transferredBytes,
          prefix,
        );
        phase = 2;
        await manager.retry(id);
        await until(
          () =>
              manager.snapshotFor(id)?.status ==
              DownloadTransportStatus.complete,
          'same-generation completion',
        );
        expect(calls, [0, prefix, prefix]);
        expect((await logical.get(id))?.taskId, taskId);
        expect(
          sha256.convert(await File(destination).readAsBytes()),
          sha256.convert(payload),
        );
      } finally {
        if (!stopped.isCompleted) stopped.complete();
        await origin.close(force: true);
        await manager.dispose();
        pkg.destroy();
        pkg.database.destroy();
        await worker.close();
        debugDefaultTargetPlatformOverride = priorPlatform;
        PathProviderPlatform.instance = priorPaths;
        await root.delete(recursive: true);
      }
    },
    skip: !desktop,
    timeout: const Timeout(Duration(seconds: 45)),
  );
}
