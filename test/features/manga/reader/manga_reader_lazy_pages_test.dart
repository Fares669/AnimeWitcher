import 'dart:io';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_continuous_reader.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_webtoon_reader.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_page_image.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_settled_pages.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

final class _LifecycleProbe extends StatefulWidget {
  const _LifecycleProbe({
    required this.label,
    required this.onDispose,
  });

  final String label;
  final VoidCallback onDispose;

  @override
  State<_LifecycleProbe> createState() => _LifecycleProbeState();
}

final class _LifecycleProbeState extends State<_LifecycleProbe> {
  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Text(widget.label);
}

void main() {
  setUpAll(() {
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
  });
  testWidgets('long webtoon does not eagerly build every page', (tester) async {
    final pages = List<MangaPage>.generate(
      120,
      (index) => MangaPage(
        index: index,
        imageUrl: 'https://example.test/$index.webp',
      ),
    );
    var builds = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 800,
          child: MangaWebtoonReader(
            pages: pages,
            initialPage: 0,
            onPageChanged: (_) {},
            pageBuilder: (_, page) {
              builds++;
              return SizedBox(
                height: 500,
                child: Text('page-${page.index}'),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();

    expect(pages, hasLength(120));
    expect(builds, lessThan(10));
  });
  testWidgets('visited webtoon pages stay alive until chapter closes', (
    tester,
  ) async {
    final pages = List<MangaPage>.generate(
      80,
      (index) => MangaPage(
        index: index,
        imageUrl: 'https://example.test/keep-$index.webp',
      ),
    );
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var firstDisposed = false;

    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 700,
          child: MangaWebtoonReader(
            pages: pages,
            initialPage: 0,
            controller: controller,
            onPageChanged: (_) {},
            pageBuilder: (_, page) => SizedBox(
              height: 500,
              child: _LifecycleProbe(
                label: 'probe-${page.index}',
                onDispose: page.index == 0
                    ? () => firstDisposed = true
                    : () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(firstDisposed, isFalse);
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(firstDisposed, isFalse);
  });

  testWidgets('continuous reader keeps visited pages alive until chapter closes', (
    tester,
  ) async {
    final pages = List<MangaPage>.generate(
      80,
      (index) => MangaPage(
        index: index,
        imageUrl: 'https://example.test/continuous-$index.webp',
      ),
    );
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var firstDisposed = false;

    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 700,
          child: MangaContinuousReader(
            pages: pages,
            initialPage: 0,
            scrollDirection: Axis.vertical,
            reverse: false,
            settings: const MangaReaderSettings(),
            controller: controller,
            onPageChanged: (_) {},
            pageBuilder: (_, page) => SizedBox(
              height: 500,
              child: _LifecycleProbe(
                label: 'continuous-probe-${page.index}',
                onDispose: page.index == 0
                    ? () => firstDisposed = true
                    : () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(firstDisposed, isFalse);
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(firstDisposed, isFalse);
  });





  for (final webtoon in [true, false]) {
    testWidgets('${webtoon ? 'webtoon' : 'continuous'} append replays the exact real settled history', (tester) async {
      const stock = bool.fromEnvironment('CYCLE29_PACKED_REPLAY_BASELINE');
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 400);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final folder = Directory.systemTemp.createTempSync('reader-replay-');
      addTearDown(() => folder.deleteSync(recursive: true));
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final all = List<MangaPage>.generate(104, (index) => MangaPage(
        index: index,
        imageUrl: File('${folder.path}/missing-$index.webp').uri.toString(),
      ));
      final original = all.sublist(0, 96);
      const settings = MangaReaderSettings(pagePreloadAmount: 20, showPageGaps: false);
      int? reported;
      final reader = webtoon ? find.byType(MangaWebtoonReader) : find.byType(MangaContinuousReader);
      Widget scene(List<MangaPage> pages) => MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: Scaffold(body: webtoon
            ? MangaWebtoonReader(pages: pages, initialPage: 0, settings: settings,
                controller: controller, onPageChanged: (page) => reported = page)
            : MangaContinuousReader(pages: pages, initialPage: 0, settings: settings,
                scrollDirection: Axis.vertical, reverse: false,
                controller: controller, onPageChanged: (page) => reported = page)),
      );
      await tester.pumpWidget(scene(original));
      await tester.pump();
      final state = tester.state(reader);
      // The actual error view's post-frame settled callback is part of
      // ordinary reader admission. Missing local paths give deterministic
      // 0.8-viewport-height rows with no network/decoder, not fake history.
      Future<void> visitPhysicalPage(int index) async {
        final position = controller.position;
        final target = (index * 320.0).clamp(position.minScrollExtent, position.maxScrollExtent).toDouble();
        controller.jumpTo(target);
        await tester.pump();
        await tester.pump();
        final pageFinder = find.byWidgetPredicate((widget) => widget is MangaPageImage && widget.page.index == index,
            skipOffstage: false);
        for (var wait=0; wait<5 && pageFinder.evaluate().isEmpty; wait++) {
          await tester.pump(const Duration(milliseconds:16));
        }
        expect(pageFinder, findsOneWidget, reason: 'admitted physical page $index');
      }
      for (var index = 0; index < original.length; index++) {
        await visitPhysicalPage(index);
      }
      await tester.pump();
      expect(reported, greaterThanOrEqualTo(90));
      final beforeOffset = controller.offset;
      final beforePage = reported;
      final trace = <(int, int)>[];
      MangaReaderSettledPages.debugOnReplay = (callbacks, copiedBytes) => trace.add((callbacks, copiedBytes));
      try {
        await tester.pumpWidget(scene(all));
        await tester.pump();
        expect(tester.state(reader), same(state));
        expect(controller.offset, beforeOffset);
        expect(reported, beforePage);
      } finally {
        MangaReaderSettledPages.debugOnReplay = null;
      }
      expect(trace, stock ? [(96, 0)] : [(0, 12)]);
      // ignore: avoid_print
      print('CYCLE29_READER_RESET mode=${webtoon ? 'webtoon' : 'continuous'} replay=$trace page=$reported offset=$beforeOffset');
      for (var index=96; index<all.length; index++) {
        await visitPhysicalPage(index);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  test('reader session anchor is not reset by progress rebuilds', () {
    final webtoon = File(
      'lib/features/manga/reader/widgets/manga_webtoon_reader.dart',
    ).readAsStringSync();
    final continuous = File(
      'lib/features/manga/reader/widgets/manga_continuous_reader.dart',
    ).readAsStringSync();

    for (final source in <String>[webtoon, continuous]) {
      expect(source, contains('late final int _sessionInitialPage'));
      expect(
        source,
        isNot(contains('oldWidget.initialPage != widget.initialPage')),
      );
      expect(source, contains('final _settledPages = MangaReaderSettledPages()'));
      expect(source, contains('_settledPages.visitAscending'));
      expect(source, contains('_settledPages.contains'));
    }
  });

}
