import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_continuous_reader.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_continuous_plain_layout.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_paged_split_layout.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_page_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:super_sliver_list/super_sliver_list.dart';
import 'package:visibility_detector/visibility_detector.dart';

List<MangaPage> _pages(int count) => List.generate(
  count,
  (i) => MangaPage(
    index: i,
    imageUrl: 'file:///__reader_layout_fixture_missing__/$i.jpg',
  ),
);

Finder _row(int page, [String slice = 'full']) =>
    find.byKey(ValueKey<String>('manga-continuous-$page-$page:$slice'));

Finder _image(int page, [String slice = 'full']) => find.descendant(
  of: _row(page, slice),
  matching: find.byType(MangaPageImage),
);

void _readerTest(String description, WidgetTesterCallback run) {
  testWidgets(description, (tester) async {
    final visibility = VisibilityDetectorController.instance;
    final previous = visibility.updateInterval;
    visibility.updateInterval = Duration.zero;
    try {
      await run(tester);
    } finally {
      // Always unmount while visibility callbacks still run per frame. A
      // failed assertion must not leave a timer for the following fixture.
      try {
        await tester.pumpWidget(const SizedBox.shrink());
        visibility.notifyNow();
        await tester.pump();
      } finally {
        visibility.updateInterval = previous;
      }
    }
  });
}

const _markWork = bool.fromEnvironment('READER_SPLIT_WORK');

void _phase(String label) {
  if (_markWork) {
    // ignore: avoid_print
    print('READER07_PHASE $label');
  }
}

