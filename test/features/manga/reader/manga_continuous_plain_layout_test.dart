import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_continuous_plain_layout.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_continuous_reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

void main() {
  test('plain continuous rows match expanded pages, dividers and anchors', () {
    for (final pages in [0, 1, 2, 17, 127, 128, 129, 240, 1_800]) {
      for (final width in [1, 2, 15, 127, 800]) {
        final seams = <int>{-3, pages, pages + 1};
        for (var p = pages - 1; p >= 0; p -= width) {
          seams.add(p);
        }
        final layout = MangaContinuousPlainLayout(pages, seams);
        final expected = [
          for (var p = 0; p < pages; p++) ...[if (seams.contains(p)) ~p, p],
        ];
        expect(layout.length, expected.length);
        for (var i = 0; i < expected.length; i++) {
          expect(layout.pageOrDividerAt(i), expected[i]);
          if (expected[i] >= 0) expect(layout.rowForPage(expected[i]), i);
        }
        expect(layout.rowForPage(-1), 0);
        expect(layout.rowForPage(pages), 0);
        expect(() => layout.pageOrDividerAt(-1), throwsRangeError);
        expect(() => layout.pageOrDividerAt(layout.length), throwsRangeError);
      }
    }
  });

  testWidgets(
    'a long continuous chapter resumes at the same divider and page',
    (tester) async {
      final visibility = VisibilityDetectorController.instance;
      final previous = visibility.updateInterval;
      visibility.updateInterval = Duration.zero;
      addTearDown(() => visibility.updateInterval = previous);
      final pages = List.generate(
        240,
        (i) => MangaPage(index: i, imageUrl: 'fixture:$i'),
      );
      final offset = ScrollController();
      addTearDown(offset.dispose);
      final dividers = <int, Widget>{
        0: const SizedBox(height: 32, child: Text('opening')),
        143: const SizedBox(height: 32, child: Text('before-143')),
        144: const SizedBox(height: 32, child: Text('before-144')),
        239: const SizedBox(height: 32, child: Text('before-last')),
      };
      final reports = <int>[];
      Widget surface() => MaterialApp(
        home: MangaContinuousReader(
          pages: pages,
          controller: offset,
          initialPage: 143,
          scrollDirection: Axis.vertical,
          reverse: false,
          settings: MangaReaderSettings(showPageGaps: false),
          sectionDividers: dividers,
          onPageChanged: reports.add,
          pageBuilder: (_, page) => SizedBox(
            height: 128,
            child: Center(child: Text('fixture-page-${page.index}')),
          ),
        ),
      );
      await tester.pumpWidget(surface());
      await tester.pumpAndSettle();
      expect(find.text('fixture-page-143'), findsOneWidget);
      expect(find.text('fixture-page-144'), findsOneWidget);
      expect(find.text('opening'), findsNothing);
      final next = tester.getTopLeft(find.text('before-144')).dy;
      expect(
        next,
        greaterThan(tester.getTopLeft(find.text('fixture-page-143')).dy),
      );
      expect(
        next,
        lessThan(tester.getTopLeft(find.text('fixture-page-144')).dy),
      );
      dividers[144] = const SizedBox(
        height: 32,
        child: Text('replacement-144'),
      );
      await tester.pumpWidget(surface());
      await tester.pumpAndSettle();
      expect(find.text('replacement-144'), findsOneWidget);
      expect(find.text('before-144'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
