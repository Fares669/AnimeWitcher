import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/services/download_v2/download_transport_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_source_resolver_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/services/download_v2/manga_chapter_transport_v2.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/manga_image_fixtures.dart';

void main() {
  test('simultaneous chapters with the same readable path retain one canonical writer', () async {
    final temp = await Directory.systemTemp.createTemp(
      'aw-manga-clean-collision-',
    );
    addTearDown(() => temp.delete(recursive: true));
    final gateway = _Gateway();
    final store = InMemoryLogicalDownloadStoreV2();
    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: _VideoResolver(),
      mangaChapterPageResolver: _MangaResolver(),
    );
    addTearDown(manager.dispose);
    final results = await Future.wait([
      for (final chapter in ['first', 'second'])
        () async {
          try {
            await manager.start(
              DownloadStartRequestV2(
                logicalId: logicalDownloadIdForMangaChapter(
                  mangaId: 'm1',
                  chapterId: chapter,
                ),
                mediaKind: DownloadMediaKind.mangaChapter,
                mediaId: 'm1',
                unitKey: chapter,
                variantKey: 'pages',
                destinationPath: '${temp.path}/الفصل 357',
                sourceDescriptor: const {},
                allowPause: true,
                retries: 1,
                parallelChunks: 1,
              ),
            );
            return true;
          } on StateError catch (error) {
            expect(
              error.message,
              contains('Canonical destination is already owned'),
            );
            return false;
          }
        }(),
    ]);
    expect(results.where((started) => started), hasLength(1));
    expect(gateway.mangaSpecs, hasLength(1));
    expect(await store.all(), hasLength(1));
    expect(
      gateway.mangaSpecs.single.destinationDirectory,
      '${temp.path}/الفصل 357',
    );
  });

  test('startup orphan chapters respect admission without changing generation or pages', () async {
    final temp = await Directory.systemTemp.createTemp('aw-manga-orphans-');
    addTearDown(() => temp.delete(recursive: true));
    final store = InMemoryLogicalDownloadStoreV2();
    final gateway = _Gateway();
    final ids = <DownloadLogicalId>[];
    for (var chapter = 1; chapter <= 2; chapter++) {
      final id = logicalDownloadIdForMangaChapter(
        mangaId: 'm1',
        chapterId: '$chapter',
      );
      ids.add(id);
      final dir = Directory('${temp.path}/$chapter');
      await dir.create();
      await File('${dir.path}/0001.webp').writeAsBytes(tinyMangaPng);
      await store.put(
        LogicalDownloadRecordV2(
          schemaVersion: kLogicalDownloadSchemaVersionV2,
          logicalId: id,
          mediaKind: DownloadMediaKind.mangaChapter,
          mediaId: 'm1',
          unitKey: '$chapter',
          variantKey: 'pages',
          generation: 3,
          taskId: taskIdForGeneration(id, 3),
          intent: DownloadUserIntent.active,
          destinationPath: dir.path,
          sourceDescriptor: <String, Object?>{
            'mangaUrl': 'manga://m1',
            'chapterId': '$chapter',
          },
          parallelChunks: 1,
          updatedAtMillis: chapter,
        ),
      );
    }
    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: _VideoResolver(),
      mangaChapterPageResolver: _MangaResolver(),
      maxConcurrentDownloads: () => 1,
    );
    addTearDown(manager.dispose);
    await manager.initialize();
    await manager.reconcileAdmission();
    expect(gateway.mangaSpecs, hasLength(1));
    final waiting = (await store.all()).singleWhere(
      (record) => record.awaitingAdmission,
    );
    expect(waiting.generation, 3);
    expect(waiting.taskId, taskIdForGeneration(waiting.logicalId, 3));
    expect(
      await File('${waiting.destinationPath}/0001.webp').readAsBytes(),
      tinyMangaPng,
    );
    expect(
      (await manager.resume(waiting.logicalId)).status,
      DownloadTransportStatus.queued,
    );
    expect(gateway.mangaSpecs, hasLength(1));

    final runningId = ids.singleWhere((id) => id != waiting.logicalId);
    await manager.pause(runningId);
    await manager.reconcileAdmission();
    expect(gateway.mangaSpecs, hasLength(2));
    expect(gateway.mangaSpecs.last.taskId, waiting.taskId);
    expect((await store.get(waiting.logicalId))?.generation, 3);
    expect(
      await File('${waiting.destinationPath}/0001.webp').readAsBytes(),
      tinyMangaPng,
    );
  });

  test('manga start resolves pages and never uses video parallelism', () async {
    final store = InMemoryLogicalDownloadStoreV2();
    final gateway = _Gateway();
    final videoResolver = _VideoResolver();
    final mangaResolver = _MangaResolver();
    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: videoResolver,
      mangaChapterPageResolver: mangaResolver,
    );
    final logicalId = logicalDownloadIdForMangaChapter(
      mangaId: 'm1',
      chapterId: '12.5',
    );

    await manager.start(
      DownloadStartRequestV2(
        logicalId: logicalId,
        mediaKind: DownloadMediaKind.mangaChapter,
        mediaId: 'm1',
        unitKey: '12.5',
        variantKey: 'pages',
        destinationPath: 'manga/m1/12.5',
        sourceDescriptor: const <String, Object?>{
          'providerId': 'animewitcher.native',
          'mangaUrl': 'https://animewitcher.com/manga/m1',
          'chapterId': '12.5',
        },
        allowPause: true,
        retries: 2,
        parallelChunks: 16,
      ),
    );

    expect(videoResolver.calls, 0);
    expect(mangaResolver.calls, 1);
    expect(gateway.mangaSpecs, hasLength(1));
    expect(gateway.videoSpecs, isEmpty);
    expect(gateway.mangaSpecs.single.pages, hasLength(2));
    expect(gateway.mangaSpecs.single.maxConcurrentPages, 16);

    final record = await store.get(logicalId);
    expect(record, isNotNull);
    expect(record!.parallelChunks, 16);
    expect(record.mediaKind, DownloadMediaKind.mangaChapter);
  });

  test(
    'multiple manga chapters keep configured page connection counts',
    () async {
      final store = InMemoryLogicalDownloadStoreV2();
      final gateway = _Gateway();
      final manager = DownloadManagerV2(
        store: store,
        gateway: gateway,
        sourceResolver: _VideoResolver(),
        mangaChapterPageResolver: _MangaResolver(),
        maxConcurrentDownloads: () => 5,
      );

      DownloadStartRequestV2 request(int index) {
        final mangaId = 'm$index';
        final chapterId = '$index';
        return DownloadStartRequestV2(
          logicalId: logicalDownloadIdForMangaChapter(
            mangaId: mangaId,
            chapterId: chapterId,
          ),
          mediaKind: DownloadMediaKind.mangaChapter,
          mediaId: mangaId,
          unitKey: chapterId,
          variantKey: 'pages',
          destinationPath: 'manga/$mangaId/$chapterId',
          sourceDescriptor: <String, Object?>{
            'providerId': 'animewitcher.native',
            'mangaUrl': 'manga://$mangaId',
            'chapterId': chapterId,
          },
          allowPause: true,
          retries: 2,
          parallelChunks: 16,
        );
      }

      final requests = <DownloadStartRequestV2>[
        for (var index = 1; index <= 5; index++) request(index),
      ];

      for (final item in requests) {
        final snapshot = await manager.start(item);
        expect(snapshot.status, DownloadTransportStatus.running);
      }

      expect(gateway.mangaSpecs, hasLength(5));
      expect(gateway.videoSpecs, isEmpty);

      for (final item in requests) {
        final record = await store.get(item.logicalId);
        expect(record, isNotNull);
        expect(record!.awaitingAdmission, isFalse);
        expect(record.parallelChunks, 16);
      }
    },
  );

  test('large chapters retain width 16 while logical task cap queues FIFO', () async {
    final temp = await Directory.systemTemp.createTemp('aw-manga-weighted-large-');
    addTearDown(() => temp.delete(recursive: true));
    final store = InMemoryLogicalDownloadStoreV2();
    final gateway = _Gateway();
    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: _VideoResolver(),
      mangaChapterPageResolver: _MangaResolver(pageCount: 20),
      maxConcurrentDownloads: () => 3,
    );
    addTearDown(manager.dispose);
    final requests = [
      for (var index = 1; index <= 6; index++) _capacityRequest(temp, index),
    ];
    for (var index = 0; index < requests.length; index++) {
      final snapshot = await manager.start(requests[index]);
      expect(snapshot.status, index < 3
          ? DownloadTransportStatus.running
          : DownloadTransportStatus.queued);
      final record = (await store.get(requests[index].logicalId))!;
      expect(record.parallelChunks, 16);
      expect(record.awaitingAdmission, index >= 3);
      expect(record.generation, 1);
      expect(record.taskId, snapshot.taskId);
    }
    // Three real page lists can each use width 16. Gopeed admission is
    // bounded by the configured logical task count, not a 32-body total.
    expect(gateway.mangaSpecs.map((spec) => spec.chapterId), ['1', '2', '3']);
    expect(gateway.mangaSpecs.every((spec) => spec.maxConcurrentPages == 16 &&
        spec.pages.length == 20), isTrue);
    expect(gateway.videoSpecs, isEmpty);

    for (var index = 0; index < 3; index++) {
      await manager.pause(requests[index].logicalId);
      await manager.reconcileAdmission();
      final admittedIndex = index + 3;
      expect(gateway.mangaSpecs.last.chapterId, '${admittedIndex + 1}');
      expect(gateway.mangaSpecs.length, admittedIndex + 1);
      expect(gateway.mangaSpecs.last.maxConcurrentPages, 16);
      expect(gateway.mangaSpecs.last.pages, hasLength(20));
      final admitted = (await store.get(requests[admittedIndex].logicalId))!;
      expect(admitted.generation, 1);
      expect(admitted.parallelChunks, 16);
      expect(admitted.awaitingAdmission, isFalse);
      expect(admitted.taskId, gateway.mangaSpecs.last.taskId);
      for (var waiting = admittedIndex + 1; waiting < requests.length; waiting++) {
        expect((await store.get(requests[waiting].logicalId))!.awaitingAdmission,
            isTrue);
      }
      expect(gateway.handles.values.where((handle) =>
          handle.current.status == DownloadTransportStatus.running), hasLength(3));
    }
    expect(gateway.mangaSpecs.map((spec) => spec.chapterId),
        ['1', '2', '3', '4', '5', '6']);
  });

  test('two fresh width 32 short chapters can occupy two logical slots', () async {
    final temp = await Directory.systemTemp.createTemp('aw-manga-weighted-unknown-');
    addTearDown(() => temp.delete(recursive: true));
    final store = InMemoryLogicalDownloadStoreV2();
    final gateway = _Gateway();
    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: _VideoResolver(),
      mangaChapterPageResolver: _MangaResolver(),
      maxConcurrentDownloads: () => 2,
    );
    addTearDown(manager.dispose);
    final first = _capacityRequest(temp, 1, width: 32);
    final second = _capacityRequest(temp, 2, width: 32);
    final third = _capacityRequest(temp, 3, width: 32);
    expect((await manager.start(first)).status, DownloadTransportStatus.running);
    expect((await manager.start(second)).status, DownloadTransportStatus.running);
    final waiting = await manager.start(third);
    expect(waiting.status, DownloadTransportStatus.queued);
    expect(gateway.mangaSpecs.map((spec) => spec.chapterId), ['1', '2']);
    expect(gateway.mangaSpecs.every((spec) => spec.maxConcurrentPages == 32 &&
        spec.pages.length == 2), isTrue);
    for (final request in [first, second, third]) {
      final record = (await store.get(request.logicalId))!;
      expect(record.parallelChunks, 32);
      expect(record.generation, 1);
      expect(record.awaitingAdmission, request == third);
    }
    await manager.pause(first.logicalId);
    await manager.reconcileAdmission();
    expect(gateway.mangaSpecs.map((spec) => spec.chapterId), ['1', '2', '3']);
    expect(gateway.mangaSpecs.last.maxConcurrentPages, 32);
    expect(gateway.mangaSpecs.last.pages, hasLength(2));
    final admitted = (await store.get(third.logicalId))!;
    expect(admitted.generation, 1);
    expect(admitted.awaitingAdmission, isFalse);
    expect(admitted.taskId, waiting.taskId);
    expect(gateway.mangaSpecs.last.taskId, waiting.taskId);
    expect(gateway.handles.values.where((handle) =>
        handle.current.status == DownloadTransportStatus.running), hasLength(2));
  });

  test('replacement respects reduced logical limit and resolved page list is frozen', () async {
    final temp = await Directory.systemTemp.createTemp('aw-manga-weighted-replace-');
    addTearDown(() => temp.delete(recursive: true));
    final store = InMemoryLogicalDownloadStoreV2();
    final gateway = _Gateway();
    final resolver = _MangaResolver();
    var limit = 2;
    final manager = DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: _VideoResolver(),
      mangaChapterPageResolver: resolver,
      maxConcurrentDownloads: () => limit,
    );
    addTearDown(manager.dispose);
    final first = _capacityRequest(temp, 1, width: 32);
    final second = _capacityRequest(temp, 2);
    expect((await manager.start(first)).status, DownloadTransportStatus.running);
    final firstId = (await store.get(first.logicalId))!.taskId;
    final firstHandle = gateway.handles[firstId]!;
    resolver.lastResolved!.add(const MangaPage(index: 2, imageUrl: 'https://cdn.test/2.webp'));
    expect(gateway.mangaSpecs.single.pages, hasLength(2));
    expect(gateway.mangaSpecs.single.maxConcurrentPages, 32);
    expect(() => gateway.mangaSpecs.single.pages.clear(), throwsUnsupportedError);
    expect((await manager.start(second)).status, DownloadTransportStatus.running);
    expect(gateway.mangaSpecs.map((spec) => spec.chapterId), ['1', '2']);
    // The second owner now fills the only logical slot, even while the
    // previous generation of the first chapter is being retired.
    limit = 1;
    resolver.pageCount = 32;
    expect((await manager.restart(first.logicalId)).status, DownloadTransportStatus.queued);
    final queued = (await store.get(first.logicalId))!;
    expect(queued.generation, 2);
    expect(queued.parallelChunks, 32);
    expect(queued.awaitingAdmission, isTrue);
    expect(queued.taskId, isNot(firstId));
    expect(queued.taskId, taskIdForGeneration(first.logicalId, 2));
    expect(firstHandle.current.status, DownloadTransportStatus.canceled);
    expect(gateway.handles.containsKey(firstId), isFalse);
    expect(gateway.mangaSpecs, hasLength(2));
    await manager.pause(second.logicalId);
    await manager.reconcileAdmission();
    expect(gateway.mangaSpecs.last.taskId, queued.taskId);
    expect(gateway.mangaSpecs.last.pages, hasLength(32));
    expect(gateway.mangaSpecs.last.maxConcurrentPages, 32);
    final replacement = (await store.get(first.logicalId))!;
    expect(replacement.generation, 2);
    expect(replacement.taskId, queued.taskId);
    expect(replacement.awaitingAdmission, isFalse);
    final third = _capacityRequest(temp, 3, width: 1);
    expect((await manager.start(third)).status, DownloadTransportStatus.queued);
    expect((await store.get(third.logicalId))!.awaitingAdmission, isTrue);
    expect(gateway.mangaSpecs, hasLength(3));
    expect(gateway.handles.values.where((handle) =>
        handle.current.status == DownloadTransportStatus.running), hasLength(1));
  });

  test('cold recovered owner occupies its logical slot and retains width', () async {
    final temp = await Directory.systemTemp.createTemp('aw-manga-weighted-recover-');
    addTearDown(() => temp.delete(recursive: true));
    final store = InMemoryLogicalDownloadStoreV2();
    final gateway = _Gateway();
    DownloadManagerV2 create() => DownloadManagerV2(
      store: store,
      gateway: gateway,
      sourceResolver: _VideoResolver(),
      mangaChapterPageResolver: _MangaResolver(),
      maxConcurrentDownloads: () => 2,
    );
    final firstManager = create();
    final first = _capacityRequest(temp, 1, width: 32);
    expect((await firstManager.start(first)).status, DownloadTransportStatus.running);
    final owner = (await store.get(first.logicalId))!.taskId;
    final ownerHandle = gateway.handles[owner]!;
    expect(gateway.mangaSpecs.single.maxConcurrentPages, 32);
    await firstManager.dispose();

    final restored = create();
    addTearDown(restored.dispose);
    await restored.initialize();
    final retained = (await store.get(first.logicalId))!;
    expect(retained.taskId, owner);
    expect(retained.generation, 1);
    expect(retained.parallelChunks, 32);
    expect(retained.awaitingAdmission, isFalse);
    expect(gateway.handles[owner], same(ownerHandle));
    expect(ownerHandle.current.status, DownloadTransportStatus.running);
    final second = _capacityRequest(temp, 2, width: 1);
    final third = _capacityRequest(temp, 3, width: 1);
    expect((await restored.start(second)).status, DownloadTransportStatus.running);
    final secondRecord = (await store.get(second.logicalId))!;
    expect(secondRecord.generation, 1);
    expect(secondRecord.parallelChunks, 1);
    expect(secondRecord.awaitingAdmission, isFalse);
    final waiting = await restored.start(third);
    expect(waiting.status, DownloadTransportStatus.queued);
    expect((await store.get(third.logicalId))!.awaitingAdmission, isTrue);
    expect(gateway.mangaSpecs.map((spec) => spec.chapterId), ['1', '2']);
    expect(gateway.mangaSpecs.last.maxConcurrentPages, 1);
    expect(gateway.mangaSpecs.last.taskId, secondRecord.taskId);
    expect((await store.get(first.logicalId))!.taskId, owner);
    await restored.pause(first.logicalId);
    await restored.reconcileAdmission();
    expect(gateway.mangaSpecs.map((spec) => spec.chapterId), ['1', '2', '3']);
    expect(gateway.mangaSpecs.last.maxConcurrentPages, 1);
    expect(gateway.mangaSpecs.last.taskId, waiting.taskId);
    final admitted = (await store.get(third.logicalId))!;
    expect(admitted.generation, 1);
    expect(admitted.awaitingAdmission, isFalse);
    expect(admitted.taskId, waiting.taskId);
    expect((await store.get(first.logicalId))!.taskId, owner);
    expect(ownerHandle.current.status, DownloadTransportStatus.paused);
    expect(gateway.handles.values.where((handle) =>
        handle.current.status == DownloadTransportStatus.running), hasLength(2));
  });

  test(
    'paused manga relaunch resumes the same generation from manifest',
    () async {
      final temp = await Directory.systemTemp.createTemp('aw_manga_paused_');
      addTearDown(() => temp.delete(recursive: true));

      final store = InMemoryLogicalDownloadStoreV2();
      final gateway = _Gateway();
      final logicalId = logicalDownloadIdForMangaChapter(
        mangaId: 'm1',
        chapterId: '12.5',
      );
      final taskId = taskIdForGeneration(logicalId, 3);
      await store.put(
        LogicalDownloadRecordV2(
          schemaVersion: kLogicalDownloadSchemaVersionV2,
          logicalId: logicalId,
          mediaKind: DownloadMediaKind.mangaChapter,
          mediaId: 'm1',
          unitKey: '12.5',
          variantKey: 'pages',
          generation: 3,
          taskId: taskId,
          intent: DownloadUserIntent.paused,
          destinationPath: temp.path,
          sourceDescriptor: const <String, Object?>{
            'providerId': 'animewitcher.native',
            'mangaUrl': 'manga://m1',
            'mangaId': 'm1',
            'chapterId': '12.5',
            'chapterUrl': 'chapter://12.5',
            'chapterName': 'Chapter 12.5',
          },
          parallelChunks: 1,
          updatedAtMillis: 1,
        ),
      );

      final manager = DownloadManagerV2(
        store: store,
        gateway: gateway,
        sourceResolver: _VideoResolver(),
        mangaChapterPageResolver: _MangaResolver(),
      );
      await manager.initialize();
      final snapshot = await manager.resume(logicalId);

      expect(snapshot.taskId, taskId);
      expect(gateway.mangaSpecs.single.taskId, taskId);
      final record = await store.get(logicalId);
      expect(record?.generation, 3);
      expect(record?.intent, DownloadUserIntent.active);
    },
  );

  test(
    'active manga relaunch keeps generation instead of duplicating writer',
    () async {
      final temp = await Directory.systemTemp.createTemp('aw_manga_active_');
      addTearDown(() => temp.delete(recursive: true));

      final store = InMemoryLogicalDownloadStoreV2();
      final gateway = _Gateway();
      final logicalId = logicalDownloadIdForMangaChapter(
        mangaId: 'm2',
        chapterId: '7',
      );
      final taskId = taskIdForGeneration(logicalId, 4);
      await store.put(
        LogicalDownloadRecordV2(
          schemaVersion: kLogicalDownloadSchemaVersionV2,
          logicalId: logicalId,
          mediaKind: DownloadMediaKind.mangaChapter,
          mediaId: 'm2',
          unitKey: '7',
          variantKey: 'pages',
          generation: 4,
          taskId: taskId,
          intent: DownloadUserIntent.active,
          destinationPath: temp.path,
          sourceDescriptor: const <String, Object?>{
            'providerId': 'animewitcher.native',
            'mangaUrl': 'manga://m2',
            'mangaId': 'm2',
            'chapterId': '7',
            'chapterUrl': 'chapter://7',
            'chapterName': 'Chapter 7',
          },
          parallelChunks: 1,
          updatedAtMillis: 1,
        ),
      );

      final manager = DownloadManagerV2(
        store: store,
        gateway: gateway,
        sourceResolver: _VideoResolver(),
        mangaChapterPageResolver: _MangaResolver(),
      );
      await manager.initialize();

      expect(gateway.mangaSpecs.single.taskId, taskId);
      final record = await store.get(logicalId);
      expect(record?.generation, 4);
    },
  );

  test('video start preserves requested parallel width', () async {
    final gateway = _Gateway();
    final manager = DownloadManagerV2(
      store: InMemoryLogicalDownloadStoreV2(),
      gateway: gateway,
      sourceResolver: _VideoResolver(),
      mangaChapterPageResolver: _MangaResolver(),
    );
    final logicalId = logicalDownloadIdFor(
      animeId: 'a1',
      episodeKey: '1',
      variantKey: 'sub',
    );

    await manager.start(
      DownloadStartRequestV2(
        logicalId: logicalId,
        mediaId: 'a1',
        unitKey: '1',
        variantKey: 'sub',
        destinationPath: 'downloads/a1/1.mp4',
        sourceDescriptor: const <String, Object?>{'providerId': 'p'},
        allowPause: true,
        retries: 2,
        parallelChunks: 8,
      ),
    );

    expect(gateway.videoSpecs, hasLength(1));
    expect(gateway.videoSpecs.single.parallelChunks, 8);
    expect(gateway.mangaSpecs, isEmpty);
  });

  test(
    'queued chapters are promoted in enqueue order after a pause and resume',
    () async {
      final temp = await Directory.systemTemp.createTemp('aw-manga-fifo-');
      addTearDown(() => temp.delete(recursive: true));
      final gateway = _Gateway();
      final store = InMemoryLogicalDownloadStoreV2();
      final manager = DownloadManagerV2(
        store: store,
        gateway: gateway,
        sourceResolver: _VideoResolver(),
        mangaChapterPageResolver: _MangaResolver(),
        maxConcurrentDownloads: () => 1,
      );
      addTearDown(manager.dispose);

      DownloadStartRequestV2 chapter(String id) => DownloadStartRequestV2(
        logicalId: logicalDownloadIdForMangaChapter(
          mangaId: 'm1',
          chapterId: id,
        ),
        mediaKind: DownloadMediaKind.mangaChapter,
        mediaId: 'm1',
        unitKey: id,
        variantKey: 'pages',
        destinationPath: '${temp.path}/chapter-$id',
        sourceDescriptor: const <String, Object?>{},
        allowPause: true,
        retries: 1,
        parallelChunks: 1,
      );

      final first = chapter('1');
      final second = chapter('2');
      final third = chapter('3');
      await manager.start(first);
      await manager.start(second);
      await manager.start(third);
      expect(gateway.mangaSpecs, hasLength(1));

      await manager.pause(second.logicalId);
      final resumed = await manager.resume(second.logicalId);
      expect(resumed.status, DownloadTransportStatus.queued);

      await manager.cancel(first.logicalId);
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (gateway.mangaSpecs.length < 2 &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(gateway.mangaSpecs, hasLength(2));
      expect(
        gateway.mangaSpecs.last.taskId,
        (await store.get(second.logicalId))!.taskId,
      );
      expect((await store.get(third.logicalId))!.awaitingAdmission, isTrue);
    },
  );
}

