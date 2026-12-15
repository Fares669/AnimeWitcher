import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/more/presentation/more_screen.dart';
import 'package:animewitcher/features/more/presentation/more_sidebar_shell.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/features/settings/presentation/cache_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/account_notifications_button.dart';
import 'package:animewitcher/shared/widgets/app_side_menu.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';

const _frame = ValueKey('more-menu');
const _name = 'قرّاء المساء';
const _email = 'reader@example.invalid';
const _masked = 'r•••••@example.invalid';
const _login = 'تسجيل الدخول أو إنشاء حساب';
const _settings = 'الإعدادات';
const _sideInsets = EdgeInsets.fromLTRB(55, 0, 52, 21);
const _landscape = Size(844, 390);
const _wide = Size(1000, 740);
const _active = AnimeWitcherProfile(
  documentId: 'offline-doc',
  uid: 'offline-user',
  signInMethod: AnimeWitcherSignInMethod.email,
  userName: _name,
  email: _email,
);

class _MemoryOnly extends SecureTokenStorage {
  _MemoryOnly(super.storage);

  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) =>
      throw StateError('Unexpected write in offline menu fixture');
  @override
  Future<void> delete(String key) =>
      throw StateError('Unexpected delete in offline menu fixture');
  @override
  Future<void> clearAll() =>
      throw StateError('Unexpected clear in offline menu fixture');
}

class _LocalAccount extends AnimeWitcherAccountController {
  _LocalAccount(this.initial);
  final AnimeWitcherProfile? initial;
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      AnimeWitcherAccountSnapshot(profile: initial);

  void publish(AnimeWitcherProfile? profile) =>
      state = AsyncData(AnimeWitcherAccountSnapshot(profile: profile));
}

Future<_LocalAccount> _open(
  WidgetTester t, {
  Size size = const Size(390, 844),
  double scale = 1,
  EdgeInsets insets = EdgeInsets.zero,
  AnimeWitcherProfile? profile = _active,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final account = _LocalAccount(profile);
  final memory = MemoryStorageService();
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountControllerProvider.overrideWith(() => account),
        accountNotificationCountProvider.overrideWith((_) async => 0),
        storageServiceProvider.overrideWithValue(memory),
        secureTokenStorageProvider.overrideWithValue(_MemoryOnly(memory)),
        appVersionProvider.overrideWith((_) async => 'test'),
        cacheSizeProvider.overrideWith((_) async => 0),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            padding: insets,
            viewPadding: insets,
          ),
          child: RepaintBoundary(key: _frame, child: child!),
        ),
        home: AppSideMenuScope(open: () {}, child: const MoreScreen()),
      ),
    ),
  );
  await t.pumpAndSettle();
  return account;
}

