import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_continuous_reader.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_webtoon_double_layout.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:super_sliver_list/super_sliver_list.dart';
import 'package:visibility_detector/visibility_detector.dart';

const _markWork = bool.fromEnvironment('READER09_DOUBLE_WORK');

void _phase(String name) {
  if (_markWork) print('READER09_PHASE $name');
}

List<MangaPage> _pages(int count) => [
  for (var page = 0; page < count; page++)
    MangaPage(index: page, imageUrl: 'fixture:$page'),
];

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void _readerTest(String name, WidgetTesterCallback run) {
  testWidgets(name, (tester) async {
    final visibility = VisibilityDetectorController.instance;
    final previous = visibility.updateInterval;
    visibility.updateInterval = Duration.zero;
    try {
      await run(tester);
    } finally {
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

List<({int first, int? second, bool divider})> _stockRows(
  int pageCount,
  bool singleFirst,
  Iterable<int> starts,
) {
  final boundaries = starts.toSet();
  return [
    for (final spread in mangaReaderPageSpreads(
      pageCount: pageCount,
      singleFirst: singleFirst,
      sectionStarts: starts,
    )) ...[
      if (boundaries.contains(spread.first))
        (first: spread.first, second: null, divider: true),
      (
        first: spread.first,
        second: spread.length == 2 ? spread[1] : null,
        divider: false,
      ),
    ],
  ];
}

void main() {
  test(
    'arithmetic merged chapter spreads match the eager reference exactly',
    () {
      for (final count in [0, 1, 2, 7, 127, 128, 1800]) {
        for (final singleFirst in [false, true]) {
          for (final starts in [
            const <int>[],
            [count - 1, 0, 7, -1, count, 17, 7, 147, 143, 144],
          ]) {
            final expected = _stockRows(count, singleFirst, starts);
            final layout = MangaWebtoonDoubleLayout(
              pageCount: count,
              singleFirst: singleFirst,
              dividerPages: starts,
            );
            expect(layout.rowCount, expected.length);
            for (var row = 0; row < expected.length; row++) {
              expect(layout.rowAt(row), expected[row]);
              if (!expected[row].divider) {
                expect(layout.rowForPage(expected[row].first), row);
                if (expected[row].second case final page?) {
                  expect(layout.rowForPage(page), row);
                }
              }
            }
          }
        }
      }
    },
  );

  for (final singleFirst in [false, true]) {
    _readerTest(
      'connected 1800-page paired reader resumes and appends, singleFirst=$singleFirst',
      (tester) async {
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        final pages = _pages(1800);
        const target = 144;
        final dividers = <int, Widget>{
          147: const SizedBox(height: 20, child: Text('seam-147')),
          0: const SizedBox(height: 20, child: Text('opening')),
          143: const SizedBox(height: 20, child: Text('seam-143')),
          1797: const SizedBox(height: 20, child: Text('seam-1797')),
        };
        final reports = <int>[];
        Widget reader(List<MangaPage> content, {bool gaps = false}) =>
            MaterialApp(
              home: MangaContinuousReader(
                pages: content,
                controller: scroll,
                initialPage: target,
                scrollDirection: Axis.vertical,
                reverse: false,
                doublePage: true,
                settings: MangaReaderSettings(
                  doublePageSingleFirstPage: singleFirst,
                  webtoonSidePadding: 0,
                  pagePreloadAmount: 2,
                  showPageGaps: gaps,
                ),
                sectionDividers: dividers,
                trailingPage: const SizedBox(height: 80, child: Text('end')),
                onPageChanged: reports.add,
                pageBuilder: (_, page) => SizedBox(
                  height: 128,
                  child: Center(child: Text('projected-${page.index}')),
                ),
              ),
            );
        final list = find.byType(SuperListView, skipOffstage: false);
        int count() => tester
            .widget<SuperListView>(list)
            .childrenDelegate
            .estimatedChildCount!;
        Finder label(int page) => find.text('projected-$page');

        _phase('paired-cold-$singleFirst');
        await tester.pumpWidget(reader(pages));
        await _frames(tester);
        final expected = _stockRows(pages.length, singleFirst, dividers.keys);
        expect(count(), expected.length + 1);
        final pair = expected.singleWhere(
          (row) =>
              !row.divider && (row.first == target || row.second == target),
        );
        expect(pair.second, isNotNull);
        expect(label(pair.first), findsOneWidget);
        expect(label(pair.second!), findsOneWidget);
        expect(
          tester.getRect(label(pair.first)).top,
          tester.getRect(label(pair.second!)).top,
        );
        expect(
          tester.getRect(label(pair.first)).left,
          lessThan(tester.getRect(label(pair.second!)).left),
        );
        expect(find.text('opening'), findsNothing);
        final seamTop = tester.getTopLeft(find.text('seam-147')).dy;
        expect(seamTop, greaterThan(tester.getTopLeft(label(target)).dy));
        expect(seamTop, lessThan(tester.getTopLeft(label(147)).dy));

        _phase('paired-warm-$singleFirst');
        for (var i = 0; i < 6; i++) {
          await tester.pumpWidget(reader(pages, gaps: i.isEven));
          await _frames(tester);
          expect(label(target), findsOneWidget);
        }

        _phase('paired-append-$singleFirst');
        dividers[147] = const SizedBox(height: 20, child: Text('updated-147'));
        dividers[1800] = const SizedBox(
          height: 20,
          child: Text('appended-1800'),
        );
        final appended = [...pages, ..._pages(1840).skip(1800)];
        await tester.pumpWidget(reader(appended));
        await _frames(tester);
        expect(
          count(),
          _stockRows(appended.length, singleFirst, dividers.keys).length + 1,
        );
        expect(label(target), findsOneWidget);
        expect(find.text('updated-147'), findsOneWidget);
        expect(find.text('seam-147'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  _readerTest(
    'short paired chapters retain their projection and divider placement',
    (tester) async {
      _phase('short-paired-control');
      await tester.pumpWidget(
        MaterialApp(
          home: MangaContinuousReader(
            pages: _pages(127),
            initialPage: 0,
            scrollDirection: Axis.vertical,
            reverse: false,
            doublePage: true,
            settings: const MangaReaderSettings(
              doublePageSingleFirstPage: false,
              webtoonSidePadding: 0,
            ),
            sectionDividers: const {
              0: SizedBox(height: 10, child: Text('short-start')),
            },
            onPageChanged: (_) {},
            pageBuilder: (_, page) => SizedBox(
              height: 96,
              child: Center(child: Text('short-${page.index}')),
            ),
          ),
        ),
      );
      await _frames(tester);
      final list = tester.widget<SuperListView>(
        find.byType(SuperListView, skipOffstage: false),
      );
      expect(list.childrenDelegate.estimatedChildCount, 65);
      expect(find.text('short-start'), findsOneWidget);
      expect(find.text('short-0'), findsOneWidget);
      expect(find.text('short-1'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('short-0')).dy,
        tester.getTopLeft(find.text('short-1')).dy,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