DownloadStartRequestV2 _capacityRequest(
  Directory directory,
  int index, {
  int width = 16,
}) => DownloadStartRequestV2(
  logicalId: logicalDownloadIdForMangaChapter(
    mangaId: 'manga-capacity',
    chapterId: '$index',
  ),
  mediaKind: DownloadMediaKind.mangaChapter,
  mediaId: 'manga-capacity',
  unitKey: '$index',
  variantKey: 'pages',
  destinationPath: '${directory.path}/chapter-$index',
  sourceDescriptor: const <String, Object?>{},
  allowPause: true,
  retries: 1,
  parallelChunks: width,
);

final class _MangaResolver implements MangaChapterPageResolverV2 {
  _MangaResolver({this.pageCount = 2});
  int pageCount;
  int calls = 0;
  List<MangaPage>? lastResolved;

  @override
  Future<List<MangaPage>> resolve(Map<String, Object?> descriptor) async {
    calls++;
    return lastResolved = [
      for (var i = 0; i < pageCount; i++)
        MangaPage(index: i, imageUrl: 'https://cdn.test/$i.webp'),
    ];
  }
}

final class _VideoResolver implements DownloadSourceResolverV2 {
  int calls = 0;

  @override
  Future<ResolvedDownloadSourceV2> resolve(
    Map<String, Object?> descriptor,
  ) async {
    calls++;
    return const ResolvedDownloadSourceV2(url: 'https://cdn.test/video.mp4');
  }
}

