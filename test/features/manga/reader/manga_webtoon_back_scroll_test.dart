import 'dart:io';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_page_image.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_webtoon_reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../support/manga_image_fixtures.dart';

final _pages = [
  for (var index = 0; index < 21; index++)
    MangaPage(index: index, imageUrl: 'https://example.test/$index.jpg'),
];

void main() {
  setUp(() {
    final visibility = VisibilityDetectorController.instance;
    final previousInterval = visibility.updateInterval;
    visibility.updateInterval = Duration.zero;
    addTearDown(() => visibility.updateInterval = previousInterval);
  });

  testWidgets(
    'a Webtoon jump to page 13 keeps its nearest earlier pages above it',
    (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final built = <int>{};
      Future<void> jumpToPage(int index) async {
        await tester.pumpWidget(
          MaterialApp(
            home: MangaWebtoonReader(
              key: ValueKey(index),
              pages: _pages,
              initialPage: index,
              controller: controller,
              settings: const MangaReaderSettings(
                showPageGaps: false,
                pagePreloadAmount: 3,
              ),
              onPageChanged: (_) {},
              pageBuilder: (_, page) {
                built.add(page.index + 1);
                return SizedBox(
                  height: 600,
                  key: ValueKey('fixture-page-${page.index + 1}'),
                  child: const ColoredBox(color: Colors.white),
                );
              },
            ),
          ),
        );
        await tester.pump();
      }

      final viewport = find.byType(CustomScrollView);
      void expectAtTop(int page) {
        final finder = find.byKey(ValueKey('fixture-page-$page'));
        expect(finder, findsOneWidget);
        expect(tester.getTopLeft(finder).dy, tester.getTopLeft(viewport).dy);
      }

      await jumpToPage(0);
      expectAtTop(1);
      built.clear();
      await jumpToPage(12);
      expectAtTop(13);
      expect(built.where((page) => page < 13).take(2), [12, 11]);

      for (final (offset, page) in const [
        (-600.0, 12),
        (-1200.0, 11),
        (-1800.0, 10),
        (0.0, 13),
        (600.0, 14),
      ]) {
        controller.jumpTo(offset);
        await tester.pump();
        expectAtTop(page);
      }
    },
  );

  testWidgets('a Webtoon jump admits real image widgets just above page 13', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('webtoon_jump_back_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final pages = [
      for (var index = 0; index < _pages.length; index++)
        MangaPage(
          index: index,
          imageUrl: (File(
            '${dir.path}/$index.gif',
          )..writeAsBytesSync(tinyMangaGif87a)).uri.toString(),
        ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: MangaWebtoonReader(
          pages: pages,
          initialPage: 12,
          onPageChanged: (_) {},
          settings: const MangaReaderSettings(pagePreloadAmount: 3),
        ),
      ),
    );
    for (final index in [11, 10]) {
      final row = find.byKey(
        ValueKey('manga-webtoon-$index-$index'),
        skipOffstage: false,
      );
      final image = find.descendant(
        of: row,
        matching: find.byType(MangaPageImage, skipOffstage: false),
        skipOffstage: false,
      );
      expect(
        image,
        findsOneWidget,
        reason: 'Page ${index + 1} must be admitted',
      );
      expect(tester.widget<MangaPageImage>(image).page, same(pages[index]));
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a Webtoon jump retains paired pages and chapter divider order', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final built = <int>{};
    const dividerKey = ValueKey('fixture-chapter-divider');
    await tester.pumpWidget(
      MaterialApp(
        home: MangaWebtoonReader(
          pages: _pages,
          initialPage: 12,
          controller: controller,
          doublePage: true,
          sectionDividers: const {10: SizedBox(height: 50, key: dividerKey)},
          settings: const MangaReaderSettings(
            showPageGaps: false,
            pagePreloadAmount: 3,
            doublePageSingleFirstPage: false,
          ),
          onPageChanged: (_) {},
          pageBuilder: (_, page) {
            built.add(page.index + 1);
            return SizedBox(
              height: 600,
              key: ValueKey('fixture-page-${page.index + 1}'),
              child: const ColoredBox(color: Colors.white),
            );
          },
        ),
      ),
    );
    await tester.pump();

    expect(built.where((page) => page < 13).take(4), [11, 12, 9, 10]);
    controller.jumpTo(-600);
    await tester.pump();
    final top = tester.getTopLeft(find.byType(CustomScrollView)).dy;
    for (final page in [11, 12]) {
      expect(
        tester.getTopLeft(find.byKey(ValueKey('fixture-page-$page'))).dy,
        top,
      );
    }

    controller.jumpTo(-650);
    await tester.pump();
    expect(tester.getTopLeft(find.byKey(dividerKey)).dy, top);

    controller.jumpTo(-1250);
    await tester.pump();
    for (final page in [9, 10]) {
      expect(
        tester.getTopLeft(find.byKey(ValueKey('fixture-page-$page'))).dy,
        top,
      );
    }
  });
}
