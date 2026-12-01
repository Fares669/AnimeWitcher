import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_webtoon_reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

void main() {
  testWidgets(
    'single Webtoon seam rows track changed maps and chapter growth',
    (tester) async {
      final detectors = VisibilityDetectorController.instance;
      final interval = detectors.updateInterval;
      detectors.updateInterval = Duration.zero;
      addTearDown(() => detectors.updateInterval = interval);

      const seam = SizedBox(key: ValueKey('seam'), height: 40);
      final controller = ScrollController();
      addTearDown(controller.dispose);

      Future<void> render(int count, Map<int, Widget> dividers) async {
        final pages = [
          for (var index = 0; index < count; index++)
            MangaPage(index: index, imageUrl: 'test:$index'),
        ];
        await tester.pumpWidget(
          MaterialApp(
            home: MangaWebtoonReader(
              key: const ValueKey('same reader'),
              pages: pages,
              initialPage: 5,
              controller: controller,
              onPageChanged: (_) {},
              sectionDividers: dividers,
              settings: const MangaReaderSettings(showPageGaps: false),
              pageBuilder: (context, page) => SizedBox(
                height: 600,
                child: ColoredBox(
                  key: ValueKey('page-${page.index}'),
                  color: Colors.blue,
                ),
              ),
            ),
          ),
        );
      }

      List<int?> counts() {
        // The leading sliver grows backward and can be offstage during the
        // center layout. Inspect the scroll view's delegates, not visibility.
        final scroll = tester.widget<CustomScrollView>(
          find.byType(CustomScrollView, skipOffstage: false),
        );
        return [
          for (final sliver in scroll.slivers.whereType<SliverList>())
            (sliver.delegate as SliverChildBuilderDelegate).childCount,
        ];
      }

      const initial = {6: seam, 13: seam};
      await render(12, initial);
      expect(counts(), [5, 8]);
      await render(12, initial);
      expect(counts(), [5, 8]);

      const updated = {3: seam, 6: seam, 13: seam};
      await render(12, updated);
      expect(counts(), [6, 8]);
      // The identical map now has a formerly out-of-range divider in range.
      await render(15, updated);
      expect(counts(), [6, 12]);
      await render(15, const {});
      expect(counts(), [5, 10]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
