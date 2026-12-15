import 'package:animewitcher/shared/widgets/cards_wrapper.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:flutter/gestures.dart';
// The same Material widgets as the poster under test.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show TransformLayer;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('first touch-mode focus scales the mounted poster and Hero', (
    tester,
  ) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    var opens = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 112,
              height: 220,
              child: MultimediaCard(
                title: 'رحلة جديدة',
                imageUrl: null,
                heroTag: 'poster',
                focusNode: node,
                onTap: () => opens++,
              ),
            ),
          ),
        ),
      ),
    );
    final card = find.byType(MultimediaCard);
    final hero = find.byType(Hero);
    final poster = find.byType(FallbackPosterImage);
    final mountedHero = tester.state(hero);
    final mountedPoster = tester.state(poster);
    final rect = tester.getRect(hero);
    await tester.tap(card);
    await tester.pumpAndSettle();
    expect(opens, 1);
    expect(FocusManager.instance.highlightMode, FocusHighlightMode.touch);
    node.requestFocus();
    await tester.pumpAndSettle();
    expect(node.hasPrimaryFocus, isTrue);
    expect(tester.getRect(hero).width, closeTo(rect.width * 1.05, .001));
    expect(tester.state(hero), same(mountedHero));
    expect(tester.state(poster), same(mountedPoster));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(opens, 2);
    node.unfocus();
    await tester.pumpAndSettle();
    expect(tester.getRect(hero), rect);
    expect(tester.state(poster), same(mountedPoster));
  });

  testWidgets('hover transforms live hit coordinates and releases its layer', (
    tester,
  ) async {
    const face = ValueKey('hover-face');
    final downs = <Offset>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: CardsWrapper(
            retainChildOnScale: true,
            scaleFactor: 1.1,
            onTap: () {},
            child: RepaintBoundary(
              key: face,
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (event) => downs.add(event.localPosition),
                child: const SizedBox(width: 100, height: 80),
              ),
            ),
          ),
        ),
      ),
    );
    final box = find.byKey(face);
    final initial = tester.renderObject(box);
    final bounds = tester.getRect(box);
    final originalLayers = tester.layers.toSet();
    final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await pointer.addPointer(location: Offset.zero);
    await pointer.moveTo(bounds.center);
    await tester.pumpAndSettle();
    expect(tester.renderObject(box), same(initial));
    expect(tester.getRect(box).width, closeTo(110, .001));
    final scale = tester.layers.whereType<TransformLayer>().singleWhere(
      (layer) => !originalLayers.contains(layer),
    );
    await tester.tapAt(bounds.center + const Offset(22, 11));
    expect(downs.single.dx, closeTo(70, .001));
    expect(downs.single.dy, closeTo(50, .001));
    await pointer.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    expect(scale.attached, isFalse);
    expect(tester.getRect(box), bounds);
    await pointer.moveTo(bounds.center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pumpWidget(const SizedBox.shrink());
    await pointer.removePointer();
    await tester.pumpAndSettle();
    expect(initial.attached, isFalse);
    expect(tester.binding.transientCallbackCount, 0);
  });
}
