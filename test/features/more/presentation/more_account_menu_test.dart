import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings_screen.dart';
import 'package:animewitcher/features/more/presentation/more_screen.dart';
import 'package:animewitcher/features/more/presentation/more_sidebar_shell.dart';
import 'package:animewitcher/features/player/presentation/local_video_launcher.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/features/settings/presentation/animewitcher_profile_screen.dart';
import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/features/settings/presentation/cache_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/account_notifications_button.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/app_side_menu.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';
import '../../settings/presentation/settings_navigation.dart';

const _frame = ValueKey('more-menu');
const _name = 'قرّاء المساء';
const _email = 'reader@example.invalid';
const _masked = 'r•••••@example.invalid';
const _login = 'تسجيل الدخول أو إنشاء حساب';
const _settings = 'الإعدادات';
const _sideInsets = EdgeInsets.fromLTRB(55, 0, 52, 21);
const _landscape = Size(844, 390);
const _wide = Size(1000, 740);
const _profileOptions = ValueKey('animewitcher-profile-options');
const _profileSettings = ValueKey('animewitcher-profile-account-settings');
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

class _LocalProfiles extends AnimeWitcherAccountService {
  _LocalProfiles(
    StorageService storage,
    SecureTokenStorage secureStorage,
    this.profile,
  ) : super(storage: storage, secureStorage: secureStorage);

  final AnimeWitcherProfile? profile;

