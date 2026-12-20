import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/providers/locale_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/onboarding/first_run_setup_screen.dart';
import 'package:animewitcher/features/settings/presentation/account_ui_helpers.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

class _LocalSettings extends MemoryStorageService {
  String language = 'ar';

  @override
  String getLanguage() => language;

  @override
  Future<void> setLanguage(String value) async => language = value;
}

void main() {
  for (final (label, size, platform) in [
    ('phone', const Size(320, 650), TargetPlatform.iOS),
    ('desktop', const Size(1000, 750), TargetPlatform.linux),
  ]) {
    testWidgets('$label onboarding follows a live language switch', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view.reset();
      });
      final storage = _LocalSettings();
      final container = ProviderContainer(
        overrides: [storageServiceProvider.overrideWithValue(storage)],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (context, ref, _) => MaterialApp(
              locale: ref.watch(localeProvider).localeOverride,
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(1.5),
                  disableAnimations: true,
                ),
                child: child!,
              ),
              home: const FirstRunSetupScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('المظهر'), findsOneWidget);
      expect(find.text('داكن'), findsOneWidget);
      expect(
        Directionality.of(tester.element(find.text('المظهر'))),
        TextDirection.rtl,
      );

      await container.read(localeProvider.notifier).select(AppLanguage.english);
      await tester.pumpAndSettle();
      expect(storage.language, 'en');
      expect(find.text('Appearance'), findsOneWidget);
      expect(find.text('Dark'), findsOneWidget);
      expect(find.text('Show Manga in navigation'), findsOneWidget);
      if (label == 'desktop') {
        expect(find.text('Bottom dock'), findsOneWidget);
        expect(find.text('Top bar'), findsOneWidget);
      }
      expect(
        Directionality.of(tester.element(find.text('Appearance'))),
        TextDirection.ltr,
      );

      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(find.text('Player'), findsOneWidget);
      expect(find.text('Skip intros and credits'), findsOneWidget);
      expect(find.text('Back'), findsOneWidget);
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(find.text('Account'), findsOneWidget);
      expect(find.text('Step 3 of 3'), findsOneWidget);
      expect(find.text('Start watching').hitTestable(), findsOneWidget);

      await container.read(localeProvider.notifier).select(AppLanguage.arabic);
      await tester.pumpAndSettle();
      expect(find.text('الحساب'), findsOneWidget);
      expect(find.text('الخطوة 3 من 3'), findsOneWidget);
      expect(find.text('ابدأ المشاهدة').hitTestable(), findsOneWidget);
      expect(find.text('Start watching'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('account errors use the app locale, not raw server copy', (
    tester,
  ) async {
    Future<void> show(String locale, String code) => tester.pumpWidget(
      MaterialApp(
        locale: Locale(locale),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Builder(
          builder: (context) => Text(
            localizedAnimeWitcherAccountError(
              context,
              AnimeWitcherAccountException(code, 'خطأ من الخادم'),
            ),
          ),
        ),
      ),
    );
    await show('en', 'invalid-credentials');
    await tester.pumpAndSettle();
    expect(
      find.text('The email address or password is incorrect.'),
      findsOneWidget,
    );

    await show('en', 'unmapped-runtime-error');
    await tester.pumpAndSettle();
    expect(
      find.text('The operation could not be completed. Try again.'),
      findsOneWidget,
    );
    expect(find.text('خطأ من الخادم'), findsNothing);

    await show('ar', 'invalid-credentials');
    await tester.pumpAndSettle();
    expect(
      find.text('البريد الإلكتروني أو كلمة المرور غير صحيحة.'),
      findsOneWidget,
    );
  });
}
