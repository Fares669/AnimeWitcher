import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/account_privacy_settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const privacyRouteName = 'الخصوصية والمحتوى';
const favoritesLabel = 'إظهار مفضلتي للمستخدمين';
const privacySave = 'حفظ التغييرات';
const launchPrivacy = 'فتح إعدادات الخصوصية';

Future<void> openPrivacy(WidgetTester t, {double scale = 1}) async {
  await t.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      theme: AppTheme.createDarkTheme(null),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: RepaintBoundary(
          key: const ValueKey('privacy-canvas'),
          child: child!,
        ),
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<bool>(
                  // The real route hosts a Consumer under ProviderScope.
                  // Showing the discard prompt changes its ModalRoute status.
                  builder: (_) => const ProviderScope(
                    child: AnimeWitcherPrivacySettingsScreen(
                      initialSettings: AnimeWitcherPrivacySettings(
                        showFavoritesToUsers: true,
                      ),
                    ),
                  ),
                ),
              ),
              child: const Text(launchPrivacy),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  await t.tap(find.text(launchPrivacy));
  await t.pumpAndSettle();
}

/// Open a real privacy route, change one option, cancel leaving, then discard.
/// This fixture deliberately never saves to or signs in with an online account.
Future<void> exercisePrivacyJourney(WidgetTester t) async {
  await openPrivacy(t);
  final control = find.text(favoritesLabel);
  await Scrollable.ensureVisible(t.element(control), alignment: .45);
  await t.pumpAndSettle();
  await t.tap(control);
  await t.pumpAndSettle();
  await t.tap(find.byType(AppBackButton));
  await t.pumpAndSettle();
  expect(find.text('متابعة التعديل'), findsOneWidget);
  await t.tap(find.text('متابعة التعديل'));
  await t.pumpAndSettle();
  expect(t.widget<Switch>(find.byType(Switch).first).value, isFalse);
  expect(
    t
        .widget<FilledButton>(find.widgetWithText(FilledButton, privacySave))
        .onPressed,
    isNotNull,
  );
  await t.tap(find.byType(AppBackButton));
  await t.pumpAndSettle();
  await t.tap(find.text('تجاهل التغييرات'));
  await t.pumpAndSettle();
  expect(find.text(launchPrivacy).hitTestable(), findsOneWidget);
}