Future<void> _settingsRoute(WidgetTester t) async {
  await t.scrollUntilVisible(
    find.text(_settings),
    180,
    scrollable: find.byType(Scrollable).first,
  );
  await t.pumpAndSettle();
  await t.tap(find.text(_settings).hitTestable());
  await t.pumpAndSettle();
  expect(find.byType(SettingsScreen), findsOneWidget);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadArabicSurfaceFonts);
  testWidgets(
    'A named phone account has a recognizable masked identity in More',
    (t) async {
      await _open(t);
      await captureArabicSurface(t, _frame, 'more-phone-account');
      expect(find.text(_name), findsOneWidget);
      expect(find.text(_email), findsNothing);
      expect(find.text(_masked), findsOneWidget);
      expect(
        t.widget<Text>(find.text(_masked)).textDirection,
        TextDirection.ltr,
      );
      expect(find.byTooltip('إظهار البريد'), findsNothing);
    },
  );
  testWidgets(
    'Assistive navigation cannot read a full address from the More tile',
    (t) async {
      await _open(t);
      final data = t.getSemantics(find.text(_name)).getSemanticsData();
      expect(data.label, contains(_name));
      expect(data.label, isNot(contains(_email)));
      expect(data.flagsCollection.isButton, isTrue);
    },
  );
  testWidgets(
    'A missing phone username never duplicates the email in its heading',
    (t) async {
      await _open(t, profile: _active.copyWith(userName: '  '));
      expect(find.text(_email), findsNothing);
      expect(find.text(_masked), findsOneWidget);
      expect(find.text('AnimeWitcher'), findsWidgets);
    },
  );
  testWidgets(
    'Two-pane More uses a masked identity even with a blank username',
    (t) async {
      await _open(
        t,
        size: _wide,
        profile: _active.copyWith(userName: '  '),
      );
      final header = t.widget<MoreSidebarHeader>(
        find.byType(MoreSidebarHeader),
      );
      expect(header.name, _masked);
      expect(header.subtitle, 'مسجّل الدخول');
      expect(find.text(_email), findsNothing);
    },
  );
  testWidgets(
    'More does not use a case variant of the account email as a public display name',
    (t) async {
      await _open(
        t,
        profile: _active.copyWith(userName: ' READER@EXAMPLE.INVALID '),
      );
      expect(find.text('READER@EXAMPLE.INVALID'), findsNothing);
      expect(find.text(_masked), findsOneWidget);
    },
  );
  testWidgets(
    'An explicit reveal belongs to Account, not to the return to More',
    (t) async {
      await _open(t);
      await t.tap(find.text(_name));
      await t.pumpAndSettle();
      expect(find.byType(AnimeWitcherAccountScreen), findsOneWidget);
      expect(find.text(_email), findsNothing);
      await t.tap(find.byTooltip('إظهار البريد'));
      await t.pumpAndSettle();
      expect(find.text(_email), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.byType(MoreScreen), findsOneWidget);
      expect(find.text(_email), findsNothing);
      expect(find.text(_masked), findsOneWidget);
    },
  );
  testWidgets(
    'Account does not bypass the eye with a username equal to the address',
    (t) async {
      await _open(
        t,
        size: _wide,
        profile: _active.copyWith(userName: _email),
      );
      final page = find.byType(AnimeWitcherAccountScreen);
      expect(
        find.descendant(of: page, matching: find.text(_email)),
        findsNothing,
      );
      expect(
        find.descendant(of: page, matching: find.byTooltip('إظهار البريد')),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'A live profile switch replaces the old masked identity and handles sign-out',
    (t) async {
      final account = await _open(t);
      account.publish(
        _active.copyWith(userName: 'حساب آخر', email: 'other@example.invalid'),
      );
      await t.pumpAndSettle();
      expect(find.text(_name), findsNothing);
      expect(find.text(_masked), findsNothing);
      expect(find.text('o••••@example.invalid'), findsOneWidget);
      account.publish(null);
      await t.pumpAndSettle();
      expect(find.text(_login), findsOneWidget);
      expect(find.textContaining('@example.invalid'), findsNothing);
    },
  );
  testWidgets(
    'Changes hidden by the same mask do not rebuild the phone account row',
    (t) async {
      final account = await _open(t);
      final before = t.widget<Text>(find.text(_name));
      account.publish(_active.copyWith(email: 'riddle@example.invalid'));
      await t.pumpAndSettle();
      expect(identical(t.widget<Text>(find.text(_name)), before), isTrue);
    },
  );
  testWidgets(
    'A signed-out phone still opens the account page from the same entry point',
    (t) async {
      await _open(t, profile: null);
      await t.tap(find.text(_login).hitTestable());
      await t.pumpAndSettle();
      expect(find.byType(AnimeWitcherAccountScreen), findsOneWidget);
      expect(find.byTooltip('إظهار البريد'), findsNothing);
    },
  );
  testWidgets(
    'Narrow default-sized Arabic sign-in action is not reduced to an ellipsis',
    (t) async {
      await _open(t, profile: null, size: const Size(320, 640), scale: 1.2);
      await captureArabicSurface(t, _frame, 'more-compact-guest');
      expect(
        t.renderObject<RenderParagraph>(find.text(_login)).didExceedMaxLines,
        isFalse,
      );
    },
  );
  testWidgets('Phone More rows stay between the cutouts in landscape', (
    t,
  ) async {
    await _open(t, size: _landscape, insets: _sideInsets);
    await captureArabicSurface(t, _frame, 'more-phone-cutouts');
    final tile = t.getRect(
      find.ancestor(of: find.text(_name), matching: find.byType(InkWell)).first,
    );
    expect(tile.left, greaterThanOrEqualTo(_sideInsets.left));
    expect(tile.right, lessThanOrEqualTo(_landscape.width - _sideInsets.right));
    expect(find.text(_name).hitTestable(), findsOneWidget);
  });
  testWidgets(
    'The Settings route opened from More keeps real rows clear of side cutouts',
    (t) async {
      await _open(t, size: _landscape, insets: _sideInsets);
      await _settingsRoute(t);
      await captureArabicSurface(t, _frame, 'settings-page-cutouts');
      final row = find.byType(SettingsTile).first;
      final rect = t.getRect(row);
      expect(rect.left, greaterThanOrEqualTo(_sideInsets.left));
      expect(
        rect.right,
        lessThanOrEqualTo(_landscape.width - _sideInsets.right),
      );
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Two-pane account and destinations fit the usable width, not the physical edge',
    (t) async {
      await _open(t, size: _wide, insets: _sideInsets);
      final shell = t.getRect(find.byType(MoreSidebarShell));
      expect(shell.left, greaterThanOrEqualTo(_sideInsets.left));
      expect(shell.right, lessThanOrEqualTo(_wide.width - _sideInsets.right));
      expect(find.byType(AnimeWitcherAccountScreen), findsOneWidget);
    },
  );
  testWidgets(
    'Below the usable two-pane threshold More keeps the phone navigation path',
    (t) async {
      await _open(t, size: const Size(780, 700), insets: _sideInsets);
      expect(find.byType(MoreSidebarShell), findsNothing);
      await _settingsRoute(t);
      expect(find.byType(SettingsScreen), findsOneWidget);
    },
  );
  testWidgets(
    'A 740-point usable split still keeps the settings categories beside the account',
    (t) async {
      await _open(
        t,
        size: const Size(780, 700),
        insets: const EdgeInsets.symmetric(horizontal: 20),
      );
      expect(find.byType(MoreSidebarShell), findsOneWidget);
      expect(find.byType(AnimeWitcherAccountScreen), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
