import 'dart:async';
import 'dart:collection';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_controller.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_duplicate_chapters.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_page_cache.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart' show debugPrint, debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

const _book = 'reader-progress-book';
const _a = MangaChapter(
  id: 'a',
  mangaId: _book,
  url: 'fixture:a',
  name: 'A',
  number: 1,
);
const _aAlt = MangaChapter(
  id: 'a-alt',
  mangaId: _book,
  url: 'fixture:a-alt',
  name: 'A alt',
  number: 1,
);
const _b = MangaChapter(
  id: 'b',
  mangaId: _book,
  url: 'fixture:b',
  name: 'B',
  number: 2,
);
const _bAlt = MangaChapter(
  id: 'b-alt',
  mangaId: _book,
  url: 'fixture:b-alt',
  name: 'B alt',
  number: 2,
);

class _MemoryStore extends StorageService {
  final values = <String, String>{};
  @override
  String? getString(String key) => values[key];
  @override
  Future<void> setString(String key, String? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

class _Progress extends MangaReadingRepository {
  _Progress({MangaCloudReadLookup? isCloudRead})
      : super(_MemoryStore(), isCloudRead: isCloudRead);

  Completer<void>? nextSave;
  String? nextFailureChapter;

  @override
  Future<void> save(MangaReadingProgress progress) async {
    final gate = nextSave;
    nextSave = null;
    if (gate != null) await gate.future;
    if (nextFailureChapter == progress.chapterId) {
      nextFailureChapter = null;
      throw StateError('fixture edition write rejected');
    }
    await super.save(progress);
  }
}

class _TimingProgress extends _Progress {
  final writes = <MangaReadingProgress>[];

  @override
  Future<void> save(MangaReadingProgress progress) async {
    await super.save(progress);
    writes.add(progress);
  }
}

class _CountingCatalogue extends ListBase<MangaChapter> {
  _CountingCatalogue(List<MangaChapter> rows)
      : _rows = List<MangaChapter>.unmodifiable(rows);

  final List<MangaChapter> _rows;
  int reads = 0;
  @override
  int get length => _rows.length;
  @override
  set length(int value) => throw UnsupportedError('Frozen catalogue');
  @override
  MangaChapter operator [](int index) {
    reads++;
    return _rows[index];
  }
  @override
  void operator []=(int index, MangaChapter value) =>
      throw UnsupportedError('Frozen catalogue');
}

class _Source extends Fake implements AnimeWitcherProvider {
  final requests = <String>[];
  Future<List<MangaPage>> Function(MangaChapter)? onRequest;

  @override
  Future<List<MangaPage>> getMangaChapterPages(
    String url,
    MangaChapter chapter,
  ) async {
    requests.add(chapter.id);
    return onRequest?.call(chapter) ?? pages(chapter);
  }

  static Future<List<MangaPage>> pages(MangaChapter chapter) async => [
    for (var i = 0; i < 3; i++)
      MangaPage(index: i, imageUrl: '${chapter.url}:page:$i'),
  ];
}

class _Cache extends MangaReaderPageCache {
  @override
  Future<List<MangaPage>?> get(String mangaId, MangaChapter chapter) async =>
      null;
  @override
  Future<void> remove(String mangaId, MangaChapter chapter) async {}
  @override
  Future<void> put(
    String mangaId,
    MangaChapter chapter,
    List<MangaPage> pages,
  ) async {}
}

MangaChapter _labelChapter(String id, String label, {double? number}) =>
    MangaChapter(
      id: id,
      mangaId: _book,
      url: 'fixture:$id',
      name: label,
      number: number,
    );

Future<MangaReaderController> _reader(
  _Progress progress,
  _Source source, {
  MangaChapter chapter = _a,
  List<MangaChapter> chapters = const [_a, _b],
  bool guardClampedArtwork = false,
}) async {
  final controller = MangaReaderController(
    provider: source,
    progressRepository: progress,
    manga: MultimediaItem(
      title: 'Scope test',
      url: 'fixture:book',
      posterUrl: '',
    ),
    chapter: chapter,
    chapters: chapters,
    pageCache: _Cache(),
    initialMode: guardClampedArtwork ? MangaReaderMode.pagedRtl : null,
    guardClampedResumeArtwork: guardClampedArtwork,
  );
  addTearDown(controller.close);
  await controller.load();
  expect(controller.currentChapter, chapter);
  expect(controller.pages, hasLength(3));
  return controller;
}

void main() {
  test('reader page turns retain one exact trailing checkpoint deadline', () {
    const stock = bool.fromEnvironment('CYCLE25_READER_PROGRESS_BASELINE');
    fakeAsync((fake) {
      final progress = _TimingProgress();
      void finish(Future<void> future) {
        var done = false;
        future.then((_) => done = true);
        fake.flushMicrotasks();
        expect(done, isTrue);
      }
      List<(String, int, int, bool, bool)> writes() => progress.writes
          .map((p) => (p.chapterId, p.pageIndex, p.pageCount, p.isRead, p.isBookmarked))
          .toList();
      finish(progress.save(MangaReadingProgress(
        mangaId: _book,
        chapterId: _a.id,
        pageIndex: 0,
        pageCount: 3,
        updatedAt: 1,
        isBookmarked: true,
      )));
      progress.writes.clear();
      final controller = MangaReaderController(
        provider: _Source(),
        progressRepository: progress,
        manga: MultimediaItem(title: 'Reader deadline', url: 'fixture:book', posterUrl: ''),
        chapter: _a,
        chapters: const [_a, _b],
        pageCache: _Cache(),
      );
      try {
        finish(controller.load());
        expect(controller.pages, hasLength(3));
        expect(controller.pageIndex, 0);
        var accepted = 0;
        controller.addListener(() => accepted++);
        final timers = <Duration>[];
        runZoned(() {
          for (var i = 0; i < 30; i++) {
            controller.setPageIndex(i.isEven ? 1 : 2);
            if (i < 29) fake.elapse(const Duration(milliseconds: 10));
          }
          // Same page must neither publish nor move the last real deadline.
          fake.elapse(const Duration(milliseconds: 500));
          controller.setPageIndex(2);
          expect(accepted, 30);
          fake.elapse(const Duration(milliseconds: 499));
          expect(writes(), isEmpty);
          expect(progress.get(_book, _a.id)?.pageIndex, 0);
          fake.elapse(const Duration(milliseconds: 1));
          fake.flushMicrotasks();
          expect(writes(), [(_a.id, 2, 3, true, true)]);
          expect(fake.nonPeriodicTimerCount, 0);
        }, zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, delay, callback) {
            timers.add(delay);
            return parent.createTimer(zone, delay, callback);
          },
        ));
        debugPrintSynchronously('CYCLE25_READER_DEADLINE timers=${timers.length} accepted=$accepted writes=${writes()}');
        expect(timers, stock
            ? List<Duration>.filled(30, const Duration(seconds: 1))
            : const [Duration(seconds: 1), Duration(milliseconds: 290)]);

        // Explicit background flush cancels the trailing wake and preserves
        // monotonic completion/bookmark semantics when reading backwards.
        controller.setPageIndex(1);
        fake.elapse(const Duration(milliseconds: 400));
        finish(controller.flushProgress());
        expect(writes().last, (_a.id, 1, 3, true, true));
        expect(writes(), hasLength(2));
        expect(fake.nonPeriodicTimerCount, 0);
        fake.elapse(const Duration(seconds: 2));
        expect(writes(), hasLength(2));

        // Reload cancels the old deadline; its own accepted resume gets a
        // fresh full quiet period, not the retired timer's remaining time.
        controller.setPageIndex(0);
        fake.elapse(const Duration(milliseconds: 400));
        finish(controller.reload());
        expect(controller.pageIndex, 0);
        fake.elapse(const Duration(milliseconds: 999));
        expect(writes(), hasLength(2));
        fake.elapse(const Duration(milliseconds: 1));
        fake.flushMicrotasks();
        expect(writes().last, (_a.id, 0, 3, true, true));
        expect(writes(), hasLength(3));

        // Chapter change saves the departing chapter only, then retires
        // its pending wake. No stale event may save the new chapter early.
        controller.setPageIndex(2);
        fake.elapse(const Duration(milliseconds: 100));
        finish(controller.openChapter(_b));
        expect(controller.currentChapter, _b);
        expect(controller.pageIndex, 0);
        expect(writes().last, (_a.id, 2, 3, true, true));
        expect(writes(), hasLength(4));
        expect(fake.nonPeriodicTimerCount, 0);
        fake.elapse(const Duration(seconds: 2));
        expect(writes(), hasLength(4));
        expect(progress.get(_book, _b.id), isNull);

        final held = progress.nextSave = Completer<void>();
        controller.setPageIndex(1);
        fake.elapse(const Duration(seconds: 1));
        fake.flushMicrotasks();
        expect(progress.nextSave, isNull);
        expect(writes(), hasLength(4));
        expect(fake.nonPeriodicTimerCount, 0);
        controller.setPageIndex(2);
        fake.elapse(const Duration(milliseconds: 400));
        held.complete();
        fake.flushMicrotasks();
        expect(writes().last, (_b.id, 1, 3, false, false));
        expect(writes(), hasLength(5));
        fake.elapse(const Duration(milliseconds: 599));
        expect(writes(), hasLength(5));
        fake.elapse(const Duration(milliseconds: 1));
        fake.flushMicrotasks();
        expect(writes().last, (_b.id, 2, 3, true, false));
        expect(writes(), hasLength(6));
        controller.setPageIndex(1);
        fake.elapse(const Duration(milliseconds: 333));
        finish(controller.close());
        expect(writes().last, (_b.id, 1, 3, true, false));
        expect(writes(), hasLength(7));
        expect(fake.nonPeriodicTimerCount, 0);
        fake.elapse(const Duration(seconds: 2));
        expect(writes(), hasLength(7));
        expect(progress.get(_book, _b.id)?.pageIndex, 1);
      } finally {
        finish(controller.close());
      }
    });
  });

