import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_config.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/account_notifications_button.dart';
// Match the app's Material compatibility path.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/inert_account_sections.dart';

const _address = 'reader.six@example.invalid';
const _hint = 'r••••••••@example.invalid';
const _first = AnimeWitcherProfile(
  documentId: 'one',
  uid: 'A',
  userName: 'قارئ',
  email: _address,
  signInMethod: AnimeWitcherSignInMethod.email,
);
final _other = _first.copyWith(
  uid: 'B',
  userName: 'ضيف',
  email: 'guest@example.invalid',
);
const _title = 'حذف الحساب';
const _warning = 'سنطلب حذف الحساب نهائيًا ونسجّل خروجك فورًا.';
const _sent = 'تم إرسال طلب حذف الحساب.';
const _logout = 'تسجيل الخروج';
const _next = 'الوجهة الجديدة';
const _capture = ValueKey('local-confirmation');
final _deleteTile = find.widgetWithText(SettingsTile, _title);
final _exitTile = find.widgetWithText(SettingsTile, _logout);
final _dialog = find.byType(AlertDialog);
final _confirm = find.widgetWithText(FilledButton, _title);
final _exit = find.widgetWithText(FilledButton, 'خروج');
final _cancel = find.widgetWithText(TextButton, 'إلغاء');

// Confirmation only records local signals. No services, storage or network.
class _Signals extends AnimeWitcherAccountController {
  _Signals(this.initial);
  final AnimeWitcherProfile initial;
  int deleteSignals = 0;
  int exitSignals = 0;
  final notices = NotificationService();
  final visible = ValueNotifier(true);
  Completer<void>? block;
  bool completeSignedOut = false;
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      AnimeWitcherAccountSnapshot(profile: initial);
  void publish(AnimeWitcherProfile? value) =>
      state = AsyncData(AnimeWitcherAccountSnapshot(profile: value));
  @override
  Future<void> deleteAccount() async {
    deleteSignals++;
    await block?.future;
    if (completeSignedOut) publish(null);
  }

  @override
  Future<void> signOut() async {
    exitSignals++;
    await block?.future;
  }
}

Future<_Signals> _open(
  WidgetTester t, {
  AnimeWitcherProfile initial = _first,
  Size size = const Size(390, 844),
  double scale = 1,
  bool exit = false,
  bool prompt = true,
}) async {
  final local = _Signals(initial);
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  addTearDown(local.notices.clearToasts);
  addTearDown(local.visible.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountControllerProvider.overrideWith(() => local),
        ...inertAccountSections(),
        accountNotificationCountProvider.overrideWith((_) async => 0),
        notificationServiceProvider.overrideWithValue(local.notices),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => RepaintBoundary(
          key: _capture,
          child: MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => ValueListenableBuilder<bool>(
                      valueListenable: local.visible,
                      child: const AnimeWitcherAccountScreen(),
                      builder: (_, visible, child) =>
                          TickerMode(enabled: visible, child: child!),
                    ),
                  ),
                ),
                child: const Text('فتح الحساب'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('فتح الحساب'));
  await t.pumpAndSettle();
  final target = exit ? _exitTile : _deleteTile;
  await t.scrollUntilVisible(
    target,
    220,
    scrollable: find.byType(Scrollable).first,
    maxScrolls: 50,
  );
  await Scrollable.ensureVisible(t.element(target), alignment: .5);
  await t.pumpAndSettle();
  if (prompt) {
    await t.tap(target);
    await t.pumpAndSettle();
    expect(_dialog, findsOneWidget);
  }
  return local;
}

Future<void> _cover(WidgetTester t, Finder from) async {
  unawaited(
    Navigator.of(t.element(from)).push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text(_next)),
      ),
    ),
  );
  await t.pumpAndSettle();
  expect(find.text(_next), findsOneWidget);
}

Future<void> _tap(WidgetTester t, Finder button) async {
  await t.tap(button);
  await t.pumpAndSettle();
}

