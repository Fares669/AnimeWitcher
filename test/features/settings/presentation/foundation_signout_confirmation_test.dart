import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/account_notifications_button.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/inert_account_sections.dart';

class _LocalAccount extends AnimeWitcherAccountController {
  int requests = 0;
  Object? failure;
  Completer<void>? hold;

  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot(
        profile: AnimeWitcherProfile(
          documentId: 'fixture-only',
          uid: 'fixture-only',
          userName: 'قارئ',
          signInMethod: AnimeWitcherSignInMethod.email,
        ),
      );

  @override
  Future<void> signOut() async {
    requests++;
    final waiting = hold;
    if (waiting != null) await waiting.future;
    final error = failure;
    if (error != null) throw error;
    state = const AsyncData(AnimeWitcherAccountSnapshot());
  }
}

const _signOut = 'تسجيل الخروج';
const _title = 'تسجيل الخروج؟';
const _pending = 'جارٍ تسجيل الخروج…';
const _cancel = 'إلغاء';
const _confirm = 'خروج';
final _row = find.widgetWithText(SettingsTile, _signOut);
final _dialog = find.byType(AlertDialog);

Future<_LocalAccount> _open(
  WidgetTester t, {
  Size size = const Size(390, 844),
  double scale = 1,
  bool openDialog = true,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    t.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  final auth = _LocalAccount();
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountControllerProvider.overrideWith(() => auth),
        ...inertAccountSections(),
        accountNotificationCountProvider.overrideWith((_) async => 2),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: const AnimeWitcherAccountScreen(),
      ),
    ),
  );
  await t.pumpAndSettle();
  await t.scrollUntilVisible(
    _row,
    240,
    maxScrolls: 30,
    scrollable: find.byType(Scrollable).first,
  );
  await Scrollable.ensureVisible(t.element(_row), alignment: 0.5);
  await t.pumpAndSettle();
  if (openDialog) {
    await t.tap(_row);
    await t.pumpAndSettle();
  }
  return auth;
}

Future<void> _submit(WidgetTester t) async {
  await t.tap(find.widgetWithText(FilledButton, _confirm));
  await t.pump();
}

void main() {
  testWidgets(
    '1168 rapid Account sign-out activation never stacks confirmation routes',
    (t) async {
      final auth = await _open(t, openDialog: false);
      final at = t.getCenter(_row);
      await t.tapAt(at);
      await t.tapAt(at);
      await t.pumpAndSettle();
      expect(find.text(_title), findsOneWidget);
      await t.tap(find.text(_cancel));
      await t.pumpAndSettle();
      expect(_dialog, findsNothing);
      expect(auth.requests, 0);
    },
  );

  testWidgets(
    '1169 pending sign-out remains on screen and Back cannot abandon its result',
    (t) async {
      final auth = await _open(t);
      final gate = auth.hold = Completer<void>();
      final at = t.getCenter(find.text(_confirm));
      await t.tapAt(at);
      await t.tapAt(at);
      await t.pumpAndSettle();
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      final pendingShown = find.text(_pending).evaluate().isNotEmpty;
      final cancel = find.widgetWithText(TextButton, _cancel).evaluate();
      final cancelDisabled =
          cancel.length == 1 &&
          (cancel.single.widget as TextButton).onPressed == null;
      gate.complete();
      await t.pumpAndSettle();
      expect(auth.requests, 1);
      expect(pendingShown, isTrue);
      expect(cancelDisabled, isTrue);
      expect(_dialog, findsNothing);
    },
  );

  testWidgets(
    '1170 failed sign-out stays recoverable and does not print transport details',
    (t) async {
      final auth = await _open(t);
      auth.failure = StateError('fixture-private-backend');
      await _submit(t);
      await t.pumpAndSettle();
      expect(find.textContaining('fixture-private-backend'), findsNothing);
      expect(find.text('تعذر إكمال العملية. حاول مرة ثانية.'), findsOneWidget);
      auth.failure = null;
      await _submit(t);
      await t.pumpAndSettle();
      expect(auth.requests, 2);
      expect(_dialog, findsNothing);
    },
  );

  testWidgets(
    '1171 cancel leaves the signed-in profile and makes no service request',
    (t) async {
      final auth = await _open(t);
      await t.tap(find.text(_cancel));
      await t.pumpAndSettle();
      expect(_dialog, findsNothing);
      expect(auth.requests, 0);
      expect(
        find.byKey(const ValueKey('account-notifications-button')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    '1172 sign-out choice is legible and usable at 200 percent in short landscape',
    (t) async {
      final auth = await _open(t, size: const Size(580, 300), scale: 2);
      expect(find.text(_cancel).hitTestable(), findsOneWidget);
      expect(find.text(_confirm).hitTestable(), findsOneWidget);
      expect(auth.requests, 0);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '1173 healthy sign-out changes to the signed-out entry and reports no duplicate request',
    (t) async {
      final auth = await _open(t);
      await _submit(t);
      await t.pumpAndSettle();
      expect(_dialog, findsNothing);
      expect(auth.requests, 1);
      expect(find.text('خلي تقدمك وقوائمك معك دائمًا'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('account-notifications-button')),
        findsNothing,
      );
    },
  );
}
