import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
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
}
