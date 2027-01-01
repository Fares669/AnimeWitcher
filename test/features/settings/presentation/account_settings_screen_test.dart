import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_config.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/account_management_screens.dart';
import 'package:animewitcher/features/settings/presentation/account_privacy_settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/inert_account_sections.dart';

const _frame = ValueKey<String>('account-settings-frame');
const _open = 'افتح إعدادات الحساب';
const _privacy = 'الخصوصية والمحتوى';
const _delete = 'حذف الحساب';
const _cancel = 'إلغاء';
const _changed = 'تغيّر الحساب. افتح إعدادات الحساب من جديد للمتابعة.';
const _fixture = AnimeWitcherProfile(
  documentId: 'fixture-document',
  uid: 'fixture-user',
  signInMethod: AnimeWitcherSignInMethod.email,
  userName: 'قارئ الأنمي',
  email: 'reader@example.test',
  bio: 'هذه النبذة تظهر في الملف الشخصي فقط.',
  privacySettings: AnimeWitcherPrivacySettings(showCommentsToUsers: false),
);
const _replacement = AnimeWitcherProfile(
  documentId: 'other-document',
  uid: 'other-user',
  signInMethod: AnimeWitcherSignInMethod.email,
  userName: 'الحساب البديل',
  email: 'private@example.test',
);

class _FixtureController extends AnimeWitcherAccountController {
  _FixtureController(this.initial);
  final AnimeWitcherProfile? initial;
  final privacyWrites = <AnimeWitcherPrivacySettings>[];
  int deletionRequests = 0;
  int passwordRequests = 0;

  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      AnimeWitcherAccountSnapshot(profile: initial);

  void publish(AnimeWitcherProfile? profile) {
    state = AsyncData(AnimeWitcherAccountSnapshot(profile: profile));
  }

  @override
  Future<void> updatePrivacySettings(
    AnimeWitcherPrivacySettings settings,
  ) async {
    privacyWrites.add(settings);
    final current = state.asData?.value.profile;
    if (current != null) publish(current.copyWith(privacySettings: settings));
  }

  @override
  Future<void> deleteAccount() async {
    deletionRequests++;
    publish(null);
  }

  @override
  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    passwordRequests++;
  }
}

Finder _tile(String label) => find.widgetWithText(SettingsTile, label);

Future<_FixtureController> _openSettings(
  WidgetTester tester, {
  AnimeWitcherProfile? profile = _fixture,
  ({String documentId, String uid})? owner,
  Size viewport = const Size(390, 844),
  TextScaler scaler = TextScaler.noScaling,
  bool oceanForCapture = false,
}) async {
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final account = _FixtureController(profile);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountControllerProvider.overrideWith(() => account),
        ...inertAccountSections(),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: oceanForCapture
            ? AppTheme.createPaletteTheme(AppTheme.oceanPalette)
            : AppTheme.createDarkTheme(null),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: scaler),
          child: RepaintBoundary(key: _frame, child: child!),
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => AnimeWitcherAccountSettingsScreen(
                      owner: owner,
                    ),
                  ),
                ),
                child: const Text(_open),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text(_open));
  await tester.pumpAndSettle();
  return account;
}

Future<Finder> _revealTile(WidgetTester tester, String label) async {
  final tile = _tile(label);
  await tester.scrollUntilVisible(
    tile,
    220,
    scrollable: find.byType(Scrollable).first,
  );
  await Scrollable.ensureVisible(tester.element(tile), alignment: 0.5);
  await tester.pumpAndSettle();
  return tile;
}

Future<void> _openTile(WidgetTester tester, String label) async {
  final tile = await _revealTile(tester, label);
  await tester.tap(tile);
  await tester.pumpAndSettle();
}

Future<void> _capture(WidgetTester tester, String? path, String name) async {
  if (path == null || path.isEmpty) return;
  final directory = Directory(path)..createSync(recursive: true);
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File('${directory.path}/$name.png').writeAsBytes(
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  });
}