  @override
  Future<AnimeWitcherPublicProfile?> loadPublicProfile(String documentId) async =>
      AnimeWitcherPublicProfile(
        documentId: documentId,
        userName: profile?.userName?.trim().toLowerCase() ==
                profile?.email?.toLowerCase()
            ? null
            : profile?.userName,
      );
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
  final secure = _MemoryOnly(memory);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountControllerProvider.overrideWith(() => account),
        animeWitcherAccountServiceProvider.overrideWithValue(
          _LocalProfiles(memory, secure, profile),
        ),
        accountNotificationCountProvider.overrideWith((_) async => 0),
        storageServiceProvider.overrideWithValue(memory),
        secureTokenStorageProvider.overrideWithValue(secure),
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
  testWidgets(
    'Phone Settings has one route per category and direct account and reader links',
    (t) async {
      await _open(
        t,
        profile: null,
        size: const Size(428, 926),
        insets: const EdgeInsets.only(top: 47, bottom: 34),
      );
      await _settingsRoute(t);
      expect(
        t
            .widgetList<SettingsGroup>(find.byType(SettingsGroup))
            .map((group) => group.title),
        ['المشاهدة والقراءة', 'التخصيص', 'الحساب والتطبيق'],
      );
      final rows = t.widgetList<SettingsTile>(find.byType(SettingsTile));
      expect(rows.map((tile) => tile.title), [
        'المشغل',
        'المصادر والسيرفرات',
        'التنزيلات',
        'قارئ المانجا',
        if (supportsLocalVideoPlayback) 'تشغيل فيديو محلي',
        'المظهر واللغة',
        'الرئيسية والتنقل',
        'البوسترات والصور',
        'الحساب والخصوصية',
        'بيانات التطبيق',
        'حول التطبيق والدعم',
      ]);
      // The local-video row can push the last category past the first frame,
      // but every action must remain a reachable 48px touch target.
      await captureArabicSurface(t, _frame, 'settings-index');
      for (final tile in rows.toList()) {
        final target = find.byWidget(tile);
        await Scrollable.ensureVisible(t.element(target), alignment: .5);
        await t.pumpAndSettle();
        expect(target.hitTestable(), findsOneWidget, reason: tile.title);
        expect(t.getSize(target).height, greaterThanOrEqualTo(48));
      }
      if (supportsLocalVideoPlayback) {
        final localVideo = find.byKey(
          const ValueKey('settings-play-local-video'),
        );
        expect(t.widget<SettingsTile>(localVideo).onTap, isNotNull);
      }
      final account = find.byKey(const ValueKey('settings-witcher-account'));
      await Scrollable.ensureVisible(t.element(account), alignment: .5);
      await t.pumpAndSettle();
      await t.tap(account.hitTestable());
      await t.pumpAndSettle();
      expect(find.byType(AnimeWitcherAccountScreen), findsOneWidget);
      await t.tap(find.byType(AppBackButton));
      await t.pumpAndSettle();
      await openSettingsSection(t, SettingsSection.reader);
      expect(find.byType(MangaReaderSettingsScreen), findsOneWidget);
      await t.tap(find.byType(AppBackButton));
      await t.pumpAndSettle();
      expect(
        find.byKey(const ValueKey(SettingsSection.reader)),
        findsOneWidget,
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Short RTL phone: category Back remains on the left and restores the index position',
    (t) async {
      await _open(t, profile: null, size: const Size(320, 640), scale: 2);
      await _settingsRoute(t);
      final target = find.byKey(const ValueKey(SettingsSection.home));
      final index = find
          .descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      await t.scrollUntilVisible(target, 160, scrollable: index);
      await Scrollable.ensureVisible(t.element(target), alignment: .5);
      await t.pumpAndSettle();
      final rect = t.getRect(target);
      await t.tap(target.hitTestable());
      await t.pumpAndSettle();
      final back = find.byType(AppBackButton);
      final title = find.text('الرئيسية والتنقل');
      expect(t.getCenter(back).dx, lessThan(56));
      expect(t.renderObject<RenderParagraph>(title).didExceedMaxLines, isFalse);
      expect(t.getRect(back).overlaps(t.getRect(title)), isFalse);
      expect(
        find.text('الشاشة الرئيسية الافتراضية').hitTestable(),
        findsOneWidget,
      );
      await t.tap(back);
      await t.pumpAndSettle();
      expect(t.getRect(target), rect);
      expect(t.takeException(), isNull);
    },
  );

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
    'An explicit reveal belongs to private account settings, not the profile',
    (t) async {
      await _open(t);
      await t.tap(find.text(_name));
      await t.pumpAndSettle();
      expect(find.byType(AnimeWitcherProfileScreen), findsOneWidget);
      expect(find.text(_email), findsNothing);
      expect(find.byTooltip('إظهار البريد'), findsNothing);
      await t.tap(find.byKey(_profileOptions));
      await t.pumpAndSettle();
      await t.tap(find.byKey(_profileSettings));
      await t.pumpAndSettle();
      expect(find.byType(AnimeWitcherAccountSettingsScreen), findsOneWidget);
      await t.tap(find.byTooltip('إظهار البريد'));
      await t.pumpAndSettle();
      expect(find.text(_email), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.byType(AnimeWitcherProfileScreen), findsOneWidget);
      expect(find.text(_email), findsNothing);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.byType(MoreScreen), findsOneWidget);
      expect(find.text(_email), findsNothing);
      expect(find.text(_masked), findsOneWidget);
    },
  );
  testWidgets(
    'The wide profile never exposes an email as a display name',
    (t) async {
      await _open(
        t,
        size: _wide,
        profile: _active.copyWith(userName: _email),
      );
      final page = find.byType(AnimeWitcherProfileScreen);
      expect(
        find.descendant(of: page, matching: find.text(_email)),
        findsNothing,
      );
      expect(
        find.descendant(of: page, matching: find.byTooltip('إظهار البريد')),
        findsNothing,
      );
    },
  );
  testWidgets('desktop sidebar avatar returns to the own-profile pane', (
    t,
  ) async {
    await _open(t, size: _wide);
    expect(find.byType(AnimeWitcherProfileScreen), findsOneWidget);
    final sidebarList = find.descendant(
      of: find.byType(MoreSidebarShell),
      matching: find.byType(ListView),
    ).first;
    final sidebarScroll = find.descendant(
      of: sidebarList,
      matching: find.byType(Scrollable),
    ).first;
    final appearance = find.descendant(
      of: sidebarList,
      matching: find.text('المظهر واللغة'),
    );
    await t.scrollUntilVisible(
      appearance,
      180,
      scrollable: sidebarScroll,
    );
    await t.pumpAndSettle();
    expect(appearance.hitTestable(), findsOneWidget);
    await t.tap(appearance.hitTestable());
    await t.pumpAndSettle();
    expect(find.byType(AnimeWitcherProfileScreen), findsNothing);
    t.state<ScrollableState>(sidebarScroll).position.jumpTo(0);
    await t.pumpAndSettle();
    expect(find.byType(MoreSidebarHeader).hitTestable(), findsOneWidget);
    await t.tap(find.byType(MoreSidebarHeader).hitTestable());
    await t.pumpAndSettle();
    expect(find.byType(AnimeWitcherProfileScreen), findsOneWidget);
    expect(find.byType(AnimeWitcherAccountSettingsScreen), findsNothing);
    expect(find.byType(MoreScreen), findsOneWidget);
  });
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
      expect(find.byType(AnimeWitcherProfileScreen), findsOneWidget);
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
      expect(find.byType(AnimeWitcherProfileScreen), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
