import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _LocalAccount extends AnimeWitcherAccountController {
  final signIns = <(String, String)>[];
  final newAccounts = <(String, String, String)>[];
  Completer<void>? hold;
  Object? failure;

  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();

  @override
  Future<void> signInWithEmail({
    required String email,
    required String password,
  }) async {
    signIns.add((email, password));
    final wait = hold;
    if (wait != null) await wait.future;
    final error = failure;
    if (error != null) throw error;
  }

  @override
  Future<void> createEmailAccount({
    required String userName,
    required String email,
    required String password,
  }) async => newAccounts.add((userName, email, password));
  final resends = <(String, String)>[];
  Completer<void>? resendHold;
  Object? resendFailure;

  @override
  Future<void> resendEmailVerification({
    required String email,
    required String password,
  }) async {
    resends.add((email, password));
    final wait = resendHold;
    if (wait != null) await wait.future;
    final error = resendFailure;
    if (error != null) throw error;
  }
}

class _LocalNotifications extends NotificationService {
  @override
  void showToast({
    String? title,
    required String message,
    ToastType type = ToastType.info,
    IconData? icon,
    Widget? leading,
    Duration duration = NotificationService.defaultDuration,
    VoidCallback? onAction,
    String? actionLabel,
  }) {}

  @override
  void showSuccess(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = NotificationService.defaultDuration,
  }) {}

  @override
  void showError(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = NotificationService.defaultDuration,
  }) {}
}

const _email = 'البريد الإلكتروني';
const _password = 'كلمة المرور';
const _confirm = 'تأكيد كلمة المرور';
const _signIn = 'تسجيل الدخول';
const _create = 'حساب جديد';
const _username = 'اسم المستخدم';
const _invalid = 'أدخل بريدًا إلكترونيًا صحيحًا.';
const _empty = 'أدخل البريد الإلكتروني وكلمة المرور.';
const _mismatch = 'كلمتا المرور غير متطابقتين.';

Finder _field(String label) => find.byWidgetPredicate(
  (widget) =>
      widget is TextField &&
      (widget.decoration?.labelText == label ||
          widget.decoration?.hintText == label),
);

Finder _submit(String label) => find.widgetWithText(FilledButton, label);

Future<_LocalAccount> _open(WidgetTester t, {double scale = 1}) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    t.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  final controller = _LocalAccount();
  final toasts = _LocalNotifications();
  addTearDown(toasts.dispose);
  await t.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        animeWitcherAccountControllerProvider.overrideWith(() => controller),
        notificationServiceProvider.overrideWithValue(toasts),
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
  return controller;
}

Future<void> _enter(WidgetTester t, String label, String value) async {
  final field = _field(label);
  await t.ensureVisible(field);
  await t.enterText(field, value);
  await t.pumpAndSettle();
}

Future<void> _pick(WidgetTester t, String mode) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await t.pumpAndSettle();
  final target = find.text(mode);
  await Scrollable.ensureVisible(t.element(target), alignment: 0.5);
  await t.pump();
  await t.tap(target);
  await t.pumpAndSettle();
  if (mode == _create) expect(_field(_username), findsOneWidget);
}

Future<void> _tapSubmit(WidgetTester t, [String label = _signIn]) async {
  await t.ensureVisible(_submit(label));
  await t.tap(_submit(label));
  await t.pump();
}

const _resendLabel = 'إعادة إرسال رسالة التحقق';
const _resendPending = 'جارٍ إعادة إرسال رسالة التحقق…';
const _sentAgain = 'تم إرسال رسالة التحقق مرة ثانية.';
const _verifyFirst = 'لم يتم التحقق من البريد الإلكتروني بعد.';

Future<_LocalAccount> _unverified(WidgetTester t) async {
  final auth = await _open(t);
  await _enter(t, _email, 'unverified@example.invalid');
  await _enter(t, _password, 'fixturePass');
  auth.failure = const AnimeWitcherAccountException(
    'email-not-verified',
    'fixture verification pending',
  );
  await _tapSubmit(t);
  await t.pumpAndSettle();
  return auth;
}

Future<Finder> _resendButton(WidgetTester t) async {
  final button = find.widgetWithText(TextButton, _resendLabel);
  expect(button, findsOneWidget);
  await Scrollable.ensureVisible(t.element(button), alignment: 0.5);
  await t.pumpAndSettle();
  return button;
}