void main() {
  final capturePath = Platform.environment['AW_SOCIAL_CAPTURE_DIR'];
  final captureEnabled = capturePath != null && capturePath.isNotEmpty;
  final configured = AnimeWitcherAccountConfig.firebaseConfigured;
  if (captureEnabled) {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUpAll(() async {
      final font = FontLoader(AppTheme.appFontFamily);
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
        font.addFont(
          rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
        );
      }
      await font.load();
      final icons = FontLoader('MaterialIcons');
      icons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      await icons.load();
    });
  }

  testWidgets('private settings do not contain public profile sections', (
    tester,
  ) async {
    await _openSettings(tester, oceanForCapture: captureEnabled);
    expect(find.byType(AnimeWitcherAccountSettingsScreen), findsOneWidget);
    expect(find.text('إعدادات الحساب'), findsOneWidget);
    expect(find.text('قارئ الأنمي'), findsOneWidget);
    expect(find.text('reader@example.test'), findsNothing);
    expect(find.text('r•••••@example.test'), findsOneWidget);
    expect(find.text(_fixture.bio!), findsNothing);
    expect(_tile('تعليقاتي'), findsNothing);
    expect(_tile('مراجعاتي'), findsNothing);
    expect(
      find.byKey(const ValueKey('account-notifications-button')),
      findsNothing,
    );
    expect(_tile(_privacy).hitTestable(), findsOneWidget);
    expect(_tile('تعديل الملف الشخصي'), findsOneWidget);
    expect(_tile('تغيير كلمة المرور'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _capture(tester, capturePath, 'account-settings');
    if (captureEnabled) {
      final deleteTile = _tile(_delete);
      await tester.scrollUntilVisible(
        deleteTile,
        220,
        scrollable: find.byType(Scrollable).first,
      );
      await Scrollable.ensureVisible(tester.element(deleteTile), alignment: 0.5);
      await tester.pumpAndSettle();
      expect(deleteTile.hitTestable(), findsOneWidget);
      await _capture(tester, capturePath, 'account-settings-danger');
    }
  });

  testWidgets('settings only save the verified account visibility switches', (
    tester,
  ) async {
    final account = await _openSettings(tester, oceanForCapture: captureEnabled);
    await _openTile(tester, _privacy);
    expect(find.byType(AnimeWitcherPrivacySettingsScreen), findsOneWidget);
    await _capture(tester, capturePath, 'account-privacy');
    final switches = find.byType(Switch);
    expect(
      tester.widgetList<Switch>(switches).map((toggle) => toggle.value),
      [true, false, true, false],
    );
    await tester.tap(switches.first);
    await tester.pumpAndSettle();
    expect(account.privacyWrites, isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, 'حفظ التغييرات'));
    await tester.pumpAndSettle();
    expect(account.privacyWrites, hasLength(1));
    expect(account.privacyWrites.single.showFavoritesToUsers, isFalse);
    expect(account.privacyWrites.single.showCommentsToUsers, isFalse);
    expect(account.privacyWrites.single.showReviewsToUsers, isTrue);
    expect(find.byType(AnimeWitcherAccountSettingsScreen), findsOneWidget);
  }, skip: !configured);

  testWidgets('deletion requires explicit confirmation in private settings', (
    tester,
  ) async {
    final account = await _openSettings(tester);
    await _openTile(tester, _delete);
    expect(find.text('حذف حساب قارئ الأنمي؟'), findsOneWidget);
    expect(account.deletionRequests, 0);
    await tester.tap(find.text(_cancel));
    await tester.pumpAndSettle();
    expect(account.deletionRequests, 0);
    await _openTile(tester, _delete);
    await tester.tap(find.widgetWithText(FilledButton, _delete));
    await tester.pumpAndSettle();
    expect(account.deletionRequests, 1);
    expect(find.byType(AnimeWitcherAccountSettingsScreen), findsNothing);
  }, skip: !configured);

  testWidgets('a stale settings menu cannot open the replacement account', (
    tester,
  ) async {
    await _openSettings(
      tester,
      profile: _replacement,
      owner: (documentId: _fixture.documentId, uid: _fixture.uid),
    );
    expect(find.text(_changed), findsOneWidget);
    expect(find.text(_replacement.userName!), findsNothing);
    expect(_tile(_privacy), findsNothing);
  });

  testWidgets('settings retire after sign-out even if the old owner returns', (
    tester,
  ) async {
    final account = await _openSettings(tester);
    account.publish(null);
    account.publish(_fixture);
    await tester.pumpAndSettle();
    expect(find.text(_changed), findsOneWidget);
    expect(find.byTooltip('إظهار البريد'), findsNothing);
    expect(_tile(_delete), findsNothing);
  });

  testWidgets('a credential form retires if its owner changes', (tester) async {
    final account = await _openSettings(tester);
    await _openTile(tester, 'تغيير كلمة المرور');
    expect(find.byType(AnimeWitcherChangePasswordScreen), findsOneWidget);
    final passwordFields = find.byType(TextField);
    expect(passwordFields, findsNWidgets(3));
    await tester.enterText(passwordFields.first, 'fixture-only');
    account.publish(_replacement);
    await tester.pumpAndSettle();
    expect(passwordFields, findsNothing);
    expect(
      find.text('تغيّر الحساب. افتح هذا الإعداد من جديد للمتابعة.'),
      findsOneWidget,
    );
    expect(account.passwordRequests, 0);
  }, skip: !configured);

  testWidgets('settings remain readable on a narrow phone at large text', (
    tester,
  ) async {
    await _openSettings(
      tester,
      viewport: const Size(320, 680),
      scaler: const TextScaler.linear(2),
    );
    expect(find.text('إعدادات الحساب'), findsOneWidget);
    // Large text can legitimately push Privacy below the fold, particularly
    // with the stock test font. Verify that real scrolling reveals it and
    // that its full label and action remain usable.
    final tile = await _revealTile(tester, _privacy);
    expect(tile.hitTestable(), findsOneWidget);
    final label = find.descendant(of: tile, matching: find.text(_privacy));
    expect(label, findsOneWidget);
    expect(
      tester.renderObject<RenderParagraph>(label).didExceedMaxLines,
      isFalse,
    );
    expect(tester.getRect(label).left, greaterThanOrEqualTo(0));
    expect(tester.getRect(label).right, lessThanOrEqualTo(320));
    if (configured) {
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.byType(AnimeWitcherPrivacySettingsScreen), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });
}
