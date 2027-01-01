import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_continuous_zoom_surface.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_zoomable_page.dart';
import 'package:flutter/foundation.dart'
    show FlutterMemoryAllocations, ObjectCreated, ObjectDisposed, ObjectEvent;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _artwork = ValueKey('inert-zoom-artwork');
const _focalPoint = Offset(134, 218);

Future<void> _pumpZoomFixture(
  WidgetTester tester, {
  required bool continuous,
  bool reduceMotion = false,
}) async {
  tester.view.physicalSize = const Size(400, 600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final platform = tester.view.platformDispatcher;
  platform.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(
    reduceMotion: reduceMotion,
  );
  addTearDown(platform.clearAccessibilityFeaturesTestValue);
  final scroll = ScrollController();
  addTearDown(scroll.dispose);
  const child = SizedBox.expand(
    key: _artwork,
    child: ColoredBox(color: Color(0xff496a83)),
  );
  await tester.pumpWidget(
    MaterialApp(
      key: ValueKey(continuous),
      home: Scaffold(
        body: continuous
            ? MangaContinuousZoomSurface(
                scrollController: scroll,
                scrollDirection: Axis.vertical,
                settings: const MangaReaderSettings(),
                child: child,
              )
            : const MangaZoomablePage(child: child),
      ),
    ),
  );
  final context = tester.element(find.byKey(_artwork));
  expect(MediaQuery.reduceMotionOf(context), reduceMotion);
  expect(MediaQuery.disableAnimationsOf(context), isFalse);
}

RenderBox _artworkBox(WidgetTester tester) =>
    tester.renderObject<RenderBox>(find.byKey(_artwork));

double _paintedScale(WidgetTester tester) {
  final box = _artworkBox(tester);
  return (box.localToGlobal(const Offset(100, 0)) -
              box.localToGlobal(Offset.zero))
          .distance /
      100;
}

Future<void> _doubleTap(WidgetTester tester) async {
  await tester.tapAt(_focalPoint);
  await tester.pump(const Duration(milliseconds: 60));
  await tester.tapAt(_focalPoint);
  await tester.pump();
}

void main() {
  testWidgets('continuous zoom allocates a ticker only for timed motion', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final platform = tester.view.platformDispatcher;
    platform.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      reduceMotion: true,
    );
    addTearDown(platform.clearAccessibilityFeaturesTestValue);
    final showReader = ValueNotifier(false);
    final tickerEnabled = ValueNotifier(false);
    final scroll = ScrollController();
    addTearDown(showReader.dispose);
    addTearDown(tickerEnabled.dispose);
    addTearDown(scroll.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: tickerEnabled,
            builder: (_, enabled, child) =>
                TickerMode(enabled: enabled, child: child!),
            child: ValueListenableBuilder<bool>(
              valueListenable: showReader,
              child: const SizedBox.expand(
                key: _artwork,
                child: ColoredBox(color: Color(0xff496a83)),
              ),
              builder: (_, show, child) => show
                  ? MangaContinuousZoomSurface(
                      scrollController: scroll,
                      scrollDirection: Axis.vertical,
                      settings: const MangaReaderSettings(),
                      child: child!,
                    )
                  : child!,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final made = <AnimationController>[];
    final released = <AnimationController>[];
    void meter(ObjectEvent event) {
      final object = event.object;
      if (object is! AnimationController) return;
      if (event is ObjectCreated) made.add(object);
      if (event is ObjectDisposed && made.contains(object)) {
        released.add(object);
      }
    }

    final allocations = FlutterMemoryAllocations.instance;
    allocations.addListener(meter);
    try {
      // Mount only the real zoom surface, after the surrounding route has
      // settled. Merely entering the reader should not register a ticker.
      showReader.value = true;
      await tester.pump();
      final surface = tester.state(find.byType(MangaContinuousZoomSurface));
      expect(made, isEmpty);
      await _doubleTap(tester);
      expect(_paintedScale(tester), closeTo(2.5, .001));
      expect(made, isEmpty);

      // A later timed zoom creates one reusable controller and follows the
      // actual TickerMode of the same mounted reader.
      platform.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures();
      tickerEnabled.value = true;
      await tester.pump();
      await _doubleTap(tester);
      await tester.pump(const Duration(milliseconds: 100));
      expect(made, hasLength(1));
      expect(made.single.isAnimating, isTrue);
      expect(_paintedScale(tester), inExclusiveRange(1, 2.5));

      tickerEnabled.value = false;
      await tester.pump();
      final held = _paintedScale(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(_paintedScale(tester), closeTo(held, .001));
      tickerEnabled.value = true;
      await tester.pumpAndSettle();
      expect(_paintedScale(tester), closeTo(1, .001));
      expect(tester.state(find.byType(MangaContinuousZoomSurface)), same(surface));

      await _doubleTap(tester);
      await tester.pump(const Duration(milliseconds: 100));
      expect(_paintedScale(tester), inExclusiveRange(1, 2.5));
      expect(made, hasLength(1));
      expect(made.single.isAnimating, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      expect(released, [same(made.single)]);
    } finally {
      allocations.removeListener(meter);
    }
  });

  testWidgets(
    'only the first animated zoom needs a controller, even after Reduce Motion',
    (tester) async {
      await _pumpZoomFixture(tester, continuous: false, reduceMotion: true);
      final page = tester.state(find.byType(MangaZoomablePage));
      final made = <AnimationController>[];
      final released = <AnimationController>[];
      void meter(ObjectEvent event) {
        final object = event.object;
        if (object is! AnimationController) return;
        if (event is ObjectCreated) made.add(object);
        if (event is ObjectDisposed && made.contains(object)) {
          released.add(object);
        }
      }

      final allocations = FlutterMemoryAllocations.instance;
      allocations.addListener(meter);
      addTearDown(() => allocations.removeListener(meter));
      await _doubleTap(tester);
      expect(_paintedScale(tester), closeTo(2.5, .001));
      expect(made, isEmpty);

      final platform = tester.view.platformDispatcher;
      platform.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures();
      await tester.pump();
      expect(tester.state(find.byType(MangaZoomablePage)), same(page));
      await _doubleTap(tester);
      await tester.pump(const Duration(milliseconds: 121));
      expect(made, hasLength(1));
      expect(made.single.isAnimating, isTrue);
      expect(_paintedScale(tester), inExclusiveRange(1, 2.5));

      platform.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        reduceMotion: true,
      );
      await tester.pump();
      await _doubleTap(tester);
      expect(made.single.isAnimating, isFalse);
      expect(_paintedScale(tester), closeTo(1, .001));
      await tester.pump(const Duration(milliseconds: 900));
      expect(_paintedScale(tester), closeTo(1, .001));

      platform.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures();
      await tester.pump();
      await _doubleTap(tester);
      expect(made, hasLength(1));
      expect(made.single.isAnimating, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      expect(released, [same(made.single)]);
    },
  );

  testWidgets(
    'retapping a page does not accumulate zoom curves or own its transform',
    (tester) async {
      final transform = TransformationController();
      addTearDown(transform.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: MangaZoomablePage(
            transformationController: transform,
            child: const SizedBox.expand(key: _artwork),
          ),
        ),
      );
      final page = tester.state(find.byType(MangaZoomablePage));
      var curves = 0;
      void countZoomCurves(ObjectEvent event) {
        final object = event.object;
        if (object is! CurvedAnimation || object.curve != Curves.easeOutCubic) {
          return;
        }
        if (event is ObjectCreated) curves++;
        if (event is ObjectDisposed) curves--;
      }

      final allocations = FlutterMemoryAllocations.instance;
      allocations.addListener(countZoomCurves);
      try {
        for (var i = 0; i < 6; i++) {
          await _doubleTap(tester);
          // Retap during the first zoom and dismiss during the last.
          final interrupt = i == 0 || i == 5;
          await tester.pump(Duration(milliseconds: interrupt ? 113 : 810));
          expect(tester.state(find.byType(MangaZoomablePage)), same(page));
          if (interrupt) {
            expect(_paintedScale(tester), inExclusiveRange(1.0, 2.5));
          } else {
            expect(_paintedScale(tester), closeTo(i.isEven ? 2.5 : 1, .001));
          }
        }
        // One reusable curve is fine; one active listener per tap is not.
        expect(curves, lessThanOrEqualTo(1));
      } finally {
        allocations.removeListener(countZoomCurves);
      }

      await tester.pumpWidget(const SizedBox.shrink());
      final detached = transform.value;
      await tester.pump(const Duration(seconds: 1));
      expect(transform.value, same(detached));
      var callbacks = 0;
      transform.addListener(() => callbacks++);
      transform.value = Matrix4.identity();
      expect(callbacks, 1);
    },
  );

  testWidgets(
    'reset zoom matches Matrix4Tween for page, pinch and supplied transforms',
    (tester) async {
      final transform = TransformationController();
      addTearDown(transform.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: MangaZoomablePage(
            transformationController: transform,
            child: const SizedBox.expand(key: _artwork),
          ),
        ),
      );
      for (final start in [
        Matrix4.diagonal3Values(1.7, 1.7, 1)..setTranslationRaw(-43, -78, 0),
        Matrix4.diagonal3Values(1.7, 1.7, 1.7),
        Matrix4.diagonal3Values(1.7, 1.2, 1),
        Matrix4.rotationZ(.15)..scaleByDouble(1.3, 1.3, 1, 1),
        Matrix4.skewX(.2)..scaleByDouble(1.3, 1.3, 1, 1),
      ]) {
        transform.value = Matrix4.copy(start);
        await tester.pump();
        await _doubleTap(tester);
        final reference = Matrix4Tween(begin: start, end: Matrix4.identity());
        var previous = 0;
        for (final ms in [37, 139, 371, 643, 800]) {
          await tester.pump(Duration(milliseconds: ms - previous));
          previous = ms;
          final progress = Curves.easeOutCubic.transform(ms / 800);
          expect(
            transform.value.storage,
            reference.transform(progress).storage,
          );
        }
        await tester.pump(const Duration(milliseconds: 1));
      }
    },
  );

  testWidgets(
    'R10K-027 Apple-style Reduce Motion snaps to the same anchored zoom without intermediate scale frames',
    (tester) async {
      final intermediateFrames = <List<double>>[];
      for (final continuous in [false, true]) {
        await _pumpZoomFixture(
          tester,
          continuous: continuous,
          reduceMotion: true,
        );
        final tappedPoint = _artworkBox(tester).globalToLocal(_focalPoint);
        await _doubleTap(tester);
        final firstScale = _paintedScale(tester);
        await tester.pump(const Duration(milliseconds: 100));
        final after100 = _paintedScale(tester);
        intermediateFrames.add([firstScale, after100]);
        debugPrint(
          'reader_reduce_motion continuous=$continuous first=$firstScale '
          'after100ms=$after100',
        );
        await tester.pumpAndSettle(const Duration(milliseconds: 100));
        expect(_paintedScale(tester), closeTo(2.5, 0.001));
        expect(
          (_artworkBox(tester).localToGlobal(tappedPoint) - _focalPoint)
              .distance,
          lessThan(0.01),
        );
      }
      expect(intermediateFrames, [
        [closeTo(2.5, 0.001), closeTo(2.5, 0.001)],
        [closeTo(2.5, 0.001), closeTo(2.5, 0.001)],
      ]);
    },
  );

  testWidgets(
    'R10K-028 control: ordinary double-tap zoom keeps the configured motion and final zoom in both views',
    (tester) async {
      for (final continuous in [false, true]) {
        await _pumpZoomFixture(tester, continuous: continuous);
        await _doubleTap(tester);
        final first = _paintedScale(tester);
        await tester.pump(const Duration(milliseconds: 100));
        final moving = _paintedScale(tester);
        expect(first, closeTo(1, 0.001));
        expect(moving, inExclusiveRange(1.0, 2.5));
        debugPrint(
          'reader_normal_zoom continuous=$continuous after100ms=$moving',
        );
        await tester.pump(const Duration(milliseconds: 700));
        expect(_paintedScale(tester), closeTo(2.5, 0.001));
      }
    },
  );

  testWidgets(
    'R10K-029 control: a direct pinch still expands the artwork with Reduce Motion on',
    (tester) async {
      for (final continuous in [false, true]) {
        await _pumpZoomFixture(
          tester,
          continuous: continuous,
          reduceMotion: true,
        );
        final left = await tester.startGesture(
          const Offset(147, 300),
          pointer: 1,
        );
        final right = await tester.startGesture(
          const Offset(253, 300),
          pointer: 2,
        );
        for (var i = 0; i < 4; i++) {
          await left.moveBy(const Offset(-15, 0));
          await right.moveBy(const Offset(15, 0));
          await tester.pump(const Duration(milliseconds: 17));
        }
        final duringPinch = _paintedScale(tester);
        debugPrint(
          'reader_direct_pinch continuous=$continuous scale=$duringPinch',
        );
        expect(duringPinch, greaterThan(1.2));
        await left.up();
        await right.up();
        await tester.pumpAndSettle();
      }
    },
  );
}
