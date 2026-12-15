import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_config.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/account_privacy_settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/account_notifications_button.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';

const _shotBoundary = ValueKey('privacy-surface');
const _owner = AnimeWitcherProfile(
  documentId: 'one',
  uid: 'user-a',
  signInMethod: AnimeWitcherSignInMethod.email,
  userName: 'قارئ',
  providerIds: ['password'],
);
const _other = AnimeWitcherProfile(
  documentId: 'one',
  uid: 'user-b',
  signInMethod: AnimeWitcherSignInMethod.email,
  userName: 'ضيف',
  providerIds: ['password'],
);

class _MemoryOnly extends SecureTokenStorage {
  _MemoryOnly(super.storage);
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) =>
      throw StateError('Unexpected write');
  @override
  Future<void> delete(String key) => throw StateError('Unexpected deletion');
  @override
  Future<void> clearAll() => throw StateError('Unexpected reset');
}

class _Account extends AnimeWitcherAccountController {
  final notices = NotificationService();
  final saves = <AnimeWitcherPrivacySettings>[];
  Completer<void>? gate;
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot(profile: _owner);
  void publish(AnimeWitcherProfile? p) {
    state = AsyncData(AnimeWitcherAccountSnapshot(profile: p));
  }

  @override
  Future<void> updatePrivacySettings(AnimeWitcherPrivacySettings value) async {
    saves.add(value);
    await gate?.future;
  }
}

const _title = 'الخصوصية والمحتوى';
const _favorite = 'إظهار مفضلتي للمستخدمين';
const _comments = 'إظهار تعليقاتي للمستخدمين';
const _save = 'حفظ التغييرات';
const _failure = 'تعذّر الاتصال بخادم AnimeWitcher. حاول مرة ثانية.';
const _exception = AnimeWitcherAccountException(
  'network-or-server-error',
  'internal-only',
);
final _screen = find.byType(AnimeWitcherPrivacySettingsScreen);
Finder _in(Finder target) => find.descendant(of: _screen, matching: target);
final _commit = _in(find.widgetWithText(FilledButton, _save));

Future<_Account> _open(
  WidgetTester t, {
  Size size = const Size(390, 844),
  double scale = 1,
  FakeViewPadding padding = const FakeViewPadding(top: 24),
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  t.view.padding = padding;
  addTearDown(t.view.reset);
  final account = _Account();
  final memory = MemoryStorageService();
  addTearDown(account.notices.clearToasts);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountControllerProvider.overrideWith(() => account),
        storageServiceProvider.overrideWithValue(memory),
        secureTokenStorageProvider.overrideWithValue(_MemoryOnly(memory)),
        accountNotificationCountProvider.overrideWith((ref) async => 0),
        notificationServiceProvider.overrideWithValue(account.notices),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => RepaintBoundary(
          key: _shotBoundary,
          child: MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
        ),
        home: const AnimeWitcherAccountScreen(),
      ),
    ),
  );
  await t.pumpAndSettle();
  final tile = find.widgetWithText(SettingsTile, _title);
  await Scrollable.ensureVisible(t.element(tile), alignment: .5);
  await t.pumpAndSettle();
  await t.tap(tile);
  await t.pumpAndSettle();
  expect(_screen, findsOneWidget);
  return account;
}

Future<void> _toggle(WidgetTester t, [String label = _favorite]) async {
  final text = _in(find.text(label));
  await Scrollable.ensureVisible(t.element(text), alignment: .45);
  await t.pumpAndSettle();
  await t.tap(text);
  await t.pumpAndSettle();
  expect(_commit, findsOneWidget);
}

