import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

// Count actual calls on the ancestor shared by both viewport transforms
// and the card. Do not instrument CardFlight's production path.
class _Probe extends SingleChildRenderObjectWidget {
  const _Probe({required super.child});

  @override
  _PaintTransformProbe createRenderObject(BuildContext context) =>
      _PaintTransformProbe();
}

class _PaintTransformProbe extends RenderProxyBox {
  int visits = 0;

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) {
    visits++;
    super.applyPaintTransform(child, transform);
  }
}

void main() {
  for (final width in [136.0, 80.0]) {
    testWidgets('a fixed card follows a resized viewport ($width)', (t) async {
      final extent = ValueNotifier(200.0);
      addTearDown(extent.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: ValueListenableBuilder<double>(
              valueListenable: extent,
              builder: (_, width, child) => SizedBox(
                width: width,
                height: 100,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: child,
                ),
              ),
              child: Row(
                children: [
                  const SizedBox(width: 80),
                  SizedBox(
                    width: 100,
                    height: 100,
                    child: CardFlightSource.builder(
                      builder: (context) => GestureDetector(
                        onTap: () => CardFlight.run(context, () {
                          Navigator.of(context).push(
                            CardFlight.route<void>(
                              builder: (_) => const Scaffold(),
                            ),
                          );
                        }),
                        child: const ColoredBox(color: Colors.red),
                      ),
                    ),
                  ),
                  const SizedBox(width: 300),
                ],
              ),
            ),
          ),
        ),
      );
      final source = find.byType(CardFlightSource, skipOffstage: false);
      final original = t.getRect(source);
      final marker = t.renderObject<RenderOpacity>(source);
      await t.tap(source);
      await t.pumpAndSettle();
      await t.binding.handlePopRoute();
      await t.pump();
      await t.pump(const Duration(milliseconds: 96));
      expect(marker.opacity, 0);
      extent.value = width;
      await t.pump();
      expect(t.getRect(source), original);
      await t.pump(const Duration(milliseconds: 294));
      if (width == original.left) {
        expect(marker.opacity, 1);
      } else {
        final frame = find.byKey(const ValueKey('card-flight-clip'));
        final clip = t
            .widget<ClipRRect>(frame)
            .clipper!
            .getClip(t.getSize(frame));
        expect(clip.right, closeTo(width, .2));
        expect(clip.left, closeTo(original.left, .2));
        expect(marker.opacity, 0);
      }
      await t.pumpAndSettle();
      expect(marker.opacity, 1);
      expect(t.getRect(source), original);
    });
  }

  testWidgets(
    'nested viewports share their projection and recheck only moved slots',
    (t) async {
      final vertical = ScrollController();
      final left = ValueNotifier(4.0);
      final header = ValueNotifier(64.0);
      addTearDown(vertical.dispose);
      addTearDown(left.dispose);
      addTearDown(header.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: _Probe(
            child: SingleChildScrollView(
              controller: vertical,
              child: Column(
                children: [
                  ValueListenableBuilder<double>(
                    valueListenable: header,
                    builder: (_, height, _) => SizedBox(height: height),
                  ),
                  SizedBox(
                    height: 150,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: [
                        const SizedBox(width: 112),
                        SizedBox(
                          width: 146,
                          child: Stack(
                            children: [
                              ValueListenableBuilder<double>(
                                valueListenable: left,
                                builder: (_, x, child) => Positioned(
                                  left: x,
                                  width: 92,
                                  top: 8,
                                  height: 96,
                                  child: child!,
                                ),
                                child: CardFlightSource.builder(
                                  builder: (context) => GestureDetector(
                                    onTap: () => CardFlight.run(context, () {
                                      Navigator.of(context).push(
                                        CardFlight.route<void>(
                                          builder: (_) => const Scaffold(),
                                        ),
                                      );
                                    }),
                                    child: const ColoredBox(color: Colors.red),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 1100),
                ],
              ),
            ),
          ),
        ),
      );
      final source = find.byType(CardFlightSource);
      final probe = t.renderObject<_PaintTransformProbe>(find.byType(_Probe));
      await t.tap(source);
      probe.visits = 0;
      await t.pumpAndSettle();
      expect(probe.visits, 1);

      final frame = find.byKey(const ValueKey('card-flight-clip'));
      Rect clip() => t
          .widget<ClipRRect>(frame)
          .clipper!
          .getClip(t.getSize(frame))
          .outerRect;
      Future<List<Rect>> close({required bool moveHeader}) async {
        await t.binding.handlePopRoute();
        await t.pump();
        final frames = <Rect>[];
        for (var i = 1; i <= 49; i++) {
          if (i == 6) vertical.jumpTo(40);
          if (i == 12) left.value = 44;
          if (i == 18 && moveHeader) header.value = 116;
          await t.pump(const Duration(milliseconds: 8));
          frames.add(clip());
        }
        return frames;
      }

      // A late header change must not restart the horizontal motion.
      final moved = await close(moveHeader: true);
      // Entry, return and three independent layout/paint changes. A
      // stationary return tick must not repeat the ancestor walk.
      expect(probe.visits, 5);
      final target = t.getRect(source);
      expect(moved.last.left, closeTo(target.left, 1));
      expect(moved.last.top, closeTo(target.top, 1));
      await t.pumpAndSettle();
      expect(t.renderObject<RenderOpacity>(source).opacity, 1);

      vertical.jumpTo(0);
      left.value = 4;
      header.value = 64;
      await t.pumpAndSettle();
      await t.tap(source);
      await t.pumpAndSettle();
      final control = await close(moveHeader: false);
      for (var i = 0; i < moved.length; i++) {
        expect(moved[i].left, closeTo(control[i].left, .001));
        expect(moved[i].right, closeTo(control[i].right, .001));
      }
      expect(moved.last.top - control.last.top, closeTo(52, 1));
      await t.pumpAndSettle();
      header.value = 116;
      await t.pumpAndSettle();

      // Rotate with the card fixed at the same top-left coordinates.
      // The new screen must not replace the previous frame mid-curve.
      addTearDown(t.view.reset);
      await t.tap(source);
      await t.pumpAndSettle();
      await t.binding.handlePopRoute();
      await t.pump();
      await t.pump(const Duration(milliseconds: 64));
      final before = clip();
      t.view.physicalSize = const Size(600, 800) * t.view.devicePixelRatio;
      await t.pump(const Duration(milliseconds: 8));
      await t.pump(const Duration(milliseconds: 8));
      expect(t.getRect(source), target);
      expect((before.center - clip().center).distance, lessThan(48));
      await t.pumpAndSettle();
      expect(t.renderObject<RenderOpacity>(source).opacity, 1);
    },
    // Exclude the framework's own accessibility-coordinate queries
    // from the transform counter; the route tests keep semantics enabled.
    semanticsEnabled: false,
  );
}
