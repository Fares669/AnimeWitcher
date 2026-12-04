import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/library/presentation/download_episode_artwork.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:background_downloader/background_downloader.dart'
    show TaskStatus;
import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../core/services/download_v2/download_v2_test_support.dart';
import '../../../support/manga_image_fixtures.dart';
import '../../../support/memory_storage_service.dart';

class _LocalOnlyGateway implements BackgroundDownloaderGateway {
  final startup = Completer<void>();

  @override
  Future<void> initialize() => startup.future;

  void close() {
    if (!startup.isCompleted) {
      // The manager already consumes its own failed startup path.
      startup.future.ignore();
      startup.completeError(StateError('fixture ended'));
    }
  }

  @override
  Future<List<DownloadTransportHandle>> rehydrate() async => const [];
  @override
  Future<DownloadTransportHandle?> attach(String taskId) async => null;
  @override
  Future<void> removeTracking(String taskId) async {}
  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) async =>
      throw StateError('A local archive must not start a transfer');
}

class _Metadata extends MemoryStorageService {
  final rows = <String, Map<String, dynamic>>{};

  @override
  Future<Map<String, Map<String, dynamic>>> getAllDownloadMetadata() async =>
      rows;
}

class _HeldSupport extends PathProviderPlatform {
  _HeldSupport(this.root);
  final String root;
  final blocked = Completer<String>();
  int total = 0;
  int heavyAdmissions = 0;
  int foregroundPermits = 0;

  @override
  Future<String?> getApplicationSupportPath() {
    total++;
    if (foregroundPermits > 0) {
      foregroundPermits--;
      return Future.value(root);
    }
    if (!blocked.isCompleted) heavyAdmissions++;
    return blocked.future;
  }

  @override
  Future<String?> getTemporaryPath() async => root;

  void release() {
    if (!blocked.isCompleted) blocked.complete(root);
  }
}

LogicalDownloadRecordV2 _record(Directory support, int n) {
  final id = logicalDownloadIdFor(
    animeId: 'archive-show-$n',
    episodeKey: 'fixture-episode-1',
    variantKey: 'original',
  );
  return LogicalDownloadRecordV2(
    schemaVersion: kLogicalDownloadSchemaVersionV2,
    logicalId: id,
    mediaId: 'archive-show-$n',
    unitKey: 'fixture-episode-1',
    variantKey: 'original',
    generation: 1,
    taskId: taskIdForGeneration(id, 1),
    intent: DownloadUserIntent.active,
    destinationPath: '${support.path}/archive-$n.mp4',
    sourceDescriptor: const {},
    expectedBytes: 3,
    updatedAtMillis: n + 1,
    completedAtMillis: n + 1,
  );
}

String _ownedPath(Directory support, DownloadLogicalId logical) =>
    '${support.path}/download_artwork_v2/${sha256.convert(utf8.encode(logical.value))}';

