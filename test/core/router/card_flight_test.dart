import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/characters/presentation/character_card.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/cards_wrapper.dart';
import 'package:flutter/cupertino.dart' show CupertinoPageTransition;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/card_flight_samples.dart';

const _slot = ValueKey('slot-raster');
final _lift = find.byKey(const ValueKey('card-flight-lift'));
final _incoming = find.byKey(const ValueKey('card-flight-page'));
const _frame = ValueKey('flight-raster');
const _viewport = Size(390, 844);
const _source = ValueKey('second-copy');
const _page = ValueKey('destination');
final _clip = find.byKey(const ValueKey('card-flight-clip'));

RRect? _geometry(WidgetTester tester) =>
    tester.widget<ClipRRect>(_clip).clipper?.getClip(tester.getSize(_clip));

RenderOpacity _pageOpacity(WidgetTester tester) =>
    tester.renderObject<RenderTransform>(_incoming).child! as RenderOpacity;

class _PaintProbe extends CustomPainter {
  _PaintProbe(this.onPaint);
  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) => onPaint();

  @override
  bool shouldRepaint(_PaintProbe oldDelegate) => false;
}

Future<List<int>> _pixel(
  WidgetTester tester,
  Offset position, {
  Key key = _frame,
}) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final rgba = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final start =
          (position.dy.floor() * image.width + position.dx.floor()) * 4;
      return List<int>.generate(4, (i) => rgba.getUint8(start + i));
    } finally {
      image.dispose();
    }
  }))!;
}

class _Deck {
  final scroll = ScrollController(initialScrollOffset: 120);
  final present = ValueNotifier(true);
  final focus = FocusNode();
  int layouts = 0;
  int builds = 0;
  int origins = 0;
  int opens = 0;
  int cardPaints = 0;
  int otherPaints = 0;

  Future<void> mount(
    WidgetTester tester, {
    bool reduced = false,
    ThemeData? theme,
    bool gradient = false,
    bool rightAligned = false,
    Widget? pageBody,
    Widget? cardBody,
  }) async {
    tester.view.physicalSize = _viewport;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(scroll.dispose);
    addTearDown(present.dispose);
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme ?? AppTheme.createDarkTheme(null),
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: RepaintBoundary(key: _frame, child: child!),
        ),
        home: Builder(
          builder: (context) {
            origins++;
            void open() {
              opens++;
              Navigator.of(context).push(
                CardFlight.route<void>(
                  builder: (_) {
                    builds++;
                    return LayoutBuilder(
                      builder: (_, constraints) {
                        layouts++;
                        expect(constraints.biggest, _viewport);
                        return Scaffold(
                          key: _page,
                          backgroundColor: const Color(0xff0000ff),
                          body: pageBody ?? const Text('صفحة العمل'),
                        );
                      },
                    );
                  },
                ),
              );
            }

            final list = Scaffold(
              backgroundColor: gradient
                  ? Colors.transparent
                  : theme == null
                  ? const Color(0xffffff00)
                  : null,
              body: SingleChildScrollView(
                controller: scroll,
                child: Column(
                  textDirection: TextDirection.ltr,
                  crossAxisAlignment: rightAligned
                      ? CrossAxisAlignment.end
                      : CrossAxisAlignment.start,
                  children: [
                    SizedBox(height: 180, width: _viewport.width),
                    for (final second in [false, true])
                      Padding(
                        padding: const EdgeInsets.only(bottom: 44),
                        child: ValueListenableBuilder<bool>(
                          valueListenable: present,
                          builder: (_, visible, _) => (second && !visible)
                              ? const SizedBox(width: 118, height: 190)
                              : RepaintBoundary(
                                  key: second ? _slot : null,
                                  child: CardsWrapper(
                                    key: second
                                        ? _source
                                        : const ValueKey('first-copy'),
                                    focusNode: second ? focus : null,
                                    onTap: open,
                                    child: CustomPaint(
                                      painter: _PaintProbe(() {
                                        if (second) {
                                          cardPaints++;
                                        } else {
                                          otherPaints++;
                                        }
                                      }),
                                      child: ColoredBox(
                                        color: second
                                            ? const Color(0xffff0000)
                                            : const Color(0xff00ff00),
                                        child:
                                            (second ? cardBody : null) ??
                                            const SizedBox(
                                              width: 118,
                                              height: 190,
                                              child: Text('نفس العمل'),
                                            ),
                                      ),
                                    ),
                                  ),
                                ),
                        ),
                      ),
                    const SizedBox(height: 1600),
                  ],
                ),
              ),
            );
            if (!gradient) return list;
            return DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    Theme.of(context).scaffoldBackgroundColor,
                    Theme.of(context).colorScheme.primary,
                  ],
                ),
              ),
              child: list,
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> enter(WidgetTester tester) async {
    await tester.tap(find.byKey(_source));
    await tester.pump(); // Navigator measures a new page offstage first.
    await tester.pump();
  }
}