Future<void> _cover(WidgetTester t) async {
  unawaited(
    Navigator.of(t.element(_screen)).push(
      MaterialPageRoute<bool>(
        builder: (_) => const Scaffold(body: Text('وجهة جديدة')),
      ),
    ),
  );
  await t.pump();
  await t.pump(const Duration(milliseconds: 500));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadArabicSurfaceFonts);
  group('Account to privacy', skip: !AnimeWitcherAccountConfig.firebaseConfigured, () {
    testWidgets(
      'a replacement login sharing the profile id cannot submit the old draft',
      (t) async {
        final account = await _open(t);
        await _toggle(t);
        final stale = t.widget<FilledButton>(_commit).onPressed!;
        account.publish(_other);
        stale();
        await t.pumpAndSettle();
        expect(account.saves, isEmpty);
        expect(_in(find.byType(Switch)), findsNothing);
        expect(account.notices.toasts, isEmpty);
      },
    );

    testWidgets(
      'a signed-out user does not see or discard previous private choices',
      (t) async {
        final account = await _open(t);
        await _toggle(t);
        account.publish(null);
        await t.pumpAndSettle();
        expect(_in(find.text(_favorite)), findsNothing);
        expect(_commit, findsNothing);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(find.text('مغادرة دون حفظ؟'), findsNothing);
        expect(_screen, findsNothing);
        expect(account.saves, isEmpty);
      },
    );
    testWidgets(
      'a same-profile sync cannot re-enable untouched private comments on save',
      (t) async {
        final account = await _open(t);
        await _toggle(t);
        account.publish(
          _owner.copyWith(
            privacySettings: const AnimeWitcherPrivacySettings(
              showCommentsToUsers: false,
              hideEcchiAnime: true,
            ),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(_commit);
        await t.pumpAndSettle();
        expect(
          account.saves.single.toJson(),
          const AnimeWitcherPrivacySettings(
            showFavoritesToUsers: false,
            showCommentsToUsers: false,
            hideEcchiAnime: true,
          ).toJson(),
        );
        expect(_screen, findsNothing);
      },
    );

    testWidgets(
      'a saved draft retires only its own page without covering newer content',
      (t) async {
        final account = await _open(t);
        await _toggle(t);
        account.gate = Completer();
        await t.tap(_commit);
        await t.pump();
        await _cover(t);
        account.gate!.complete();
        await t.pumpAndSettle();
        expect(find.text('وجهة جديدة'), findsOneWidget);
        expect(account.notices.toasts, isEmpty);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(_screen, findsNothing);
        expect(find.byType(AnimeWitcherAccountScreen), findsOneWidget);
      },
    );

    testWidgets(
      'a rejected update under another route stays local until return',
      (t) async {
        final account = await _open(t);
        await _toggle(t);
        account.gate = Completer();
        await t.tap(_commit);
        await t.pump();
        await _cover(t);
        account.gate!.completeError(_exception);
        await t.pumpAndSettle();
        expect(account.notices.toasts, isEmpty);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(_in(find.text(_failure)), findsOneWidget);
        expect(_commit.hitTestable(), findsOneWidget);
        expect(account.saves, hasLength(1));
      },
    );

    testWidgets(
      'a privacy save error stays readable and keeps the original edit for retry',
      (t) async {
        final account = await _open(t);
        await _toggle(t);
        account.gate = Completer();
        await t.tap(_commit);
        await t.pump();
        account.gate!.completeError(_exception);
        await t.pumpAndSettle();
        await t.pump(const Duration(seconds: 3));
        await t.pumpAndSettle();
        await captureArabicSurface(t, _shotBoundary, 'privacy-retry');
        expect(_in(find.text(_failure)), findsOneWidget);
        expect(find.textContaining('internal-only'), findsNothing);
        expect(_commit.hitTestable(), findsOneWidget);
        account.gate = null;
        await t.tap(_commit);
        await t.pumpAndSettle();
        expect(account.saves.map((s) => s.showFavoritesToUsers), [
          false,
          false,
        ]);
        expect(_screen, findsNothing);
      },
    );

    testWidgets(
      'the discard confirmation cannot be bypassed by a retained Save action',
      (t) async {
        final account = await _open(t);
        await _toggle(t);
        final stale = t.widget<FilledButton>(_commit).onPressed!;
        await t.tap(_in(find.byType(AppBackButton)));
        await t.pumpAndSettle();
        expect(find.text('مغادرة دون حفظ؟'), findsOneWidget);
        stale();
        await t.pumpAndSettle();
        expect(account.saves, isEmpty);
        await t.tap(find.text('متابعة التعديل'));
        await t.pumpAndSettle();
        expect(_commit.hitTestable(), findsOneWidget);
      },
    );

    testWidgets(
      'saving exposes a single spoken status and waits for the response',
      (t) async {
        final account = await _open(t);
        await _toggle(t);
        account.gate = Completer();
        await t.tap(_commit);
        await t.pump();
        await t.binding.handlePopRoute();
        await t.pump();
        expect(_screen, findsOneWidget);
        expect(
          _in(find.bySemanticsLabel(RegExp('جارٍ الحفظ'))),
          findsOneWidget,
        );
        account.gate!.complete();
        await t.pumpAndSettle();
        expect(account.saves, hasLength(1));
        expect(_screen, findsNothing);
      },
    );

    testWidgets(
      'concurrent taps on two settings keep a coherent single write',
      (t) async {
        final account = await _open(t);
        await t.tap(_in(find.text(_favorite)));
        await t.tap(_in(find.text(_comments)));
        await t.pumpAndSettle();
        final save = t.widget<FilledButton>(_commit).onPressed!;
        save();
        save();
        await t.pumpAndSettle();
        expect(
          account.saves.single.toJson(),
          const AnimeWitcherPrivacySettings(
            showFavoritesToUsers: false,
            showCommentsToUsers: false,
          ).toJson(),
        );
      },
    );

    testWidgets('landscape privacy controls respect both cutouts', (t) async {
      await _open(
        t,
        size: const Size(750, 390),
        padding: const FakeViewPadding(left: 55, right: 53),
      );
      await _toggle(t);
      await captureArabicSurface(t, _shotBoundary, 'privacy-cutout');
      final toggle = _in(find.byType(Switch)).first;
      expect(t.getRect(toggle).left, greaterThanOrEqualTo(55));
      expect(
        t.getRect(_in(find.byIcon(Icons.favorite_outline_rounded))).right,
        lessThanOrEqualTo(697),
      );
    });

    testWidgets('enlarged privacy header preserves its top safety margin', (
      t,
    ) async {
      await _open(t, size: const Size(900, 620), scale: 3);
      final heading = t.getRect(_in(find.text(_title)));
      final bar = t.getRect(_in(find.byType(AppPageAppBar)));
      expect(heading.top, greaterThanOrEqualTo(24));
      expect(heading.bottom, lessThanOrEqualTo(bar.bottom));
      expect(
        t.getRect(_in(find.textContaining('تُحفظ هذه الخيارات'))).top,
        greaterThanOrEqualTo(bar.bottom),
      );
    });
  });
}
