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

      await t.binding.handlePopRoute();
      await t.pump();
      for (var i = 1; i <= 31; i++) {
        if (i == 6) vertical.jumpTo(40);
        if (i == 12) left.value = 44;
        if (i == 18) header.value = 116;
        await t.pump(const Duration(milliseconds: 8));
      }
      // Entry, return and three independent layout/paint changes. A
      // stationary return tick must not repeat the ancestor walk.
      expect(probe.visits, 5);
      final frame = find.byKey(const ValueKey('card-flight-clip'));
      Rect clip() => t
          .widget<ClipRRect>(frame)
          .clipper!
          .getClip(t.getSize(frame))
          .outerRect;
      final end = clip();
      final target = t.getRect(source);
      expect(end.left, closeTo(target.left, 1));
      expect(end.top, closeTo(target.top, 1));
      await t.pumpAndSettle();
      expect(t.renderObject<RenderOpacity>(source).opacity, 1);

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