void main() {
  testWidgets('touch down counts the first vsync without an extra idle frame', (
    tester,
  ) async {
    final deck = _Deck();
    await deck.mount(tester);
    final source = tester.renderObject<RenderOpacity>(find.byKey(_source));
    final touch = await tester.createGesture();
    tester.binding.scheduleFrame(); // advance the idle fixture's vsync clock
    await tester.pump(const Duration(milliseconds: 100));
    await touch.down(
      tester.getCenter(find.byKey(_source)),
      timeStamp: tester.binding.currentSystemFrameTimeStamp,
    );
    await tester.pump(const Duration(milliseconds: 16));
    final layer = source.debugLayer! as TransformLayer;
    expect(layer.transform!.storage[0], closeTo(.99688, .00001));
    await tester.pump(const Duration(milliseconds: 64));
    expect(layer.transform!.storage[0], closeTo(.97, .00001));
    await touch.cancel();
    await tester.pumpAndSettle();
    expect(source.debugLayer, isNull);
  });

  for (final (ms, scale) in [(40, .985), (80, .97)]) {
    testWidgets(
      'a ${ms}ms touch hands its painted pose directly to the route',
      (tester) async {
        final deck = _Deck();
        await deck.mount(tester);
        final source = tester.renderObject<RenderOpacity>(find.byKey(_source));
        final slot = tester.getRect(find.byKey(_source));
        final finger = await tester.startGesture(slot.center);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        final layer = source.debugLayer! as TransformLayer;
        final initial = layer.transform!;
        final previous = Matrix4.copy(initial);
        final paints = deck.cardPaints;
        await tester.pump(Duration(milliseconds: ms - 16));
        expect(source.debugLayer, same(layer));
        expect(layer.transform, isNot(same(initial)));
        expect(initial, previous);
        expect(deck.cardPaints, paints);
        expect(layer.transform!.storage[0], closeTo(scale, .00001));
        final pressed = MatrixUtils.transformRect(
          source.child!.getTransformTo(null),
          Offset.zero & source.size,
        );
        expect(pressed.center, slot.center);
        expect(pressed.width, closeTo(slot.width * scale, .001));
        expect(tester.getRect(find.byKey(_source)), slot);
        await finger.up();
        expect(deck.opens, 1, reason: 'touch-up must not wait for the squeeze');
        await tester.pump();
        await tester.pump();
        expect(_geometry(tester)!.outerRect, rectMoreOrLessEquals(pressed));
        expect(tester.getRect(_lift), rectMoreOrLessEquals(pressed));
        expect(source.opacity, 0);
        expect(source.debugLayer, isNull);
        expect(_pageOpacity(tester).opacity, 0);
        await tester.pump(const Duration(milliseconds: 8));
        expect(_geometry(tester)!.width, greaterThan(pressed.width));
        final moving = _geometry(tester)!;
        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(
          _geometry(tester)!.outerRect,
          rectMoreOrLessEquals(moving.outerRect),
        );
        await tester.pumpAndSettle();
        expect(source.opacity, 1);
        expect(source.isRepaintBoundary, isFalse);
        expect(tester.getRect(find.byKey(_source)), slot);
        expect(tester.binding.transientCallbackCount, 0);
      },
    );
  }

  testWidgets(
    'a canceled press, scroll and rapid re-tap never strand the card',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      final source = tester.renderObject<RenderOpacity>(find.byKey(_source));
      final slot = tester.getRect(find.byKey(_source));
      for (final scroll in [false, true]) {
        final touch = await tester.startGesture(slot.center);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(source.isRepaintBoundary, isTrue);
        if (scroll) await touch.moveBy(const Offset(0, -36));
        await touch.cancel();
        await tester.pumpAndSettle();
        expect(source.debugLayer, isNull);
        expect(deck.opens, 0);
      }
      final tap = await tester.startGesture(slot.center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 56));
      await tap.cancel();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      await tester.tapAt(slot.center);
      await tester.pumpAndSettle();
      expect(deck.opens, 1);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(source.debugLayer, isNull);
      expect(tester.binding.transientCallbackCount, 0);
    },
  );

  testWidgets('reduced motion skips the press as well as both flight legs', (
    tester,
  ) async {
    final deck = _Deck();
    await deck.mount(tester, reduced: true);
    final source = tester.renderObject<RenderOpacity>(find.byKey(_source));
    final finger = await tester.startGesture(
      tester.getCenter(find.byKey(_source)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(source.debugLayer, isNull);
    await finger.up();
    await tester.pumpAndSettle();
    expect(_lift, findsNothing);
    expect(deck.opens, 1);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(source.debugLayer, isNull);
  });

  testWidgets(
    'only the card compresses to 98% and settles inside the 400ms Back',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      final slot = tester.getRect(find.byKey(_source));
      await deck.enter(tester);
      final route = ModalRoute.of(tester.element(find.byKey(_page)))!;
      await tester.pump(const Duration(milliseconds: 449));
      expect(route.animation!.isCompleted, isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      expect(route.animation!.isCompleted, isTrue);
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 214));
      var previous = 2.0;
      for (var ms = 216; ms <= 398; ms += 2) {
        await tester.pump(const Duration(milliseconds: 2));
        final width = tester.getRect(_lift).width / slot.width;
        expect(_geometry(tester)!.width, greaterThanOrEqualTo(slot.width));
        expect(_pageOpacity(tester).opacity, 0);
        expect(width, greaterThanOrEqualTo(.97999));
        if (ms == 280) expect(width, closeTo(.98, .0001));
        if (ms > 280) {
          expect(width, greaterThanOrEqualTo(previous));
          expect(width, lessThanOrEqualTo(1));
        } else {
          expect(width, lessThanOrEqualTo(previous));
        }
        previous = width;
      }
      expect(previous, closeTo(1, .0001));
      await tester.pump(const Duration(milliseconds: 2));
      expect(_clip, findsNothing);
      expect(tester.getRect(find.byKey(_source)), slot);
      expect(tester.binding.transientCallbackCount, 0);
    },
  );

  testWidgets('a resized source redirects the compressed face without a snap', (
    tester,
  ) async {
    final deck = _Deck();
    final extent = ValueNotifier<double>(100);
    addTearDown(extent.dispose);
    await deck.mount(
      tester,
      cardBody: ValueListenableBuilder<double>(
        valueListenable: extent,
        builder: (_, width, _) => SizedBox(width: width, height: width * 1.6),
      ),
    );
    await deck.enter(tester);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 280));
    var last = tester.getRect(_lift);
    expect(last.width, closeTo(98, .01));
    extent.value = 160;
    await tester.pump();
    for (var i = 1; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 4));
      final visible = tester.getRect(_lift);
      expect((visible.width - last.width).abs(), lessThan(4));
      expect((visible.center - last.center).distance, lessThan(5));
      last = visible;
    }
    await tester.pump(const Duration(milliseconds: 4));
    expect(_lift, findsNothing);
    final target = tester.getRect(find.byKey(_source));
    expect(target.width, 160);
    expect(last.width, closeTo(target.width, .4));
    expect((last.center - target.center).distance, lessThan(.5));
  });

  testWidgets('detaching during a press drops the frame callback and pose', (
    tester,
  ) async {
    final deck = _Deck();
    await deck.mount(tester);
    final slot = tester.getRect(find.byKey(_source));
    final finger = await tester.startGesture(slot.center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    final old = tester.renderObject<RenderOpacity>(find.byKey(_source));
    expect(old.isRepaintBoundary, isTrue);
    deck.present.value = false;
    await tester.pump();
    expect(old.attached, isFalse);
    await finger.cancel();
    deck.present.value = true;
    await tester.pumpAndSettle();
    final next = tester.renderObject<RenderOpacity>(find.byKey(_source));
    expect(next, isNot(same(old)));
    expect(next.debugLayer, isNull);
    expect(next.opacity, 1);
    expect(deck.opens, 0);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('card flight replaces the legacy character Hero, not the route', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: SizedBox(
                width: 130,
                height: 240,
                child: CharacterPosterCard(
                  character: const AnimeWitcherCharacterHit(
                    id: '11',
                    name: 'ران',
                  ),
                  onTap: () => Navigator.of(context).push(
                    CardFlight.route<void>(
                      builder: (_) => const Scaffold(
                        key: _page,
                        body: Hero(tag: 'character-11', child: Text('ران')),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final source = find.byType(CharacterPosterCard);
    final rect = tester.getRect(source);
    await tester.tap(source);
    await tester.pump();
    await tester.pump();
    expect(_geometry(tester)!.outerRect, rect);
    await tester.pump(const Duration(milliseconds: 150));
    expect(_geometry(tester)!.width, greaterThan(rect.width));
    expect(
      tester
          .widgetList<HeroMode>(
            find.ancestor(
              of: find.byKey(_page),
              matching: find.byType(HeroMode),
            ),
          )
          .any((mode) => !mode.enabled),
      isTrue,
    );
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.getRect(source), rect);
  });

  testWidgets(
    'card flight discards an async origin unmounted before navigation',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      final gate = Completer<void>();
      final push = CardFlight.run(
        tester.element(find.byKey(_source)),
        () async {
          await gate.future;
          return CardFlight.take();
        },
      );
      deck.present.value = false;
      await tester.pumpAndSettle();
      gate.complete();
      expect(await push, isNull);
    },
  );

  testWidgets(
    'card flight lifts only the tapped copy, leaving a transparent slot, then releases both layers',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      final source = tester.renderObject<RenderOpacity>(find.byKey(_source));
      final other = tester.renderObject<RenderOpacity>(
        find.byKey(const ValueKey('first-copy')),
      );
      final spot = tester.getCenter(find.byKey(_source));
      expect(source.isRepaintBoundary, isFalse);
      expect(other.isRepaintBoundary, isFalse);
      expect(await _pixel(tester, spot), [255, 0, 0, 255]);
      await deck.enter(tester);
      final page = _pageOpacity(tester);
      bool hit(RenderOpacity box) => box.hitTest(
        BoxHitTestResult(),
        position: box.size.center(Offset.zero),
      );
      expect(page.opacity, 0);
      expect(hit(page), isFalse);
      expect(source.opacity, 1);
      expect(await _pixel(tester, spot), [255, 0, 0, 255]);

      // Sample the same near-card phase (12.63% after the 4 x 2ms steps below).
      await tester.pump(
        FlightSamples.openBlend - const Duration(milliseconds: 8),
      );
      final lifted = tester.renderObject<RenderBox>(_lift);
      expect(source.opacity, 0);
      expect(hit(source), isFalse);
      final sourceLayer = lifted.debugLayer;
      final pageLayer = page.debugLayer;
      expect(sourceLayer, isA<OffsetLayer>());
      expect(sourceLayer, isNot(isA<OpacityLayer>()));
      expect(pageLayer, isA<OpacityLayer>());
      final atEntry = page.opacity;
      final pageConfig = tester.widget(_incoming);
      final clipConfig = tester.widget<ClipRRect>(_clip);
      final viewport = tester.renderObject<RenderClipRRect>(_clip);
      final mask = viewport.debugLayer! as ClipRRectLayer;
      final initialClip = mask.clipRRect;
      final paints = (deck.cardPaints, deck.otherPaints);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 2));
        // The configuration stays put; the render listeners must still update
        // the composed clip, hit mask and fade every frame.
        expect(tester.widget(_incoming), same(pageConfig));
        expect(tester.widget(_clip), same(clipConfig));
        expect(viewport.debugLayer, same(mask));
        expect(mask.clipRRect, isNot(initialClip));
        expect(mask.clipRRect, _geometry(tester));
        final corner = mask.clipRRect!.outerRect.topLeft + const Offset(.1, .1);
        expect(viewport.hitTest(BoxHitTestResult(), position: corner), isFalse);
        expect(lifted.debugLayer, same(sourceLayer));
        expect(page.debugLayer, same(pageLayer));
        expect(other.opacity, 1);
        expect(other.isRepaintBoundary, isFalse);
      }
      expect((deck.cardPaints, deck.otherPaints), paints);
      expect(page.opacity, inExclusiveRange(atEntry, 1));
      final blend = page.opacity;
      expect(
        await _pixel(tester, source.size.center(Offset.zero), key: _slot),
        [0, 0, 0, 0],
      );
      // The blue page dissolves over the opaque red face while still
      // close to the card. The yellow list must not leak into the blend.
      final slot = tester.getRect(find.byKey(_source));
      final flight = _geometry(tester)!.outerRect;
      final besideSlot = Offset(
        slot.center.dx < _viewport.width / 2
            ? (slot.right + flight.right) / 2
            : (slot.left + flight.left) / 2,
        spot.dy,
      );
      expect(flight.contains(besideSlot), isTrue);
      expect(slot.contains(besideSlot), isFalse);
      final outside = await _pixel(tester, besideSlot);
      expect(outside[0], closeTo(255 * (1 - blend), 2));
      expect(outside[1], 0);
      expect(outside[2], closeTo(255 * blend, 2));
      final pixel = await _pixel(tester, spot);
      expect(pixel, outside);

      await tester.pump(const Duration(milliseconds: 90));
      expect(source.opacity, 0);
      expect(hit(source), isFalse);
      expect(_lift, findsNothing);
      expect(page.opacity, 1);
      expect(source.isRepaintBoundary, isFalse);
      expect(page.isRepaintBoundary, isFalse);
      expect(await _pixel(tester, besideSlot), [0, 0, 255, 255]);
      await tester.pumpAndSettle();
      expect(tester.widget(_incoming), same(pageConfig));
      expect(viewport.debugLayer, isNull);
      expect(_geometry(tester), isNull);
      expect(await _pixel(tester, spot), [0, 0, 255, 255]);
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(source.opacity, 0);
      expect(_lift, findsNothing);
      expect(page.opacity, 1);
      expect(page.isRepaintBoundary, isFalse);
      expect(await _pixel(tester, besideSlot), [0, 0, 255, 255]);
      // 78.124ms returning and 16ms opening have 12.63% expansion.
      await tester.pump(
        FlightSamples.backBlend - const Duration(milliseconds: 40),
      );
      expect(_lift, findsOneWidget);
      expect(page.opacity, blend);
      expect(await _pixel(tester, besideSlot), outside);
      expect(await _pixel(tester, spot), pixel);
      await tester.pumpAndSettle();
      expect(source.opacity, 1);
      expect(hit(source), isTrue);
      expect(source.isRepaintBoundary, isFalse);
      expect(await _pixel(tester, spot), [255, 0, 0, 255]);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'the borrowed face covers its clip without compounding transforms',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester, rightAligned: true);
      await deck.enter(tester);

      RenderTransform checkCover() {
        final face = tester.renderObject<RenderBox>(_lift);
        final parent = face.parent! as RenderTransform;
        final clip = _geometry(tester)!.outerRect;
        final scale = math.max(
          clip.width / face.size.width,
          clip.height / face.size.height,
        );
        final center = clip.center - face.size.center(Offset.zero) * scale;
        final expected = Matrix4.diagonal3Values(scale, scale, 1)
          ..setTranslationRaw(center.dx, center.dy, 0);
        final actual = Matrix4.identity();
        parent.applyPaintTransform(face, actual);
        expect(actual.storage, orderedEquals(expected.storage));
        return parent;
      }

      await tester.pump(const Duration(milliseconds: 8));
      final projection = checkCover();
      final layer = projection.debugLayer! as TransformLayer;
      final initial = layer.transform!;
      final saved = Matrix4.copy(initial);
      await tester.pump(const Duration(milliseconds: 8));
      expect(checkCover(), same(projection));
      expect(projection.debugLayer, same(layer));
      expect(initial, saved);
      expect(layer.transform, isNot(same(initial)));
      await tester.pumpAndSettle();
      expect(projection.attached, isFalse);
      expect(_lift, findsNothing);

      Navigator.of(tester.element(find.byKey(_page))).pop();
      await tester.pump();
      await tester.pump(FlightSamples.backBlend);
      expect(checkCover(), isNot(same(projection)));
      await tester.pumpAndSettle();
      expect(_lift, findsNothing);
      expect(deck.builds, 1);
    },
  );

  testWidgets('a moving projection refreshes layer and hit coordinates', (
    tester,
  ) async {
    const marker = ValueKey('page-hit-target');
    final deck = _Deck();
    await deck.mount(
      tester,
      pageBody: const Center(
        child: AnnotatedRegion<int>(
          value: 17,
          child: Listener(
            key: marker,
            behavior: HitTestBehavior.opaque,
            child: SizedBox.square(dimension: 32),
          ),
        ),
      ),
    );
    await deck.enter(tester);
    await tester.pump(const Duration(milliseconds: 32));
    final projection = tester.renderObject<RenderTransform>(_incoming);
    final target = tester.renderObject<RenderBox>(find.byKey(marker));
    final layer = projection.debugLayer! as TransformLayer;
    final first = layer.transform!;
    final saved = Matrix4.copy(first);
    Offset center() => target.localToGlobal(
      target.size.center(Offset.zero),
      ancestor: projection,
    );
    bool hit(Offset point) {
      final result = BoxHitTestResult();
      projection.hitTest(result, position: point);
      return result.path.any((entry) => entry.target == target);
    }

    final a = center();
    expect(layer.find<int>(a), 17); // Prime the layer's cached inverse.
    expect(hit(a), isTrue);
    await tester.pump(const Duration(milliseconds: 100));
    final b = center();
    expect((b - a).distance, greaterThan(32));
    expect(projection.debugLayer, same(layer));
    expect(first, saved);
    expect(layer.transform, isNot(same(first)));
    expect(layer.find<int>(a), isNull);
    expect(layer.find<int>(b), 17);
    expect(hit(a), isFalse);
    expect(hit(b), isTrue);
    await tester.pumpAndSettle();
  });

  testWidgets('card flight restores the origin if a route vanishes mid-push', (
    tester,
  ) async {
    final deck = _Deck();
    await deck.mount(tester);
    final source = tester.renderObject<RenderOpacity>(find.byKey(_source));
    await deck.enter(tester);
    await tester.pump(FlightSamples.openBlend);
    expect(source.opacity, 0);
    expect(_lift, findsOneWidget);
    expect(_pageOpacity(tester).opacity, inExclusiveRange(0, 1));
    final context = tester.element(find.byKey(_page));
    Navigator.of(context).removeRoute(ModalRoute.of(context)!);
    await tester.pumpAndSettle();
    expect(find.byKey(_page), findsNothing);
    expect(source.opacity, 1);
    expect(source.isRepaintBoundary, isFalse);
    expect(deck.opens, 1);
  });

  testWidgets(
    'card flight starts at the activated duplicate and reverses without relayout',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      final start = tester.getRect(find.byKey(_source));
      final offset = deck.scroll.offset;
      await deck.enter(tester);
      final route = ModalRoute.of(tester.element(find.byKey(_page)))!;
      expect(route.transitionDuration, const Duration(milliseconds: 450));
      expect(
        route.reverseTransitionDuration,
        const Duration(milliseconds: 400),
      );
      expect(_geometry(tester)!.outerRect, start);
      expect(_geometry(tester)!.tlRadiusX, greaterThan(0));
      // The first presented frame must leave the tapped card intact. A
      // destination without decoded artwork must not flash over it.
      final projection = tester.renderObject<RenderTransform>(_incoming);
      final page = _pageOpacity(tester);
      void expectProjection(Rect rect) {
        expect(
          tester.renderObject<RenderTransform>(_incoming),
          same(projection),
        );
        expect(projection.child, same(page));
        expect(projection.transformHitTests, isTrue);
        final actual = Matrix4.identity();
        projection.applyPaintTransform(page, actual);
        final sx = rect.width / _viewport.width;
        final sy = rect.height / _viewport.height;
        final scale = sx > sy ? sx : sy;
        final expected = Matrix4.diagonal3Values(scale, scale, 1)
          ..setTranslationRaw(
            rect.center.dx - _viewport.width * scale / 2,
            rect.top,
            0,
          );
        expect(actual.storage, orderedEquals(expected.storage));
      }

      expectProjection(start);
      expect(_pageOpacity(tester).opacity, 0);
      final originBuilds = deck.origins;
      final pageBuilds = deck.builds;
      final pageLayouts = deck.layouts;
      final pageElement = tester.element(find.byKey(_page));
      // Halfway is now a geometric milestone, not half the wall clock.
      // A critical spring reaches it at omega * t = 1.67834699.
      var elapsed = Duration.zero;
      for (var i = 1; i <= 5; i++) {
        final at = FlightSamples.openHalf * (i / 5);
        await tester.pump(at - elapsed);
        elapsed = at;
        final rect = _geometry(tester)!.outerRect;
        expect(rect.width, inExclusiveRange(start.width, _viewport.width));
        expect(rect.height, inExclusiveRange(start.height, _viewport.height));
        expectProjection(rect);
      }
      final halfway = _geometry(tester)!;
      expect(halfway.width, closeTo((start.width + _viewport.width) / 2, 0.3));
      expect(deck.origins, originBuilds);
      expect(deck.builds, pageBuilds);
      expect(deck.layouts, pageLayouts);
      await tester.pumpAndSettle();
      expect(tester.element(find.byKey(_page)), same(pageElement));
      expect(_geometry(tester), isNull);
      expectProjection(Offset.zero & _viewport);
      await tester.binding.handlePopRoute();
      await tester.pump();
      const halfClose = FlightSamples.backHalf;
      await tester.pump(halfClose);
      final returning = _geometry(tester)!.outerRect;
      expect(
        (returning.topLeft - halfway.outerRect.topLeft).distance,
        lessThan(.02),
      );
      expect(
        (returning.bottomRight - halfway.outerRect.bottomRight).distance,
        lessThan(.02),
      );
      expectProjection(returning);
      await tester.pump(const Duration(milliseconds: 396) - halfClose);
      expect(_lift, findsOneWidget);
      final face = await _pixel(tester, start.center);
      expect(face, [255, 0, 0, 255]);

      // Cross the tolerance-settled Back endpoint in one tick. Pumping at the
      // exact settle boundary can build a zero-progress frame first, masking a
      // blank on overlay removal.
      await tester.pump(const Duration(milliseconds: 8));
      expect(_clip, findsNothing);
      expect(await _pixel(tester, start.center), face);
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byKey(_source)), start);
      expect(deck.scroll.offset, offset);
      expect(deck.opens, 1);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  for (final (right, distance, coalesced) in [
    (false, 92.0, false),
    (true, 146.0, false),
    (true, 121.0, true),
  ]) {
    testWidgets(
      'card flight fast left-edge release lands directly on the ${right ? "right" : "left"} card'
      '${coalesced ? " with move/up in one frame" : ""}',
      (tester) async {
        final deck = _Deck();
        await deck.mount(tester, rightAligned: right);
        final origin = tester.getRect(find.byKey(_source));
        await deck.enter(tester);
        await tester.pumpAndSettle();
        final route = ModalRoute.of(tester.element(find.byKey(_page)))!;
        final drag = await tester.startGesture(const Offset(1, 400));
        for (var i = 1; i <= 5; i++) {
          await drag.moveBy(
            Offset(distance / 5, 0),
            timeStamp: Duration(milliseconds: i * 10),
          );
          if (!coalesced || i < 5) {
            await tester.pump(const Duration(milliseconds: 10));
          }
        }
        expect(route.popGestureInProgress, isTrue);
        expect(route.animation!.value, greaterThan(.5)); // fling, not distance
        var previous = _geometry(tester)!.outerRect;
        await drag.up(timeStamp: const Duration(milliseconds: 51));
        await tester.pump();
        expect(_geometry(tester)!.outerRect, previous);
        for (var tick = 0; tick < 56; tick++) {
          await tester.pump(const Duration(milliseconds: 8));
          if (_clip.evaluate().isEmpty) break;
          final rect = _geometry(tester)!.outerRect;
          expect(rect.width, lessThanOrEqualTo(previous.width + .001));
          expect(rect.height, lessThanOrEqualTo(previous.height + .001));
          // Preserve the signed release momentum, then converge without
          // redirecting outward after the spring has turned toward the slot.
          if (tick >= 8) {
            expect(
              (rect.left - origin.left).abs(),
              lessThanOrEqualTo((previous.left - origin.left).abs() + .001),
            );
            expect(
              (rect.right - origin.right).abs(),
              lessThanOrEqualTo((previous.right - origin.right).abs() + .001),
            );
          }
          previous = rect;
        }
        expect(_clip, findsNothing);
        expect(await _pixel(tester, origin.center), [255, 0, 0, 255]);
        expect(deck.scroll.offset, 120);
        expect(tester.getRect(find.byKey(_source)), origin);
        expect(deck.opens, 1);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  for (final (canceling, moved) in [
    (false, false),
    (true, false),
    (true, true),
  ]) {
    testWidgets('Back keeps the presented pose and signed edge velocity '
        'when interrupting ${canceling ? "a canceled swipe" : "opening"}'
        '${moved ? " with a moved source" : ""}', (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      var slot = tester.getRect(find.byKey(_source));
      await deck.enter(tester);
      final route = ModalRoute.of(tester.element(find.byKey(_page)))!;
      if (canceling) {
        await tester.pumpAndSettle();
        final touch = await tester.startGesture(const Offset(1, 404));
        for (var i = 1; i <= 2; i++) {
          await touch.moveBy(
            const Offset(42, 0),
            timeStamp: Duration(milliseconds: i * 140),
          );
          await tester.pump(const Duration(milliseconds: 140));
        }
        await tester.pump(const Duration(milliseconds: 75));
        if (moved) {
          // An attached card can shift under the held page. Back then
          // interrupts cancel while the old slot still owns the visible pose.
          deck.scroll.jumpTo(deck.scroll.offset + 56);
          await tester.pump();
          final destination = tester.getRect(find.byKey(_source));
          expect(destination.top, slot.top - 56);
          slot = destination;
        }
        await touch.cancel(timeStamp: const Duration(milliseconds: 355));
        await tester.pump();
        expect(route.popGestureInProgress, isTrue);
        expect(route.isCurrent, isTrue);
        expect(route.animation!.status, AnimationStatus.forward);
      }
      final controller = route.animation!;
      const step = Duration(microseconds: 100);
      await tester.pump(const Duration(milliseconds: 24) - step * 2);
      final earlier = _geometry(tester)!.outerRect;
      await tester.pump(step);
      final before = _geometry(tester)!.outerRect;
      await tester.pump(step);
      final hold = _geometry(tester)!.outerRect;
      Navigator.of(tester.element(find.byKey(_page))).pop();
      await tester.pump();
      expect(route.animation, same(controller));
      expect(
        _geometry(tester)!.outerRect,
        rectMoreOrLessEquals(hold, epsilon: .001),
      );
      await tester.pump(step);
      final after = _geometry(tester)!.outerRect;
      await tester.pump(step);
      final later = _geometry(tester)!.outerRect;
      // Compare one-sided derivatives at the actual interruption. Plain
      // adjacent deltas also include half a step of the new acceleration.
      void check(Offset Function(Rect rect) edge) {
        final leading =
            (edge(hold) - edge(before)) * 3 - (edge(before) - edge(earlier));
        final trailing =
            (edge(after) - edge(hold)) * 3 - (edge(later) - edge(after));
        final speed = leading.distance * 5000;
        expect(speed, greaterThan(20));
        expect(
          (leading - trailing).distance * 5000,
          lessThan(speed * .005 + 1),
        );
      }

      check((r) => r.topLeft);
      check((r) => r.bottomRight);
      if (moved) {
        await tester.pump(const Duration(milliseconds: 386) - step * 2);
        expect(
          _geometry(tester)!.outerRect,
          rectMoreOrLessEquals(slot, epsilon: .15),
        );
      }
      await tester.pumpAndSettle();
      expect(_clip, findsNothing);
      expect(find.byKey(_page), findsNothing);
      expect(tester.getRect(find.byKey(_source)), slot);
      expect(await _pixel(tester, slot.center), [255, 0, 0, 255]);
      expect(tester.binding.transientCallbackCount, 0);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  testWidgets(
    'a coalesced cancel restores from the last clip, not an unseen pointer move',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      await deck.enter(tester);
      await tester.pumpAndSettle();
      final route = ModalRoute.of(tester.element(find.byKey(_page)))!;
      final touch = await tester.startGesture(const Offset(1, 400));
      var ms = 0;
      for (final dx in [29, 32, 31, -18, -17, -16]) {
        final dt = dx > 0 ? 12 : 10;
        ms += dt;
        await touch.moveBy(
          Offset(dx.toDouble(), 0),
          timeStamp: Duration(milliseconds: ms),
        );
        if (dx != -16) await tester.pump(Duration(milliseconds: dt));
      }
      final held = _geometry(tester)!.outerRect;
      await touch.up(timeStamp: Duration(milliseconds: ms + 1));
      await tester.pump();
      expect(
        _geometry(tester)!.outerRect,
        rectMoreOrLessEquals(held, epsilon: .001),
      );
      var last = held;
      for (var step = 0; step < 56 && !route.animation!.isCompleted; step++) {
        await tester.pump(const Duration(milliseconds: 8));
        final next = _geometry(tester)?.outerRect ?? (Offset.zero & _viewport);
        expect(next.width, inInclusiveRange(last.width, _viewport.width));
        expect(next.height, inInclusiveRange(last.height, _viewport.height));
        last = next;
      }
      expect(route.animation!.isCompleted, isTrue);
      await tester.pumpAndSettle();
      expect(route.isCurrent, isTrue);
      expect(route.popGestureInProgress, isFalse);
      expect(_geometry(tester), isNull);
      expect(deck.opens, 1);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'nearby predictive cancel positions give nearby interrupted flights',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      Future<Rect> interrupt(double held, Duration frame) async {
        await deck.enter(tester);
        await tester.pumpAndSettle();
        final route = ModalRoute.of(tester.element(find.byKey(_page)))!;
        route.handleStartBackGesture(progress: 1);
        route.handleUpdateBackGestureProgress(progress: held);
        await tester.pump(frame);
        route.handleCancelBackGesture();
        await tester.pump();
        await tester.pump(frame);
        final before = _geometry(tester)!.outerRect;
        route.navigator!.pop();
        await tester.pump();
        expect(
          _geometry(tester)!.outerRect,
          rectMoreOrLessEquals(before, epsilon: .001),
        );
        await tester.pump(frame);
        final after = _geometry(tester)!.outerRect;
        await tester.pumpAndSettle();
        expect(_clip, findsNothing);
        expect(tester.binding.transientCallbackCount, 0);
        return after;
      }

      for (final us in [8333, 16667]) {
        final frame = Duration(microseconds: us);
        for (final held in [.14, .23]) {
          // Only .039 logical pixels of input difference on this screen.
          final a = await interrupt(held, frame);
          final b = await interrupt(held + .0001, frame);
          expect(b, rectMoreOrLessEquals(a, epsilon: 1));
        }
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  for (final commit in [false, true]) {
    testWidgets(
      'predictive Back ${commit ? "commits" : "cancels"} from the presented pose',
      (tester) async {
        final deck = _Deck();
        await deck.mount(tester);
        final slot = tester.getRect(find.byKey(_source));
        await deck.enter(tester);
        await tester.pumpAndSettle();
        final route = ModalRoute.of(tester.element(find.byKey(_page)))!;
        final navigator = route.navigator!;
        final animation = route.animation!;
        route.handleStartBackGesture(progress: 1);
        for (final p in [.9, .75, .62]) {
          route.handleUpdateBackGestureProgress(progress: p);
          await tester.pump(const Duration(milliseconds: 16));
          expect(animation.value, p);
          expect(route.popGestureInProgress, isTrue);
        }
        final last = _geometry(tester)!.outerRect;
        if (commit) {
          route.handleCommitBackGesture();
        } else {
          route.handleCancelBackGesture();
        }
        await tester.pump();
        expect(
          _geometry(tester)!.outerRect,
          rectMoreOrLessEquals(last, epsilon: .001),
        );
        await tester.pump(const Duration(milliseconds: 8));
        final next = _geometry(tester)!.outerRect;
        expect(
          next.width,
          commit ? lessThan(last.width) : greaterThan(last.width),
        );
        if (commit) {
          // Reacquire after Android inserts the previous route's transform.
          // The last visible frame must actually reach the original slot.
          await tester.pump(const Duration(milliseconds: 8));
          await tester.pump(const Duration(milliseconds: 360));
          expect(
            _geometry(tester)!.outerRect,
            rectMoreOrLessEquals(slot, epsilon: .5),
          );
        }
        await tester.pumpAndSettle();
        expect(navigator.userGestureInProgress, isFalse);
        expect(deck.opens, 1);
        if (!commit) {
          expect(_geometry(tester), isNull);
          expect(route.isCurrent, isTrue);
          expect(route.animation, same(animation));
          expect(animation.isCompleted, isTrue);
          navigator.pop();
          await tester.pumpAndSettle();
        }
        expect(_clip, findsNothing);
        expect(find.byKey(_page), findsNothing);
        expect(tester.getRect(find.byKey(_source)), slot);
        expect(await _pixel(tester, slot.center), [255, 0, 0, 255]);
        expect(tester.binding.transientCallbackCount, 0);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  // Independent reference for a floating viewport's stationary release;
  // flings still carry signed velocity and share the same final bounds.
  for (final (label, steps, interval) in [
    ('fast', [22, 22, 23, 23, 24], 8),
    ('held', [34, 52, 54, 54, 52], 75),
    ('near', [30, 56, 56, 56, 56, 56, 30], 10),
  ]) {
    testWidgets('committed $label swipe follows the guarded critical spring', (
      tester,
    ) async {
      final deck = _Deck();
      await deck.mount(tester, rightAligned: label == 'near');
      final slot = tester.getRect(find.byKey(_source));
      await deck.enter(tester);
      await tester.pumpAndSettle();
      final touch = await tester.startGesture(const Offset(1, 400));
      var stamp = 0;
      for (final step in steps) {
        stamp += interval;
        await touch.moveBy(
          Offset(step.toDouble(), 0),
          timeStamp: Duration(milliseconds: stamp),
        );
        await tester.pump(Duration(milliseconds: interval));
      }
      if (label == 'held') {
        stamp += 140;
        await tester.pump(const Duration(milliseconds: 140));
      }
      final held = _geometry(tester)!.outerRect;
      await touch.up(timeStamp: Duration(milliseconds: stamp + 1));
      await tester.pump();
      expect(_geometry(tester)!.outerRect, held);

      var elapsed = 0;
      var previous = held;
      for (final ms in [80, 160, 320, 400]) {
        await tester.pump(Duration(milliseconds: ms - elapsed));
        elapsed = ms;
        final pose = _geometry(tester)!.outerRect;
        if (label == 'held') {
          final u = 27.53178 * ms / 1000;
          final expected = Rect.lerp(slot, held, (1 + u) * math.exp(-u))!;
          expect(pose, rectMoreOrLessEquals(expected, epsilon: .002));
        } else {
          expect((pose.topLeft - slot.topLeft).distance,
              lessThan((previous.topLeft - slot.topLeft).distance));
          expect((pose.bottomRight - slot.bottomRight).distance,
              lessThan((previous.bottomRight - slot.bottomRight).distance));
        }
        previous = pose;
      }
      await tester.pumpAndSettle();
      expect(_clip, findsNothing);
      expect(tester.getRect(find.byKey(_source)), slot);
      expect(await _pixel(tester, slot.center), [255, 0, 0, 255]);
      expect(tester.binding.transientCallbackCount, 0);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  testWidgets(
    'a committed floating swipe carries signed speed into the same landing',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      final target = tester.getRect(find.byKey(_source));
      RRect? release;

      Future<({double center, double width, int elapsed})> swipe(double speed) async {
        await deck.enter(tester);
        await tester.pumpAndSettle();
        final touch = await tester.startGesture(const Offset(1, 400));
        // Cross halfway, then finish every swipe at x=246 with a distinct
        // last 80 ms of travel. Negative speed is below the cancel threshold.
        final start = 246.0 - speed * .08;
        await touch.moveTo(
          Offset(start, 400),
          timeStamp: const Duration(milliseconds: 12),
        );
        await tester.pump();
        for (var step = 0; step <= 5; step++) {
          await touch.moveTo(
            Offset(start + step * speed * .016, 400),
            timeStamp: Duration(milliseconds: 125 + step * 16),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        final held = _geometry(tester)!;
        release ??= held;
        expect(held.top, closeTo(release!.top, .001));
        await touch.up(timeStamp: const Duration(milliseconds: 206));
        await tester.pump();
        expect(_geometry(tester), held);
        var previous = held.outerRect;
        var elapsed = 0;
        Rect? early;
        while (elapsed < 450) {
          elapsed += 8;
          await tester.pump(const Duration(milliseconds: 8));
          if (_clip.evaluate().isEmpty) break;
          final next = _geometry(tester)!.outerRect;
          if (elapsed == 16) early = next;
          if (elapsed >= 80) {
            expect((next.center - target.center).distance,
                lessThanOrEqualTo((previous.center - target.center).distance + .001));
          }
          previous = next;
        }
        expect(_clip, findsNothing);
        expect(tester.getRect(find.byKey(_source)), target);
        expect(await _pixel(tester, target.center), [255, 0, 0, 255]);
        return (center: early!.center.dx, width: early.width, elapsed: elapsed);
      }

      final rest = await swipe(0);
      final opposing = await swipe(-195);
      final slow = await swipe(195);
      final fast = await swipe(1560);
      expect(opposing.center, lessThan(rest.center));
      expect(slow.center, greaterThan(rest.center));
      expect(fast.center, greaterThan(slow.center));
      expect(opposing.width, greaterThan(rest.width));
      expect(slow.width, lessThan(rest.width));
      expect(fast.width, lessThan(slow.width));
      for (final elapsed in [rest.elapsed, opposing.elapsed, slow.elapsed, fast.elapsed]) {
        expect(elapsed, inInclusiveRange(400, 440));
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  for (final clipped in [false, true]) {
    testWidgets(
      'swipe release rechecks a moved card without jumping (clipped: $clipped)',
      (tester) async {
        final deck = _Deck();
        await deck.mount(tester);
        final offset = clipped ? 460.0 : 120.0;
        if (clipped) {
          deck.scroll.jumpTo(offset);
          await tester.pumpAndSettle();
        }
        final screen = Offset.zero & _viewport;
        await deck.enter(tester);
        await tester.pumpAndSettle();
        final route = ModalRoute.of(tester.element(find.byKey(_page)))!;
        final touch = await tester.startGesture(const Offset(1, 400));
        for (var i = 1; i <= 6; i++) {
          await touch.moveBy(
            Offset(clipped ? 59 : 40, 0),
            timeStamp: Duration(milliseconds: i * 20),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        // The very same render object is still present, with no index change.
        deck.scroll.jumpTo(offset + 56);
        await tester.pump();
        final movedCard = tester.getRect(find.byKey(_source));
        final slot = movedCard.intersect(screen);
        final held = _geometry(tester)!;
        expect(_pageOpacity(tester).opacity, 1);
        expect(_lift, findsNothing);
        await touch.up(timeStamp: const Duration(milliseconds: 121));
        await tester.pump();
        expect(route.isCurrent, isFalse);
        expect(_geometry(tester), held);
        expect(_pageOpacity(tester).opacity, 1);
        expect(_lift, findsNothing);
        var last = held.outerRect;
        var blended = false;
        for (var i = 0; i < 56; i++) {
          await tester.pump(const Duration(milliseconds: 8));
          if (_clip.evaluate().isEmpty) break;
          last = _geometry(tester)!.outerRect;
          final opacity = _pageOpacity(tester).opacity;
          if (!blended && opacity > 0 && opacity < 1) {
            expect(_lift, findsOneWidget);
            if (clipped) {
              // The first visible face must flow from the full held card
              // toward the new full card, not stretch from the clipped slot.
              final u = 27.53178 * (i + 1) * .008;
              final landed = 1 - (1 + u) * math.exp(-u);
              final face = Rect.fromLTRB(
                last.left + (movedCard.left - slot.left) * landed,
                last.top + (movedCard.top - slot.top) * landed,
                last.right + (movedCard.right - slot.right) * landed,
                last.bottom + (movedCard.bottom - slot.bottom) * landed,
              );
              final size = tester.getSize(_lift);
              final scale = math.max(
                face.width / size.width,
                face.height / size.height,
              );
              expect(
                tester.getRect(_lift),
                rectMoreOrLessEquals(
                  Rect.fromCenter(
                    center: face.center,
                    width: size.width * scale,
                    height: size.height * scale,
                  ),
                  epsilon: .1,
                ),
              );
            }
            blended = true;
          }
        }
        expect(_clip, findsNothing);
        expect(blended, isTrue);
        expect(last.top, closeTo(slot.top, 2));
        expect(last.bottom, closeTo(slot.bottom, 3));
        expect(await _pixel(tester, slot.center), [255, 0, 0, 255]);
        expect(deck.scroll.offset, offset + 56);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets(
    'card flight ignores body, slow, short, vertical and canceled edge drags',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      await deck.enter(tester);
      await tester.pumpAndSettle();
      const edge = Offset(389, 400);
      for (final (start, delta, speed) in [
        (const Offset(350, 400), const Offset(-100, 0), 1800.0),
        (edge, const Offset(-100, 0), 200.0),
        (edge, const Offset(-26, 0), 1800.0),
        (edge, const Offset(-70, 170), 1800.0),
      ]) {
        await tester.flingFrom(start, delta, speed);
        await tester.pumpAndSettle();
        expect(find.byKey(_page), findsOneWidget);
        expect(_geometry(tester), isNull);
      }
      final canceled = await tester.startGesture(edge);
      for (var i = 1; i <= 5; i++) {
        await canceled.moveBy(
          const Offset(-24, 0),
          timeStamp: Duration(milliseconds: i * 10),
        );
      }
      await canceled.cancel(timeStamp: const Duration(milliseconds: 51));
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  for (final guarded in [true, false]) {
    testWidgets(
      'card flight right-edge fling respects ${guarded ? "PopScope" : "a child drag"}',
      (tester) async {
        final deck = _Deck();
        var childDrags = 0;
        await deck.mount(
          tester,
          pageBody: guarded
              ? const PopScope(canPop: false, child: SizedBox.expand())
              : GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragEnd: (_) => childDrags++,
                  child: const SizedBox.expand(),
                ),
        );
        await deck.enter(tester);
        await tester.pumpAndSettle();
        await tester.flingFrom(
          const Offset(389, 400),
          const Offset(-100, 0),
          1800,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(_page), findsOneWidget);
        expect(childDrags, guarded ? 0 : 1);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets(
    'card flight remains interactive on physical left in RTL, including cancellation',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      await deck.enter(tester);
      CupertinoPageTransition transition() => tester.widget(
        find.ancestor(
          of: _clip,
          matching: find.byType(CupertinoPageTransition),
        ),
      );

      // The clip moves every frame. Its platform gesture wrapper should not
      // rebuild with it, and its temporary paint layer must go away at rest.
      await tester.pump(const Duration(milliseconds: 40));
      final platform = transition();
      final boundary = tester.renderObject(_clip).parent!;
      final start = _geometry(tester);
      expect(platform.linearTransition, isFalse);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(transition(), same(platform));
        expect(boundary.isRepaintBoundary, isTrue);
      }
      expect(_geometry(tester), isNot(start));
      await tester.pumpAndSettle();
      expect(boundary.isRepaintBoundary, isFalse);
      expect(boundary.debugLayer, isNull);
      final context = tester.element(find.byKey(_page));
      final route = ModalRoute.of(context)!;
      final source = tester.renderObject<RenderOpacity>(
        find.byKey(_source, skipOffstage: false),
      );
      expect(Directionality.of(context), TextDirection.rtl);
      final scope = FocusScope.of(context);
      for (final cancel in [true, false]) {
        expect(scope.canRequestFocus, isTrue);
        final gesture = await tester.startGesture(const Offset(1, 400));
        await gesture.moveBy(const Offset(28, 0));
        await gesture.moveBy(const Offset(132, 0));
        await tester.pump();
        expect(route.popGestureInProgress, isTrue);
        expect(transition().linearTransition, isTrue);
        expect(scope.canRequestFocus, isFalse);
        expect(boundary.isRepaintBoundary, isTrue);
        expect(source.opacity, 0);
        expect(_lift, findsNothing);
        expect(_pageOpacity(tester).opacity, 1);
        expect(_pageOpacity(tester).isRepaintBoundary, isFalse);
        final drag = _geometry(tester)!.outerRect;
        expect(drag.width, inExclusiveRange(118, 390));
        expect(drag.left, closeTo(160 * .7575, .1));
        final spot = tester.getCenter(find.byKey(_source));
        expect(spot.dx, lessThan(drag.left));
        // Read actual composite pixels, not a visibility flag: against a
        // bright yellow list the whole vacated area should still be yellow.
        for (final dx in [-53.0, 0.0, 53.0]) {
          expect(await _pixel(tester, spot + Offset(dx, 0)), [
            255,
            255,
            0,
            255,
          ]);
        }
        expect(
          await _pixel(
            tester,
            tester.getCenter(find.byKey(const ValueKey('first-copy'))),
          ),
          [0, 255, 0, 255],
        );
        await tester.pump(const Duration(milliseconds: 200));
        if (cancel) {
          await gesture.moveBy(const Offset(-35, 0));
        } else {
          await gesture.moveBy(const Offset(195, 0));
        }
        await tester.pump();
        final beforeRelease = _geometry(tester);
        final beforeAlpha = _pageOpacity(tester).opacity;
        if (!cancel) {
          // The panel is near the right edge; it retains its own geometry
          // and the full details face until Cupertino commits Back.
          expect(route.animation!.value, inExclusiveRange(0, .2));
        }
        expect(_lift, findsNothing);
        expect(beforeAlpha, 1);
        await gesture.up();
        await tester.pump();
        expect(_geometry(tester), beforeRelease);
        expect(_pageOpacity(tester).opacity, beforeAlpha);
        expect(_lift, findsNothing);
        if (!cancel) {
          expect(route.isCurrent, isFalse);
          await tester.pump(const Duration(milliseconds: 144));
          expect(_lift, findsOneWidget);
          expect(_pageOpacity(tester).opacity, inExclusiveRange(0, 1));
        }
        await tester.pumpAndSettle();
        expect(find.byKey(_page), cancel ? findsOneWidget : findsNothing);
        expect(source.opacity, 1);
        expect(source.isRepaintBoundary, isFalse);
        if (cancel) {
          expect(_pageOpacity(tester).opacity, 1);
          expect(scope.canRequestFocus, isTrue);
          expect(boundary.isRepaintBoundary, isFalse);
        }
      }
      expect(deck.scroll.offset, 120);
      expect(deck.opens, 1);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'iOS floats half-size details at the right edge and tracks vertical drag',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      final slot = tester.getRect(find.byKey(_source));
      await deck.enter(tester);
      await tester.pumpAndSettle();
      final route = ModalRoute.of(tester.element(find.byKey(_page)))!;
      final drag = await tester.startGesture(const Offset(1, 400));
      await drag.moveTo(const Offset(29, 400), timeStamp: const Duration(milliseconds: 30));
      await tester.pump(const Duration(milliseconds: 30));
      // A little beyond the edge also catches a zero-width native back
      // clock: it must remain interactive and settle only on release.
      await drag.moveTo(const Offset(395, 400), timeStamp: const Duration(milliseconds: 260));
      await tester.pump(const Duration(milliseconds: 230));
      final right = _geometry(tester)!;
      expect(route.isCurrent, isTrue);
      expect(route.animation!.value, greaterThan(0));
      expect(right.width / _viewport.width, closeTo(.525, .00001));
      expect(right.height / _viewport.height, closeTo(.525, .00001));
      expect(right.outerRect.center.dx / _viewport.width, closeTo(1.02, .00001));
      expect(right.tlRadiusX / _viewport.width, closeTo(.056, .00001));
      expect(
        right.outerRect.intersect(Offset.zero & _viewport).width / right.width,
        inExclusiveRange(.44, .48),
      );
      expect(_pageOpacity(tester).opacity, 1);
      expect(_lift, findsNothing);

      // Pure vertical motion has no change in Cupertino's scalar clock,
      // and now pulls against an increasingly resistant upward rubber band.
      final horizontalClock = route.animation!.value;
      double upwardDisplacement() {
        final pose = _geometry(tester)!;
        final rise = right.outerRect.center.dy - pose.outerRect.center.dy;
        expect(
          pose.outerRect,
          rectMoreOrLessEquals(right.outerRect.shift(Offset(0, -rise))),
        );
        expect(pose.tlRadiusX, right.tlRadiusX);
        expect(route.animation!.value, horizontalClock);
        expect(_pageOpacity(tester).opacity, 1);
        expect(_lift, findsNothing);
        return rise;
      }

      await drag.moveBy(const Offset(0, -40),
          timeStamp: const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 40));
      final smallRise = upwardDisplacement();
      expect(smallRise, inExclusiveRange(15, 25));
      await drag.moveBy(const Offset(0, -150),
          timeStamp: const Duration(milliseconds: 440));
      await tester.pump(const Duration(milliseconds: 140));
      final midRise = upwardDisplacement();
      expect(midRise, inExclusiveRange(45, 65));
      await drag.moveBy(const Offset(0, -200),
          timeStamp: const Duration(milliseconds: 640));
      await tester.pump(const Duration(milliseconds: 200));
      final largeRise = upwardDisplacement();
      expect(largeRise, inExclusiveRange(70, 85));
      expect(largeRise - midRise, lessThan(midRise - smallRise));

      // Stress the asymptote even beyond the physical touchscreen.
      await drag.moveBy(const Offset(0, -800),
          timeStamp: const Duration(milliseconds: 840));
      await tester.pump(const Duration(milliseconds: 200));
      final extremeRise = upwardDisplacement();
      expect(extremeRise, greaterThan(largeRise));
      expect(extremeRise, lessThan(_viewport.height * .14));

      // The return through neutral is continuous; downward motion remains
      // completely responsive, with no horizontal shift or rescaling.
      await drag.moveBy(const Offset(0, 1189.9),
          timeStamp: const Duration(milliseconds: 1040));
      await tester.pump(const Duration(milliseconds: 200));
      expect(upwardDisplacement(), closeTo(.1, .001));
      await drag.moveBy(const Offset(0, .2),
          timeStamp: const Duration(milliseconds: 1050));
      await tester.pump(const Duration(milliseconds: 10));
      expect(upwardDisplacement(), closeTo(-.1, .001));
      await drag.moveBy(const Offset(0, 69.9),
          timeStamp: const Duration(milliseconds: 1120));
      await tester.pump(const Duration(milliseconds: 70));
      expect(upwardDisplacement(), closeTo(-70, .001));

      // Release with a measured downward tangent. The first frame is the
      // held pose, then it starts moving immediately with the same sign.
      for (var i = 1; i <= 5; i++) {
        await drag.moveBy(const Offset(0, 10),
            timeStamp: Duration(milliseconds: 1120 + i * 10));
        await tester.pump(const Duration(milliseconds: 10));
      }
      final held = _geometry(tester)!;
      expect(_pageOpacity(tester).opacity, 1);
      await drag.up(timeStamp: const Duration(milliseconds: 1171));
      await tester.pump();
      expect(route.isCurrent, isFalse);
      expect(_geometry(tester), held);
      expect(_lift, findsNothing);
      await tester.pump(const Duration(milliseconds: 1));
      expect(_geometry(tester)!.outerRect.center.dy, greaterThan(held.outerRect.center.dy));
      await tester.pump(const Duration(milliseconds: 150));
      expect(_geometry(tester)!.outerRect.center.dx, lessThan(held.outerRect.center.dx));
      expect(_lift, findsOneWidget);
      expect(_pageOpacity(tester).opacity, inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsNothing);
      expect(tester.getRect(find.byKey(_source)), slot);
      expect(await _pixel(tester, slot.center), [255, 0, 0, 255]);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'iOS upward release inherits the rubber-band tangent',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      final slot = tester.getRect(find.byKey(_source));

      Future<double> firstStep({required bool moving}) async {
        await deck.enter(tester);
        await tester.pumpAndSettle();
        final route = ModalRoute.of(tester.element(find.byKey(_page)))!;
        final drag = await tester.startGesture(const Offset(1, 400));
        await drag.moveTo(const Offset(29, 400),
            timeStamp: const Duration(milliseconds: 30));
        await tester.pump(const Duration(milliseconds: 30));
        await drag.moveTo(const Offset(395, 400),
            timeStamp: const Duration(milliseconds: 260));
        await tester.pump(const Duration(milliseconds: 230));
        await drag.moveBy(const Offset(0, -130),
            timeStamp: const Duration(milliseconds: 390));
        await tester.pump(const Duration(milliseconds: 130));

        // The final six samples describe a constant -1000 px/s velocity,
        // ending at -190 px of raw finger travel (about -56 px on screen).
        for (var i = 1; i <= 6; i++) {
          await drag.moveBy(const Offset(0, -10),
              timeStamp: Duration(milliseconds: 390 + i * 10));
          await tester.pump(const Duration(milliseconds: 10));
        }
        final held = _geometry(tester)!;
        expect(held.outerRect.center.dy,
            closeTo(_viewport.height / 2 - 56.4383, .01));
        if (!moving) await tester.pump(const Duration(milliseconds: 200));
        await drag.up(
            timeStamp: Duration(milliseconds: moving ? 451 : 651));
        await tester.pump();
        expect(route.isCurrent, isFalse);
        expect(_geometry(tester), held);
        expect(_pageOpacity(tester).opacity, 1);
        expect(_lift, findsNothing);
        await tester.pump(const Duration(milliseconds: 1));
        final step = _geometry(tester)!.outerRect.center.dy -
            held.outerRect.center.dy;
        await tester.pumpAndSettle();
        expect(find.byKey(_page), findsNothing);
        expect(tester.getRect(find.byKey(_source)), slot);
        return step;
      }

      final stationary = await firstStep(moving: false);
      final moving = await firstStep(moving: true);
      // Both springs have the same held pose and target. The difference
      // after 1 ms isolates the mapped initial velocity. Raw finger velocity
      // would contribute nearly -1 px; the rubber-band derivative (~.149)
      // must instead contribute roughly -.145 px without a release jump.
      expect(moving - stationary, inExclusiveRange(-.25, -.07));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'a deep iOS Back that retracts and cancels never borrows the card face',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      final slot = tester.getRect(find.byKey(_source));
      await deck.enter(tester);
      await tester.pumpAndSettle();
      final page = tester.element(find.byKey(_page));
      final route = ModalRoute.of(page)!;

      void expectDetailsFace() {
        expect(_pageOpacity(tester).opacity, 1);
        expect(_lift, findsNothing);
      }

      final drag = await tester.startGesture(const Offset(1, 400));
      await drag.moveBy(const Offset(28, 0));
      await drag.moveBy(const Offset(322, 0));
      await tester.pump();
      expect(route.popGestureInProgress, isTrue);
      expect(route.animation!.value, inExclusiveRange(0, .2));
      final deep = _geometry(tester)!.outerRect;
      await tester.pump(const Duration(milliseconds: 160));
      expect(_geometry(tester)!.outerRect, deep);
      expectDetailsFace();

      await drag.moveBy(const Offset(0, 100));
      await tester.pump();
      expect(_geometry(tester)!.outerRect,
          rectMoreOrLessEquals(deep.shift(const Offset(0, 100))));
      expectDetailsFace();

      await drag.moveBy(const Offset(0, -290));
      await tester.pump();
      final rise = deep.center.dy - _geometry(tester)!.outerRect.center.dy;
      expect(rise, inExclusiveRange(45, 65));
      expectDetailsFace();

      await drag.moveBy(const Offset(-262, 0));
      await tester.pump();
      expect(route.animation!.value, inExclusiveRange(.5, 1));
      final retracted = _geometry(tester)!;
      expectDetailsFace();
      await drag.up();
      await tester.pump();
      expect(_geometry(tester), retracted);
      expectDetailsFace();
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        _geometry(tester)!.outerRect.center.dy,
        greaterThan(retracted.outerRect.center.dy),
      );
      expectDetailsFace();
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expectDetailsFace();
      }
      await tester.pumpAndSettle();

      expect(route.isCurrent, isTrue);
      expect(route.popGestureInProgress, isFalse);
      expect(tester.element(find.byKey(_page)), same(page));
      expect(_geometry(tester), isNull);
      expectDetailsFace();
      expect(tester.getRect(find.byKey(_source, skipOffstage: false)), slot);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  for (final (label, light, gradient) in [
    ('light', true, false),
    ('amber dark', false, false),
    ('gradient', false, true),
  ]) {
    testWidgets(
      'card flight reveals the actual $label backing during a back swipe',
      (tester) async {
        final deck = _Deck();
        final theme = light
            ? AppTheme.createLightTheme(null)
            : AppTheme.createAmberTheme();
        await deck.mount(tester, theme: theme, gradient: gradient);
        final spot = tester.getCenter(find.byKey(_source));
        final points = [spot - const Offset(45, 0), spot + const Offset(45, 0)];
        Future<List<List<int>>> sample() async => [
          for (final point in points) await _pixel(tester, point),
        ];

        // Compare with these exact pixels of the visible list, without
        // assuming its color is ThemeData.scaffoldBackgroundColor.
        deck.present.value = false;
        await tester.pumpAndSettle();
        final background = await sample();
        expect(background.first, isNot([0, 0, 0, 255]));
        if (gradient) expect(background.first, isNot(background.last));
        deck.present.value = true;
        await tester.pumpAndSettle();
        final original = await sample();
        expect(original, isNot(background));
        await deck.enter(tester);
        await tester.pumpAndSettle();
        final gesture = await tester.startGesture(const Offset(1, 400));
        await gesture.moveBy(const Offset(28, 0));
        await gesture.moveBy(const Offset(135, 0));
        await tester.pump();
        expect(_geometry(tester)!.left, greaterThan(points.last.dx));
        expect(await sample(), background);
        await gesture.moveBy(const Offset(180, 0));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(await sample(), original);
        expect(deck.scroll.offset, 120);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets('card flight blends only near the card in both directions', (
    tester,
  ) async {
    final deck = _Deck();
    await deck.mount(tester);
    final origin = tester.getRect(find.byKey(_source));
    await deck.enter(tester);
    final page = _pageOpacity(tester);
    for (final opening in [true, false]) {
      if (!opening) {
        await tester.binding.handlePopRoute();
        await tester.pump();
      }
      var blended = 0;
      var previous = opening ? 0.0 : 1.0;
      for (var i = 0; i < (opening ? 45 : 40); i++) {
        if (i > 0) await tester.pump(const Duration(milliseconds: 10));
        final rect = _geometry(tester)!.outerRect;
        final progress =
            (rect.height - origin.height) / (_viewport.height - origin.height);
        // Use the rendered geometry, not the controller, to catch a
        // second easing pass or accidental bounce in either direction.
        final u = (opening ? 24.44954 : 27.53178) * i / 100;
        final residual = (1 + u) * math.exp(-u);
        expect(progress, closeTo(opening ? 1 - residual : residual, .000001));
        final alpha = page.opacity;
        expect(opening ? alpha >= previous : alpha <= previous, isTrue);
        previous = alpha;
        if (progress >= .2) {
          expect(_lift, findsNothing);
          expect(alpha, 1);
          expect(page.isRepaintBoundary, isFalse);
        } else if (alpha > 0 && alpha < 1) {
          blended++;
          expect(_lift, findsOneWidget);
          expect(page.debugLayer, isA<OpacityLayer>());
        }
      }
      // The opening has a shorter dissolve; the spring settles more
      // slowly on approach. Both blend only inside that same 2–20% span.
      expect(blended, opening ? 3 : 10);
      await tester.pumpAndSettle();
    }
    expect(tester.getRect(find.byKey(_source)), origin);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
    'a scroll correction during Back moves the target without restarting zoom',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester, rightAligned: true);
      final slot = tester.getRect(find.byKey(_source));
      await deck.enter(tester);
      await tester.pumpAndSettle();
      final route = ModalRoute.of(tester.element(find.byKey(_page)))!;
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 34));
      for (var i = 1; i <= 4; i++) {
        deck.scroll.jumpTo(deck.scroll.offset + 1);
        await tester.pump(const Duration(milliseconds: 16));
        final zoom = Rect.lerp(
          slot,
          Offset.zero & _viewport,
          route.animation!.value,
        )!;
        final clip = _geometry(tester)!.outerRect;
        expect(clip.left, closeTo(zoom.left, .001));
        expect(clip.height, closeTo(zoom.height, .001));
        expect(clip.top, inInclusiveRange(zoom.top - i, zoom.top));
      }
      await tester.pumpAndSettle();
      final target = tester.getRect(find.byKey(_source));
      expect(target, slot.translate(0, -4));
      expect(await _pixel(tester, target.center), [255, 0, 0, 255]);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  for (final shrink in [false, true]) {
    testWidgets(
      shrink
          ? 'source reflow covers the old pose until the next route tick'
          : 'source reflow keeps the other dimension of the zoom moving',
      (tester) async {
        final size = ValueNotifier(const Size(118, 190));
        addTearDown(size.dispose);
        final deck = _Deck();
        await deck.mount(
          tester,
          cardBody: ValueListenableBuilder<Size>(
            valueListenable: size,
            builder: (_, value, child) =>
                SizedBox.fromSize(size: value, child: child),
            child: const Center(
              child: SizedBox.square(
                dimension: 36,
                child: ColoredBox(color: Color(0xff00ffff)),
              ),
            ),
          ),
        );
        final slot = tester.getRect(find.byKey(_source));
        await deck.enter(tester);
        await tester.pumpAndSettle();
        final route = ModalRoute.of(tester.element(find.byKey(_page)))!;
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump(Duration(milliseconds: shrink ? 212 : 56));

        // The tapped card lays out after the route has sampled this tick.
        size.value = shrink ? const Size(118, 140) : const Size(118, 191);
        await tester.pump(const Duration(milliseconds: 8));
        if (shrink) {
          expect(_pageOpacity(tester).opacity, 0);
          final clip = _geometry(tester)!.outerRect;
          final edge = Offset(clip.center.dx, clip.bottom - 7);
          expect(await _pixel(tester, edge), [255, 0, 0, 255]);
          // Restoring the height on the next frame must not apply the
          // old cover scale a second time to the centered cyan square.
          size.value = slot.size;
          await tester.pump(const Duration(milliseconds: 8));
          final center = _geometry(tester)!.outerRect.center;
          expect(await _pixel(tester, center), [0, 255, 255, 255]);
          expect(await _pixel(tester, center + const Offset(21, 0)), [
            255,
            0,
            0,
            255,
          ]);
        } else {
          await tester.pump(const Duration(milliseconds: 16));
          final zoom = Rect.lerp(
            slot,
            Offset.zero & _viewport,
            route.animation!.value,
          )!;
          final clip = _geometry(tester)!.outerRect;
          expect(clip.width, closeTo(zoom.width, .001));
          expect(clip.height, inInclusiveRange(zoom.height, zoom.height + 1));
        }
        await tester.pumpAndSettle();
        final target = tester.getRect(find.byKey(_source));
        expect(target.size, size.value);
        expect(await _pixel(tester, target.center), [0, 255, 255, 255]);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets(
    'retargets stay smooth when Cupertino commits a canceled pointer',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      final source = find.byKey(_source, skipOffstage: false);
      final slot = tester.getRect(source);
      await deck.enter(tester);
      await tester.pumpAndSettle();

      // The iOS recognizer has crossed its threshold. A system cancel
      // still commits but there is no release speed for a fitted spring.
      final route = ModalRoute.of(tester.element(find.byKey(_page)))!;
      final drag = await tester.startGesture(const Offset(1, 400));
      for (final x in [28, 70, 111, 155, 198, 242, 272]) {
        await drag.moveTo(
          Offset(x.toDouble(), 400),
          timeStamp: Duration(milliseconds: x * 3),
        );
        await tester.pump(const Duration(milliseconds: 120));
      }
      await tester.pump(const Duration(milliseconds: 80));
      await drag.cancel(timeStamp: const Duration(milliseconds: 896));
      await tester.pump();
      expect(route.isCurrent, isFalse);
      expect(route.animation!.status, AnimationStatus.reverse);
      // Cupertino's settle can outlast the ordinary 250 ms return.
      await tester.pump(const Duration(milliseconds: 256));
      deck.scroll.jumpTo(deck.scroll.offset + 80);
      await tester.pump(const Duration(milliseconds: 8));
      await tester.pump(const Duration(milliseconds: 8));
      final clip = _geometry(tester)!.outerRect;
      expect(slot.top - clip.top, inExclusiveRange(0, 30));
      await tester.pumpAndSettle();
      expect(tester.getRect(source), slot.translate(0, -80));
      expect(tester.renderObject<RenderOpacity>(source).opacity, 1);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('card flight remeasures a moved card on return after settling', (
    tester,
  ) async {
    final deck = _Deck();
    await deck.mount(tester);
    final original = tester.getRect(find.byKey(_source));
    final selected = tester.element(find.byKey(_source));
    await deck.enter(tester);
    await tester.pumpAndSettle();
    deck.scroll.jumpTo(deck.scroll.offset + 80);
    await tester.pumpAndSettle();
    final moved = original.translate(0, -80);
    await tester.binding.handlePopRoute();
    await tester.pump();
    const halfClose = FlightSamples.backHalf;
    await tester.pump(halfClose);
    final half = _geometry(tester)!.outerRect;
    expect(half.top, closeTo(moved.top / 2, .3));
    await tester.pump(const Duration(milliseconds: 245) - halfClose);
    final landing = _geometry(tester)!.outerRect;
    expect(landing.top, closeTo(moved.top, 2));
    expect(_lift, findsOneWidget);
    await tester.pumpAndSettle();
    expect(tester.element(find.byKey(_source)), same(selected));
    expect(tester.getRect(find.byKey(_source)), moved);
    expect(deck.scroll.offset, 200);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  // Lose the target while opaque, during the handoff and after the
  // destination is fully transparent. Neither it nor a replacement may flash.
  for (final elapsed in [35, 80, 125, 200, 240]) {
    testWidgets(
      'card flight redirects to centre when its source disappears at ${elapsed}ms of Back',
      (tester) async {
        final deck = _Deck();
        await deck.mount(tester);
        final old = tester.renderObject<RenderOpacity>(find.byKey(_source));
        await deck.enter(tester);
        await tester.pumpAndSettle();
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump(Duration(milliseconds: elapsed));
        final before = _geometry(tester)!;
        final page = _pageOpacity(tester);
        final alpha = page.opacity;
        if (elapsed == 240) {
          expect(alpha, 0, reason: 'exercise source loss after the handoff');
        }
        expect(before.width, lessThan(_viewport.width));

        final centre = _viewport.center(Offset.zero);
        deck.present.value = false;
        await tester.pump();
        expect(old.attached, isFalse);
        expect(_geometry(tester), before, reason: 'no jump on detachment');
        await tester.pump(const Duration(milliseconds: 8));
        final redirected = _geometry(tester)!;
        expect(redirected.width, lessThan(before.width));
        expect(
          (redirected.outerRect.center - before.outerRect.center).distance,
          lessThan(22),
          reason: 'ease the directional change rather than jump to centre',
        );
        expect(page.opacity, lessThanOrEqualTo(alpha));
        expect(_lift, findsNothing);
        final fading = page.opacity;
        deck.present.value = true;
        await tester.pump(const Duration(milliseconds: 24));
        final replacement = tester.renderObject<RenderOpacity>(
          find.byKey(_source),
        );
        expect(replacement, isNot(same(old)));
        expect(replacement.opacity, 1);
        expect(_geometry(tester)!.width, lessThan(redirected.width));
        expect(page.opacity, lessThanOrEqualTo(fading));
        expect(_lift, findsNothing);
        await tester.pump(const Duration(milliseconds: 88));
        final tail = _geometry(tester)!.outerRect;
        expect(
          (tail.center - centre).distance,
          lessThan((before.outerRect.center - centre).distance),
        );
        expect(_lift, findsNothing);
        await tester.pumpAndSettle();
        expect(find.byKey(_page), findsNothing);
        expect(replacement.opacity, 1);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets(
    'card flight honors reduced motion on first paint and on return',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester, reduced: true);
      final source = tester.renderObject<RenderOpacity>(find.byKey(_source));
      await deck.enter(tester);
      expect(source.opacity, 1);
      expect(source.isRepaintBoundary, isFalse);
      expect(_pageOpacity(tester).opacity, 1);
      expect(_pageOpacity(tester).isRepaintBoundary, isFalse);
      expect(_geometry(tester), isNull);
      final route = ModalRoute.of(tester.element(find.byKey(_page)))!;
      expect(route.transitionDuration, Duration.zero);
      expect(route.reverseTransitionDuration, Duration.zero);
      expect(
        ModalRoute.of(tester.element(find.byKey(_page)))!
            .animation!
            .isCompleted,
        isTrue,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(_source), findsOneWidget);
    },
  );

  for (final removed in [true, false]) {
    testWidgets(
      'card flight shrinks toward the centre for a ${removed ? "removed" : "scrolled-away"} origin',
      (tester) async {
        final deck = _Deck();
        await deck.mount(tester);
        await deck.enter(tester);
        await tester.pumpAndSettle();
        if (removed) {
          deck.present.value = false;
        } else {
          deck.scroll.jumpTo(920);
        }
        await tester.pumpAndSettle();
        await tester.binding.handlePopRoute();
        await tester.pump();
        final start = _geometry(tester)!.outerRect;
        expect(start, Offset.zero & _viewport);
        await tester.pump(const Duration(milliseconds: 100));
        final centre = _viewport.center(Offset.zero);
        final middle = _geometry(tester)!.outerRect;
        expect((middle.center - centre).distance, lessThan(.001));
        expect(middle.width, inExclusiveRange(0, start.width));
        expect(_lift, findsNothing);
        final page = _pageOpacity(tester);
        final alpha = page.opacity;
        await tester.pump(const Duration(milliseconds: 65));
        final tail = _geometry(tester)!.outerRect;
        expect((tail.center - centre).distance, lessThan(.001));
        expect(tail.width, inExclusiveRange(0, middle.width));
        expect(page.opacity, inExclusiveRange(0, alpha));
        expect(_lift, findsNothing);
        await tester.pumpAndSettle();
        expect(find.byKey(_page), findsNothing);
        expect(deck.scroll.offset, removed ? 120 : 920);
      },
    );
  }

  testWidgets('Back rebases a source-less opening from actual full screen', (
    tester,
  ) async {
    final deck = _Deck();
    await deck.mount(tester);
    await tester.tap(find.byKey(_source));
    deck.present.value = false;
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 96));
    expect(_geometry(tester), isNull);
    final route = ModalRoute.of(tester.element(find.byKey(_page)))!;
    expect(route.animation!.value, inExclusiveRange(0, 1));
    expect(_pageOpacity(tester).opacity, 1);

    await tester.binding.handlePopRoute();
    await tester.pump();
    final screen = Offset.zero & _viewport;
    expect(_geometry(tester)!.outerRect, screen);
    expect(_geometry(tester)!.tlRadiusX, 0);
    expect(_pageOpacity(tester).opacity, 1);
    await tester.pump(const Duration(milliseconds: 96));
    expect(_geometry(tester)!.width, lessThan(screen.width));
    expect(_lift, findsNothing);
    await tester.pumpAndSettle();
    expect(find.byKey(_page), findsNothing);
  });

  testWidgets(
    'a cancelled iOS Back with no source restores the same full page',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      await deck.enter(tester);
      await tester.pumpAndSettle();
      final page = tester.element(find.byKey(_page));
      deck.present.value = false;
      await tester.pumpAndSettle();

      final route = ModalRoute.of(page)!;
      final drag = await tester.startGesture(const Offset(1, 400));
      await drag.moveBy(
        const Offset(44, 0),
        timeStamp: const Duration(milliseconds: 140),
      );
      await tester.pump(const Duration(milliseconds: 140));
      await drag.moveBy(
        const Offset(42, 0),
        timeStamp: const Duration(milliseconds: 280),
      );
      await tester.pump(const Duration(milliseconds: 140));
      expect(route.popGestureInProgress, isTrue);
      expect(route.animation!.value, inExclusiveRange(.5, 1));
      final held = _geometry(tester)!.outerRect;
      expect(held.width, lessThan(_viewport.width));
      expect(held.center.dx, greaterThan(_viewport.width / 2));
      expect(_lift, findsNothing);
      await tester.pump(const Duration(milliseconds: 60));
      await drag.cancel(timeStamp: const Duration(milliseconds: 340));
      await tester.pumpAndSettle();

      expect(tester.element(find.byKey(_page)), same(page));
      expect(_pageOpacity(tester).opacity, 1);
      expect(_geometry(tester), isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'an accepted iOS swipe continues from its held pose without a source',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      await deck.enter(tester);
      await tester.pumpAndSettle();
      final route = ModalRoute.of(tester.element(find.byKey(_page)))!;
      deck.present.value = false;
      await tester.pumpAndSettle();
      final drag = await tester.startGesture(const Offset(1, 400));
      for (var step = 1; step <= 6; step++) {
        await drag.moveBy(
          const Offset(44, 0),
          timeStamp: Duration(milliseconds: step * 35),
        );
        await tester.pump(const Duration(milliseconds: 35));
      }
      expect(route.popGestureInProgress, isTrue);
      expect(route.animation!.value, inExclusiveRange(0, .5));
      final held = _geometry(tester)!.outerRect;
      await drag.up(timeStamp: const Duration(milliseconds: 212));
      await tester.pump();
      expect(route.isCurrent, isFalse);
      expect(_geometry(tester)!.outerRect, rectMoreOrLessEquals(held));
      await tester.pump(const Duration(milliseconds: 64));
      final settle = _geometry(tester)!.outerRect;
      expect(settle.width, lessThan(held.width));
      expect(
        settle.center.dx,
        inExclusiveRange(_viewport.width / 2, held.center.dx),
      );
      expect(_lift, findsNothing);
      await tester.pumpAndSettle();
      expect(find.byKey(_page), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'card flight works with keyboard activation and async choices do not leak',
    (tester) async {
      final deck = _Deck();
      await deck.mount(tester);
      final context = tester.element(find.byKey(_source));
      final gate = Completer<void>();
      final first = CardFlight.run(context, () async {
        await gate.future;
        final flight = CardFlight.take();
        expect(CardFlight.take(), isNull);
        return flight;
      }, identity: 'A');
      expect(CardFlight.take(), isNull);
      final second = CardFlight.run(context, CardFlight.take, identity: 'B');
      expect(second?.identity, 'B');
      gate.complete();
      expect((await first)?.identity, 'A');
      expect(CardFlight.take(), isNull);
      deck.focus.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump();
      expect(_geometry(tester), isNotNull);
      await tester.pumpAndSettle();
      expect(deck.opens, 1);
    },
  );
}
