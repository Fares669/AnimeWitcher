import 'dart:io';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_page_image.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_webtoon_reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../support/manga_image_fixtures.dart';

void main() {
  testWidgets('Webtoon progress reuses the frozen strip but admits new art', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(240, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final visibility = VisibilityDetectorController.instance;
    final interval = visibility.updateInterval;
    visibility.updateInterval = Duration.zero;
    addTearDown(() => visibility.updateInterval = interval);

    final dir = Directory.systemTemp.createTempSync('webtoon-progress-body-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/page.gif')
      ..writeAsBytesSync(tinyMangaGif87a);
    final replacementFile = File('${dir.path}/replacement.gif')
      ..writeAsBytesSync(tinyMangaGif89a);
    var pages = List<MangaPage>.unmodifiable([
      for (var index = 0; index < 18; index++)
        MangaPage(index: index, imageUrl: file.uri.toString()),
    ]);
    var settings = const MangaReaderSettings(
      pagePreloadAmount: 1,
      showPageGaps: false,
    );
    var immutable = true;
    var progress = 0;
    var session = 0;
    var dividers = const <int, Widget>{};
    const divider = ValueKey<String>('appended-chapter-divider');
    final controller = ScrollController(keepScrollOffset: false);
    addTearDown(controller.dispose);
    final reports = <(int, int)>[];
    late StateSetter rebuild;
    final strip = find.byType(CustomScrollView);
    Finder row(int index) => find.byKey(
      ValueKey('manga-webtoon-$index-$index'),
      skipOffstage: false,
    );
    Finder page(int index) => find.descendant(
      of: row(index),
      matching: find.byType(MangaPageImage, skipOffstage: false),
      skipOffstage: false,
    );
    bool ready(int index) => find.descendant(
      of: row(index),
      matching: find.byType(RawImage, skipOffstage: false),
      skipOffstage: false,
    ).evaluate().any((element) => (element.widget as RawImage).image != null);

    Future<void> waitForArt(int index) async {
      for (var attempt = 0; attempt < 100 && !ready(index); attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 4)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(ready(index), isTrue);
      await tester.pumpAndSettle();
    }

    int rows() => tester.widget<CustomScrollView>(strip).slivers
      .whereType<SliverList>()
      .fold<int>(0, (count, sliver) => count + sliver.delegate.estimatedChildCount!);

    try {
      await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: child!),
        home: Scaffold(body: StatefulBuilder(builder: (_, setState) {
          rebuild = setState;
          final stamp = progress;
          return MangaWebtoonReader(
            key: ValueKey(session),
            pages: pages,
            initialPage: progress,
            controller: controller,
            settings: settings,
            immutablePageSnapshot: immutable,
            sectionDividers: dividers,
            onPageChanged: (page) => reports.add((stamp, page)),
          );
        })),
      ));
      rebuild(() => progress = 1);
      await tester.pump();
      await waitForArt(2);
      expect(ready(0), isTrue);
      expect(ready(1), isTrue);
      expect(controller.offset, 0);

      Future<(int, int)> measure(bool retain) async {
        rebuild(() => immutable = retain);
        await tester.pumpAndSettle();
        var stripReplacements = 0;
        var pageReplacements = 0;
        for (var sample = 0; sample < 12; sample++) {
          final previousBody = tester.widget<CustomScrollView>(strip);
          final previousPage = tester.widget<MangaPageImage>(page(0));
          rebuild(() => progress++);
          await tester.pump();
          if (!identical(previousBody, tester.widget<CustomScrollView>(strip))) {
            stripReplacements++;
          }
          if (!identical(previousPage, tester.widget<MangaPageImage>(page(0)))) {
            pageReplacements++;
          }
          expect(controller.offset, 0);
          expect(ready(0), isTrue);
        }
        return (stripReplacements, pageReplacements);
      }

      final cold = await measure(false);
      final warm = await measure(true);
      debugPrint('CYCLE10_WEBTOON_BODY cold=$cold warm=$warm');
      expect(cold.$1, 12);
      expect(cold.$2, greaterThan(0));
      expect(warm, (0, 0));

      reports.clear();
      controller.jumpTo(240);
      await tester.pumpAndSettle();
      expect(reports, isNotEmpty);
      expect(reports.last.$1, progress);
      expect(reports.last.$2, greaterThan(0));
      controller.jumpTo(0);
      await tester.pumpAndSettle();

      var previous = tester.widget<CustomScrollView>(strip);
      rebuild(() => settings = settings.copyWith(
        showPageGaps: true,
        webtoonSidePadding: 10,
      ));
      await tester.pumpAndSettle();
      expect(tester.widget<CustomScrollView>(strip), isNot(same(previous)));
      expect(find.byKey(const ValueKey('manga-reader-page-gap')), findsWidgets);

      previous = tester.widget<CustomScrollView>(strip);
      tester.view.physicalSize = const Size(280, 480);
      await tester.pumpAndSettle();
      expect(tester.widget<CustomScrollView>(strip), isNot(same(previous)));
      expect(tester.getSize(strip).width, closeTo(224, .01));

      final replacement = MangaPage(index: 0, imageUrl: replacementFile.uri.toString());
      previous = tester.widget<CustomScrollView>(strip);
      final previousRows = rows();
      rebuild(() {
        dividers = const {18: SizedBox(key: divider, height: 60)};
        pages = List<MangaPage>.unmodifiable([
          replacement,
          ...pages.skip(1),
          MangaPage(index: 18, imageUrl: file.uri.toString()),
        ]);
      });
      await tester.pump();
      expect(tester.widget<CustomScrollView>(strip), isNot(same(previous)));
      expect(rows(), previousRows + 2);
      expect(tester.widget<MangaPageImage>(page(0)).page, same(replacement));
      await waitForArt(0);
      expect(tester.widget<Image>(find.descendant(of: page(0), matching: find.byType(Image))).image, FileImage(replacementFile));

      rebuild(() {
        session++;
        progress = 4;
      });
      await tester.pump();
      expect(row(4), findsOneWidget);
      expect(tester.getTopLeft(row(4)).dy, closeTo(tester.getTopLeft(strip).dy, .01));
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}
