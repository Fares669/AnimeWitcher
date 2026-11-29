import 'package:animewitcher/features/details/presentation/widgets/details_hero_actions.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Exercise both the position and the menu on the actual details route.
Future<void> chooseListFromDetailsHero(
  WidgetTester tester, {
  required String choose,
}) async {
  final back = find.byType(AppleLiquidGlassBackButton);
  final hero = find.byType(DetailsHeroActionRow);
  final list = find.byTooltip('اختر قائمة');
  final heart = find.byTooltip('إزالة من المفضلة');
  for (final control in [list, heart]) {
    expect(control, findsOneWidget);
    expect(find.descendant(of: hero, matching: control), findsOneWidget);
    expect(
      tester.getTopLeft(control).dy,
      greaterThan(tester.getBottomLeft(back).dy),
    );
  }

  final initialOffsets = [
    for (final control in [back, list, heart]) tester.getCenter(control),
  ];
  final scroll = Scrollable.of(
    tester.element(find.byType(DetailsHeroActionRow)),
  ).position;
  final offset = scroll.maxScrollExtent.clamp(0.0, 48.0).toDouble();
  expect(offset, greaterThan(0), reason: 'the details fixture can scroll');
  scroll.jumpTo(offset);
  await tester.pump();
  expect(tester.getCenter(back), initialOffsets[0]);
  expect(tester.getCenter(list).dy, closeTo(initialOffsets[1].dy - offset, .5));
  expect(
    tester.getCenter(heart).dy,
    closeTo(initialOffsets[2].dy - offset, .5),
  );
  scroll.jumpTo(0);
  await tester.pumpAndSettle();

  await tester.tap(list.hitTestable());
  await tester.pumpAndSettle();
  await tester.tap(find.text(choose).hitTestable());
  await tester.pumpAndSettle();
  expect(find.text(choose), findsOneWidget);
  expect(find.byType(BlurredMenuPanel), findsNothing);
}