  test('duplicate edition lookup reuses only the exact frozen catalogue', () {
    final complete = _labelChapter('main-7', 'Volume 2 Chapter 7');
    final alternate = _labelChapter('other-7', 'الفصل ٧');
    final catalogue = _CountingCatalogue([
      complete,
      alternate,
      for (var i = 8; i < 608; i++) _labelChapter('row-$i', 'Chapter $i'),
    ]);
    final lookup = MangaReaderDuplicateChapters();
    final first = lookup.matchingSiblings(catalogue, complete);
    expect(first, [alternate]);
    expect(catalogue.reads, catalogue.length);
    expect(() => first.clear(), throwsUnsupportedError);

    catalogue.reads = 0;
    for (var i = 0; i < 12; i++) {
      expect(MangaReaderDuplicateChapters().matchingSiblings(catalogue, complete), [alternate]);
    }
    final coldReads = catalogue.reads;
    expect(coldReads, 12 * catalogue.length);
    catalogue.reads = 0;
    for (var i = 0; i < 12; i++) {
      expect(lookup.matchingSiblings(catalogue, complete), same(first));
    }
    final warmReads = catalogue.reads;
    debugPrint('CYCLE9_DUPLICATE_CATALOGUE cold_row_reads=$coldReads warm_row_reads=$warmReads rows=${catalogue.length} repeats=12');
    expect(warmReads, 0);
    // This is actual production metadata enumeration, not device FPS.
    // The previous controller rescanned the same catalogue on each flush.
    expect(coldReads - warmReads, 7224);

    // Same ID and URL do not imply the same edition label after a refresh.
    final relabelled = _labelChapter(complete.id, 'Chapter 8');
    final chapter8 = catalogue[2];
    expect(lookup.matchingSiblings(catalogue, relabelled), [chapter8]);
    final newer = _labelChapter('replacement-7', 'Chapter 7');
    final refreshed = _CountingCatalogue([complete, newer]);
    expect(lookup.matchingSiblings(refreshed, complete), [newer]);
    expect(refreshed.reads, refreshed.length);
  });

