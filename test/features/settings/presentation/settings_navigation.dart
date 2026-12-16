import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Open a category through the real index, including on short screens where
/// the launcher isn't mounted until scrolled into the viewport.
Future<void> openSettingsSection(
  WidgetTester tester,
  SettingsSection section,
) async {
  final link = find.byKey(ValueKey(section));
  final list = find
      .descendant(
        of: find.byType(SettingsScreen),
        matching: find.byType(Scrollable),
      )
      .first;
  if (link.evaluate().isEmpty) {
    await tester.scrollUntilVisible(link, 240, scrollable: list);
  }
  await Scrollable.ensureVisible(tester.element(link), alignment: .5);
  await tester.pumpAndSettle();
  await tester.tap(link.hitTestable());
  await tester.pumpAndSettle();
}
