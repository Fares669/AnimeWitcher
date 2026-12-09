import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/manga_chapter_manifest_v2.dart';
import 'package:animewitcher/core/services/download_v2/manga_chapter_transport_v2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../../support/manga_image_fixtures.dart';

void main() {
  test('fresh chapter writes one durable empty manifest; resumed chapter still rewrites', () async {
    final directory = await Directory.systemTemp.createTemp('aw-fresh-manga-checkpoint-');
    addTearDown(() => directory.delete(recursive: true));
    final io = _DelayedManifestPublicationIO(
      p.join(directory.path, '${MangaChapterManifestV2.fileName}.tmp'),
    );
    final starter = _FakePageStarter();
    const pages = [MangaPage(index: 0, imageUrl: 'http://127.0.0.1/first.png')];
    final spec = MangaChapterTransportSpecV2(
      taskId: 'fresh',
      mangaId: 'manga',
      chapterId: 'chapter',
      destinationDirectory: directory.path,
      retries: 1,
      maxConcurrentPages: 1,
      pages: pages,
    );
    await IOOverrides.runWithIOOverrides(() async {
      final first = await MangaChapterTransportV2(startPage: starter.start).start(spec);
      await starter.waitUntilStarted(0);
      expect(io.publicationCount, 1);
      expect(io.flushedWrites, 1);
      final original = await File(
        p.join(directory.path, MangaChapterManifestV2.fileName),
      ).readAsString();
      final manifest = MangaChapterManifestV2.fromJson(jsonDecode(original))!;
      expect(manifest.completedIndexes, isEmpty);
      expect(manifest.isComplete, isFalse);
      await first.dispose();

      final second = await MangaChapterTransportV2(startPage: starter.start).start(spec);
      expect(io.publicationCount, 2);
      expect(io.flushedWrites, 2);
      expect(await File(
        p.join(directory.path, MangaChapterManifestV2.fileName),
      ).readAsString(), original);
      await second.dispose();
    }, io);
    if (const bool.fromEnvironment('AW_LANE_BENCH')) {
      // ignore: avoid_print
      print('0405 actual fresh manga startup flushed checkpoint writes and renames 2 -> 1; resumed remains 1');
    }
  });

  test('completion still resolves the current page URL if a source changes while queued', () async {
    final directory = await Directory.systemTemp.createTemp('aw-change-page-suffix-');
    addTearDown(() => directory.delete(recursive: true));
    final starter = _FakePageStarter();
    final pages = [const MangaPage(index: 0, imageUrl: 'http://127.0.0.1/old.png')];
    final handle = await MangaChapterTransportV2(startPage: starter.start).start(
      MangaChapterTransportSpecV2(
        taskId: 'changing-page',
        mangaId: 'manga',
        chapterId: 'chapter',
        destinationDirectory: directory.path,
        retries: 1,
        maxConcurrentPages: 1,
        pages: pages,
      ),
    );
    addTearDown(handle.dispose);
    await starter.waitUntilStarted(0);
    expect(starter.startedTasks.single.destinationPath, endsWith('0001.png'));
    pages[0] = const MangaPage(index: 0, imageUrl: 'http://127.0.0.1/new.jpeg');
    final replacement = File(p.join(directory.path, '0001.jpeg'));
    await replacement.writeAsBytes(tinyMangaJpeg);
    starter.handles[0]!.complete();
    await _waitForStatus(handle, DownloadTransportStatus.complete);
    final manifest = (await MangaChapterManifestV2.readFrom(directory))!;
    expect(manifest.pageDigests[0], await MangaChapterManifestV2.pageDigest(replacement));
    expect(await File(starter.startedTasks.single.destinationPath).exists(), isFalse);
  });

  test('startAllPagesImmediately still honors a page limit below the page count', () async {
    final temp = await Directory.systemTemp.createTemp('aw-manga-start-all-');
    addTearDown(() => temp.delete(recursive: true));
    final starter = _FakePageStarter();
    final handle = await MangaChapterTransportV2(
      startPage: starter.start,
      startAllPagesImmediately: true,
    ).start(
      MangaChapterTransportSpecV2(
        taskId: 'start-all', mangaId: 'm1', chapterId: 'c1',
        destinationDirectory: temp.path, retries: 1, maxConcurrentPages: 2,
        pages: const [
          MangaPage(index: 0, imageUrl: 'https://cdn.test/0.png'),
          MangaPage(index: 1, imageUrl: 'https://cdn.test/1.png'),
          MangaPage(index: 2, imageUrl: 'https://cdn.test/2.png'),
          MangaPage(index: 3, imageUrl: 'https://cdn.test/3.png'),
          MangaPage(index: 4, imageUrl: 'https://cdn.test/4.png'),
        ],
      ),
    );
    addTearDown(handle.dispose);
    // The configured limit is 2: handing all five pages to the session at
    // once is what silently ignored the user's per-manga connection limit
    // on device. Only the limit's worth of pages may be in flight.
    await starter.waitUntilStarted(1);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(starter.startedPageIndexes, <int>[0, 1]);
    await starter.complete(0);
    await starter.waitUntilStarted(2);
    expect(starter.startedPageIndexes, <int>[0, 1, 2]);
    await starter.complete(1);
    await starter.waitUntilStarted(3);
    await starter.complete(2);
    await starter.waitUntilStarted(4);
    await starter.complete(3);
    await starter.complete(4);
    await _waitForStatus(handle, DownloadTransportStatus.complete);
    expect(starter.startedPageIndexes, <int>[0, 1, 2, 3, 4]);
    expect(starter.maxActive, 2);
  });

  test('startAllPagesImmediately hands every page over at once when the limit covers them', () async {
    final temp = await Directory.systemTemp.createTemp('aw-manga-start-all-');
    addTearDown(() => temp.delete(recursive: true));
    final starter = _FakePageStarter();
    final handle = await MangaChapterTransportV2(
      startPage: starter.start,
      startAllPagesImmediately: true,
    ).start(
      MangaChapterTransportSpecV2(
        taskId: 'start-all', mangaId: 'm1', chapterId: 'c1',
        destinationDirectory: temp.path, retries: 1, maxConcurrentPages: 16,
        pages: const [
          MangaPage(index: 0, imageUrl: 'https://cdn.test/0.png'),
          MangaPage(index: 1, imageUrl: 'https://cdn.test/1.png'),
          MangaPage(index: 2, imageUrl: 'https://cdn.test/2.png'),
          MangaPage(index: 3, imageUrl: 'https://cdn.test/3.png'),
          MangaPage(index: 4, imageUrl: 'https://cdn.test/4.png'),
        ],
      ),
    );
    addTearDown(handle.dispose);
    await starter.waitUntilStarted(4);
    expect(starter.startedPageIndexes, <int>[0, 1, 2, 3, 4]);
    for (var index = 0; index < 5; index++) {
      await starter.complete(index);
    }
    await _waitForStatus(handle, DownloadTransportStatus.complete);
  });

  test('page progress ripples are coalesced while real changes land at once', () async {
    final temp = await Directory.systemTemp.createTemp('aw-manga-throttle-');
    addTearDown(() => temp.delete(recursive: true));
    final starter = _FakePageStarter();
    final handle = await MangaChapterTransportV2(startPage: starter.start).start(
      MangaChapterTransportSpecV2(
        taskId: 'throttle', mangaId: 'm1', chapterId: 'c1',
        destinationDirectory: temp.path, retries: 1,
        pages: const [
          MangaPage(index: 0, imageUrl: 'https://cdn.test/0.png'),
          MangaPage(index: 1, imageUrl: 'https://cdn.test/1.png'),
        ],
      ),
    );
    addTearDown(handle.dispose);
    await starter.waitUntilStarted(1);
    final emitted = <DownloadTransportSnapshot>[];
    final sub = handle.snapshots.listen(emitted.add);
    addTearDown(sub.cancel);
    // Let the page-start aggregates settle out of the sample (the
    // coalescing window is a second, matching the episode cadence).
    await Future<void>.delayed(const Duration(milliseconds: 1150));
    emitted.clear();

    Future<void> untilEmitted(int count) async {
      for (var attempt = 0; attempt < 300 && emitted.length < count; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(emitted, hasLength(count));
    }

    final page = starter.handles[0]!;
    page.setSpeed(1);
    await untilEmitted(1);
    expect(emitted.single.networkSpeedMBps, -1);

    // A burst of callbacks nudging the rate by a tenth is a ripple: nothing
    // is republished inside the coalescing window.
    for (var i = 0; i < 20; i++) {
      page.setSpeed(1.1);
    }
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(emitted, hasLength(1));

    // The trailing emission is a chapter checkpoint, not another image speed.
    await untilEmitted(2);
    expect(emitted.last.networkSpeedMBps, -1);

    // Even large single-image speed changes must not redraw the whole list.
    emitted.clear();
    page.setSpeed(2);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(emitted, isEmpty);
    await untilEmitted(1);
    expect(emitted.single.networkSpeedMBps, -1);

    await starter.complete(0);
    await starter.complete(1);
    await _waitForStatus(handle, DownloadTransportStatus.complete);
  });

  test(
    'steady manga page callbacks skip child scans but keep the latest progress',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'aw-manga-steady-progress-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final starter = _FakePageStarter();
      const width = 16;
      final handle = await MangaChapterTransportV2(startPage: starter.start).start(
        MangaChapterTransportSpecV2(
          taskId: 'steady-progress',
          mangaId: 'm1',
          chapterId: 'c1',
          destinationDirectory: temp.path,
          retries: 1,
          maxConcurrentPages: width,
          pages: List<MangaPage>.generate(
            width,
            (index) =>
                MangaPage(index: index, imageUrl: 'https://cdn.test/$index.png'),
          ),
        ),
      );
      addTearDown(handle.dispose);
      await starter.waitUntilStarted(width - 1);
      await Future<void>.delayed(Duration.zero);
      expect(handle.current.activeConnections, width);

      int currentReads() => starter.handles.values.fold(
        0,
        (sum, page) => sum + page.currentReads,
      );

      final before = currentReads();
      final trailing = handle.snapshots.firstWhere(
        (snapshot) => snapshot.transferredBytes == width * 640,
      );
      for (var tick = 1; tick <= 64; tick++) {
        for (var index = 0; index < width; index++) {
          starter.handles[index]!.setProgress(
            tick / 100,
            timeRemaining: Duration(seconds: index + tick),
          );
        }
      }
      await Future<void>.delayed(Duration.zero);
      expect(currentReads() - before, 0);
      expect(handle.current.transferredBytes, 0);
      final sample = await trailing.timeout(const Duration(seconds: 3));
      expect(sample.activeConnections, width);
      expect(sample.completedPages, 0);
      expect(sample.timeRemaining, const Duration(seconds: 79));

      // A real change of connection state is never delayed by the byte timer.
      starter.handles[width - 1]!.setHeldSpeed(1);
      await Future<void>.delayed(Duration.zero);
      expect(handle.current.activeConnections, width - 1);
      starter.handles[width - 1]!.setProgress(0.7);
      await Future<void>.delayed(Duration.zero);
      expect(handle.current.activeConnections, width);
      expect(handle.current.transferredBytes, (width - 1) * 640 + 700);

      expect(await handle.pause(), isTrue);
      expect(handle.current.status, DownloadTransportStatus.paused);
      expect(handle.current.activeConnections, 0);
      expect(await handle.resume(), isTrue);
      await _waitForStatus(handle, DownloadTransportStatus.running);
      expect(handle.current.activeConnections, width);
      expect(await handle.cancel(), isTrue);
      await _waitForStatus(handle, DownloadTransportStatus.canceled);
      expect(handle.current.activeConnections, 0);
    },
  );

  test('held manga pages show zero speed when every network connection has stopped', () async {
    final temp = await Directory.systemTemp.createTemp('aw-manga-no-stale-speed-');
    addTearDown(() => temp.delete(recursive: true));
    final starter = _FakePageStarter();
    final handle = await MangaChapterTransportV2(startPage: starter.start).start(
      MangaChapterTransportSpecV2(
        taskId: 'interrupted', mangaId: 'm1', chapterId: 'c1',
        destinationDirectory: temp.path, retries: 1, maxConcurrentPages: 1,
        pages: const [MangaPage(index: 0, imageUrl: 'https://cdn.test/0.png')],
      ),
    );
    addTearDown(handle.dispose);
    await starter.waitUntilStarted(0);
    starter.handles[0]!.setSpeed(1.1);
    await Future<void>.delayed(Duration.zero);
    expect(handle.current.networkSpeedMBps, -1,
        reason: 'the parent exposes bytes, not speed of an individual image');
    starter.handles[0]!.setHeldSpeed(1.1);
    await Future<void>.delayed(Duration.zero);
    expect(handle.current.activeConnections, 0);
    expect(handle.current.networkSpeedMBps, 0);
  });

  test('chapter exposes cumulative received image bytes for global speed sampling', () async {
    final temp = await Directory.systemTemp.createTemp('aw-manga-bandwidth-');
    addTearDown(() => temp.delete(recursive: true));
    final starter = _FakePageStarter();
    final handle = await MangaChapterTransportV2(startPage: starter.start).start(
      MangaChapterTransportSpecV2(
        taskId: 'bandwidth', mangaId: 'm1', chapterId: 'c1',
        destinationDirectory: temp.path, retries: 1, maxConcurrentPages: 1,
        pages: const [
          MangaPage(index: 0, imageUrl: 'https://cdn.test/0.png'),
          MangaPage(index: 1, imageUrl: 'https://cdn.test/1.png'),
        ],
      ),
    );
    addTearDown(handle.dispose);
    await starter.waitUntilStarted(0);
    expect(handle.current.transferredBytes, 0);
    starter.handles[0]!.setProgress(0.2);
    // Ordinary page progress is intentionally coalesced into a 1s aggregate.
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(handle.current.transferredBytes, greaterThan(0));
    final before = handle.current.transferredBytes!;
    await starter.complete(0);
    await starter.waitUntilStarted(1);
    expect(handle.current.transferredBytes, greaterThanOrEqualTo(before),
        reason: 'completing a page must not reset session received bytes');
  });

  test('manga progress counts validated whole pages and ignores child bytes', () async {
    final temp = await Directory.systemTemp.createTemp('aw-manga-page-progress-');
    addTearDown(() => temp.delete(recursive: true));
    final starter = _FakePageStarter();
    final handle = await MangaChapterTransportV2(startPage: starter.start).start(
      MangaChapterTransportSpecV2(
        taskId: 'page-progress', mangaId: 'm1', chapterId: 'c1',
        destinationDirectory: temp.path, retries: 1, maxConcurrentPages: 2,
        pages: const [
          MangaPage(index: 0, imageUrl: 'https://cdn.test/0.png'),
          MangaPage(index: 1, imageUrl: 'https://cdn.test/1.png'),
        ],
      ),
    );
    addTearDown(handle.dispose);
    await starter.waitUntilStarted(1);
    starter.handles[0]!.setProgress(.9);
    starter.handles[1]!.setProgress(.8);
    await Future<void>.delayed(Duration.zero);
    expect(handle.current.progress, 0,
      reason: 'partial page bytes do not count as completed pages');
    await starter.complete(0);
    await _waitUntilManifestContains(temp, 0);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(handle.current.progress, .5);
    expect(handle.current.completedPages, 1);
    expect(handle.current.totalPages, 2);
    await starter.complete(1);
    await _waitForStatus(handle, DownloadTransportStatus.complete);
    expect(handle.current.progress, 1);
  });

  for (final symlink in ['title', 'manifest']) {
    test('stored chapter destination refuses a $symlink symlink before writing', () async {
      if (Platform.isWindows) return;
      final root = await Directory.systemTemp.createTemp('aw-manga-linked-owner-');
      addTearDown(() => root.delete(recursive: true));
      final outside = Directory(p.join(root.path, 'outside'));
      await outside.create();
      final title = Directory(p.join(root.path, 'manga', 'Example'));
      if (symlink == 'title') {
        await title.parent.create();
        await Link(title.path).create(outside.path);
      }
      final chapter = Directory(p.join(title.path, 'Chapter'));
      await chapter.create(recursive: true);
      final manifestDirectory = symlink == 'manifest' ? outside : chapter;
      await MangaChapterManifestV2(version: 1, mangaId: 'm1', chapterId: 'c1',
        pageCount: 1, completedIndexes: {}, isComplete: false).writeTo(manifestDirectory);
      if (symlink == 'manifest') {
        await Link(p.join(chapter.path, 'manifest.json')).create(p.join(outside.path, 'manifest.json'));
      }
      final starter = _FakePageStarter();
      await expectLater(MangaChapterTransportV2(startPage: starter.start).start(
        MangaChapterTransportSpecV2(taskId: 'linked-owner', mangaId: 'm1', chapterId: 'c1',
          destinationDirectory: chapter.path, pages: const [MangaPage(index: 0, imageUrl: 'https://cdn.test/0.webp')], retries: 1),
      ), throwsStateError);
      expect(starter.startedPageIndexes, isEmpty);
      expect((await MangaChapterManifestV2.readFrom(manifestDirectory))!.completedIndexes, isEmpty);
    });
  }

  for (final foreignManifest in [false, true]) {
    test('transport refuses ${foreignManifest ? 'foreign' : 'unowned'} content arriving after planning', () async {
      final temp = await Directory.systemTemp.createTemp('aw-manga-write-boundary-');
      addTearDown(() => temp.delete(recursive: true));
      final page = File(p.join(temp.path, '0001.webp'));
      await page.writeAsBytes(tinyMangaPng);
      if (foreignManifest) {
        await MangaChapterManifestV2(version: 1, mangaId: 'other', chapterId: 'other',
          pageCount: 1, completedIndexes: {0}, isComplete: true).writeTo(temp);
      }
      final starter = _FakePageStarter();
      MangaChapterTransportHandleV2? handle;
      try {
        await expectLater(() async {
          handle = await MangaChapterTransportV2(startPage: starter.start).start(
            MangaChapterTransportSpecV2(taskId: 'write-boundary', mangaId: 'm1', chapterId: 'c1',
              destinationDirectory: temp.path, pages: const [MangaPage(index: 0, imageUrl: 'https://cdn.test/0.webp')], retries: 1),
          );
        }, throwsStateError);
        expect(starter.startedPageIndexes, isEmpty);
        expect(await page.readAsBytes(), tinyMangaPng);
        final manifest = await MangaChapterManifestV2.readFrom(temp);
        expect(manifest?.mangaId, foreignManifest ? 'other' : null);
      } finally {
        await handle?.cancel();
        await handle?.dispose();
      }
    });
  }

  test('dispose joins an issued manifest publication before chapter reconstruction', () async {
    final temp = await Directory.systemTemp.createTemp('aw-manga-dispose-publication-');
    addTearDown(() => temp.delete(recursive: true));
    final io = _DelayedManifestPublicationIO(
      p.join(temp.path, '${MangaChapterManifestV2.fileName}.tmp'),
    );
    await IOOverrides.runWithIOOverrides(() async {
      final starter = _FakePageStarter();
      final handle = await MangaChapterTransportV2(startPage: starter.start).start(
        MangaChapterTransportSpecV2(
          taskId: 'dispose-publication', mangaId: 'm1', chapterId: 'c1',
          destinationDirectory: temp.path, retries: 1,
          pages: const [MangaPage(index: 0, imageUrl: 'https://cdn.test/0.png')],
        ),
      );
      await starter.waitUntilStarted(0);
      io.delayNextPublication = true;
      await starter.complete(0);
      await io.entered.future.timeout(const Duration(seconds: 2));
      await handle.pause();
      expect(handle.current.progress, 0,
        reason: 'manifest publication has not succeeded yet');
      expect(handle.current.completedPages, 0);
      expect(handle.current.totalPages, 1);
      var disposed = false;
      final disposal = handle.dispose().whenComplete(() => disposed = true);
      await Future<void>.delayed(Duration.zero);
      try {
        expect(disposed, isFalse, reason: 'an issued old checkpoint must settle before disposal completes');
      } finally {
        io.release.complete();
        await io.published.future;
        await disposal;
      }
      final checkpoint = (await MangaChapterManifestV2.readFrom(temp))!;
      expect(checkpoint.completedIndexes, const {0});
      expect(checkpoint.isComplete, isTrue);
      final reopenedStarter = _FakePageStarter();
      final reopened = await MangaChapterTransportV2(startPage: reopenedStarter.start).start(
        MangaChapterTransportSpecV2(
          taskId: 'dispose-reconstructed', mangaId: 'm1', chapterId: 'c1',
          destinationDirectory: temp.path, retries: 1,
          pages: const [
            MangaPage(index: 0, imageUrl: 'https://cdn.test/0.png'),
            MangaPage(index: 1, imageUrl: 'https://cdn.test/1.png'),
          ],
        ),
      );
      await reopenedStarter.waitUntilStarted(1);
      await reopened.cancel();
      await reopened.dispose();
      final fresh = (await MangaChapterManifestV2.readFrom(temp))!;
      expect(fresh.pageCount, 2);
      expect(fresh.completedIndexes, isEmpty);
      expect(fresh.pageDigests, isEmpty);
      expect(await File(p.join(temp.path, '0001.png')).readAsBytes(), tinyMangaPng);
    }, io);
  });

  test(
    'completion updates connection count before checkpoint publication',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'aw-manga-progress-slot-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final io = _DelayedManifestPublicationIO(
        p.join(temp.path, '${MangaChapterManifestV2.fileName}.tmp'),
      );
      await IOOverrides.runWithIOOverrides(() async {
        final starter = _FakePageStarter();
        final handle = await MangaChapterTransportV2(
          startPage: starter.start,
        ).start(
          MangaChapterTransportSpecV2(
            taskId: 'progress-slot',
            mangaId: 'm1',
            chapterId: 'c1',
            destinationDirectory: temp.path,
            retries: 1,
            maxConcurrentPages: 2,
            pages: const [
              MangaPage(index: 0, imageUrl: 'https://cdn.test/0.png'),
              MangaPage(index: 1, imageUrl: 'https://cdn.test/1.png'),
            ],
          ),
        );
        try {
          await starter.waitUntilStarted(1);
          await Future<void>.delayed(Duration.zero);
          expect(handle.current.activeConnections, 2);
          io.delayNextPublication = true;
          await starter.complete(0);
          await io.entered.future.timeout(const Duration(seconds: 2));

          starter.handles[1]!.setProgress(0.5);
          await Future<void>.delayed(Duration.zero);
          expect(handle.current.activeConnections, 1);
          expect(handle.current.completedPages, 0);
          io.release.complete();
          await io.published.future;
          await starter.complete(1);
          await _waitForStatus(handle, DownloadTransportStatus.complete);
        } finally {
          if (!io.release.isCompleted) io.release.complete();
          await handle.dispose();
        }
      }, io);
    },
  );

  test('fresh extensionless real image completes and records its digest', () async {
    final temp = await Directory.systemTemp.createTemp('aw-extensionless-page-');
    addTearDown(() => temp.delete(recursive: true));
    final starter = _FakePageStarter();
    final handle = await MangaChapterTransportV2(startPage: starter.start).start(
      MangaChapterTransportSpecV2(
        taskId: 'extensionless', mangaId: 'm1', chapterId: 'c1',
        destinationDirectory: temp.path,
        pages: const <MangaPage>[MangaPage(index: 0, imageUrl: 'https://cdn.test/page?token=1')],
        retries: 1,
      ),
    );
    await starter.waitUntilStarted(0);
    await starter.complete(0, bytes: tinyMangaJpeg);
    await _waitForStatus(handle, DownloadTransportStatus.complete);
    final page = File(p.join(temp.path, '0001.img'));
    final manifest = (await MangaChapterManifestV2.readFrom(temp))!;
    expect(manifest.isComplete, isTrue);
    expect(manifest.completedIndexes, <int>{0});
    expect(manifest.pageDigests[0], await MangaChapterManifestV2.pageDigest(page));
    expect(await manifest.isPageValid(0, page), isTrue);
  });

  test('HTTP-200 HTML body never completes and valid siblings survive source renewal', () async {
    final temp = await Directory.systemTemp.createTemp('aw-html-page-');
    addTearDown(() => temp.delete(recursive: true));
    final starter = _FakePageStarter();
    final handle = await MangaChapterTransportV2(startPage: starter.start).start(
      MangaChapterTransportSpecV2(
        taskId: 'html-page', mangaId: 'm1', chapterId: 'c1',
        destinationDirectory: temp.path,
        pages: const <MangaPage>[
          MangaPage(index: 0, imageUrl: 'https://cdn.test/0.webp'),
          MangaPage(index: 1, imageUrl: 'https://cdn.test/1.webp'),
        ],
        retries: 1,
      ),
    );
    final statuses = <DownloadTransportStatus>[];
    final subscription = handle.snapshots.listen((snapshot) => statuses.add(snapshot.status));
    addTearDown(subscription.cancel);
    await starter.waitUntilStarted(1);
    await starter.complete(0);
    await _waitUntilManifestContains(temp, 0);
    final validPage = File(p.join(temp.path, '0001.webp'));
    final validDigest = await MangaChapterManifestV2.pageDigest(validPage);
    await starter.complete(1, bytes: utf8.encode('<html><body>Session expired</body></html>'));
    await _waitForTerminal(handle);
    expect(handle.current.status, DownloadTransportStatus.failed);
    expect(handle.current.failureCategory, DownloadFailureCategory.sourceExpired);
    expect(statuses, isNot(contains(DownloadTransportStatus.complete)));
    final rejected = (await MangaChapterManifestV2.readFrom(temp))!;
    expect(rejected.isComplete, isFalse);
    expect(rejected.completedIndexes, <int>{0});
    expect(rejected.pageDigests, <int, String>{0: validDigest});
    expect(await validPage.readAsBytes(), tinyMangaPng);

    final renewedStarter = _FakePageStarter();
    final renewed = await MangaChapterTransportV2(startPage: renewedStarter.start).start(
      MangaChapterTransportSpecV2(
        taskId: 'renewed-html-page', mangaId: 'm1', chapterId: 'c1',
        destinationDirectory: temp.path,
        pages: const <MangaPage>[
          MangaPage(index: 0, imageUrl: 'https://cdn.test/0.webp?fresh=1'),
          MangaPage(index: 1, imageUrl: 'https://cdn.test/1.webp?fresh=1'),
        ],
        retries: 1,
      ),
    );
    await renewedStarter.waitUntilStarted(1);
    expect(renewedStarter.startedPageIndexes, <int>[1]);
    await renewedStarter.complete(1);
    await _waitForStatus(renewed, DownloadTransportStatus.complete);
    expect(await validPage.readAsBytes(), tinyMangaPng);
  });

  test('failed restores keep rejected digest until a valid replacement completes', () async {
    final temp = await Directory.systemTemp.createTemp('aw-rejected-hash-retry-');
    addTearDown(() => temp.delete(recursive: true));
    final file = File(p.join(temp.path, '0001.webp'));
    final html = utf8.encode('<html>expired source</html>');
    await file.writeAsBytes(html, flush: true);
    final rejectedDigest = await MangaChapterManifestV2.pageDigest(file);
    await MangaChapterManifestV2(
      version: MangaChapterManifestV2.currentVersion,
      mangaId: 'm1', chapterId: 'c1', pageCount: 1,
      completedIndexes: const <int>{0}, isComplete: true,
      pageDigests: <int, String>{0: rejectedDigest},
    ).writeTo(temp);
    for (var attempt = 0; attempt < 3; attempt++) {
      final starter = _FakePageStarter();
      final handle = await MangaChapterTransportV2(startPage: starter.start).start(
        MangaChapterTransportSpecV2(
          taskId: 'rejected-retry-$attempt', mangaId: 'm1', chapterId: 'c1',
          destinationDirectory: temp.path,
          pages: const <MangaPage>[MangaPage(index: 0, imageUrl: 'https://cdn.test/0.webp')],
          retries: 1,
        ),
      );
      await starter.waitUntilStarted(0);
      final before = (await MangaChapterManifestV2.readFrom(temp))!;
      expect(before.completedIndexes, isEmpty);
      expect(before.pageDigests, <int, String>{0: rejectedDigest});
      await starter.complete(0, bytes: attempt < 2 ? html : tinyMangaPng);
      await _waitForTerminal(handle);
      final after = (await MangaChapterManifestV2.readFrom(temp))!;
      if (attempt < 2) {
        expect(handle.current.failureCategory, DownloadFailureCategory.sourceExpired);
        expect(after.completedIndexes, isEmpty);
        expect(after.pageDigests, <int, String>{0: rejectedDigest});
      } else {
        expect(handle.current.status, DownloadTransportStatus.complete);
        expect(after.pageDigests[0], await MangaChapterManifestV2.pageDigest(file));
        expect(after.pageDigests[0], isNot(rejectedDigest));
      }
    }
  });

  test('restored hash-matching HTML page is fetched again', () async {
    final temp = await Directory.systemTemp.createTemp('aw-restore-html-page-');
    addTearDown(() => temp.delete(recursive: true));
    final file = File(p.join(temp.path, '0001.webp'));
    await file.writeAsString('<html>expired source</html>', flush: true);
    await MangaChapterManifestV2(
      version: MangaChapterManifestV2.currentVersion,
      mangaId: 'm1', chapterId: 'c1', pageCount: 1,
      completedIndexes: const <int>{0}, isComplete: true,
      pageDigests: <int, String>{0: await MangaChapterManifestV2.pageDigest(file)},
    ).writeTo(temp);
    final starter = _FakePageStarter();
    final handle = await MangaChapterTransportV2(startPage: starter.start).start(
      MangaChapterTransportSpecV2(
        taskId: 'restore-html', mangaId: 'm1', chapterId: 'c1',
        destinationDirectory: temp.path,
        pages: const <MangaPage>[MangaPage(index: 0, imageUrl: 'https://cdn.test/0.webp')],
        retries: 1,
      ),
    );
    expect(handle.current.status, isNot(DownloadTransportStatus.complete));
    await starter.waitUntilStarted(0);
    expect(starter.startedPageIndexes, <int>[0]);
    await starter.complete(0);
    await _waitForStatus(handle, DownloadTransportStatus.complete);
    expect(await file.readAsBytes(), tinyMangaPng);
  });

  test(
    'manga chapter fills 16 page connections and reuses freed slots',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'aw_manga_transport_',
      );
      addTearDown(() => temp.delete(recursive: true));

      final starter = _FakePageStarter();
      final transport = MangaChapterTransportV2(startPage: starter.start);
      final handle = await transport.start(
        MangaChapterTransportSpecV2(
          taskId: 'chapter-parent',
          mangaId: 'm1',
          chapterId: '12.5',
          destinationDirectory: temp.path,
          pages: <MangaPage>[
            for (var index = 0; index < 20; index++)
              MangaPage(index: index, imageUrl: 'https://cdn.test/$index.webp'),
          ],
          retries: 2,
          maxConcurrentPages: 16,
        ),
      );

      expect(starter.startedPageIndexes, List<int>.generate(16, (i) => i));
      expect(starter.maxActive, 16);
      await Future<void>.delayed(Duration.zero);
      expect(handle.current.configuredConnections, 16);
      expect(handle.current.activeConnections, 16);

      await Future.wait(List<Future<void>>.generate(16, starter.complete));
      await _waitUntilStartedCount(starter, 20);
      for (var index = 16; index < 20; index++) {
        await starter.complete(index);
      }

      await _waitForStatus(handle, DownloadTransportStatus.complete);
      expect(starter.startedPageIndexes, List<int>.generate(20, (i) => i));
      expect(starter.maxActive, 16);
      expect(handle.current.status, DownloadTransportStatus.complete);
      expect(handle.current.progress, 1);

      final manifest = await MangaChapterManifestV2.readFrom(temp);
      expect(manifest, isNotNull);
      expect(
        manifest!.completedIndexes,
        Set<int>.from(List<int>.generate(20, (i) => i)),
      );
      expect(manifest.isComplete, isTrue);
    },
  );

  test('corrupted completed manga page is downloaded again on reopen', () async {
    final temp = await Directory.systemTemp.createTemp('aw-manga-rehash-');
    addTearDown(() => temp.delete(recursive: true));
    const page = MangaPage(index: 0, imageUrl: 'https://cdn.test/0.webp');
    const spec = MangaChapterTransportSpecV2(
      taskId: 'page-hash-generation-one',
      mangaId: 'm1',
      chapterId: 'sha-test',
      destinationDirectory: 'unused',
      pages: <MangaPage>[page],
      retries: 1,
    );
    final starter = _FakePageStarter();
    final initial = await MangaChapterTransportV2(startPage: starter.start).start(
      MangaChapterTransportSpecV2(
        taskId: spec.taskId,
        mangaId: spec.mangaId,
        chapterId: spec.chapterId,
        destinationDirectory: temp.path,
        pages: spec.pages,
        retries: spec.retries,
      ),
    );
    await starter.complete(0);
    await _waitForStatus(initial, DownloadTransportStatus.complete);
    final stored = (await MangaChapterManifestV2.readFrom(temp))!;
    expect(stored.pageDigests[0], hasLength(64));
    final savedFile = File(p.join(temp.path, '0001.webp'));
    await savedFile.writeAsBytes(<int>[1], flush: true);

    final reopenedStarter = _FakePageStarter();
    await MangaChapterTransportV2(startPage: reopenedStarter.start).start(
      MangaChapterTransportSpecV2(
        taskId: 'page-hash-generation-two',
        mangaId: 'm1',
        chapterId: 'sha-test',
        destinationDirectory: temp.path,
        pages: const <MangaPage>[page],
        retries: 1,
      ),
    );
    await reopenedStarter.waitUntilStarted(0);
    expect(reopenedStarter.startedPageIndexes, <int>[0]);
  });

  test('manga chapter starts only as many pages as it has', () async {
    final temp = await Directory.systemTemp.createTemp(
      'aw_manga_small_chapter_',
    );
    addTearDown(() => temp.delete(recursive: true));

    final starter = _FakePageStarter();
    final transport = MangaChapterTransportV2(startPage: starter.start);
    final handle = await transport.start(
      MangaChapterTransportSpecV2(
        taskId: 'chapter-small',
        mangaId: 'm1',
        chapterId: '2',
        destinationDirectory: temp.path,
        pages: List<MangaPage>.generate(
          10,
          (index) => MangaPage(
            index: index,
            imageUrl: 'https://cdn.test/$index.webp',
          ),
        ),
        retries: 2,
        maxConcurrentPages: 16,
      ),
    );

    await Future<void>.delayed(Duration.zero);
    expect(starter.maxActive, 10);
    expect(starter.startedPageIndexes, List<int>.generate(10, (i) => i));
    expect(handle.current.configuredConnections, 16);
    expect(handle.current.activeConnections, 10);

    for (var index = 0; index < 10; index++) {
      await starter.complete(index);
    }
    await _waitForStatus(handle, DownloadTransportStatus.complete);
  });

  test('manga page downloads use compatible image request headers', () async {
    final temp = await Directory.systemTemp.createTemp(
      'aw_manga_image_headers_',
    );
    addTearDown(() => temp.delete(recursive: true));

    final starter = _FakePageStarter();
    final transport = MangaChapterTransportV2(startPage: starter.start);
    await transport.start(
      MangaChapterTransportSpecV2(
        taskId: 'chapter-headers',
        mangaId: 'm1',
        chapterId: '18',
        destinationDirectory: temp.path,
        pages: const <MangaPage>[
          MangaPage(
            index: 0,
            imageUrl: 'https://tempsolo.mangalik.net/chapter/1.jpg',
            headers: <String, String>{
              'Referer': 'https://mangalik.net/manga/example/18/',
            },
          ),
        ],
        retries: 2,
        maxConcurrentPages: 1,
      ),
    );

    await starter.waitUntilStarted(0);
    final headers = starter.startedTasks.single.headers;
    expect(
      headers['Referer'],
      'https://mangalik.net/manga/example/18/',
    );
    final userAgents = headers.entries
        .where((entry) => entry.key.toLowerCase() == 'user-agent')
        .map((entry) => entry.value)
        .toList();
    expect(userAgents, hasLength(1));
    expect(userAgents.single, isNot(contains('Dart/')));
  });

  test('failed page pause resumes pages that already paused', () async {
    final temp = await Directory.systemTemp.createTemp(
      'aw_manga_partial_pause_',
    );
    addTearDown(() => temp.delete(recursive: true));

    final starter = _FakePageStarter();
    final transport = MangaChapterTransportV2(startPage: starter.start);
    final handle = await transport.start(
      MangaChapterTransportSpecV2(
        taskId: 'chapter-pause-rollback',
        mangaId: 'm1',
        chapterId: '3',
        destinationDirectory: temp.path,
        pages: const <MangaPage>[
          MangaPage(index: 0, imageUrl: 'https://cdn.test/0.webp'),
          MangaPage(index: 1, imageUrl: 'https://cdn.test/1.webp'),
        ],
        retries: 2,
        maxConcurrentPages: 2,
      ),
    );
    addTearDown(() async {
      await handle.cancel();
    });

    starter.handles[1]!.pauseAccepted = false;

    expect(await handle.pause(), isFalse);
    expect(starter.handles[0]!.current.status, DownloadTransportStatus.running);
    expect(starter.handles[0]!.resumeCalls, 1);
    expect(handle.current.status, DownloadTransportStatus.running);
  });

  test('rejected page cancellation does not cancel the whole chapter', () async {
    final temp = await Directory.systemTemp.createTemp(
      'aw_manga_partial_cancel_',
    );
    addTearDown(() => temp.delete(recursive: true));

    final starter = _FakePageStarter();
    final transport = MangaChapterTransportV2(startPage: starter.start);
    final handle = await transport.start(
      MangaChapterTransportSpecV2(
        taskId: 'chapter-cancel-rollback',
        mangaId: 'm1',
        chapterId: '4',
        destinationDirectory: temp.path,
        pages: const <MangaPage>[
          MangaPage(index: 0, imageUrl: 'https://cdn.test/0.webp'),
          MangaPage(index: 1, imageUrl: 'https://cdn.test/1.webp'),
        ],
        retries: 2,
        maxConcurrentPages: 2,
      ),
    );
    addTearDown(() async {
      await handle.cancel();
    });

    starter.handles[1]!.cancelAccepted = false;

    expect(await handle.cancel(), isFalse);
    expect(handle.current.status, isNot(DownloadTransportStatus.canceled));
    await _waitUntilStartedCount(starter, 3);
    expect(starter.startedPageIndexes, <int>[0, 1, 0]);
    expect(starter.handles[1]!.current.status, DownloadTransportStatus.running);
  });

  test('accepted page cancel waits for actual native settlement', () async {
    final temp = await Directory.systemTemp.createTemp('aw_manga_cancel_settle_');
    addTearDown(() => temp.delete(recursive: true));
    final starter = _FakePageStarter();
    final handle = await MangaChapterTransportV2(startPage: starter.start).start(
      MangaChapterTransportSpecV2(
        taskId: 'chapter-cancel-ack',
        mangaId: 'm1',
        chapterId: 'cancel-ack',
        destinationDirectory: temp.path,
        pages: const <MangaPage>[
          MangaPage(index: 0, imageUrl: 'https://cdn.test/0.webp'),
        ],
        retries: 1,
      ),
    );
    await starter.waitUntilStarted(0);
    starter.handles[0]!.cancelAcknowledgesWithoutSettling = true;
    final cancel = handle.cancel();
    await Future<void>.delayed(Duration.zero);
    expect(handle.current.status, isNot(DownloadTransportStatus.canceled));

    starter.handles[0]!.complete();
    expect(await cancel, isTrue);
    expect(handle.current.status, DownloadTransportStatus.canceled);
  });

  test('completed child page never reports the whole chapter complete early', () async {
    final temp = await Directory.systemTemp.createTemp('aw_manga_child_complete_');
    addTearDown(() => temp.delete(recursive: true));

    final starter = _DelayedAlreadyCompleteStarter();
    final transport = MangaChapterTransportV2(startPage: starter.start);
    final handle = await transport.start(
      MangaChapterTransportSpecV2(
        taskId: 'chapter-parent',
        mangaId: 'm1',
        chapterId: '16',
        destinationDirectory: temp.path,
        pages: const <MangaPage>[
          MangaPage(index: 0, imageUrl: 'https://cdn.test/0.webp'),
          MangaPage(index: 1, imageUrl: 'https://cdn.test/1.webp'),
        ],
        retries: 2,
      ),
    );

    final statuses = <DownloadTransportStatus>[];
    final subscription = handle.snapshots.listen(
      (snapshot) => statuses.add(snapshot.status),
    );
    addTearDown(subscription.cancel);

    await starter.firstRequested.future;
    starter.releaseFirst.complete();
    await starter.secondRequested.future;
    await _waitUntilManifestContains(temp, 0);

    expect(statuses, isNot(contains(DownloadTransportStatus.complete)));
    expect(handle.current.status, isNot(DownloadTransportStatus.complete));

    final manifest = await MangaChapterManifestV2.readFrom(temp);
    expect(manifest, isNotNull);
    expect(manifest!.completedIndexes, <int>{0});
    expect(manifest.isComplete, isFalse);
  });

  test('relative manga directory resolves under app documents root', () async {
    final root = await Directory.systemTemp.createTemp('aw_manga_root_');
    addTearDown(() => root.delete(recursive: true));

    final starter = _FakePageStarter();
    final transport = MangaChapterTransportV2(
      startPage: starter.start,
      resolveDirectory: (relativePath) async =>
          Directory(p.join(root.path, relativePath)),
    );

    await transport.start(
      const MangaChapterTransportSpecV2(
        taskId: 'chapter-relative',
        mangaId: 'm1',
        chapterId: '1',
        destinationDirectory: 'manga/m1/1',
        pages: <MangaPage>[
          MangaPage(index: 0, imageUrl: 'https://cdn.test/0.webp'),
        ],
        retries: 2,
      ),
    );

    expect(
      starter.handles[0]!.destinationPath,
      p.join(root.path, 'manga', 'm1', '1', '0001.webp'),
    );
  });

  test('repeated chapter pause samples each settled child once per scan', () async {
    final temp = await Directory.systemTemp.createTemp('aw_manga_paused_');
    addTearDown(() => temp.delete(recursive: true));
    final starter = _FakePageStarter();
    final transport = MangaChapterTransportV2(startPage: starter.start);
    final handle = await transport.start(
      MangaChapterTransportSpecV2(
        taskId: 'chapter-paused',
        mangaId: 'm1',
        chapterId: 'paused',
        destinationDirectory: temp.path,
        pages: List.generate(
          4,
          (index) => MangaPage(
            index: index,
            imageUrl: 'https://cdn.test/$index.webp',
          ),
        ),
        maxConcurrentPages: 4,
        retries: 2,
      ),
    );
    addTearDown(handle.dispose);
    await starter.waitUntilStarted(3);
    expect(await handle.pause(), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(handle.current.status, DownloadTransportStatus.paused);
    for (final page in starter.handles.values) {
      page.currentReads = 0;
    }

    expect(await handle.pause(), isTrue);
    expect(handle.current.status, DownloadTransportStatus.paused);
    expect(
      starter.handles.values.map((page) => page.currentReads),
      everyElement(lessThanOrEqualTo(3)),
    );
    expect(await handle.cancel(), isTrue);
  });

  test('canceled early page reopens the earliest available slot', () async {
    final temp = await Directory.systemTemp.createTemp('aw_manga_rewind_');
    addTearDown(() => temp.delete(recursive: true));
    final starter = _FakePageStarter();
    final transport = MangaChapterTransportV2(startPage: starter.start);
    final handle = await transport.start(
      MangaChapterTransportSpecV2(
        taskId: 'chapter-rewind',
        mangaId: 'm1',
        chapterId: 'rewind',
        destinationDirectory: temp.path,
        pages: List.generate(
          4,
          (index) => MangaPage(
            index: index,
            imageUrl: 'https://cdn.test/$index.webp',
          ),
        ),
        maxConcurrentPages: 2,
        retries: 2,
      ),
    );
    addTearDown(handle.dispose);
    await starter.waitUntilStarted(1);
    expect(starter.startedPageIndexes, [0, 1]);
    final firstOwner = starter.handles[0]!;

    await starter.complete(1);
    await starter.waitUntilStarted(2);
    expect(starter.startedPageIndexes, [0, 1, 2]);
    await firstOwner.cancel();
    await Future.doWhile(() async {
      if (!identical(starter.handles[0], firstOwner)) return false;
      await Future<void>.delayed(const Duration(milliseconds: 2));
      return true;
    }).timeout(const Duration(seconds: 2));

    expect(starter.startedPageIndexes, [0, 1, 2, 0]);
    expect(starter.maxActive, 2);
    await handle.cancel();
  });

  test('manga transport resumes from first missing manifest page', () async {
    final temp = await Directory.systemTemp.createTemp('aw_manga_resume_');
    addTearDown(() => temp.delete(recursive: true));

    await MangaChapterManifestV2(
      version: MangaChapterManifestV2.currentVersion,
      mangaId: 'm1',
      chapterId: '20',
      pageCount: 3,
      completedIndexes: const <int>{0},
      isComplete: false,
    ).writeTo(temp);

    await File('${temp.path}/0001.webp').writeAsBytes(tinyMangaPng);

    final starter = _FakePageStarter();
    final transport = MangaChapterTransportV2(startPage: starter.start);
    final handle = await transport.start(
      MangaChapterTransportSpecV2(
        taskId: 'chapter-parent',
        mangaId: 'm1',
        chapterId: '20',
        destinationDirectory: temp.path,
        pages: const <MangaPage>[
          MangaPage(index: 0, imageUrl: 'https://cdn.test/0.webp'),
          MangaPage(index: 1, imageUrl: 'https://cdn.test/1.webp'),
          MangaPage(index: 2, imageUrl: 'https://cdn.test/2.webp'),
        ],
        retries: 2,
      ),
    );

    expect(starter.startedPageIndexes, <int>[1, 2]);
    expect(handle.current.progress, 1 / 3);
    await handle.cancel();
    await handle.dispose();
  });

  test('failed chapter retains ownership until uncancellable sibling settles', () async {
    final temp = await Directory.systemTemp.createTemp('aw_manga_failure_owner_');
    addTearDown(() => temp.delete(recursive: true));
    final starter = _FakePageStarter();
    final transport = MangaChapterTransportV2(startPage: starter.start);
    final handle = await transport.start(
      MangaChapterTransportSpecV2(
        taskId: 'chapter-failure-owner',
        mangaId: 'm1',
        chapterId: 'failure-owner',
        destinationDirectory: temp.path,
        pages: const <MangaPage>[
          MangaPage(index: 0, imageUrl: 'https://cdn.test/0.webp'),
          MangaPage(index: 1, imageUrl: 'https://cdn.test/1.webp'),
        ],
        retries: 2,
        maxConcurrentPages: 2,
      ),
    );
    await starter.waitUntilStarted(1);
    starter.handles[1]!.cancelAccepted = false;
    starter.handles[0]!.missing();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(handle.current.isFinal, isFalse);
    expect(handle.current.status, DownloadTransportStatus.held);
    expect(starter.handles[1]!.current.status, DownloadTransportStatus.running);
    expect(await handle.pause(), isFalse);
    expect(await handle.resume(), isFalse);
    expect(await handle.cancel(), isFalse);

    starter.handles[1]!.complete();
    await _waitForStatus(handle, DownloadTransportStatus.failed);
    expect(handle.current.failureCategory, DownloadFailureCategory.sourceExpired);
  });

  test('manga page 404 requests a fresh chapter source', () async {
    final temp = await Directory.systemTemp.createTemp('aw_manga_page_404_');
    addTearDown(() => temp.delete(recursive: true));

    final starter = _FakePageStarter();
    final transport = MangaChapterTransportV2(startPage: starter.start);
    final handle = await transport.start(
      MangaChapterTransportSpecV2(
        taskId: 'chapter-parent',
        mangaId: 'm1',
        chapterId: '404',
        destinationDirectory: temp.path,
        pages: const <MangaPage>[
          MangaPage(index: 0, imageUrl: 'https://cdn.test/gone.webp'),
        ],
        retries: 2,
      ),
    );

    starter.handles[0]!.missing();
    await _waitForStatus(handle, DownloadTransportStatus.failed);

    expect(handle.current.failureCategory, DownloadFailureCategory.sourceExpired);
    expect(handle.current.progress, 0);
  });

  test('duplicate page completion callbacks cannot corrupt the chapter manifest', () async {
    final temp = await Directory.systemTemp.createTemp(
      'aw_manga_duplicate_complete_',
    );
    addTearDown(() => temp.delete(recursive: true));

    final starter = _FakePageStarter();
    final transport = MangaChapterTransportV2(startPage: starter.start);
    final handle = await transport.start(
      MangaChapterTransportSpecV2(
        taskId: 'chapter-parent',
        mangaId: 'm1',
        chapterId: '1',
        destinationDirectory: temp.path,
        pages: const <MangaPage>[
          MangaPage(index: 0, imageUrl: 'https://cdn.test/0.webp'),
        ],
        retries: 2,
      ),
    );

    await starter.completeTwice(0);
    await _waitForStatus(handle, DownloadTransportStatus.complete);

    final manifest = await MangaChapterManifestV2.readFrom(temp);
    expect(manifest, isNotNull);
    expect(manifest!.isComplete, isTrue);
    expect(manifest.completedIndexes, <int>{0});
  });

}