final class _Gateway
    implements BackgroundDownloaderGateway, MangaChapterGatewayV2 {
  final List<DownloadTaskSpecV2> videoSpecs = <DownloadTaskSpecV2>[];
  final List<MangaChapterTransportSpecV2> mangaSpecs =
      <MangaChapterTransportSpecV2>[];
  final Map<String, _Handle> handles = <String, _Handle>{};

  @override
  Future<void> initialize() async {}

  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) async {
    videoSpecs.add(spec);
    return handles.putIfAbsent(spec.taskId, () => _Handle(spec.taskId));
  }

  @override
  Future<MangaChapterTransportHandleV2?> attachMangaChapterOwnershipV2(
    String parentTaskId, {
    required int configuredConnections,
  }) async => null;

  @override
  Future<DownloadTransportHandle> startMangaChapter(
    MangaChapterTransportSpecV2 spec,
  ) async {
    mangaSpecs.add(spec);
    return handles.putIfAbsent(spec.taskId, () => _Handle(spec.taskId));
  }

  @override
  Future<DownloadTransportHandle?> attach(String taskId) async =>
      handles[taskId];

  @override
  Future<List<DownloadTransportHandle>> rehydrate() async =>
      handles.values.toList(growable: false);

  @override
  Future<void> removeTracking(String taskId) async {
    handles.remove(taskId);
  }
}

final class _Handle implements DownloadTransportHandle {
  _Handle(this.taskId)
    : _current = DownloadTransportSnapshot(
        taskId: taskId,
        status: DownloadTransportStatus.running,
        progress: 0,
      );

  @override
  final String taskId;
  final StreamController<DownloadTransportSnapshot> _controller =
      StreamController<DownloadTransportSnapshot>.broadcast();
  DownloadTransportSnapshot _current;

  @override
  DownloadTransportSnapshot get current => _current;

  @override
  Stream<DownloadTransportSnapshot> get snapshots => _controller.stream;

  void _emit(DownloadTransportStatus status) {
    _current = DownloadTransportSnapshot(
      taskId: taskId,
      status: status,
      progress: 0,
    );
    _controller.add(_current);
  }

  @override
  Future<bool> pause() async {
    _emit(DownloadTransportStatus.paused);
    return true;
  }

  @override
  Future<bool> resume() async {
    _emit(DownloadTransportStatus.running);
    return true;
  }

  @override
  Future<bool> cancel() async {
    _emit(DownloadTransportStatus.canceled);
    return true;
  }
}
