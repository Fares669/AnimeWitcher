import 'dart:math' as math;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _firstCategory = 'المشغل';

Future<(Color, double)> _focusFirstCategory(
  WidgetTester tester,
  ThemeData theme,
) async {
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: theme,
        home: const SettingsScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final row = find.widgetWithText(SettingsTile, _firstCategory);
  final animatedOutline = find.descendant(
    of: row,
    matching: find.byType(AnimatedContainer),
  );
  BoxDecoration outline() =>
      tester.widget<AnimatedContainer>(animatedOutline).decoration!
          as BoxDecoration;
  expect((outline().border! as Border).top.color, Colors.transparent);

  await tester.sendKeyEvent(LogicalKeyboardKey.tab);
  await tester.pumpAndSettle();

  final box = outline();
  final stroke = (box.border! as Border).top;
  expect(stroke.width, 2.0);
  expect(
    stroke.color.a,
    1.0,
    reason: 'Tab must focus this actual Settings row.',
  );
  final panel = tester.widget<DecoratedBox>(
    find.ancestor(of: row, matching: find.byType(DecoratedBox)).first,
  );
  final around = (panel.decoration as BoxDecoration).color!;
  final fill = Color.alphaBlend(box.color!, around);
  final ratio = [
    theme.scaffoldBackgroundColor,
    around,
    fill,
  ].map((color) => _contrast(stroke.color, color)).reduce(math.min);
  expect(tester.takeException(), isNull);
  return (stroke.color, ratio);
}

double _contrast(Color a, Color b) {
  final brightest = math.max(a.computeLuminance(), b.computeLuminance());
  final darkest = math.min(a.computeLuminance(), b.computeLuminance());
  return (brightest + .05) / (darkest + .05);
}

void main() {
  testWidgets('F10K-022 a Tab-focused Settings row shows a clear light outline', (
    tester,
  ) async {
    final (_, ratio) = await _focusFirstCategory(
      tester,
      AppTheme.createLightTheme(null),
    );
    expect(
      ratio,
      greaterThanOrEqualTo(3.0),
      reason:
          'Focus outline has ${ratio.toStringAsFixed(2)}:1 against its adjacent paint.',
    );
  });

  testWidgets('F10K-023 dark Settings keeps its visible gold focus outline', (
    tester,
  ) async {
    final theme = AppTheme.createDarkTheme(null);
    final (stroke, ratio) = await _focusFirstCategory(tester, theme);
    expect(stroke, theme.colorScheme.primary);
    expect(ratio, greaterThanOrEqualTo(3.0));
  });
}