void main() {
  setUpAll(loadArabicSurfaceFonts);
  group(
    'Account confirmation',
    skip: !AnimeWitcherAccountConfig.firebaseConfigured,
    () {
      testWidgets(
        'The confirmation names the profile and shows its masked hint without disclosing the address',
        (t) async {
          final local = await _open(t);
          await captureArabicSurface(t, _capture, 'confirm-identity');
          expect(find.text('حذف حساب قارئ؟'), findsOneWidget);
          expect(find.text(_warning), findsOneWidget);
          expect(
            find.descendant(of: _dialog, matching: find.text(_hint)),
            findsOneWidget,
          );
          expect(find.textContaining(_address), findsNothing);
          await _tap(t, _cancel);
          expect(local.deleteSignals, 0);
        },
      );
      testWidgets(
        'An address used as a legacy display name cannot bypass the reveal toggle in the prompt',
        (t) async {
          await _open(
            t,
            initial: _first.copyWith(userName: _address.toUpperCase()),
          );
          await captureArabicSurface(t, _capture, 'confirm-address');
          expect(find.textContaining(_address.toUpperCase()), findsNothing);
          expect(
            find.bySemanticsLabel(RegExp('reader.six', caseSensitive: false)),
            findsNothing,
          );
          expect(
            find.descendant(of: _dialog, matching: find.textContaining(_hint)),
            findsOneWidget,
          );
        },
      );
      testWidgets(
        'A missing username keeps the masked identity instead of showing raw contact text',
        (t) async {
          await _open(t, initial: _first.copyWith(userName: ' '));
          expect(
            find.descendant(of: _dialog, matching: find.textContaining(_hint)),
            findsOneWidget,
          );
          expect(find.textContaining(_address), findsNothing);
          expect(find.text('حذف حساب  ؟'), findsNothing);
        },
      );
      testWidgets(
        'A short enlarged phone can read the complete warning and reach Cancel',
        (t) async {
          final local = await _open(t, size: const Size(740, 320), scale: 2);
          expect(t.takeException(), isNull);
          final item = t.renderObject<RenderParagraph>(find.text(_warning));
          // The shorter warning may now fit on one full-size line.
          expect(item.didExceedMaxLines, isFalse);
          expect(item.size.height, greaterThanOrEqualTo(40));
          await Scrollable.ensureVisible(
            t.element(find.text(_warning)),
            alignment: 1,
          );
          await t.pumpAndSettle();
          final visibleWarning = t
              .getRect(find.text(_warning))
              .intersect(t.getRect(_dialog));
          expect(visibleWarning.height, greaterThan(20));
          expect(t.getBottomRight(_cancel).dy, lessThanOrEqualTo(320));
          await _tap(t, _cancel);
          expect(_dialog, findsNothing);
          expect(local.deleteSignals, 0);
        },
      );
      testWidgets(
        'Two quick row activations stack only one irreversible prompt',
        (t) async {
          final local = await _open(t, prompt: false);
          final hit = t.getCenter(_deleteTile);
          await t.tapAt(hit);
          await t.tapAt(hit);
          await t.pumpAndSettle();
          expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
          await _tap(t, _cancel);
          expect(_dialog, findsNothing);
          expect(local.deleteSignals, 0);
        },
      );
      testWidgets(
        'A generic positive route result is not an explicit destructive button press',
        (t) async {
          final local = await _open(t);
          Navigator.of(t.element(_dialog)).pop(true);
          await t.pumpAndSettle();
          expect(local.deleteSignals, 0);
          expect(local.notices.toasts, isEmpty);
        },
      );
      testWidgets(
        'Opening the prompt then pressing system Back does not issue a request',
        (t) async {
          final local = await _open(t);
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          expect(local.deleteSignals, 0);
          expect(_dialog, findsNothing);
          expect(_deleteTile, findsOneWidget);
        },
      );
      testWidgets(
        'A current explicit confirmation still sends one signal and reports success after sign-out',
        (t) async {
          final local = await _open(t);
          local.completeSignedOut = true;
          expect(local.deleteSignals, 0);
          await _tap(t, _confirm);
          expect(local.deleteSignals, 1);
          expect(local.notices.toasts.single.message, _sent);
          expect(_deleteTile, findsNothing);
        },
      );
      testWidgets(
        'A refresh of unrelated profile information does not retire an otherwise valid confirmation',
        (t) async {
          final local = await _open(t);
          local.publish(_first.copyWith(bio: 'سيرة'));
          await t.pumpAndSettle();
          await _tap(t, _confirm);
          expect(local.deleteSignals, 1);
          expect(local.notices.toasts.single.message, _sent);
        },
      );
      testWidgets(
        'A different user on the same document cannot inherit the old confirmation',
        (t) async {
          final local = await _open(t);
          local.publish(_other);
          await t.pumpAndSettle();
          if (_confirm.evaluate().isNotEmpty) await _tap(t, _confirm);
          expect(local.deleteSignals, 0);
          expect(local.notices.toasts, isEmpty);
          expect(_dialog, findsNothing);
        },
      );
      testWidgets(
        'A replacement document before repaint also invalidates the confirmed owner',
        (t) async {
          final local = await _open(t);
          local.publish(_first.copyWith(documentId: 'new-document'));
          await t.tap(_confirm);
          await t.pumpAndSettle();
          expect(local.deleteSignals, 0);
          expect(local.notices.toasts, isEmpty);
        },
      );
      testWidgets(
        'An intervening sign-out retires a prompt even if the exact profile signs back in',
        (t) async {
          final local = await _open(t);
          local.publish(null);
          local.publish(_first);
          await t.pumpAndSettle();
          if (_confirm.evaluate().isNotEmpty) await _tap(t, _confirm);
          expect(local.deleteSignals, 0);
          expect(local.notices.toasts, isEmpty);
        },
      );
      testWidgets(
        'A hidden shell branch cannot confirm on behalf of the foreground page',
        (t) async {
          final local = await _open(t);
          local.visible.value = false;
          await t.pumpAndSettle();
          await _tap(t, _confirm);
          expect(local.deleteSignals, 0);
        },
      );
      testWidgets(
        'A covered destructive button cannot pop an unrelated route or trigger a signal',
        (t) async {
          final local = await _open(t);
          final stale = t.widget<FilledButton>(_confirm).onPressed!;
          await _cover(t, _confirm);
          stale();
          await t.pumpAndSettle();
          expect(find.text(_next), findsOneWidget);
          expect(local.deleteSignals, 0);
        },
      );
      testWidgets(
        'Two taps on Confirm cannot pop the account page underneath the dialog',
        (t) async {
          final local = await _open(t);
          final at = t.getCenter(_confirm);
          await t.tapAt(at);
          await t.tapAt(at);
          await t.pumpAndSettle();
          expect(local.deleteSignals, 1);
          expect(find.byType(AnimeWitcherAccountScreen), findsOneWidget);
        },
      );
      testWidgets(
        'An account replacement at dialog close before the awaiting callback issues no signal',
        (t) async {
          final local = await _open(t);
          t.widget<FilledButton>(_confirm).onPressed!();
          local.publish(_other);
          await t.pumpAndSettle();
          expect(local.deleteSignals, 0);
        },
      );
      testWidgets(
        'A new route pushed as the prompt closes cannot be mistaken for the confirming page',
        (t) async {
          final local = await _open(t);
          final nav = Navigator.of(t.element(_confirm));
          t.widget<FilledButton>(_confirm).onPressed!();
          unawaited(
            nav.push<void>(
              MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text(_next)),
              ),
            ),
          );
          await t.pumpAndSettle();
          expect(find.text(_next), findsOneWidget);
          expect(local.deleteSignals, 0);
        },
      );
      testWidgets(
        'A retained row cannot ask about a different account after it was replaced',
        (t) async {
          final local = await _open(t, prompt: false);
          final stale = t.widget<SettingsTile>(_deleteTile).onTap!;
          local.publish(_other);
          await t.pumpAndSettle();
          stale();
          await t.pumpAndSettle();
          expect(_dialog, findsNothing);
          expect(local.deleteSignals, 0);
        },
      );
      testWidgets('An old success does not show up on a replacement account', (
        t,
      ) async {
        final local = await _open(t);
        final gate = local.block = Completer<void>();
        await _tap(t, _confirm);
        expect(local.deleteSignals, 1);
        local.publish(_other);
        gate.complete();
        await t.pumpAndSettle();
        expect(local.notices.toasts, isEmpty);
        expect(t.widget<SettingsTile>(_deleteTile).onTap, isNotNull);
      });
      testWidgets(
        'A rejected request covered by another page never surfaces a misplaced error',
        (t) async {
          final local = await _open(t);
          final gate = local.block = Completer<void>();
          await _tap(t, _confirm);
          expect(local.deleteSignals, 1);
          await _cover(t, _deleteTile);
          gate.completeError(StateError('fixture-only'));
          await t.pumpAndSettle();
          expect(local.notices.toasts, isEmpty);
          expect(find.text(_next), findsOneWidget);
        },
      );
      testWidgets(
        'A current failure recovers a usable row without displaying technical details',
        (t) async {
          final local = await _open(t);
          final gate = local.block = Completer<void>();
          await _tap(t, _confirm);
          gate.completeError(StateError('fixture-only'));
          await t.pumpAndSettle();
          expect(
            local.notices.toasts.single.message,
            'تعذر إكمال العملية. حاول مرة ثانية.',
          );
          expect(t.widget<SettingsTile>(_deleteTile).onTap, isNotNull);
          await _tap(t, _deleteTile);
          await _tap(t, _cancel);
          expect(local.deleteSignals, 1);
        },
      );
      testWidgets(
        'A sign-out dialog for the old profile cannot sign out the replacement',
        (t) async {
          final local = await _open(t, exit: true);
          local.publish(_other);
          await t.pumpAndSettle();
          if (_exit.evaluate().isNotEmpty) await _tap(t, _exit);
          expect(local.exitSignals, 0);
          expect(_dialog, findsNothing);
        },
      );
      testWidgets('A covered sign-out action cannot close the new top route', (
        t,
      ) async {
        final local = await _open(t, exit: true);
        final stale = t.widget<FilledButton>(_exit).onPressed!;
        await _cover(t, _exit);
        stale();
        await t.pumpAndSettle();
        expect(local.exitSignals, 0);
        expect(find.text(_next), findsOneWidget);
      });
      testWidgets(
        'Pending sign-out closes only its own dialog when another page covers it',
        (t) async {
          final local = await _open(t, exit: true);
          final gate = local.block = Completer<void>();
          await _tap(t, _exit);
          expect(local.exitSignals, 1);
          await _cover(t, _dialog);
          gate.complete();
          await t.pumpAndSettle();
          expect(find.text(_next), findsOneWidget);
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          expect(_dialog, findsNothing);
          expect(find.byType(AnimeWitcherAccountScreen), findsOneWidget);
        },
      );
      testWidgets(
        'No profile name or hint still leaves the product and full warning visible',
        (t) async {
          const blank = AnimeWitcherProfile(
            documentId: 'blank',
            uid: 'local',
            signInMethod: AnimeWitcherSignInMethod.email,
          );
          final local = await _open(t, initial: blank);
          expect(find.text('حذف حساب AnimeWitcher؟'), findsOneWidget);
          expect(find.text(_warning), findsOneWidget);
          await _tap(t, _cancel);
          expect(local.deleteSignals, 0);
        },
      );
      testWidgets(
        'A delayed Cancel gesture from either dialog leaves a newer route in place',
        (t) async {
          for (final exit in [false, true]) {
            final local = await _open(t, exit: exit);
            final stale = t.widget<TextButton>(_cancel).onPressed!;
            await _cover(t, _cancel);
            stale();
            await t.pumpAndSettle();
            expect(find.text(_next), findsOneWidget);
            expect(local.exitSignals + local.deleteSignals, 0);
            await t.pumpWidget(const SizedBox());
            await t.pumpAndSettle();
          }
        },
      );
      testWidgets(
        'A pending exit rejection cannot leave its stale error in front of a replacement account',
        (t) async {
          final local = await _open(t, exit: true);
          final gate = local.block = Completer<void>();
          await _tap(t, _exit);
          expect(local.exitSignals, 1);
          local.publish(_other);
          gate.completeError(StateError('fixture-only'));
          await t.pumpAndSettle();
          expect(_dialog, findsNothing);
          expect(t.widget<SettingsTile>(_exitTile).onTap, isNotNull);
          expect(local.notices.toasts, isEmpty);
        },
      );
      testWidgets(
        'Discarded dialog callbacks remain harmless after the parent route is gone',
        (t) async {
          final local = await _open(t);
          final stale = t.widget<FilledButton>(_confirm).onPressed!;
          await _tap(t, _cancel);
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          expect(find.text('فتح الحساب'), findsOneWidget);
          expect(stale, returnsNormally);
          await t.pumpAndSettle();
          expect(local.deleteSignals, 0);
        },
      );
      testWidgets(
        'Changing account while an active prompt is showing retires its content without an extra tap',
        (t) async {
          final local = await _open(t);
          local.publish(_other);
          await t.pumpAndSettle();
          expect(_dialog, findsNothing);
          expect(local.deleteSignals, 0);
          await _tap(t, _deleteTile);
          expect(find.text('حذف حساب ضيف؟'), findsOneWidget);
          await _tap(t, _cancel);
        },
      );
    },
  );
}