Future<void> _waitUntil(bool Function() check, String description) async {
  final elapsed = Stopwatch()..start();
  while (!check()) {
    if (elapsed.elapsed > const Duration(seconds: 12)) {
      fail('Timed out waiting for $description');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const candidate = bool.fromEnvironment('ARCHIVE_ADMISSION_CANDIDATE');
  if (candidate) {
    test(
      'disposed archive projection never starts its queued artwork',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'aw-archive-dispose-',
        );
        final original = PathProviderPlatform.instance;
        final paths = _HeldSupport(root.path);
        final store = InMemoryLogicalDownloadStoreV2();
        final gateway = _LocalOnlyGateway();
        final manager = DownloadManagerV2(
          store: store,
          gateway: gateway,
          sourceResolver: StaticSourceResolverV2(),
        );
        final metadata = _Metadata();
        final container = ProviderContainer(
          overrides: [
            downloadManagerV2Provider.overrideWithValue(manager),
            logicalDownloadStoreV2Provider.overrideWithValue(store),
            storageServiceProvider.overrideWithValue(metadata),
          ],
        );
        var disposed = false;
        try {
          for (var n = 0; n < 6; n++) {
            final record = _record(root, n + 100);
            await File(record.destinationPath).writeAsBytes([1, 2, 3]);
            await store.put(record);
            metadata.rows[record.logicalId.value] = {
              'logicalId': record.logicalId.value,
              'timestamp': n,
              'item': MultimediaItem(
                title: 'Closed archive $n',
                url: record.mediaId,
                posterUrl: '',
              ).toJson(),
            };
          }
          PathProviderPlatform.instance = paths;
          container.listen(downloadsProvider, (_, __) {});
          final rows = await container.read(downloadsProvider.future);
          expect(rows.length, 6);
          expect(gateway.startup.isCompleted, isFalse);
          await _waitUntil(() => paths.total == 1, 'first held artwork path');
          container.dispose();
          disposed = true;
          paths.release();
          // Let the already-issued path lookup and real isolate complete.
          await Future<void>.delayed(const Duration(milliseconds: 150));
          expect(paths.total, 1);
        } finally {
          paths.release();
          if (!disposed) container.dispose();
          await manager.dispose();
          gateway.close();
          PathProviderPlatform.instance = original;
          await root.delete(recursive: true);
        }
      },
    );
  }
  test('real archived projection bounds background artwork admissions', () async {
    final root = await Directory.systemTemp.createTemp('aw-archive-admission-');
    final original = PathProviderPlatform.instance;
    final paths = _HeldSupport(root.path);
    final store = InMemoryLogicalDownloadStoreV2();
    final sourceResolver = StaticSourceResolverV2();
    final gateway = _LocalOnlyGateway();
    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: sourceResolver,
    );
    final metadata = _Metadata();
    final container = ProviderContainer(
      overrides: [
        downloadManagerV2Provider.overrideWithValue(manager),
        logicalDownloadStoreV2Provider.overrideWithValue(store),
        storageServiceProvider.overrideWithValue(metadata),
      ],
    );
    const archived = 48;
    final records = <LogicalDownloadRecordV2>[];
    try {
      for (var n = 0; n <= archived; n++) {
        final record = _record(root, n);
        records.add(record);
        await File(record.destinationPath).writeAsBytes([1, 2, 3]);
        await store.put(record);
        final data = {
          if (n < archived) 'logicalId': record.logicalId.value,
          'timestamp': n + 1,
          'item': MultimediaItem(
            title: 'Archived show $n',
            url: record.mediaId,
            posterUrl: '',
          ).toJson(),
        };
        metadata.rows[n < archived ? record.logicalId.value : record.taskId] =
            data;
        if (n == archived)
          continue; // Remains visible, but ownership is unknown.
        final owned = Directory(_ownedPath(root, record.logicalId));
        await owned.create(recursive: true);
        await File('${owned.path}/poster.img').writeAsBytes(tinyMangaJpeg);
        // Oldest item needs one actual migration after the held burst.
        if (n != 0) {
          await File('${owned.path}/episode.img').writeAsBytes(tinyMangaPng);
        }
      }
      final legacy = File(
        '${root.path}/download_episode_artwork/${sha1.convert(records.first.taskId.codeUnits)}.img',
      );
      await legacy.parent.create(recursive: true);
      await legacy.writeAsBytes(tinyMangaPng);
      final migrated = File(
        '${_ownedPath(root, records.first.logicalId)}/episode.img',
      );
      PathProviderPlatform.instance = paths;
      container.listen(downloadsProvider, (_, __) {});
      final rows = await container.read(downloadsProvider.future);
      await Future<void>.delayed(Duration.zero);
      expect(rows.length, archived + 1);
      expect(rows.map((row) => row.id), records.reversed.map((r) => r.taskId));
      expect(rows.every((row) => row.status == TaskStatus.complete), isTrue);
      expect(rows.first.artworkMetadataVerified, isFalse);
      expect(gateway.startup.isCompleted, isFalse);
      final admitted = paths.heavyAdmissions;
      expect(admitted, candidate ? 1 : archived * 2);
      expect(paths.total, admitted);
      expect(!paths.blocked.isCompleted, isTrue);

      // The exact helper used by a visible title tile can get its own retained
      // image even though every background path is waiting.
      paths.foregroundPermits = 1;
      final visible = records[archived - 2];
      final poster = await existingDownloadedPosterArtwork(
        visible.logicalId.value,
      ).timeout(const Duration(seconds: 3));
      expect(poster?.path, '${_ownedPath(root, visible.logicalId)}/poster.img');
      expect(await poster!.readAsBytes(), tinyMangaJpeg);
      expect(paths.heavyAdmissions, admitted);
      expect(paths.total, admitted + 1);
      expect(paths.blocked.isCompleted, isFalse);
      paths.release();
      await _waitUntil(
        () => migrated.existsSync() && paths.total >= archived * 2 + 2,
        'the last local legacy artwork migration',
      );
      expect(await migrated.readAsBytes(), tinyMangaPng);
      expect(sourceResolver.calls, 0);
      print(
        'ARCHIVE_ARTWORK_ADMISSION started=$admitted foreground=1 migrated=1 rows=${rows.length}',
      );
    } finally {
      paths.release();
      container.dispose();
      await manager.dispose();
      gateway.close();
      PathProviderPlatform.instance = original;
      await root.delete(recursive: true);
    }
  });
}