void main() {
  testWidgets(
    '1127 Arabic sign-in address is LTR and suppresses predictive replacement',
    (t) async {
      await _open(t);
      final field = _field(_email);
      final control = t.widget<TextField>(field);
      expect(Directionality.of(t.element(field)), TextDirection.rtl);
      expect(control.textDirection, TextDirection.ltr);
      expect(control.autocorrect, isFalse);
      expect(control.enableSuggestions, isFalse);
    },
  );

  testWidgets(
    '1128 sign-in displays the email label after entry and declares saved-password roles',
    (t) async {
      await _open(t);
      await _enter(t, _email, 'current@example.invalid');
      expect(t.widget<TextField>(_field(_email)).decoration?.labelText, _email);
      expect(t.widget<TextField>(_field(_email)).autofillHints, [
        AutofillHints.email,
      ]);
      expect(t.widget<TextField>(_field(_password)).autofillHints, [
        AutofillHints.password,
      ]);
      expect(t.widget<TextField>(_field(_password)).obscureText, isTrue);
    },
  );

  testWidgets(
    '1129 register controls expose new-password roles and cancel autofill on abandonment',
    (t) async {
      await _open(t);
      await _pick(t, _create);
      expect(t.widget<TextField>(_field(_username)).autofillHints, [
        AutofillHints.nickname,
      ]);
      for (final label in [_password, _confirm]) {
        final secured = t.widget<TextField>(_field(label));
        expect(secured.autofillHints, [AutofillHints.newPassword]);
        expect(secured.obscureText, isTrue);
      }
      final group = t.widget<AutofillGroup>(
        find
            .ancestor(
              of: _field(_confirm),
              matching: find.byType(AutofillGroup),
            )
            .first,
      );
      expect(group.onDisposeAction, AutofillContextAction.cancel);
    },
  );

  testWidgets(
    '1130 same-frame sign-in taps dispatch once before the busy UI paints',
    (t) async {
      final auth = await _open(t);
      await _enter(t, _email, 'current@example.invalid');
      await _enter(t, _password, 'fixturePass');
      final gate = auth.hold = Completer<void>();
      await t.ensureVisible(_submit(_signIn));
      final p = t.getCenter(_submit(_signIn));
      await t.tapAt(p);
      await t.tapAt(p);
      await t.pump();
      gate.complete();
      await t.pumpAndSettle();
      expect(auth.signIns, [('current@example.invalid', 'fixturePass')]);
    },
  );

  testWidgets(
    '1131 sign-in address and password cannot be modified during a pending request',
    (t) async {
      final auth = await _open(t);
      await _enter(t, _email, 'current@example.invalid');
      await _enter(t, _password, 'fixturePass');
      final gate = auth.hold = Completer<void>();
      await _tapSubmit(t);
      final emailDisabled = t.widget<TextField>(_field(_email)).enabled;
      final passwordDisabled = t.widget<TextField>(_field(_password)).enabled;
      final pending = find.byType(CircularProgressIndicator).evaluate().length;
      gate.complete();
      await t.pumpAndSettle();
      expect(emailDisabled, false);
      expect(passwordDisabled, false);
      expect(pending, 1);
      expect(t.widget<TextField>(_field(_email)).enabled, true);
    },
  );

  testWidgets(
    '1132 missing required values are readable next to fields and clear with new input',
    (t) async {
      final auth = await _open(t);
      await _tapSubmit(t);
      await t.pumpAndSettle();
      expect(find.text(_empty), findsOneWidget);
      expect(auth.signIns, isEmpty);
      await _enter(t, _email, 'current@example.invalid');
      expect(find.text(_empty), findsNothing);
    },
  );

  testWidgets(
    '1133 invalid email leaves draft unchanged and never dispatches sign-in',
    (t) async {
      final auth = await _open(t);
      await _enter(t, _email, 'invalid');
      await _enter(t, _password, 'fixturePass');
      await _tapSubmit(t);
      await t.pumpAndSettle();
      expect(find.text(_invalid), findsOneWidget);
      expect(auth.signIns, isEmpty);
      expect(t.widget<TextField>(_field(_email)).controller?.text, 'invalid');
    },
  );

  testWidgets(
    '1134 provider failure stays visible by sign-in without printing fixture secrets',
    (t) async {
      final auth = await _open(t);
      await _enter(t, _email, 'current@example.invalid');
      await _enter(t, _password, 'fixturePass');
      auth.failure = const AnimeWitcherAccountException(
        'invalid-credentials',
        'fixture private error',
      );
      await _tapSubmit(t);
      await t.pumpAndSettle();
      expect(find.textContaining('fixture private error'), findsNothing);
      final banner = find.byIcon(Icons.error_outline_rounded);
      expect(banner, findsOneWidget);
      expect(t.takeException(), isNull);
      await _enter(t, _password, 'fixedPass');
      expect(banner, findsNothing);
    },
  );

  testWidgets(
    '1135 switching between sign-in and registration preserves email, not the password',
    (t) async {
      await _open(t);
      await _enter(t, _email, 'current@example.invalid');
      await _enter(t, _password, 'fixturePass');
      await _pick(t, _create);
      expect(
        t.widget<TextField>(_field(_email)).controller?.text,
        'current@example.invalid',
      );
      expect(t.widget<TextField>(_field(_password)).controller?.text, isEmpty);
      expect(t.widget<TextField>(_field(_confirm)).controller?.text, isEmpty);
    },
  );

  testWidgets(
    '1136 healthy sign-in still supports custom domains for existing accounts',
    (t) async {
      final auth = await _open(t);
      await _enter(t, _email, '  current@example.invalid  ');
      await _enter(t, _password, 'fixturePass');
      await _tapSubmit(t);
      await t.pumpAndSettle();
      expect(auth.signIns, [('current@example.invalid', 'fixturePass')]);
      expect(auth.newAccounts, isEmpty);
    },
  );

  testWidgets(
    '1137 mismatched registration never dispatches and preserves the problematic draft',
    (t) async {
      final auth = await _open(t);
      await _pick(t, _create);
      await _enter(t, _username, 'ViewerName');
      await _enter(t, _email, 'fixture@gmail.com');
      await _enter(t, _password, 'fixturePass');
      await _enter(t, _confirm, 'notMatched');
      await _tapSubmit(t, 'إنشاء الحساب');
      await t.pumpAndSettle();
      expect(find.text(_mismatch), findsOneWidget);
      expect(auth.newAccounts, isEmpty);
      expect(
        t.widget<TextField>(_field(_confirm)).controller?.text,
        'notMatched',
      );
    },
  );

  testWidgets(
    '1185 verification-only sign-in failure leaves a persistent resend action next to instructions',
    (t) async {
      final auth = await _unverified(t);
      expect(find.text(_verifyFirst), findsOneWidget);
      expect((await _resendButton(t)).hitTestable(), findsOneWidget);
      expect(auth.resends, isEmpty);
    },
  );

  testWidgets(
    '1186 changing the email clears the verification action for the previous address',
    (t) async {
      final auth = await _unverified(t);
      await _resendButton(t);
      await _enter(t, _email, 'other@example.invalid');
      expect(find.text(_resendLabel), findsNothing);
      expect(auth.resends, isEmpty);
    },
  );

  testWidgets(
    '1187 repeated same-frame verification clicks send one request for the entered address',
    (t) async {
      final auth = await _unverified(t);
      final button = await _resendButton(t);
      final gate = auth.resendHold = Completer<void>();
      final at = t.getCenter(button);
      await t.tapAt(at);
      await t.tapAt(at);
      await t.pump();
      gate.complete();
      await t.pumpAndSettle();
      expect(auth.resends, [('unverified@example.invalid', 'fixturePass')]);
    },
  );

  testWidgets(
    '1188 while verification is pending the draft cannot change and the request is visible',
    (t) async {
      final auth = await _unverified(t);
      final button = await _resendButton(t);
      final gate = auth.resendHold = Completer<void>();
      await t.tap(button);
      await t.pump();
      final disabled = t.widget<TextField>(_field(_email)).enabled == false;
      final labeled = find.text(_resendPending).evaluate().isNotEmpty;
      gate.complete();
      await t.pumpAndSettle();
      expect(disabled, isTrue);
      expect(labeled, isTrue);
    },
  );

  testWidgets(
    '1189 verification cooldown is readable inline and preserves the draft for later retry',
    (t) async {
      final auth = await _unverified(t);
      auth.resendFailure = const AnimeWitcherAccountException(
        'verification-cooldown',
        'fixture-private',
      );
      await t.tap(await _resendButton(t));
      await t.pumpAndSettle();
      expect(
        find.text('يمكنك طلب رسالة تفعيل جديدة بعد مرور 60 ثانية.'),
        findsOneWidget,
      );
      expect(find.textContaining('fixture-private'), findsNothing);
      expect(
        t.widget<TextField>(_field(_email)).controller?.text,
        'unverified@example.invalid',
      );
      expect(find.text(_resendLabel), findsOneWidget);
    },
  );

  testWidgets(
    '1190 after a completed resend the user sees a stable success acknowledgement',
    (t) async {
      await _unverified(t);
      await t.tap(await _resendButton(t));
      await t.pumpAndSettle();
      expect(find.text(_sentAgain), findsOneWidget);
      expect(find.text(_resendLabel), findsNothing);
    },
  );

  testWidgets(
    '1191 wrong credentials still do not present any verification resend action',
    (t) async {
      final auth = await _open(t);
      await _enter(t, _email, 'current@example.invalid');
      await _enter(t, _password, 'fixturePass');
      auth.failure = const AnimeWitcherAccountException(
        'invalid-credentials',
        'fixture-only',
      );
      await _tapSubmit(t);
      await t.pumpAndSettle();
      expect(find.text(_resendLabel), findsNothing);
      expect(
        find.text('البريد الإلكتروني أو كلمة المرور غير صحيحة.'),
        findsOneWidget,
      );
      expect(auth.resends, isEmpty);
    },
  );
}