  test('duplicate metadata cache never caches progress, failure or an old catalogue', () async {
    var editionCloudRead = true;
    final progress = _Progress(
      isCloudRead: (mangaId, chapterId) =>
          mangaId == _book && chapterId == _aAlt.id && editionCloudRead,
    );
    final controller = await _reader(
      progress,
      _Source(),
      chapters: const [_a, _aAlt, _b, _bAlt],
    );
    controller.setPageIndex(2, autoReadDuplicateChapters: true);
    await controller.flushProgress();
    expect(progress.get(_book, _aAlt.id)?.isRead, isTrue);

    // An account can stop reporting the edition read. The cached metadata
    // cannot authorize skipping the current account/repository lookup.
    editionCloudRead = false;
    expect(progress.get(_book, _aAlt.id), isNull);
    progress.nextFailureChapter = _aAlt.id;
    await expectLater(controller.flushProgress(), throwsStateError);
    expect(progress.get(_book, _aAlt.id), isNull);
    await controller.flushProgress();
    final before = progress.get(_book, _aAlt.id)!;
    expect(before.isRead, isTrue);

    await progress.save(before.copyWith(
      pageIndex: 1,
      pageCount: 7,
      isRead: false,
      isBookmarked: true,
    ));
    await controller.flushProgress();
    final updated = progress.get(_book, _aAlt.id)!;
    expect((updated.pageIndex, updated.pageCount, updated.isRead, updated.isBookmarked), (6, 7, true, true));

    // Even when the actual chapter progress save is parked, completion uses
    // the exact chapter from that flush and the newly published catalogue.
    await progress.setReadStates(_book, [_aAlt.id], read: false);
    final gate = progress.nextSave = Completer<void>();
    final delayed = controller.flushProgress();
    expect(progress.nextSave, isNull);
    final newer = _labelChapter('replacement-a', 'Chapter 1');
    controller.updateChapterCatalogue([_a, newer, _b, _bAlt]);
    gate.complete();
    await delayed;
    expect(progress.isChapterRead(_book, newer.id), isTrue);
    expect(progress.isChapterRead(_book, _aAlt.id), isFalse);
    expect(progress.isChapterRead(_book, _bAlt.id), isFalse);
  });

