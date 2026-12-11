import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/account_notifications_button.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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

const _title = 'الحساب';
final _bar = find.byType(AppPageAppBar);
final _heading = find.descendant(of: _bar, matching: find.text(_title));
final _bell = find.byKey(const ValueKey('account-notifications-button'));

Future<void> _open(
  WidgetTester t, {
  Size size = const Size(390, 844),
  double scale = 1,
  double safeTop = 24,
  bool signedIn = false,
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
        accountNotificationCountProvider.overrideWith((_) async => 14),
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
    '1146 account toolbar holds the full large Arabic title on an iOS landscape viewport',
    (t) async {
      await _open(t, size: const Size(600, 270), scale: 3);
      final glyph = t.getRect(_heading);
      final bar = t.getRect(_bar);
      expect(glyph.top, greaterThanOrEqualTo(24));
      expect(glyph.bottom, lessThanOrEqualTo(bar.bottom));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '1147 phone account title is not shortened to leave room for nonexistent toolbar buttons',
    (t) async {
      await _open(t, size: const Size(360, 844), scale: 2.5, signedIn: true);
      expect(
        t.renderObject<RenderParagraph>(_heading).didExceedMaxLines,
        isFalse,
      );
      expect(
        t.getRect(_bell).left,
        greaterThanOrEqualTo(t.getRect(_heading).right),
      );
      expect(_bell.hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    '1148 account extends behind the toolbar but offsets initial content by its adaptive height',
    (t) async {
      await _open(t, size: const Size(390, 844), scale: 3);
      final scroll = t.widget<ListView>(find.byType(ListView).last);
      final inset = scroll.padding!.resolve(TextDirection.rtl).top;
      final bar = t.widget<AppPageAppBar>(_bar);
      expect(inset, greaterThan(24 + kToolbarHeight));
      expect(inset, 24 + bar.preferredSize.height);
    },
  );

  testWidgets(
    '1149 desktop account places signed-in artwork below the adaptive toolbar',
    (t) async {
      await _open(t, size: const Size(1100, 770), scale: 3, signedIn: true);
      final signedInBanner = t.getRect(find.text('قارئ'));
      final toolbar = t.getRect(_bar);
      final glyph = t.getRect(_heading);
      expect(glyph.bottom, lessThanOrEqualTo(toolbar.bottom));
      expect(signedInBanner.top, greaterThan(toolbar.bottom));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '1150 ordinary account chrome keeps its existing centered title and 56-pixel toolbar',
    (t) async {
      await _open(t, signedIn: true);
      expect(
        t.widget<AppPageAppBar>(_bar).preferredSize.height,
        kToolbarHeight,
      );
      expect(t.getCenter(_heading).dx, 195);
      expect(_bell.hitTestable(), findsOneWidget);
    },
  );
}
