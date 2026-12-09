import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_row.dart';
import 'dart:collection';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/providers/episode_sort_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/download_progress_data.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_list.dart';
import 'package:background_downloader/background_downloader.dart';
// Keep the Material compatibility API used by the Details widgets.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _CountedChapterList extends ListBase<MangaChapter> {
  _CountedChapterList(int size, {bool descending = false, bool alias = false})
    : _rows = [
        for (var i = 0; i < size; i++)
          _chapter(descending ? size - i : i + 1, alias),
      ];

  static MangaChapter _chapter(int n, bool alias) => MangaChapter(
    id: alias && n == 1550 ? 'c2' : 'c$n',
    mangaId: 'manga',
    url: 'https://manga.fixture/c$n',
    name: 'Fictional Chapter $n',
    number: n.toDouble(),
  );

  final List<MangaChapter> _rows;
  int reads = 0;

  @override
  int get length => _rows.length;

  @override
  set length(int value) => throw UnsupportedError('immutable chart');

  @override
  MangaChapter operator [](int index) {
    reads++;
    return _rows[index];
  }

  @override
  void operator []=(int index, MangaChapter chapter) =>
      throw UnsupportedError('immutable chart');
}

class _Progress extends Notifier<Map<String, DownloadProgressData>> {
  @override
  Map<String, DownloadProgressData> build() => const {};
  void publish(Map<String, DownloadProgressData> next) => state = next;
}

final _progress =
    NotifierProvider<_Progress, Map<String, DownloadProgressData>>(
      _Progress.new,
    );

class _Sort extends EpisodeSortAscendingNotifier {
  @override
  bool build() => true;

  @override
  void setAscending(bool value) => state = value;
}

