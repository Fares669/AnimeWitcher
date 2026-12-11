import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_continuous_reader.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_continuous_zoom_surface.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_paged_reader.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_page_image.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_load_scheduler.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_webtoon_reader.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_navigation_overlay.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_chapter_transition_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:super_sliver_list/super_sliver_list.dart';
import 'package:visibility_detector/visibility_detector.dart';

void _ignorePage(int _) {}

const _pages = <MangaPage>[
  MangaPage(index: 0, imageUrl: 'https://example.test/0.webp'),
  MangaPage(index: 1, imageUrl: 'https://example.test/1.webp'),
  MangaPage(index: 2, imageUrl: 'https://example.test/2.webp'),
];

void main() {
  test('double-page spreads never pair pages across chapter seams', () {
    for (final singleFirst in <bool>[false, true]) {
      final spreads = mangaReaderPageSpreads(
        pageCount: 7,
        singleFirst: singleFirst,
        sectionStarts: const <int>[3, 5],
      );
      expect(spreads.expand((part) => part), orderedEquals(<int>[0, 1, 2, 3, 4, 5, 6]));
      expect(spreads.any((part) => part.first < 3 && part.last >= 3), isFalse);
      expect(spreads.any((part) => part.first < 5 && part.last >= 5), isFalse);
      expect(spreads.any((part) => part.first == 3), isTrue);
      expect(spreads.any((part) => part.first == 5), isTrue);
    }
  });

  test('preload amount two unlocks pages in ordered pairs', () {
    final controller = MangaReaderLoadBatchController(
      pageCount: 6,
      initialPage: 0,
      batchSize: 2,
    );
    addTearDown(controller.dispose);

    expect(controller.unlockedPages, <int>{0, 1});
    expect(controller.canLoad(2), isFalse);
    expect(controller.canLoad(5), isFalse);

    controller.markSettled(0);
    expect(controller.canLoad(2), isFalse);
    controller.markSettled(1);
    expect(controller.unlockedPages, containsAll(<int>{0, 1, 2, 3}));
    expect(controller.canLoad(4), isFalse);

    controller.markSettled(2);
    controller.markSettled(3);
    expect(controller.canLoad(4), isTrue);
    expect(controller.canLoad(5), isTrue);
  });

  test('preload batches reach back from a mid-list start, nearest first', () {
    expect(
      mangaReaderOrderedPreloadBatches(
        pageCount: 10,
        initialPage: 6,
        batchSize: 3,
      ),
      <List<int>>[
        <int>[6, 7, 8],
        <int>[9],
        <int>[3, 4, 5],
        <int>[0, 1, 2],
      ],
    );

    final controller = MangaReaderLoadBatchController(
      pageCount: 10,
      initialPage: 6,
      batchSize: 3,
    );
    addTearDown(controller.dispose);

    // The nearest pages behind the restored index are immediately eligible
    // alongside the starting forward batch, without waiting for page 9.
    expect(controller.unlockedPages, <int>{3, 4, 5, 6, 7, 8});
    expect(controller.canLoad(5), isTrue);
    expect(controller.canLoad(2), isFalse);
    expect(controller.canLoad(9), isFalse);

    controller.markSettled(5);
    controller.markSettled(4);
    controller.markSettled(3);
    expect(controller.canLoad(2), isTrue,
        reason: 'scrolling upward never waits for forward image downloads');
    expect(controller.canLoad(9), isFalse);

    controller.markSettled(6);
    controller.markSettled(7);
    controller.markSettled(8);
    expect(controller.canLoad(9), isTrue,
        reason: 'the forward preload limit still applies independently');
  });

  test('backward preloading continues when a forward page stalls', () {
    final controller = MangaReaderLoadBatchController(
      pageCount: 10,
      initialPage: 4,
      batchSize: 2,
    );
    addTearDown(controller.dispose);

    expect(controller.unlockedPages, <int>{2, 3, 4, 5});
    controller.markSettled(3);
    controller.markSettled(2);
    expect(controller.canLoad(1), isTrue);
    expect(controller.canLoad(0), isTrue);
    expect(controller.canLoad(6), isFalse);

    controller.markSettled(1);
    controller.markSettled(0);
    expect(controller.canLoad(6), isFalse);
    controller.markSettled(4);
    controller.markSettled(5);
    expect(controller.canLoad(6), isTrue);
    expect(controller.canLoad(7), isTrue);
  });

  test('restored page near chapter end still loads earlier pages', () {
    final controller = MangaReaderLoadBatchController(
      pageCount: 10,
      initialPage: 9,
      batchSize: 2,
    );
    addTearDown(controller.dispose);
    expect(controller.unlockedPages, <int>{7, 8, 9});
    controller.markSettled(8);
    controller.markSettled(7);
    expect(controller.canLoad(6), isTrue);
    expect(controller.canLoad(5), isTrue);
    expect(controller.canLoad(0), isFalse);
  });

  setUpAll(() {
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
  });

  testWidgets('failed reader page exposes Mangayomi retry action', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: MangaPageImage(
            page: MangaPage(
              index: 0,
              imageUrl: 'file:///definitely-missing-reader-page.webp',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('إعادة المحاولة'), findsOneWidget);
    expect(find.byIcon(Icons.refresh_rounded), findsOneWidget);
  });

  testWidgets('Mangayomi navigation overlay places RTL next zone on the left', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 600,
          height: 400,
          child: MangaReaderNavigationOverlay(
            navigationLayout: 4,
            tappingInversion: 0,
            isRtl: true,
            onClose: () {},
          ),
        ),
      ),
    );

    final next = tester.getCenter(find.text('التالي'));
    final previous = tester.getCenter(find.text('السابق'));
    expect(next.dx, lessThan(previous.dx));
  });

  test(
    'chapter transition advances only on forward overscroll at the list end',
    () {
      expect(
        mangaReaderShouldAdvancePastTransition(extentAfter: 0, overscroll: 8),
        isTrue,
      );
      expect(
        mangaReaderShouldAdvancePastTransition(extentAfter: 24, overscroll: 8),
        isFalse,
      );
      expect(
        mangaReaderShouldAdvancePastTransition(extentAfter: 0, overscroll: -8),
        isFalse,
      );
    },
  );

  testWidgets('Mangayomi chapter transition shows current and next chapters', (
    tester,
  ) async {
    const current = MangaChapter(
      id: 'c1',
      mangaId: 'm1',
      url: 'https://example.test/c1',
      name: 'Chapter 1',
    );
    const next = MangaChapter(
      id: 'c2',
      mangaId: 'm1',
      url: 'https://example.test/c2',
      name: 'Chapter 2',
    );

    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('en'),
        home: MangaReaderChapterTransitionPage(
          currentChapter: current,
          nextChapter: next,
          mangaName: 'Reader Manga',
          readerMode: MangaReaderMode.vertical,
        ),
      ),
    );

    expect(find.text('نهاية الفصل'), findsOneWidget);
    expect(find.text('Chapter 1'), findsOneWidget);
    expect(find.text('Chapter 2'), findsOneWidget);
    expect(find.text('الفصل التالي'), findsOneWidget);
  });

  testWidgets('next chapter transition card continues reading', (tester) async {
    var continued = 0;
    const current = MangaChapter(
      id: 'c1',
      mangaId: 'm1',
      url: 'https://example.test/c1',
      name: 'Chapter 1',
    );
    const next = MangaChapter(
      id: 'c2',
      mangaId: 'm1',
      url: 'https://example.test/c2',
      name: 'Chapter 2',
    );

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        home: MangaReaderChapterTransitionPage(
          currentChapter: current,
          nextChapter: next,
          mangaName: 'Reader Manga',
          readerMode: MangaReaderMode.vertical,
          onContinue: () => continued++,
        ),
      ),
    );

    await tester.tap(
      find.byKey(
        const ValueKey<String>('manga-reader-next-chapter-transition'),
      ),
    );
    await tester.pump();

    expect(continued, 1);
  });

  testWidgets('chapter divider shows the finished and next chapters', (
    tester,
  ) async {
    var continued = 0;
    const current = MangaChapter(
      id: 'c1',
      mangaId: 'm1',
      url: 'https://example.test/c1',
      name: 'Chapter 1',
    );
    const next = MangaChapter(
      id: 'c2',
      mangaId: 'm1',
      url: 'https://example.test/c2',
      name: 'Chapter 2',
    );

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        home: MangaReaderChapterDivider(
          currentChapter: current,
          nextChapter: next,
          mangaName: 'Reader Manga',
          onContinue: () => continued++,
        ),
      ),
    );

    expect(find.text('Chapter 1'), findsOneWidget);
    expect(find.text('الفصل التالي'), findsOneWidget);
    expect(find.text('Chapter 2'), findsOneWidget);
    // The divider is a between-chapters strip, not a page of its own.
    expect(find.text('نهاية الفصل'), findsNothing);

    await tester.tap(
      find.byKey(
        const ValueKey<String>('manga-reader-next-chapter-transition'),
      ),
    );
    await tester.pump();
    expect(continued, 1);
  });

  testWidgets('continuous reader advances on its own at the chapter divider', (
    tester,
  ) async {
    var advanced = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: MangaContinuousReader(
          pages: _pages,
          initialPage: 0,
          scrollDirection: Axis.vertical,
          reverse: false,
          settings: const MangaReaderSettings(),
          onPageChanged: (_) {},
          pageBuilder: (_, page) => Text('page-${page.index}'),
          trailingPage: const Text('chapter-transition'),
          onTrailingAdvance: () => advanced++,
        ),
      ),
    );

    // The whole short chapter and its divider fit on screen: reaching the
    // divider is finishing the chapter, with no tap and no overscroll.
    await tester.pump(const Duration(milliseconds: 600));
    expect(advanced, 1);
  });

  testWidgets('continuous reader advances when scrolled to the divider', (
    tester,
  ) async {
    var advanced = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: MangaContinuousReader(
          pages: _pages,
          initialPage: 0,
          scrollDirection: Axis.vertical,
          reverse: false,
          settings: const MangaReaderSettings(),
          onPageChanged: (_) {},
          pageBuilder: (_, page) =>
              SizedBox(height: 500, child: Text('page-${page.index}')),
          trailingPage: const Text('chapter-transition'),
          onTrailingAdvance: () => advanced++,
        ),
      ),
    );
    await tester.pump();
    expect(advanced, 0);

    await tester.drag(find.byType(SuperListView), const Offset(0, -1600));
    await tester.pumpAndSettle();
    expect(advanced, 1);
  });

  testWidgets('a dropped advance is retried on the next approach to the end', (
    tester,
  ) async {
    var advanced = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: MangaContinuousReader(
          pages: _pages,
          initialPage: 0,
          scrollDirection: Axis.vertical,
          reverse: false,
          settings: const MangaReaderSettings(),
          onPageChanged: (_) {},
          pageBuilder: (_, page) =>
              SizedBox(height: 500, child: Text('page-${page.index}')),
          trailingPage: const Text('chapter-transition'),
          onTrailingAdvance: () => advanced++,
        ),
      ),
    );
    await tester.pump();

    await tester.drag(find.byType(SuperListView), const Offset(0, -1600));
    await tester.pumpAndSettle();
    expect(advanced, 1);

    // The first request went nowhere (say a navigation was already in
    // flight). Scrolling away and back to the end must ask again — a
    // latched one-shot guard would leave the reader stuck here forever.
    await tester.drag(find.byType(SuperListView), const Offset(0, 1200));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(SuperListView), const Offset(0, -1600));
    await tester.pumpAndSettle();
    expect(advanced, 2);
  });

  testWidgets('webtoon reports visibility before another frame is needed', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final reported = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: MangaWebtoonReader(
          pages: _pages,
          initialPage: 0,
          controller: controller,
          onPageChanged: reported.add,
          pageBuilder: (_, page) =>
              SizedBox(height: 700, child: Text('page-${page.index}')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(reported, isEmpty);

    controller.jumpTo(720);
    // VisibilityDetector reports at the end of this paint. No second paint,
    // drag, or image decode should be needed to publish the resting page.
    await tester.pump();
    expect(reported, [1]);
  });

  testWidgets('webtoon reports the page on screen for tall pages', (
    tester,
  ) async {
    final reported = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: MangaWebtoonReader(
          pages: _pages,
          initialPage: 0,
          settings: const MangaReaderSettings(),
          onPageChanged: reported.add,
          pageBuilder: (_, page) =>
              SizedBox(height: 1400, child: Text('page-${page.index}')),
        ),
      ),
    );
    await tester.pump();

    // Each page is more than twice the viewport tall, so no page can
    // ever be more than ~43% visible. Reading the second page must
    // still report it: the first page's last fraction cannot be allowed
    // to win forever once it has scrolled away.
    for (var i = 0; i < 10 && (reported.isEmpty || reported.last != 1); i++) {
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(reported, isNotEmpty);
    expect(reported.last, 1);
  });

  testWidgets('webtoon reader advances when scrolled to the divider', (
    tester,
  ) async {
    var advanced = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: MangaWebtoonReader(
          pages: _pages,
          initialPage: 0,
          settings: const MangaReaderSettings(),
          onPageChanged: (_) {},
          pageBuilder: (_, page) =>
              SizedBox(height: 500, child: Text('page-${page.index}')),
          trailingPage: const Text('chapter-transition'),
          onTrailingAdvance: () => advanced++,
        ),
      ),
    );
    await tester.pump();
    expect(advanced, 0);

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -1600));
    await tester.pumpAndSettle();
    expect(advanced, 1);
  });

  testWidgets('continuous reader renders a section divider in the stream', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MangaContinuousReader(
          pages: _pages,
          initialPage: 0,
          scrollDirection: Axis.vertical,
          reverse: false,
          settings: const MangaReaderSettings(),
          onPageChanged: (_) {},
          pageBuilder: (_, page) =>
              SizedBox(height: 500, child: Text('page-${page.index}')),
          sectionDividers: const <int, Widget>{2: Text('between-chapters')},
        ),
      ),
    );
    await tester.pump();

    await tester.drag(find.byType(SuperListView), const Offset(0, -900));
    await tester.pumpAndSettle();

    expect(find.text('between-chapters'), findsOneWidget);
    final dividerY = tester.getTopLeft(find.text('between-chapters')).dy;
    expect(dividerY, greaterThan(tester.getTopLeft(find.text('page-1')).dy));
    expect(dividerY, lessThan(tester.getTopLeft(find.text('page-2')).dy));
  });

  testWidgets('webtoon reader renders a section divider in the stream', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MangaWebtoonReader(
          pages: _pages,
          initialPage: 0,
          settings: const MangaReaderSettings(),
          onPageChanged: (_) {},
          pageBuilder: (_, page) =>
              SizedBox(height: 500, child: Text('page-${page.index}')),
          sectionDividers: const <int, Widget>{2: Text('between-chapters')},
        ),
      ),
    );
    await tester.pump();

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -900));
    await tester.pumpAndSettle();

    expect(find.text('between-chapters'), findsOneWidget);
    final dividerY = tester.getTopLeft(find.text('between-chapters')).dy;
    expect(dividerY, greaterThan(tester.getTopLeft(find.text('page-1')).dy));
    expect(dividerY, lessThan(tester.getTopLeft(find.text('page-2')).dy));
  });

  testWidgets('paged reader appends Mangayomi chapter transition page', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MangaPagedReader(
          pages: _pages,
          initialPage: 0,
          rtl: false,
          onPageChanged: (_) {},
          pageBuilder: (_, page) => Text('page-${page.index}'),
          trailingPage: const Text('chapter-transition'),
        ),
      ),
    );

    final view = tester.widget<PageView>(find.byType(PageView));
    expect(view.childrenDelegate.estimatedChildCount, _pages.length + 1);
  });

  testWidgets('continuous reader appends Mangayomi chapter transition page', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MangaContinuousReader(
          pages: _pages,
          initialPage: 0,
          scrollDirection: Axis.vertical,
          reverse: false,
          settings: const MangaReaderSettings(),
          onPageChanged: (_) {},
          pageBuilder: (_, page) => Text('page-${page.index}'),
          trailingPage: const Text('chapter-transition'),
        ),
      ),
    );

    expect(find.byType(SuperListView), findsOneWidget);
    expect(find.text('chapter-transition'), findsOneWidget);
  });

  testWidgets('webtoon appends Mangayomi chapter transition page', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MangaWebtoonReader(
          pages: _pages,
          initialPage: 0,
          settings: const MangaReaderSettings(),
          onPageChanged: (_) {},
          pageBuilder: (_, page) =>
              SizedBox(height: 300, child: Text('page-${page.index}')),
          trailingPage: const Text('chapter-transition'),
        ),
      ),
    );

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -1200));
    await tester.pumpAndSettle();

    expect(find.text('chapter-transition'), findsOneWidget);
  });

  testWidgets('vertical reader pages along the vertical axis', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MangaPagedReader(
          pages: _pages,
          initialPage: 0,
          rtl: false,
          scrollDirection: Axis.vertical,
          onPageChanged: (_) {},
          pageBuilder: (_, page) => Text('page-${page.index}'),
        ),
      ),
    );

    final view = tester.widget<PageView>(find.byType(PageView));
    expect(view.scrollDirection, Axis.vertical);
  });

  testWidgets('horizontal continuous RTL reader reverses its list', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MangaContinuousReader(
          pages: _pages,
          initialPage: 0,
          scrollDirection: Axis.horizontal,
          reverse: true,
          settings: const MangaReaderSettings(),
          onPageChanged: (_) {},
          pageBuilder: (_, page) => Text('page-${page.index}'),
        ),
      ),
    );

    expect(find.byType(SuperListView), findsOneWidget);
    final scrollable = tester.widget<Scrollable>(
      find
          .descendant(
            of: find.byType(SuperListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(scrollable.axisDirection, AxisDirection.left);
  });

  testWidgets('double page renders a pair in one paged viewport', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MangaPagedReader(
          pages: _pages,
          initialPage: 0,
          rtl: true,
          doublePage: true,
          settings: const MangaReaderSettings(),
          onPageChanged: (_) {},
          pageBuilder: (_, page) => Text('page-${page.index}'),
        ),
      ),
    );

    expect(find.text('page-0'), findsOneWidget);
    expect(find.text('page-1'), findsOneWidget);
  });

  testWidgets('vertical continuous double page renders one spread', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MangaContinuousReader(
          pages: _pages,
          initialPage: 0,
          scrollDirection: Axis.vertical,
          reverse: false,
          doublePage: true,
          settings: const MangaReaderSettings(),
          onPageChanged: (_) {},
          pageBuilder: (_, page) =>
              SizedBox(height: 300, child: Text('page-${page.index}')),
        ),
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('manga-reader-continuous-double-page')),
      findsOneWidget,
    );
    expect(find.text('page-0'), findsOneWidget);
    expect(find.text('page-1'), findsOneWidget);
    expect(find.byType(SuperListView), findsOneWidget);
  });

  testWidgets('webtoon double page renders one vertical spread', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MangaWebtoonReader(
          pages: _pages,
          initialPage: 0,
          doublePage: true,
          settings: const MangaReaderSettings(),
          onPageChanged: (_) {},
          pageBuilder: (_, page) =>
              SizedBox(height: 300, child: Text('page-${page.index}')),
        ),
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('manga-reader-webtoon-double-page')),
      findsOneWidget,
    );
    expect(find.text('page-0'), findsOneWidget);
    expect(find.text('page-1'), findsOneWidget);
  });

  testWidgets('double page shares one Mangayomi zoom surface', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MangaPagedReader(
          pages: _pages,
          initialPage: 0,
          rtl: true,
          doublePage: true,
          settings: const MangaReaderSettings(),
          onPageChanged: (_) {},
          pageBuilder: (_, page) => Text('page-${page.index}'),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(InteractiveViewer), findsOneWidget);
  });

  testWidgets('continuous zoom leaves one-finger scroll native', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 400,
          child: MangaContinuousReader(
            pages: _pages,
            initialPage: 0,
            scrollDirection: Axis.vertical,
            reverse: false,
            settings: const MangaReaderSettings(),
            controller: controller,
            onPageChanged: (_) {},
            pageBuilder: (_, page) =>
                SizedBox(height: 320, child: Text('page-${page.index}')),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(controller.offset, 0);
    await tester.drag(find.byType(SuperListView), const Offset(0, -300));
    await tester.pumpAndSettle();

    expect(controller.offset, greaterThan(0));
  });

  testWidgets('continuous reader resumes at the persisted page index', (
    tester,
  ) async {
    final controller = ScrollController();
    final reported = <int>[];
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 360,
          child: MangaContinuousReader(
            pages: _pages,
            initialPage: 2,
            scrollDirection: Axis.vertical,
            reverse: false,
            settings: const MangaReaderSettings(),
            controller: controller,
            onPageChanged: reported.add,
            pageBuilder: (_, page) =>
                SizedBox(height: 500, child: Text('page-${page.index}')),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();

    expect(controller.hasClients, isTrue);
    expect(controller.offset, greaterThan(0));
    expect(find.text('page-2'), findsOneWidget);
    expect(reported, isNot(contains(0)));
  });

  testWidgets('continuous reader applies Mangayomi preload cache extent', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(size: Size(400, 300)),
          child: SizedBox(
            width: 400,
            height: 300,
            child: MangaContinuousReader(
              pages: _pages,
              initialPage: 0,
              scrollDirection: Axis.vertical,
              reverse: false,
              settings: MangaReaderSettings(pagePreloadAmount: 6),
              onPageChanged: _ignorePage,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(
      mangaReaderPreloadCacheExtent(
        settings: const MangaReaderSettings(pagePreloadAmount: 6),
        viewport: const Size(400, 300),
        axis: Axis.vertical,
      ),
      closeTo(1440, 0.001),
    );
  });

  testWidgets('webtoon applies Mangayomi preload cache extent', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(size: Size(400, 300)),
          child: SizedBox(
            width: 400,
            height: 300,
            child: MangaWebtoonReader(
              pages: _pages,
              initialPage: 0,
              settings: MangaReaderSettings(pagePreloadAmount: 6),
              onPageChanged: _ignorePage,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final scroll = tester.widget<CustomScrollView>(
      find.byType(CustomScrollView),
    );
    expect(scroll.scrollCacheExtent?.value, closeTo(1440, 0.001));
  });

  test('continuous reader routes loaded wide pages through split logic', () {
    expect(
      mangaContinuousPageSlices(
        settings: const MangaReaderSettings(splitWidePages: true),
        imageSize: const Size(8, 4),
        isRtl: false,
        doublePageActive: false,
        hasCustomPageBuilder: false,
      ),
      const <MangaReaderPageSlice>[
        MangaReaderPageSlice.left,
        MangaReaderPageSlice.right,
      ],
    );
    expect(
      mangaContinuousPageSlices(
        settings: const MangaReaderSettings(splitWidePages: true),
        imageSize: const Size(8, 4),
        isRtl: true,
        doublePageActive: false,
        hasCustomPageBuilder: false,
      ),
      const <MangaReaderPageSlice>[
        MangaReaderPageSlice.right,
        MangaReaderPageSlice.left,
      ],
    );
  });

  testWidgets('continuous reader uses one shared Mangayomi zoom surface', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MangaContinuousReader(
          pages: _pages,
          initialPage: 0,
          scrollDirection: Axis.vertical,
          reverse: false,
          settings: const MangaReaderSettings(),
          onPageChanged: (_) {},
          pageBuilder: (_, page) =>
              SizedBox(height: 300, child: Text('page-${page.index}')),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(MangaContinuousZoomSurface), findsOneWidget);
  });

  testWidgets('webtoon uses one shared Mangayomi zoom surface', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MangaWebtoonReader(
          pages: _pages,
          initialPage: 0,
          settings: const MangaReaderSettings(),
          onPageChanged: (_) {},
          pageBuilder: (_, page) =>
              SizedBox(height: 300, child: Text('page-${page.index}')),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(MangaContinuousZoomSurface), findsOneWidget);
  });

  testWidgets('webtoon applies side padding and optional page gaps', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MangaWebtoonReader(
          pages: _pages,
          initialPage: 0,
          settings: const MangaReaderSettings(
            webtoonSidePadding: 10,
            showPageGaps: false,
          ),
          onPageChanged: (_) {},
          pageBuilder: (_, page) =>
              SizedBox(height: 300, child: Text('page-${page.index}')),
        ),
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey('manga-reader-webtoon-padding')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('manga-reader-page-gap')), findsNothing);
  });
}