  group('opt-in duplicate read label safety', () {
    test('a volume prefix is not the completed chapter number', () async {
      final progress = _Progress();
      final completed = _labelChapter('volume-7', 'Volume 2 Chapter 7');
      final alternate = _labelChapter('alt-7', 'Chapter 7: Alternate');
      final following = _labelChapter('volume-8', 'Volume 2 Chapter 8');
      final unfinished = MangaReadingProgress(
        mangaId: _book,
        chapterId: following.id,
        pageIndex: 1,
        pageCount: 6,
        updatedAt: 123,
        isBookmarked: true,
      );
      await progress.save(unfinished);
      final controller = await _reader(
        progress,
        _Source(),
        chapter: completed,
        chapters: [completed, alternate, following],
      );

      controller.setPageIndex(2, autoReadDuplicateChapters: true);
      await controller.flushProgress();

      expect(
        (
          progress.isChapterRead(_book, completed.id),
          progress.isChapterRead(_book, alternate.id),
          progress.isChapterRead(_book, following.id),
        ),
        (true, true, false),
        reason: 'Finish chapter 7 and its alternate, never chapter 8.',
      );
      expect(progress.get(_book, following.id)?.toJson(), unfinished.toJson());
      expect(progress.get(_book, completed.id)?.pageIndex, 2);
      expect(controller.currentChapter, same(completed));
      expect(controller.pageIndex, 2);
    });

    test(
      'the provided chapter number overrides contradictory title text',
      () async {
        final progress = _Progress();
        final completed = _labelChapter('structured-7', 'Chapter 8', number: 7);
        final alternate = _labelChapter('number-only-7', '7');
        final different = _labelChapter('structured-8', 'Chapter 7', number: 8);
        final controller = await _reader(
          progress,
          _Source(),
          chapter: completed,
          chapters: [completed, alternate, different],
        );

        controller.setPageIndex(2, autoReadDuplicateChapters: true);
        await controller.flushProgress();

        expect(progress.isChapterRead(_book, completed.id), isTrue);
        expect(progress.isChapterRead(_book, alternate.id), isTrue);
        expect(progress.get(_book, different.id), isNull);
      },
    );

    test(
      'Arabic decimal chapter labels can match a plain chapter number',
      () async {
        final progress = _Progress();
        final completed = _labelChapter(
          'localized-7.5',
          'المجلد ٢، الفصل ٧٫٥: العودة',
        );
        final alternate = _labelChapter('plain-7.5', '7,5');
        final distinct = _labelChapter('plain-7', 'Chapter 7');
        final controller = await _reader(
          progress,
          _Source(),
          chapter: completed,
          chapters: [completed, alternate, distinct],
        );

        controller.setPageIndex(2, autoReadDuplicateChapters: true);
        await controller.flushProgress();

        expect(progress.isChapterRead(_book, completed.id), isTrue);
        expect(progress.isChapterRead(_book, alternate.id), isTrue);
        expect(progress.get(_book, distinct.id), isNull);
      },
    );

    for (final (label, guessedTitle) in const [
      ('Volume 2 — Extra', 'Chapter 2'),
      ('Chapter 7–8', 'Chapter 7'),
      ('2025 bonus', 'Chapter 2025'),
      ('Chapter 7 and Chapter 8', 'Chapter 7'),
    ]) {
      test('does not guess a duplicate from "$label"', () async {
        final progress = _Progress();
        final completed = _labelChapter('unknown', label);
        final guessed = _labelChapter('guessed', guessedTitle);
        final controller = await _reader(
          progress,
          _Source(),
          chapter: completed,
          chapters: [completed, guessed],
        );

        controller.setPageIndex(2, autoReadDuplicateChapters: true);
        await controller.flushProgress();

        expect(progress.isChapterRead(_book, completed.id), isTrue);
        expect(progress.get(_book, guessed.id), isNull);
      });
    }

    test('the option stays off unless explicitly enabled', () async {
      final progress = _Progress();
      final controller = await _reader(
        progress,
        _Source(),
        chapters: const [_a, _aAlt],
      );

      controller.setPageIndex(2);
      await controller.flushProgress();

      expect(progress.isChapterRead(_book, _a.id), isTrue);
      expect(progress.get(_book, _aAlt.id), isNull);
    });
  });

