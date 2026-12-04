import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_artwork_store_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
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

class _ReadHold {
  final entered = Completer<void>();
  final released = Completer<void>();

  void release() {
    if (!released.isCompleted) released.complete();
  }
}

class _HeldSupport extends PathProviderPlatform {
  _HeldSupport(this.root);
  final String root;
  _ReadHold? next;

  @override
  Future<String?> getApplicationSupportPath() async {
    final hold = next;
    if (hold != null) {
      next = null;
      hold.entered.complete();
      await hold.released.future;
    }
    return root;
  }

  @override
  Future<String?> getTemporaryPath() async => root;

  @override
  Future<String?> getApplicationDocumentsPath() async => root;
}

class _HeldMetadata extends MemoryStorageService {
  final rows = <String, Map<String, dynamic>>{};
  final initialReload = Completer<void>();
  int _calls = 0;
  _ReadHold? next;

  @override
  Future<Map<String, Map<String, dynamic>>> getAllDownloadMetadata() async {
    if (++_calls == 2) initialReload.complete();
    final hold = next;
    if (hold != null) {
      next = null;
      hold.entered.complete();
      await hold.released.future;
    }
    return Map.of(rows);
  }

  @override
  Future<bool> removeDownloadMetadataIfUnchanged(
    String taskId,
    Map<String, dynamic> expected,
  ) async {
    if (!identical(rows[taskId], expected)) return false;
    rows.remove(taskId);
    return true;
  }
}

class _LocalGateway implements BackgroundDownloaderGateway {
  final removals = <String>[];
  String? refuseOnce;

  @override
  Future<void> initialize() async {}

  @override
  Future<List<DownloadTransportHandle>> rehydrate() async => const [];

  @override
  Future<DownloadTransportHandle?> attach(String taskId) async => null;

  @override
  Future<void> removeTracking(String taskId) async {
    removals.add(taskId);
    if (taskId == refuseOnce) {
      refuseOnce = null;
      throw StateError('fixture native tracking refusal');
    }
  }

  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) async =>
      throw StateError('A downloaded archive must not start a transfer');
}

LogicalDownloadRecordV2 _record(
  Directory root,
  String title,
  int timestamp, {
  String? scope,
}) {
  final id = logicalDownloadIdFor(
    animeId: 'refusal-fixture-$title',
    episodeKey: 'fixture-ep-1',
    variantKey: 'original',
  );
  return LogicalDownloadRecordV2(
    schemaVersion: kLogicalDownloadSchemaVersionV2,
    logicalId: id,
    mediaId: 'fixture-$title',
    unitKey: 'fixture-ep-1',
    variantKey: 'original',
    generation: 1,
    taskId: taskIdForGeneration(id, 1),
    intent: DownloadUserIntent.active,
    destinationPath: '${root.path}/$title.mp4',
    sourceDescriptor: {if (scope != null) 'fixtureOwner': scope},
    expectedBytes: 3,
    updatedAtMillis: timestamp,
    completedAtMillis: timestamp,
  );
}

String _owned(Directory root, LogicalDownloadRecordV2 record) =>
    '${root.path}/download_artwork_v2/'
    '${sha256.convert(utf8.encode(record.logicalId.value))}';

File _episode(Directory root, LogicalDownloadRecordV2 record) =>
    File('${_owned(root, record)}/episode.img');

File _legacy(Directory root, LogicalDownloadRecordV2 record) => File(
  '${root.path}/download_episode_artwork/'
  '${sha1.convert(record.taskId.codeUnits)}.img',
);

Future<void> _seed(
  Directory root,
  InMemoryLogicalDownloadStoreV2 store,
  _HeldMetadata metadata,
  LogicalDownloadRecordV2 record,
  List<int> legacyBytes,
) async {
  await File(record.destinationPath).writeAsBytes([1, 2, 3], flush: true);
  await store.put(record);
  metadata.rows[record.logicalId.value] = {
    'logicalId': record.logicalId.value,
    'timestamp': record.updatedAtMillis,
    'item': MultimediaItem(
      title: record.mediaId,
      url: record.mediaId,
      posterUrl: '',
    ).toJson(),
  };
  final owned = Directory(_owned(root, record));
  await owned.create(recursive: true);
  await File('${owned.path}/poster.img').writeAsBytes(tinyMangaJpeg);
  final legacy = _legacy(root, record);
  await legacy.parent.create(recursive: true);
  await legacy.writeAsBytes(legacyBytes, flush: true);
}