Future<void> _waitForStatus(
  DownloadTransportHandle handle,
  DownloadTransportStatus status,
) async {
  for (var attempt = 0; attempt < 500; attempt++) {
    if (handle.current.status == status) return;
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  throw StateError('parent did not reach $status; current=${handle.current.status}');
}

Future<void> _waitUntilStartedCount(_FakePageStarter starter, int count) async {
  for (var attempt = 0; attempt < 500; attempt++) {
    if (starter.startedPageIndexes.length >= count) return;
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  throw StateError(
    'expected $count pages to start; started=${starter.startedPageIndexes}',
  );
}

Future<void> _waitUntilManifestContains(Directory directory, int index) async {
  for (var attempt = 0; attempt < 500; attempt++) {
    final manifest = await MangaChapterManifestV2.readFrom(directory);
    if (manifest?.completedIndexes.contains(index) == true) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  throw StateError('manifest did not record completed page $index');
}

final class _DelayedAlreadyCompleteStarter {
  final Completer<void> firstRequested = Completer<void>();
  final Completer<void> releaseFirst = Completer<void>();
  final Completer<void> secondRequested = Completer<void>();

  Future<DownloadTransportHandle> start(MangaChapterPageTaskV2 task) async {
    if (task.pageIndex == 0) {
      if (!firstRequested.isCompleted) firstRequested.complete();
      await releaseFirst.future;
      File(task.destinationPath)
        ..createSync(recursive: true)
        ..writeAsBytesSync(tinyMangaPng);
      final handle = _FakePageHandle(
        taskId: task.taskId,
        pageIndex: task.pageIndex,
        destinationPath: task.destinationPath,
        onTerminal: () {},
      );
      handle.complete();
      return handle;
    }

    if (!secondRequested.isCompleted) secondRequested.complete();
    return _FakePageHandle(
      taskId: task.taskId,
      pageIndex: task.pageIndex,
      destinationPath: task.destinationPath,
      onTerminal: () {},
    );
  }
}

final class _FakePageStarter {
  final List<int> startedPageIndexes = <int>[];
  final List<MangaChapterPageTaskV2> startedTasks = <MangaChapterPageTaskV2>[];
  final Map<int, _FakePageHandle> handles = <int, _FakePageHandle>{};
  int active = 0;
  int maxActive = 0;

  Future<DownloadTransportHandle> start(
    MangaChapterPageTaskV2 task,
  ) async {
    startedPageIndexes.add(task.pageIndex);
    startedTasks.add(task);
    active++;
    if (active > maxActive) maxActive = active;
    final handle = _FakePageHandle(
      taskId: task.taskId,
      pageIndex: task.pageIndex,
      destinationPath: task.destinationPath,
      onTerminal: () => active--,
    );
    handles[task.pageIndex] = handle;
    return handle;
  }

  Future<void> complete(int pageIndex, {List<int>? bytes}) async {
    final handle = handles[pageIndex]!;
    await File(handle.destinationPath).writeAsBytes(bytes ?? tinyMangaPng);
    handle.complete();
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> completeTwice(int pageIndex) async {
    final handle = handles[pageIndex]!;
    await File(handle.destinationPath).writeAsBytes(tinyMangaPng);
    handle.complete(times: 2);
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> waitUntilStarted(int pageIndex) async {
    for (var attempt = 0; attempt < 100; attempt++) {
      if (handles.containsKey(pageIndex)) return;
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    throw StateError('page $pageIndex did not start');
  }
}

final class _FakePageHandle implements DownloadTransportHandle {
  _FakePageHandle({
    required this.taskId,
    required this.pageIndex,
    required this.destinationPath,
    required this.onTerminal,
  });

  @override
  final String taskId;
  final int pageIndex;
  final void Function() onTerminal;
  final String destinationPath;
  bool pauseAccepted = true;
  bool resumeAccepted = true;
  bool cancelAccepted = true;
  bool cancelAcknowledgesWithoutSettling = false;
  int resumeCalls = 0;
  int currentReads = 0;

  DownloadTransportSnapshot _current = const DownloadTransportSnapshot(
    taskId: 'placeholder',
    status: DownloadTransportStatus.running,
    progress: 0,
  );
  final StreamController<DownloadTransportSnapshot> _controller =
      StreamController<DownloadTransportSnapshot>.broadcast();

  @override
  DownloadTransportSnapshot get current {
    currentReads++;
    return _current.taskId == 'placeholder'
        ? DownloadTransportSnapshot(
            taskId: taskId,
            status: DownloadTransportStatus.running,
            progress: 0,
          )
        : _current;
  }

  @override
  Stream<DownloadTransportSnapshot> get snapshots => _controller.stream;


  void setProgress(double value, {Duration timeRemaining = Duration.zero}) {
    _current = DownloadTransportSnapshot(
      taskId: taskId, status: DownloadTransportStatus.running, progress: value,
      transferredBytes: (value * 1000).round(), totalBytes: 1000,
      timeRemaining: timeRemaining,
    );
    _controller.add(_current);
  }

  void setSpeed(double mbps) {
    _current = DownloadTransportSnapshot(
      taskId: taskId, status: DownloadTransportStatus.running,
      progress: _current.progress, networkSpeedMBps: mbps,
      transferredBytes: _current.transferredBytes,
      totalBytes: _current.totalBytes,
    );
    _controller.add(_current);
  }

  void setHeldSpeed(double mbps) {
    _current = DownloadTransportSnapshot(
      taskId: taskId, status: DownloadTransportStatus.held,
      progress: _current.progress, networkSpeedMBps: mbps,
    );
    _controller.add(_current);
  }

  void missing() {
    _current = DownloadTransportSnapshot(
      taskId: taskId,
      status: DownloadTransportStatus.missing,
      progress: 0.8,
    );
    onTerminal();
    _controller.add(_current);
  }

  void complete({int times = 1}) {
    _current = DownloadTransportSnapshot(
      taskId: taskId,
      status: DownloadTransportStatus.complete,
      progress: 1,
      transferredBytes: 3,
      totalBytes: 3,
    );
    onTerminal();
    for (var index = 0; index < times; index++) {
      _controller.add(_current);
    }
  }

  @override
  Future<bool> pause() async {
    if (!pauseAccepted) return false;
    _setStatus(DownloadTransportStatus.paused);
    return true;
  }

  @override
  Future<bool> resume() async {
    resumeCalls++;
    if (!resumeAccepted) return false;
    _setStatus(DownloadTransportStatus.running);
    return true;
  }

  @override
  Future<bool> cancel() async {
    if (!cancelAccepted) return false;
    if (cancelAcknowledgesWithoutSettling) return true;
    _setStatus(DownloadTransportStatus.canceled);
    onTerminal();
    return true;
  }

  void _setStatus(DownloadTransportStatus status) {
    _current = DownloadTransportSnapshot(
      taskId: taskId,
      status: status,
      progress: current.progress,
    );
    _controller.add(_current);
  }
}

Future<void> _waitForTerminal(DownloadTransportHandle handle) async {
  for (var attempt = 0; attempt < 500; attempt++) {
    if (handle.current.isFinal) return;
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  throw StateError('parent did not reach a terminal status; current=${handle.current.status}');
}

final class _DelayedManifestPublicationIO extends IOOverrides {
  _DelayedManifestPublicationIO(this.tempPath);
  final String tempPath;
  bool delayNextPublication = false;
  int publicationCount = 0;
  int flushedWrites = 0;
  final entered = Completer<void>();
  final release = Completer<void>();
  final published = Completer<void>();
  @override
  File createFile(String path) {
    final file = super.createFile(path);
    return path == tempPath ? _DelayedManifestPublicationFile(file, this) : file;
  }
}

final class _DelayedManifestPublicationFile implements File {
  _DelayedManifestPublicationFile(this.delegate, this.io);
  final File delegate;
  final _DelayedManifestPublicationIO io;
  @override
  String get path => delegate.path;
  @override
  Future<File> writeAsString(String contents, {
    FileMode mode = FileMode.write, Encoding encoding = utf8, bool flush = false,
  }) async {
    await delegate.writeAsString(contents, mode: mode, encoding: encoding, flush: flush);
    if (flush) io.flushedWrites++;
    return this;
  }
  @override
  Future<File> rename(String newPath) async {
    io.publicationCount++;
    if (!io.delayNextPublication) return delegate.rename(newPath);
    io.delayNextPublication = false;
    io.entered.complete();
    try {
      await io.release.future;
      return await delegate.rename(newPath);
    } finally {
      io.published.complete();
    }
  }
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
