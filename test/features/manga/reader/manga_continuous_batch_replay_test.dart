import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_continuous_reader.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_page_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:super_sliver_list/super_sliver_list.dart';
import 'package:visibility_detector/visibility_detector.dart';

class _TailCallbackBinding extends AutomatedTestWidgetsFlutterBinding {
  bool tracking = false;
  int replayCallbacks = 0;
  int liveCallbacks = 0;
  int pendingTailCallbacks = 0;
  int executedTailCallbacks = 0;

  @override
  void addPostFrameCallback(
    FrameCallback callback, {
    String debugLabel = 'callback',
  }) {
    if (debugLabel == 'mangaTrailingProximity') {
      pendingTailCallbacks++;
      final original = callback;
      callback = (time) {
        pendingTailCallbacks--;
        executedTailCallbacks++;
        original(time);
      };
    }
    if (tracking) {
      final trace = StackTrace.current.toString();
      if (trace.contains('checkTrailingProximitySoon')) {
        if (trace.contains('_resetLoadBatches')) {
          replayCallbacks++;
        } else if (trace.contains('_onLoadBatchChanged')) {
          liveCallbacks++;
        }
      }
    }
    super.addPostFrameCallback(callback, debugLabel: debugLabel);
  }
}

void main() {
  final binding = _TailCallbackBinding();

  testWidgets(
    'continuous batch replay preserves admissions with one tail check',
    (tester) async {
      final visibility = VisibilityDetectorController.instance;
      final oldInterval = visibility.updateInterval;
      visibility.updateInterval = Duration.zero;
      addTearDown(() => visibility.updateInterval = oldInterval);
      final controller = ScrollController();
      addTearDown(controller.dispose);

      List<MangaPage> pages(int count) => List<MangaPage>.generate(
        count,
        (i) => MangaPage(
          index: i,
          imageUrl: 'file:///__reader_fixture_missing__/$i.jpg',
        ),
      );
      final original = pages(24);
      final expanded = [...original, ...pages(26).skip(original.length)];
      var advances = 0;
      Widget reader(int preload, List<MangaPage> content) => MaterialApp(
        home: MangaContinuousReader(
          controller: controller,
          pages: content,
          initialPage: 0,
          scrollDirection: Axis.horizontal,
          reverse: false,
          settings: MangaReaderSettings(pagePreloadAmount: preload),
          onPageChanged: (_) {},
          trailingPage: const SizedBox(
            width: 800,
            child: Center(child: Text('next chapter')),
          ),
          onTrailingAdvance: () => advances++,
        ),
      );
      Iterable<MangaPageImage> imageWidgets() =>
          tester.widgetList(find.byType(MangaPageImage, skipOffstage: false));
      const stock = bool.fromEnvironment('STOCK_READER06');
      Future<int> countReset(int preload, List<MangaPage> content) async {
        final before = binding.replayCallbacks;
        final alreadyQueued = binding.pendingTailCallbacks > 0;
        final executed = binding.executedTailCallbacks;
        binding.tracking = true;
        try {
          await tester.pumpWidget(reader(preload, content));
        } finally {
          binding.tracking = false;
        }
        final scheduled = binding.replayCallbacks - before;
        if (!stock) {
          // A replay still needs exactly one final tail check. If a live
          // settlement has already queued it, replay must not add another.
          expect(scheduled, alreadyQueued ? 0 : 1);
          expect(binding.executedTailCallbacks - executed, 1);
        }
        return scheduled;
      }

      await tester.pumpWidget(reader(12, original));
      await tester.pump();
      expect(advances, 0);
      // Missing-file tiles take MangaPageImage's actual post-frame failure
      // settlement path. At the start only the nearby cached tiles settle.
      final seeded = imageWidgets().map((image) => image.page.index).toSet();
      expect(seeded.length, greaterThan(1));
      expect(seeded.length, lessThan(original.length - 2));
      expect(
        seeded,
        equals({for (var index = 0; index < seeded.length; index++) index}),
      );
      final narrowed = await countReset(1, original);
      final appended = await countReset(1, expanded);
      print(
        'READER06_REPLAY seeded=${seeded.length} narrowed=$narrowed appended=$appended',
      );
      if (stock) {
        expect(narrowed, seeded.length);
        expect(appended, seeded.length);
      }
      expect(controller.offset, 0);
      expect(advances, 0);

      final viewport = controller.position.viewportDimension;
      final next = seeded.length;
      final notified = binding.liveCallbacks;
      binding.tracking = true;
      try {
        controller.jumpTo(next * viewport);
        await tester.pump();
        await tester.pump();
      } finally {
        binding.tracking = false;
      }
      // The first page beyond the settled prefix must be admitted by replay.
      // Its ordinary load event still reaches the freshly attached listener.
      expect(
        imageWidgets().any((image) => identical(image.page, original[next])),
        isTrue,
      );
      expect(binding.liveCallbacks, greaterThan(notified));
      controller.jumpTo((next + 1) * viewport);
      await tester.pump();
      expect(
        imageWidgets().any(
          (image) => identical(image.page, original[next + 1]),
        ),
        isTrue,
      );
      expect(advances, 0);

      // Move by item index: a single raw maxScrollExtent jump can still
      // land in estimated, not yet laid-out rows in SuperListView.
      final list = tester.widget<SuperListView>(find.byType(SuperListView));
      final listController = list.listController!;
      for (var index = next + 2; index <= expanded.length; index++) {
        listController.jumpToItem(
          index: index,
          scrollController: controller,
          alignment: 0,
        );
        await tester.pump();
      }
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pump();
      expect(find.text('next chapter'), findsOneWidget);
      expect(advances, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );
}