Future<_Progress> _mount(
  WidgetTester tester,
  List<MangaChapter> chapters, {
  ValueChanged<MangaChapter>? onDownload,
}) async {
  final storage = MemoryStorageService();
  final container = ProviderContainer(
    overrides: [
      storageServiceProvider.overrideWithValue(storage),
      mangaReadingRepositoryProvider.overrideWithValue(
        MangaReadingRepository(storage),
      ),
      episodeSortAscendingProvider.overrideWith(_Sort.new),
      downloadProgressProvider.overrideWith((ref) => ref.watch(_progress)),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Scaffold(
          body: MangaChapterList(chapters: chapters, onDownload: onDownload),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container.read(_progress.notifier);
}

DownloadProgressData _status(TaskStatus status, {double progress = .3}) =>
    DownloadProgressData(taskId: 'fixture', progress: progress, status: status);

Finder _row(int n) => find.byKey(ValueKey('manga-chapter-row-c$n'));

Future<void> _downloaded(WidgetTester tester) async {
  await tester.tap(
    find.byKey(const ValueKey('manga-chapter-filter-downloaded')),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Manga row actions do not hash chapters for foreign progress', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1150);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final chapters = _CountedChapterList(50);
    final first = chapters.first;
    final last = chapters.last;
    final launched = <MangaChapter>[];
    final progress = await _mount(tester, chapters, onDownload: launched.add);
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(MangaChapterList)),
    );
    final sort = scope.read(episodeSortAscendingProvider.notifier);
    var hashes = 0;
    final previous = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      if (message == 'DETAILS0229_CHAPTER_ACTION_HASH') hashes++;
    };
    addTearDown(() => debugPrint = previous);
    final foreign = {
      'video-1': _status(TaskStatus.running),
      first.url: _status(TaskStatus.running),
      last.url: _status(TaskStatus.running),
    };
    progress.publish(foreign);
    await tester.pumpAndSettle();
    expect(find.byTooltip('جارٍ تنزيل الفصل'), findsOneWidget);
    final cold = hashes;
    hashes = 0;
    for (var tick = 1; tick <= 8; tick++) {
      sort.setAscending(tick.isEven);
      await tester.pumpAndSettle();
      expect(find.byTooltip('جارٍ تنزيل الفصل'), findsOneWidget);
    }
    if (const bool.fromEnvironment('AW_CYCLE0229_INSTRUMENTED')) {
      const stock = bool.fromEnvironment('AW_CYCLE0229_STOCK');
      previous(
        'DETAILS0229 logical hashes cold=$cold, eight sort flips=$hashes',
      );
      if (stock) {
        expect(cold, greaterThan(8));
        expect(hashes, greaterThan(64));
      } else {
        expect(cold, 0);
        expect(hashes, 0);
      }
    }
    final canonical = logicalDownloadIdForMangaChapter(
      mangaId: first.mangaId,
      chapterId: first.id,
    ).value;
    progress.publish({...foreign, canonical: _status(TaskStatus.paused)});
    await tester.pumpAndSettle();
    final own = _row(1);
    expect(
      find.descendant(
        of: own,
        matching: find.byTooltip('التنزيل متوقف مؤقتًا'),
      ),
      findsOneWidget,
    );
    progress.publish(foreign);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: own, matching: find.byTooltip('جارٍ تنزيل الفصل')),
      findsOneWidget,
    );
    progress.publish(const {});
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: own, matching: find.byTooltip('تنزيل الفصل')),
    );
    expect(launched.single, same(first));
  });

  testWidgets('Manga downloaded filter reuses membership across sort flips', (
    tester,
  ) async {
    final chapters = _CountedChapterList(1600);
    final first = chapters.first;
    final last = chapters.last;
    final progress = await _mount(tester, chapters);
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(MangaChapterList)),
    );
    final sort = scope.read(episodeSortAscendingProvider.notifier);
    progress.publish({first.url: _status(TaskStatus.complete)});
    await _downloaded(tester);
    expect(_row(1), findsOneWidget);
    expect(_row(1600), findsNothing);
    chapters.reads = 0;
    for (var tick = 1; tick <= 8; tick++) {
      sort.setAscending(tick.isEven);
      await tester.pump();
      expect(_row(1), findsOneWidget);
      expect(_row(1600), findsNothing);
    }
    print('DETAILS0226 downloaded membership source reads=${chapters.reads}');
    const stock = bool.fromEnvironment('AW_CYCLE0226_STOCK');
    expect(chapters.reads, stock ? 12800 : 0);
    progress.publish({last.url: _status(TaskStatus.complete)});
    await tester.pumpAndSettle();
    expect(_row(1), findsNothing);
    expect(_row(1600), findsOneWidget);
  });

  testWidgets('Manga downloaded filter avoids absent canonical chapter keys', (
    tester,
  ) async {
    final chapters = _CountedChapterList(1600);
    final first = chapters.first;
    final progress = await _mount(tester, chapters);
    var digestBuilds = 0;
    final previous = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      if (message == 'DETAILS0188_CHAPTER_DIGEST') digestBuilds++;
    };
    addTearDown(() => debugPrint = previous);
    progress.publish({
      'dl_other_video': _status(TaskStatus.running),
      first.url: _status(TaskStatus.complete),
    });
    await _downloaded(tester);
    if (const bool.fromEnvironment('AW_CYCLE0188_INSTRUMENTED')) {
      previous('DETAILS0188 chapter hashes=$digestBuilds');
      const stock = bool.fromEnvironment('AW_CYCLE0188_STOCK');
      expect(digestBuilds, stock ? 1600 : 0);
    }
    expect(_row(1), findsOneWidget);
    expect(_row(2), findsNothing);
  });

  testWidgets('Manga downloaded rows ignore byte ticks but retain precedence', (
    tester,
  ) async {
    final chapters = _CountedChapterList(1600);
    final first = chapters.first;
    final canonical = logicalDownloadIdForMangaChapter(
      mangaId: first.mangaId,
      chapterId: first.id,
    ).value;
    final progress = await _mount(tester, chapters);
    Map<String, DownloadProgressData> snapshot(TaskStatus status, int tick) => {
      'dl_other_video': _status(TaskStatus.running, progress: tick / 10),
      first.url: _status(TaskStatus.complete),
      canonical: _status(status, progress: tick / 10),
    };
    progress.publish(snapshot(TaskStatus.running, 1));
    await _downloaded(tester);
    expect(_row(1), findsNothing, reason: 'active canonical overrides alias');

    chapters.reads = 0;
    for (var tick = 2; tick <= 9; tick++) {
      progress.publish(snapshot(TaskStatus.running, tick));
      await tester.pump();
      expect(_row(1), findsNothing);
    }
    debugPrint('DETAILS0189 filtered chapter scans=${chapters.reads}');
    const stock = bool.fromEnvironment('AW_CYCLE0189_STOCK');
    expect(chapters.reads, stock ? 12800 : 0);

    progress.publish(snapshot(TaskStatus.complete, 10));
    await tester.pumpAndSettle();
    expect(_row(1), findsOneWidget);
    expect(_row(2), findsNothing);

    progress.publish({
      first.url: _status(TaskStatus.complete),
      canonical: _status(TaskStatus.failed),
    });
    await tester.pumpAndSettle();
    expect(_row(1), findsNothing);
    progress.publish({first.url: _status(TaskStatus.complete)});
    await tester.pumpAndSettle();
    expect(_row(1), findsOneWidget);
  });

  testWidgets('distant Manga ranges keep source order without new catalog scans', (
    tester,
  ) async {
    final chapters = _CountedChapterList(1600, descending: true);
    await _mount(tester, chapters);

    Future<void> choose(int group) async {
      await tester.tap(
        find.byKey(const ValueKey('manga-chapter-range-menu')),
      );
      await tester.pumpAndSettle();
      final option = find.text('الفصول ${group * 50 + 1}–${(group + 1) * 50}').last;
      await Scrollable.ensureVisible(tester.element(option), alignment: .35);
      await tester.pumpAndSettle();
      await tester.tap(option.hitTestable());
      await tester.pumpAndSettle();
    }

    for (var group = 0; group < 3; group++) {
      await choose(group);
    }
    chapters.reads = 0;
    for (var group = 3; group < 11; group++) {
      await choose(group);
      expect(_row((group + 1) * 50), findsOneWidget);
      expect(_row(group * 50), findsNothing);
    }
    debugPrint('DETAILS0237 Manga source reads on eight new ranges=${chapters.reads}');
    const stock = bool.fromEnvironment('AW_CYCLE0237_STOCK');
    expect(chapters.reads, stock ? 12800 : 0);

    await tester.pumpWidget(const SizedBox());
    await _mount(tester, _CountedChapterList(1600, descending: true, alias: true));
    await choose(1);
    await choose(2);
    await choose(0);
    // The highest row shares an ID with chapter 2 and is legitimately
    // displayed by the old Manga range filter despite being outside it.
    final alias = find.byWidgetPredicate(
      (widget) => widget is MangaChapterRow && widget.chapter.number == 1550,
    );
    expect(alias.hitTestable(), findsOneWidget);
    expect(_row(50), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Manga switching back to a visited adjacent range avoids rescans',
    (tester) async {
      final chapters = _CountedChapterList(1600);
      await _mount(tester, chapters);
      Future<void> choose(String label) async {
        await tester.tap(
          find.byKey(const ValueKey('manga-chapter-range-menu')),
        );
        await tester.pumpAndSettle();
        final option = find.text(label).last;
        // The tall menu centers the previously selected range. Earlier
        // ranges may be above the viewport until the menu itself is scrolled.
        await Scrollable.ensureVisible(tester.element(option), alignment: .35);
        await tester.pumpAndSettle();
        expect(option.hitTestable(), findsOneWidget);
        await tester.tap(option.hitTestable());
        await tester.pumpAndSettle();
      }

      await choose('الفصول 1–50');
      expect(_row(1), findsOneWidget);
      await choose('الفصول 51–100');
      expect(_row(51), findsOneWidget);
      chapters.reads = 0;
      await choose('الفصول 1–50');
      debugPrint('DETAILS0190 revisited range source reads=${chapters.reads}');
      const stock = bool.fromEnvironment('AW_CYCLE0190_STOCK');
      expect(chapters.reads, stock ? 1600 : 0);
      expect(_row(1), findsOneWidget);
      expect(_row(51), findsNothing);
    },
  );
}