  test('reader C795: replacing a chapter URL cannot consume a speculative list for its old URL', () async {
    final source = _Source();
    final controller = await _reader(_Progress(), source);
    await Future<void>.delayed(Duration.zero);
    expect(source.requests, [_a.id, _b.id]);
    const moved = MangaChapter(
      id: 'b',
      mangaId: _book,
      url: 'fixture:b-new-address',
      name: 'B',
      number: 2,
    );
    await controller.openChapter(moved);
    expect(controller.currentChapter, moved);
    expect(controller.pages.first.imageUrl, 'fixture:b-new-address:page:0');
    expect(source.requests.where((id) => id == _b.id), hasLength(2));
  });

  test(
    'empty refresh cannot save an unseen clamped page as a checkpoint',
    () async {
      final progress = _Progress();
      const old = MangaReadingProgress(
        mangaId: _book,
        chapterId: 'a',
        pageIndex: 9,
        pageCount: 10,
        updatedAt: 16,
        isBookmarked: true,
      );
      await progress.save(old);
      final source = _Source();
      final controller = await _reader(
        progress,
        source,
        chapters: const [_a],
        guardClampedArtwork: true,
      );
      expect(controller.pageIndex, 2);
      expect(controller.clampedResumeArtwork!.requestedPage, old.pageIndex);
      source.onRequest = (_) async => const [];
      await controller.reload();
      expect(controller.pages, isEmpty);
      await controller.flushProgress();
      expect(progress.get(_book, 'a')!.toJson(), old.toJson());

      source.onRequest = _Source.pages;
      await controller.reload();
      expect(controller.pageIndex, 2);
      expect(controller.clampedResumeArtwork!.requestedPage, old.pageIndex);
      await controller.flushProgress();
      expect(progress.get(_book, 'a')!.toJson(), old.toJson());
    },
  );

