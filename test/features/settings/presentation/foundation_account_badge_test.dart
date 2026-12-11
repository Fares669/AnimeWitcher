import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/account_notifications_button.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _LocalAccount extends AnimeWitcherAccountController {
  _LocalAccount(this.signedIn);
  final bool signedIn;

  @override
  Future<AnimeWitcherAccountSnapshot> build() async => signedIn
      ? const AnimeWitcherAccountSnapshot(
          profile: AnimeWitcherProfile(
            documentId: 'fixture-only',
            uid: 'fixture-only',
            userName: 'قارئ',
            signInMethod: AnimeWitcherSignInMethod.email,
          ),
        )
      : const AnimeWitcherAccountSnapshot();
}

final _bell = find.byKey(const ValueKey('account-notifications-button'));

Future<void> _open(
  WidgetTester t, {
  Size size = const Size(390, 844),
  double scale = 1,
  double safeTop = 24,
  bool signedIn = true,
  int count = 14,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  t.view.padding = FakeViewPadding(top: safeTop);
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    t.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        animeWitcherAccountControllerProvider.overrideWith(
          () => _LocalAccount(signedIn),
        ),
        accountNotificationCountProvider.overrideWith((_) async => count),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const AnimeWitcherAccountScreen(),
                ),
              ),
              child: const Text('فتح'),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('فتح'));
  await t.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await font.load();
  });

  testWidgets(
    '1165 large Account badge stays inside the right edge at 250 percent',
    (t) async {
      await _open(t, size: const Size(360, 844), scale: 2.5);
      final digits = find.descendant(of: _bell, matching: find.text('14'));
      expect(digits, findsOneWidget);
      expect(t.getRect(digits).right, lessThanOrEqualTo(360));
      expect(t.getRect(digits).left, greaterThan(t.getRect(_bell).left));
      expect(find.byTooltip('الإشعارات، 14 غير مشاهدة'), findsOneWidget);
    },
  );

  testWidgets(
    '1166 capped visual unread count stays in a narrow toolbar without losing exact accessibility copy',
    (t) async {
      await _open(t, size: const Size(320, 844), scale: 3, count: 1031);
      final digits = find.descendant(of: _bell, matching: find.text('999+'));
      expect(digits, findsOneWidget);
      expect(t.getRect(digits).right, lessThanOrEqualTo(320));
      expect(find.byTooltip('الإشعارات، 1031 غير مشاهدة'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '1167 a read Account does not create an empty notification badge',
    (t) async {
      await _open(t, scale: 3, count: 0);
      expect(
        find.descendant(of: _bell, matching: find.text('0')),
        findsNothing,
      );
      expect(find.byTooltip('الإشعارات'), findsOneWidget);
      expect(_bell.hitTestable(), findsOneWidget);
    },
  );
}
