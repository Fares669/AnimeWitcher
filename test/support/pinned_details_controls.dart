import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Exercise the visible controls, not a stand-in header, after the route's
/// actual vertical scroll position has changed.
Future<void> chooseListFromScrolledDetails(
  WidgetTester tester, {
  required String choose,
}) async {
  final back = find.byType(AppleLiquidGlassBackButton);
  final list = find.byTooltip('اختر قائمة');
  final heart = find.byTooltip('إزالة من المفضلة');
  for (final control in [back, list, heart]) {
    expect(control, findsOneWidget, reason: 'no duplicate in the hero');
  }
  final before = [
    for (final c in [back, list, heart]) tester.getCenter(c),
  ];
  expect(before[0].dx, lessThan(before[1].dx));
  expect(before[0].dx, lessThan(before[2].dx));
  expect(before[0].dy, closeTo(before[1].dy, .5));
  expect(before[0].dy, closeTo(before[2].dy, .5));
  final page = find
      .byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      )
      .first;
  final scroll = tester.state<ScrollableState>(page).position;
  await tester.dragFrom(tester.getCenter(page), const Offset(0, -420));
  await tester.pumpAndSettle();
  expect(scroll.pixels, greaterThan(0), reason: 'the details body did scroll');
  expect([
    for (final c in [back, list, heart]) tester.getCenter(c),
  ], before);
  expect(heart.hitTestable(), findsOneWidget);
  await tester.tap(list.hitTestable());
  await tester.pumpAndSettle();
  await tester.tap(find.text(choose).hitTestable());
  await tester.pumpAndSettle();
  expect(find.text(choose), findsOneWidget);
  expect(find.byType(BlurredMenuPanel), findsNothing);
}
