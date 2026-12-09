import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_webtoon_double_layout.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_webtoon_reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

void main() {
  testWidgets('double-page layout refreshes divider widgets and grouping', (
    tester,
  ) async {
    final oldInterval = VisibilityDetectorController.instance.updateInterval;
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
    addTearDown(() {
      VisibilityDetectorController.instance.updateInterval = oldInterval;
    });
    final pages = List.generate(
      8,
      (i) => MangaPage(index: i, imageUrl: 'page:$i'),
    );
    const opening = SizedBox(height: 27);
    const replacement = SizedBox(height: 29);
    var divider = <int, Widget>{3: opening};
    var singleFirst = true;
    late StateSetter update;

    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (_, setState) {
            update = setState;
            return MangaWebtoonReader(
              pages: pages,
              initialPage: 3,
              doublePage: true,
              settings: MangaReaderSettings(
                doublePageSingleFirstPage: singleFirst,
              ),
              onPageChanged: (_) {},
              pageBuilder: (_, _) => const SizedBox(height: 80),
              sectionDividers: divider,
            );
          },
        ),
      ),
    );

    List<Object?> firstVisibleAndDivider() {
      final finder = find.byType(CustomScrollView);
      final scroll = tester.widget<CustomScrollView>(finder);
      final context = tester.element(finder);
      final slivers = scroll.slivers.whereType<SliverList>().toList();
      final before = slivers.first.delegate as SliverChildBuilderDelegate;
      final center = slivers.last.delegate as SliverChildBuilderDelegate;
      final row = center.builder(context, 0) as KeepAlive;
      // The leading sliver grows backward from the center.
      return [row.child.key, before.builder(context, 0)];
    }

    expect(firstVisibleAndDivider(), [
      const ValueKey<String>('manga-webtoon-3-3'),
      opening,
    ]);
    update(() => divider = {3: replacement});
    await tester.pump();
    expect(firstVisibleAndDivider(), [
      const ValueKey<String>('manga-webtoon-3-3'),
      replacement,
    ]);
    update(() => singleFirst = false);
    await tester.pump();
    expect(firstVisibleAndDivider(), [
      const ValueKey<String>('manga-webtoon-3-3-4'),
      replacement,
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
  test('sorted and shuffled chapter boundaries are consumed once', () {
    for (final singleFirst in [false, true]) {
      final expected = MangaWebtoonDoubleLayout(
        pageCount: 12,
        singleFirst: singleFirst,
        dividerPages: const [0, 3, 7],
      );
      for (final boundaries in [
        [-1, 0, 0, 3, 3, 7, 7, 12, 15],
        [12, 7, 3, -1, 7, 0, 3, 0, 15],
      ]) {
        var reads = 0;
        Iterable<int> seamSource() sync* {
          reads++;
          yield* boundaries;
        }

        final layout = MangaWebtoonDoubleLayout(
          pageCount: 12,
          singleFirst: singleFirst,
          dividerPages: seamSource(),
        );
        expect(reads, 1);
        expect(layout.rowCount, expected.rowCount);
        for (var row = 0; row < layout.rowCount; row++) {
          expect(layout.rowAt(row), expected.rowAt(row));
        }
        for (var page = 0; page < 12; page++) {
          expect(layout.rowForPage(page), expected.rowForPage(page));
        }
      }
    }
  });

  test('paired Webtoon section math keeps every old row and resume anchor', () {
    for (final pageCount in [0, 1, 2, 3, 8, 24, 155, 2400]) {
      for (final singleFirst in [false, true]) {
        final dividers = <int>{
          -1,
          0,
          2,
          5,
          37,
          51,
          60,
          pageCount,
          pageCount + 2,
        };
        final legacy = <({int first, int? second, bool divider})>[
          for (final spread in mangaReaderPageSpreads(
            pageCount: pageCount,
            singleFirst: singleFirst,
            sectionStarts: dividers,
          )) ...[
            if (dividers.contains(spread.first))
              (first: spread.first, second: null, divider: true),
            (
              first: spread.first,
              second: spread.length == 2 ? spread[1] : null,
              divider: false,
            ),
          ],
        ];
        final layout = MangaWebtoonDoubleLayout(
          pageCount: pageCount,
          singleFirst: singleFirst,
          dividerPages: dividers,
        );
        expect(layout.rowCount, legacy.length);
        for (var row = 0; row < legacy.length; row++) {
          final ref = legacy[row];
          expect(layout.rowAt(row), ref);
          if (ref.divider) continue;
          expect(layout.rowForPage(ref.first), row);
          if (ref.second case final page?) {
            expect(layout.rowForPage(page), row);
          }
        }
        expect(layout.rowForPage(-1), 0);
        expect(layout.rowForPage(pageCount), 0);
        expect(() => layout.rowAt(layout.rowCount), throwsRangeError);
      }
    }
  });
}