  test('reader C776: failed refresh and explicit Retry restore the minimum useful saved position', () async {
    final progress = _Progress();
    final source = _Source();
    final controller = await _reader(progress, source, chapters: const [_a]);
    controller.setPageIndex(1);
    expect(progress.get(_book, _a.id), isNull);

    source.onRequest = (_) async =>
        throw StateError('temporary fixture source failure');
    await controller.reload();
    expect(controller.error, isA<StateError>());
    expect(controller.pages, isEmpty);
    source.onRequest = (_) async => const [
      MangaPage(index: 0, imageUrl: 'fixture:new:0'),
      MangaPage(index: 1, imageUrl: 'fixture:new:1'),
    ];
    await controller.reload();
    expect(controller.error, isNull);
    expect(controller.pages, hasLength(2));
    expect(controller.pageIndex, 1);
    expect(source.requests, [_a.id, _a.id, _a.id]);
  });

  test(
    'reader C760: bookmark requested on A never changes B after navigation',
    () async {
      final progress = _Progress();
      final controller = await _reader(progress, _Source());
      final storage = progress.nextSave = Completer<void>();
      final bookmark = controller.toggleBookmark();
      expect(
        progress.nextSave,
        isNull,
        reason: 'bookmark flush must be parked before moving',
      );
      await controller.openChapter(_b);
      expect(controller.currentChapter, _b);
      storage.complete();
      await bookmark;
      expect(progress.get(_book, _a.id)?.isBookmarked, isTrue);
      expect(progress.get(_book, _b.id)?.isBookmarked ?? false, isFalse);
    },
  );

  test('reader C761: pending bookmark may finish storage after close without notifying a dead reader', () async {
    final progress = _Progress();
    final controller = await _reader(progress, _Source(), chapters: const [_a]);
    final storage = progress.nextSave = Completer<void>();
    final bookmark = controller.toggleBookmark();
    expect(progress.nextSave, isNull);
    await controller.close();
    storage.complete();
    await expectLater(bookmark, completes);
    expect(progress.get(_book, _a.id)?.isBookmarked, isTrue);
  });

  test('reader C762: delayed read completion only marks duplicates of its original chapter', () async {
    final progress = _Progress();
    final controller = await _reader(
      progress,
      _Source(),
      chapters: const [_a, _aAlt, _b, _bAlt],
    );
    controller.setPageIndex(2, autoReadDuplicateChapters: true);
    final storage = progress.nextSave = Completer<void>();
    final flush = controller.flushProgress();
    expect(progress.nextSave, isNull);
    await controller.openChapter(_b);
    expect(controller.pageIndex, 0);
    expect(progress.get(_book, _aAlt.id)?.isRead, isTrue);
    expect(progress.get(_book, _bAlt.id)?.isRead ?? false, isFalse);

    storage.complete();
    await flush;
    expect(controller.currentChapter, _b);
    expect(progress.get(_book, _bAlt.id)?.isRead ?? false, isFalse);
  });

  test(
    'reader C763: closing during a pending refresh preserves an unsaved page',
    () async {
      final progress = _Progress();
      final source = _Source();
      final controller = await _reader(progress, source, chapters: const [_a]);
      controller.setPageIndex(1);
      expect(progress.get(_book, _a.id), isNull);

      final requested = Completer<void>();
      final response = Completer<List<MangaPage>>();
      source.onRequest = (_) {
        requested.complete();
        return response.future;
      };
      final reload = controller.reload();
      await requested.future.timeout(const Duration(seconds: 2));
      expect(controller.isLoading, isTrue);
      await controller.close().timeout(const Duration(seconds: 2));
      final saved = progress.get(_book, _a.id);
      response.complete([]);
      await reload;
      expect(saved?.pageIndex, 1);
      expect(saved?.pageCount, 3);
      expect(saved?.isRead, isFalse);
    },
  );
}
