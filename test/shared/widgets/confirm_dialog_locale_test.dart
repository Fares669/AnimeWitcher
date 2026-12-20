import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/confirm_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('default Cancel follows a locale switch while dialog is open', (
    tester,
  ) async {
    final locale = ValueNotifier(const Locale('en'));
    addTearDown(locale.dispose);
    bool? result;
    await tester.pumpWidget(
      ValueListenableBuilder<Locale>(
        valueListenable: locale,
        builder: (_, value, _) => MaterialApp(
          locale: value,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showConfirmDialog(
                    context,
                    title: 'Fixture title',
                    message: 'Fixture message',
                    confirmLabel: 'Confirm',
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text('إلغاء'), findsNothing);

    locale.value = const Locale('ar');
    await tester.pumpAndSettle();
    expect(find.text('إلغاء'), findsOneWidget);
    expect(find.text('Cancel'), findsNothing);
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();
    expect(result, isFalse);
  });

  for (final language in ['en', 'ar']) {
    testWidgets('explicit Cancel wording remains unchanged ($language)', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(language),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showConfirmDialog(
                  context,
                  title: 'Fixture title',
                  message: 'Fixture message',
                  confirmLabel: 'Confirm',
                  cancelLabel: 'Keep watching',
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Keep watching'), findsOneWidget);
      expect(find.text('Cancel'), findsNothing);
      expect(find.text('إلغاء'), findsNothing);
    });
  }
}
