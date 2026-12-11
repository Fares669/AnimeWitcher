import 'dart:ui' as ui;

import 'package:animewitcher/features/details/presentation/widgets/scale_rating_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> showStars(
    WidgetTester tester,
    ValueNotifier<int> value, {
    bool reduceMotion = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: Scaffold(
            body: Center(
              child: ValueListenableBuilder<int>(
                valueListenable: value,
                builder: (context, n, _) => ScaleRatingBar(
                  rating: n,
                  onChanged: (v) => value.value = v,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('C029 a rating of six is one selected score, not six choices', (
    tester,
  ) async {

    final value = ValueNotifier(6);
    addTearDown(value.dispose);
    await showStars(tester, value);
    final selected = [
      for (var i = 1; i <= 10; i++)
        if (tester
                .getSemantics(find.bySemanticsLabel('$i'))
                .flagsCollection
                .isSelected ==
            ui.Tristate.isTrue)
          i,
    ];
    expect(selected, [6]);
  });
  testWidgets('C030 desktop preview does not announce an uncommitted rating', (
    tester,
  ) async {

    final value = ValueNotifier(3);
    addTearDown(value.dispose);
    await showStars(tester, value);
    final mouse = await tester.createGesture(kind: ui.PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.bySemanticsLabel('8')));
    await tester.pump();
    expect(
      tester
          .getSemantics(find.bySemanticsLabel('8'))
          .flagsCollection
          .isSelected,
      ui.Tristate.isFalse,
    );
    expect(value.value, 3);
    expect(find.byIcon(Icons.star_rounded), findsNWidgets(8));
  });
  testWidgets(
    'C031 reduced motion skips the score bounce without losing the choice',
    (tester) async {
      final value = ValueNotifier(2);
      addTearDown(value.dispose);
      await showStars(tester, value, reduceMotion: true);
      await tester.tap(find.bySemanticsLabel('7'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 12));
      final scales = tester
          .widgetList<Transform>(find.byType(Transform))
          .map((t) => t.transform.getMaxScaleOnAxis());
      expect(scales.where((v) => v > 1.001), isEmpty);
      expect(value.value, 7);
    },
  );
  testWidgets('C032 external updates pulse the new score, not a stale star', (
    tester,
  ) async {
    final value = ValueNotifier(0);
    addTearDown(value.dispose);
    await showStars(tester, value);
    value.value = 2;
    await tester.pumpAndSettle();
    value.value = 8;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final pulse = find.descendant(
      of: find.bySemanticsLabel('8'),
      matching: find.byType(Transform),
    );
    expect(
      tester.widget<Transform>(pulse).transform.getMaxScaleOnAxis(),
      greaterThan(1.01),
    );
  });

  testWidgets('leftmost star is 1 and rightmost is 10 on an RTL page', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Center(
              child: ScaleRatingBar(
                rating: 0,
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      ),
    );

    final first = tester.getRect(find.bySemanticsLabel('1'));
    final tenth = tester.getRect(find.bySemanticsLabel('10'));
    expect(first.left, lessThan(tenth.left));
  });

  testWidgets('only the tapped star scales during the bounce', (tester) async {
    var rating = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            return Scaffold(
              body: Center(
                child: ScaleRatingBar(
                  rating: rating,
                  onChanged: (value) => setState(() => rating = value),
                ),
              ),
            );
          },
        ),
      ),
    );

    await tester.tap(find.bySemanticsLabel('7'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    final scales = tester
        .widgetList<Transform>(find.byType(Transform))
        .map((transform) => transform.transform.getMaxScaleOnAxis())
        .toList(growable: false);
    expect(scales.where((scale) => scale > 1.01), hasLength(1));
  });
}