// Cached neighbours may include not-yet-admitted rows with an active spinner.
Future<void> _flushReader(WidgetTester tester) async {
  for (var frame = 0; frame < 5; frame++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  test('virtual split spread plus chapter seams matches eager rows and anchors', () {
    for (final count in [0, 1, 2, 17, 127, 128, 240, 1800]) {
      for (final stride in [1, 2, 17, 138]) {
        final wide = <int>{-1, count, count + 1};
        final dividers = <int>{-2, count, count + 2};
        for (var page = 0; page < count; page += stride) {
          wide.add(page);
        }
        // Nonmonotonic, overlapping and consecutive seam/half positions.
        for (var page = count - 1; page >= 0; page -= stride + 1) {
          dividers.add(page);
        }
        if (count > 1) dividers.addAll([0, 1, count - 1]);
        final expected = <({int page, int part, bool divider})>[
          for (var page = 0; page < count; page++) ...[
            if (dividers.contains(page))
              (page: page, part: 0, divider: true),
            (page: page, part: wide.contains(page) ? 1 : 0, divider: false),
            if (wide.contains(page))
              (page: page, part: 2, divider: false),
          ],
        ];
        final split = MangaPagedSplitLayout(pageCount: count, widePages: wide);
        final rows = MangaContinuousPlainLayout(split.length, [
          for (final page in dividers)
            if (page >= 0 && page < count) split.spreadForPage(page),
        ]);
        // Embedding inputs may mutate after snapshot creation. Neither
        // existing projection may observe those later mutations.
        wide.clear();
        dividers.clear();
        expect(rows.length, expected.length);
        for (var row = 0; row < expected.length; row++) {
          final spread = rows.pageOrDividerAt(row);
          final divider = spread < 0;
          final part = split.at(divider ? ~spread : spread);
          expect(
            (page: part.page, part: divider ? 0 : part.part, divider: divider),
            expected[row],
          );
          if (!divider && part.part != 2) {
            expect(rows.rowForPage(split.spreadForPage(part.page)), row);
          }
        }
      }
    }
  });
  _readerTest('long split reader resumes and appends at the same seam', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final pages = _pages(1800);
    final dividers = <int, Widget>{
      0: const SizedBox(height: 32, child: Text('opening')),
      143: const SizedBox(height: 32, child: Text('before-143')),
      144: const SizedBox(height: 32, child: Text('before-144')),
      1799: const SizedBox(height: 32, child: Text('last seam')),
    };
    final reports = <int>[];
    Widget reader(List<MangaPage> content, {bool gap = false}) => MaterialApp(
      home: MangaContinuousReader(
        pages: content,
        controller: controller,
        initialPage: 143,
        scrollDirection: Axis.vertical,
        reverse: false,
        settings: MangaReaderSettings(
          splitWidePages: true,
          showPageGaps: gap,
          pagePreloadAmount: 2,
        ),
        sectionDividers: dividers,
        trailingPage: const SizedBox(height: 120, child: Text('tail')),
        onPageChanged: reports.add,
      ),
    );
    SliverChildDelegate delegate() => tester
        .widget<SuperListView>(find.byType(SuperListView))
        .childrenDelegate;

    _phase('long-cold-resume');
    await tester.pumpWidget(reader(pages));
    await _flushReader(tester);

    expect(delegate().estimatedChildCount, 1805);
    expect(_row(143), findsOneWidget);
    expect(_row(144), findsOneWidget);
    expect(find.text('opening'), findsNothing);
    final top = tester.getTopLeft(_row(143)).dy;
    final seam = tester.getTopLeft(find.text('before-144')).dy;
    expect(seam, greaterThan(top));
    expect(seam, lessThan(tester.getTopLeft(_row(144)).dy));

    _phase('long-portrait-size');
    tester.widget<MangaPageImage>(_image(143)).onImageSize!(
      const Size(100, 160),
    );
    await tester.pump();
    expect(_row(143), findsOneWidget);
    expect(_row(143, 'left'), findsNothing);

    _phase('long-warm-rebuilds');
    for (var i = 0; i < 8; i++) {
      await tester.pumpWidget(reader(pages, gap: i.isEven));
      await _flushReader(tester);
      expect(_row(143), findsOneWidget);
    }

    _phase('long-append-mutated-seam');
    dividers[144] = const SizedBox(height: 32, child: Text('new-144'));
    final extra = [...pages, ..._pages(1840).skip(1800)];
    await tester.pumpWidget(reader(extra));
    await _flushReader(tester);
    expect(delegate().estimatedChildCount, 1845);
    expect(_row(143), findsOneWidget);
    expect(_row(144), findsOneWidget);
    expect(find.text('new-144'), findsOneWidget);
    expect(find.text('before-144'), findsNothing);
    expect(reports.every((index) => index >= 143), isTrue);
    expect(tester.takeException(), isNull);
  });

  for (final reverse in [false, true]) {
    _readerTest('continuous split adds and removes a row (reverse=$reverse)', (
      tester,
    ) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final pages = _pages(240);
      Widget reader({bool invert = false, bool split = true}) => MaterialApp(
        home: MangaContinuousReader(
          controller: controller,
          pages: pages,
          initialPage: 0,
          scrollDirection: Axis.horizontal,
          reverse: reverse,
          settings: MangaReaderSettings(
            splitWidePages: split,
            showPageGaps: false,
            dualPageInvert: invert,
            pagePreloadAmount: 2,
          ),
          sectionDividers: const {1: SizedBox(width: 64, child: Text('seam'))},
          onPageChanged: (_) {},
        ),
      );
      // Read the actual list without asking Flutter to visit onstage children:
      // removed keep-alive crop rows can be attached but not laid out.
      final listFinder = find.byType(SuperListView, skipOffstage: false);
      SuperListView list() => tester.widget<SuperListView>(listFinder);
      int rows() => list().childrenDelegate.estimatedChildCount!;

      _phase('medium-cold-$reverse');
      await tester.pumpWidget(reader());
      await _flushReader(tester);
      expect(rows(), 241);
      expect(_row(0), findsOneWidget);
      final notifySize = tester.widget<MangaPageImage>(_image(0)).onImageSize!;

      Future<void> jumpTo(int row) async {
        list().listController!.jumpToItem(
          index: row,
          scrollController: controller,
          alignment: 0,
        );
        await _flushReader(tester);
      }

      Future<void> expectCrops({
        required bool rightFirst,
        required double halfWidth,
      }) async {
        expect(rows(), 242);
        expect(_row(0), findsNothing);
        final viewport = tester.getRect(listFinder);
        final order = rightFirst ? ['right', 'left'] : ['left', 'right'];
        for (var index = 0; index < order.length; index++) {
          await jumpTo(index);
          final slice = order[index];
          final image = _image(0, slice);
          expect(image, findsOneWidget);
          expect(tester.getRect(image).overlaps(viewport), isTrue);
          expect(
            tester.widget<MangaPageImage>(image).sourceRect,
            Rect.fromLTWH(slice == 'right' ? halfWidth : 0, 0, halfWidth, 100),
          );
        }
        await jumpTo(2);
        expect(find.text('seam'), findsOneWidget);
        await jumpTo(0);
      }

      _phase('medium-first-wide-$reverse');
      notifySize(const Size(200, 100));
      await _flushReader(tester);
      await expectCrops(rightFirst: reverse, halfWidth: 100);

      _phase('medium-wide-resize-$reverse');
      notifySize(const Size(220, 100));
      await _flushReader(tester);
      await expectCrops(rightFirst: reverse, halfWidth: 110);

      _phase('medium-invert-$reverse');
      await tester.pumpWidget(reader(invert: true));
      await _flushReader(tester);
      await expectCrops(rightFirst: !reverse, halfWidth: 110);

      _phase('medium-last-wide-removed-$reverse');
      notifySize(const Size(100, 160));
      await _flushReader(tester);
      Future<void> expectFullLeadingPage() async {
        expect(rows(), 241);
        await jumpTo(0);
        final widget = find.byKey(
          const ValueKey<String>('manga-continuous-0-0:full'),
          skipOffstage: false,
        );
        final image = find.descendant(
          of: widget,
          matching: find.byType(MangaPageImage, skipOffstage: false),
          skipOffstage: false,
        );
        expect(image, findsOneWidget);
        expect(
          tester.getRect(image).overlaps(tester.getRect(listFinder)),
          isTrue,
        );
        expect(tester.widget<MangaPageImage>(image).sourceRect, isNull);
      }

      await expectFullLeadingPage();

      _phase('medium-split-disabled-$reverse');
      await tester.pumpWidget(reader(split: false));
      await _flushReader(tester);
      await expectFullLeadingPage();
      expect(tester.takeException(), isNull);
    });
  }

  _readerTest('short and double-page layouts retain the same row counts', (
    tester,
  ) async {
    Widget reader({required int count, required bool doublePage}) =>
        MaterialApp(
          home: MangaContinuousReader(
            key: ValueKey<int>(count),
            pages: _pages(count),
            initialPage: 0,
            scrollDirection: Axis.vertical,
            reverse: false,
            doublePage: doublePage,
            settings: const MangaReaderSettings(
              splitWidePages: true,
              doublePageSingleFirstPage: false,
            ),
            onPageChanged: (_) {},
          ),
        );
    int rows() => tester
        .widget<SuperListView>(find.byType(SuperListView))
        .childrenDelegate
        .estimatedChildCount!;

    _phase('short-split-control');
    await tester.pumpWidget(reader(count: 127, doublePage: false));
    await _flushReader(tester);
    expect(rows(), 127);
    expect(_row(0), findsOneWidget);

    _phase('double-page-control');
    await tester.pumpWidget(reader(count: 240, doublePage: true));
    await _flushReader(tester);
    expect(rows(), 120);
    expect(
      find.byKey(const ValueKey('manga-reader-continuous-double-page')),
      findsWidgets,
    );
    expect(tester.takeException(), isNull);
  });
}
