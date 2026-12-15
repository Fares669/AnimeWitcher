import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _openAbout(WidgetTester tester) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appVersionProvider.overrideWith((_) async => '1.6.7')],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: ListView(
              children: [
                SettingsScreen.buildSection(
                  context,
                  ref,
                  SettingsSection.about,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

SemanticsData _row(WidgetTester tester, String title) => tester
    .getSemantics(find.widgetWithText(ListTile, title))
    .getSemanticsData();

void main() {
  testWidgets('F10K-020 About external actions announce the app handoff', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await _openAbout(tester);
      final hints = <String, String>{};
      for (final (title, destination) in [
        ('موقع AnimeWitcher', 'animewitcher.com'),
        ('الدعم الفني', 't.me/animewitcher_support'),
        ('التواصل عبر البريد', 'animewitcher1@gmail.com'),
        ('قناة التلجرام', 't.me/AnimeWitcherUpdates'),
      ]) {
        final node = _row(tester, title);
        expect(node.label, contains(title));
        expect(node.label, contains(destination));
        expect(node.hasAction(SemanticsAction.tap), isTrue);
        hints[title] = node.hint;
      }
      expect(
        hints.values,
        everyElement('يفتح خارج التطبيق'),
        reason: 'Existing actions should disclose the external handoff: $hints',
      );
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('F10K-021 the in-app component notice has no handoff hint', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await _openAbout(tester);
      final node = _row(tester, 'تراخيص المكوّنات');
      expect(node.label, contains('تراخيص المكوّنات'));
      expect(node.hasAction(SemanticsAction.tap), isTrue);
      expect(node.hint, isEmpty);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });
}