Future<void> _waitForMigration(
  Directory root,
  LogicalDownloadRecordV2 record,
  List<int> expected,
) async {
  final timer = Stopwatch()..start();
  final result = _episode(root, record);
  final dir = Directory(_owned(root, record));
  while (timer.elapsed < const Duration(seconds: 12)) {
    if (result.existsSync() &&
        !dir.listSync().any((entry) => entry.path.contains('/.artwork-'))) {
      expect(await result.readAsBytes(), orderedEquals(expected));
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('No settled queue migration for ${record.mediaId}');
}

enum _Outcome { refusal, success, replacement }

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'older held archive offer cannot retire newer same-task artwork',
    () async {
      final root = await Directory.systemTemp.createTemp('aw-archive-offer-');
      final original = PathProviderPlatform.instance;
      final paths = _HeldSupport(root.path);
      final hold = _ReadHold();
      final observer = DownloadArtworkObserverV2.forArchiveProjection();
      try {
        final record = _record(root, 'same-task', 1);
        await _seed(
          root,
          InMemoryLogicalDownloadStoreV2(),
          _HeldMetadata(),
          record,
          tinyMangaPng,
        );
        final newLegacyRecord = record.copyWith(
          taskId: '${record.taskId}-new-art',
        );
        await _legacy(root, newLegacyRecord).writeAsBytes(tinyMangaJpeg);
        const oldPoster = 'file:///fixture/old.jpg';
        const newPoster = 'file:///fixture/new.jpg';
        bool hidden = false;
        int oldChecks = 0;
        PathProviderPlatform.instance = paths..next = hold;
        observer.observeProjected(
          record,
          DownloadArtworkSourceV2(
            posterUrl: oldPoster,
            legacyTaskId: record.taskId,
          ),
          access: () {
            oldChecks++;
            return hidden
                ? DownloadProjectedArtworkAccessV2.removalPending
                : DownloadProjectedArtworkAccessV2.allowed;
          },
        );
        await hold.entered.future.timeout(const Duration(seconds: 5));
        final checkedBeforeReplacement = oldChecks;
        hidden = true;
        observer.observeProjected(
          record,
          DownloadArtworkSourceV2(
            posterUrl: newPoster,
            legacyTaskId: newLegacyRecord.taskId,
          ),
          access: () => DownloadProjectedArtworkAccessV2.allowed,
        );
        hold.release();
        await _waitForMigration(root, record, tinyMangaJpeg);
        expect(oldChecks, checkedBeforeReplacement);
        expect(
          observer.hasProjected(
            record,
            posterUrl: newPoster,
            bannerUrl: null,
            episodeUrl: null,
          ),
          isTrue,
        );
        expect(await _legacy(root, record).readAsBytes(), tinyMangaPng);
        print(
          'ARCHIVE_REMOVAL_SAME_TASK_NEW_ART superseded=1 new_bytes=1 old_checks_after=0',
        );
      } finally {
        hold.release();
        await observer.dispose();
        PathProviderPlatform.instance = original;
        await root.delete(recursive: true);
      }
    },
  );

  for (final outcome in _Outcome.values) {
    test(
      'archived artwork while a real Downloads removal is pending: ${outcome.name}',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'aw-archive-refusal-${outcome.name}-',
        );
        final original = PathProviderPlatform.instance;
        final paths = _HeldSupport(root.path);
        final metadata = _HeldMetadata();
        final store = InMemoryLogicalDownloadStoreV2();
        final gateway = _LocalGateway();
        final resolver = StaticSourceResolverV2();
        var owner = 'old-owner';
        final manager = DownloadManagerV2(
          store: store,
          gateway: gateway,
          sourceResolver: resolver,
          sourceAllowed: (descriptor) =>
              !descriptor.containsKey('fixtureOwner') ||
              descriptor['fixtureOwner'] == owner,
        );
        final container = ProviderContainer(
          overrides: [
            downloadManagerV2Provider.overrideWithValue(manager),
            logicalDownloadStoreV2Provider.overrideWithValue(store),
            storageServiceProvider.overrideWithValue(metadata),
          ],
        );
        final pathHold = _ReadHold();
        final metadataHold = _ReadHold();
        try {
          final target = _record(root, 'target', 30, scope: owner);
          final during = _record(root, 'during', 20);
          final after = _record(root, 'after', 10);
          await _seed(root, store, metadata, target, tinyMangaPng);
          await _seed(root, store, metadata, during, tinyMangaJpeg);
          final originalMetadata = metadata.rows[target.logicalId.value];

          PathProviderPlatform.instance = paths;
          // Lifecycle is warmed before arming the deletion-specific failure.
          // Startup may forget completed native tracking successfully.
          await manager.initialize();
          gateway.removals.clear();
          paths.next = pathHold;
          container.listen(downloadsProvider, (_, __) {});
          final rows = await container.read(downloadsProvider.future);
          expect(rows.map((item) => item.id), [target.taskId, during.taskId]);
          expect(rows.first.status, TaskStatus.complete);
          expect(rows.first.artworkMetadataVerified, isTrue);
          await pathHold.entered.future.timeout(const Duration(seconds: 5));
          // Drain the subscription's initial records metadata read before
          // assigning the next hold to removal rather than startup.
          await metadata.initialReload.future.timeout(
            const Duration(seconds: 5),
          );

          metadata.next = metadataHold;
          final removal = container
              .read(downloadsProvider.notifier)
              .removeDownloads([rows.first])
              .then<Object?>(
                (removed) => removed,
                onError: (Object error, StackTrace stack) => error,
              );
          await metadataHold.entered.future.timeout(const Duration(seconds: 5));
          expect(
            container.read(downloadsProvider).requireValue.map((row) => row.id),
            [during.taskId],
          );
          // One background worker: a later row completing proves the first
          // held target job has left the queue while removal is still pending.
          // Never use a foreground artwork getter in this fixture.
          pathHold.release();
          await _waitForMigration(root, during, tinyMangaJpeg);
          expect(_episode(root, target).existsSync(), isFalse);
          expect(_legacy(root, target).existsSync(), isTrue);
          expect(gateway.removals, isEmpty);

          // This independently eligible lower-priority row appears on the
          // eventual durable reload. Its real migration witnesses post-removal
          // queue liveness and would follow a renewed newer target offer.
          await _seed(root, store, metadata, after, tinyMangaJpeg);
          LogicalDownloadRecordV2? replacement;
          if (outcome == _Outcome.refusal) {
            gateway.refuseOnce = target.taskId;
          } else if (outcome == _Outcome.replacement) {
            owner = 'new-owner';
            replacement = target.copyWith(
              taskId: taskIdForGeneration(target.logicalId, 2),
              generation: 2,
              destinationPath: '${root.path}/replacement.mp4',
              sourceDescriptor: {'fixtureOwner': owner},
              updatedAtMillis: 40,
              completedAtMillis: 40,
            );
            await _seed(root, store, metadata, replacement, tinyMangaJpeg);
            expect(
              manager.canAccessSourceDescriptor(target.sourceDescriptor),
              isFalse,
            );
            expect(
              manager.canAccessSourceDescriptor(replacement.sourceDescriptor),
              isTrue,
            );
          }
          metadataHold.release();
          final result = await removal.timeout(const Duration(seconds: 12));
          await _waitForMigration(root, after, tinyMangaJpeg);
          final restored = container.read(downloadsProvider).requireValue;
          final record = await store.get(target.logicalId);
          final oldMedia = File(target.destinationPath);
          switch (outcome) {
            case _Outcome.refusal:
              expect(result, isA<StateError>());
              expect(
                result.toString(),
                contains('fixture native tracking refusal'),
              );
              expect(gateway.removals, [target.taskId]);
              expect(record?.toJson(), target.toJson());
              expect(
                metadata.rows[target.logicalId.value],
                same(originalMetadata),
              );
              expect(restored.first.id, target.taskId);
              expect(restored.first.artworkMetadataVerified, isTrue);
              expect(restored.first.status, TaskStatus.complete);
              expect(await oldMedia.readAsBytes(), [1, 2, 3]);
              expect(await _legacy(root, target).readAsBytes(), tinyMangaPng);
              // The restored newer-priority row must already have been
              // backfilled before the after-removal sentinel drained.
              expect(await _episode(root, target).readAsBytes(), tinyMangaPng);
            case _Outcome.success:
              expect(result, isTrue);
              expect(gateway.removals, [target.taskId]);
              expect(record, isNull);
              expect(
                metadata.rows.containsKey(target.logicalId.value),
                isFalse,
              );
              expect(
                restored.map((row) => row.id),
                isNot(contains(target.taskId)),
              );
              expect(oldMedia.existsSync(), isFalse);
              expect(_legacy(root, target).existsSync(), isFalse);
              expect(Directory(_owned(root, target)).existsSync(), isFalse);
            case _Outcome.replacement:
              expect(result, isTrue);
              expect(gateway.removals, isEmpty);
              expect(record?.toJson(), replacement!.toJson());
              expect(restored.first.id, replacement.taskId);
              expect(restored.first.artworkMetadataVerified, isTrue);
              expect(await oldMedia.readAsBytes(), [1, 2, 3]);
              expect(await File(replacement.destinationPath).readAsBytes(), [
                1,
                2,
                3,
              ]);
              expect(
                await _episode(root, replacement).readAsBytes(),
                tinyMangaJpeg,
              );
              expect(await _legacy(root, target).readAsBytes(), tinyMangaPng);
          }
          expect(resolver.calls, 0);
          print(
            'ARCHIVE_REMOVAL_${outcome.name.toUpperCase()} '
            'generation=${record?.generation ?? 0} '
            'episode=${_episode(root, target).existsSync() ? 1 : 0} '
            'during=1 after=1 foreground=0',
          );
        } finally {
          pathHold.release();
          metadataHold.release();
          container.dispose();
          await manager.dispose();
          PathProviderPlatform.instance = original;
          await root.delete(recursive: true);
        }
      },
    );
  }
}
