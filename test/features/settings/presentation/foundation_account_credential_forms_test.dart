import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/features/settings/presentation/account_management_screens.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _profile = AnimeWitcherProfile(
  documentId: 'fixture-profile',
  uid: 'fixture-user',
  signInMethod: AnimeWitcherSignInMethod.email,
  email: 'previous@example.test',
);

class _Account extends AnimeWitcherAccountController {
  final mailRequests = <String>[];
  int passwordRequests = 0;
  Completer<void>? gate;

  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot(profile: _profile);

  @override
  Future<void> requestEmailChange({
    required String newEmail,
    required String currentPassword,
  }) async {
    mailRequests.add(newEmail);
    final waiting = gate;
    if (waiting != null) await waiting.future;
  }

  @override
  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    passwordRequests++;
    final waiting = gate;
    if (waiting != null) await waiting.future;
  }
}

const _email = 'البريد الإلكتروني الجديد';
const _current = 'كلمة المرور الحالية';
const _new = 'كلمة المرور الجديدة';
const _confirm = 'تأكيد كلمة المرور الجديدة';
const _emailAction = 'إرسال رابط التحقق';
const _passwordAction = 'تغيير كلمة المرور';

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

Future<_Account> _open(
  WidgetTester tester, {
  bool password = false,
  Locale locale = const Locale('ar'),
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    tester.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  final notifier = _Account();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountControllerProvider.overrideWith(() => notifier),
      ],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<bool>(
                    builder: (_) => password
                        ? const AnimeWitcherChangePasswordScreen(
                            profile: _profile,
                          )
                        : const AnimeWitcherChangeEmailScreen(
                            profile: _profile,
                          ),
                  ),
                ),
                child: const Text('فتح'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('فتح'));
  await tester.pumpAndSettle();
  return notifier;
}

Future<void> _typeEmail(
  WidgetTester t, {
  String address = 'new@example.test',
}) async {
  await t.enterText(_field(_email), address);
  await t.enterText(_field(_current), 'dummy-current');
}

Future<void> _typePassword(
  WidgetTester t, {
  String confirm = 'dummy-new',
  bool enterCurrent = true,
}) async {
  if (enterCurrent) await t.enterText(_field(_current), 'dummy-current');
  await t.enterText(_field(_new), 'dummy-new');
  await t.enterText(_field(_confirm), confirm);
}

Finder _submit(bool password) => find.ancestor(
  of: find.text(password ? _passwordAction : _emailAction),
  matching: find.byWidgetPredicate((widget) => widget is FilledButton),
);

void main() {
  testWidgets('English email validation stays on the form', (t) async {
    final account = await _open(t, locale: const Locale('en'));
    final email = _field('New email address');
    expect(t.widget<TextField>(email).textDirection, TextDirection.ltr);
    await t.enterText(email, 'not-an-address');
    await t.enterText(_field('Current password'), 'dummy-current');
    await t.tap(find.text('Send verification link'));
    await t.pumpAndSettle();
    expect(find.text('Enter a valid email address.'), findsOneWidget);
    expect(account.mailRequests, isEmpty);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    '1100 the Arabic email editor keeps address character order and disables substitutions',
    (t) async {
      await _open(t);
      final email = t.widget<TextField>(_field(_email));
      expect(email.textDirection, TextDirection.ltr);
      expect(email.autocorrect, isFalse);
      expect(email.enableSuggestions, isFalse);
    },
  );

  testWidgets('1101 rapid taps start just one verification request', (t) async {
    final account = await _open(t);
    final held = account.gate = Completer<void>();
    await _typeEmail(t);
    final point = t.getCenter(_submit(false));
    await t.tapAt(point);
    await t.tapAt(point);
    await t.pump();
    expect(account.mailRequests, ['new@example.test']);
    held.complete();
    await t.pumpAndSettle();
    expect(find.text('فتح').hitTestable(), findsOneWidget);
  });

  testWidgets(
    '1102 verification cannot sign out behind a dismissed change-email form',
    (t) async {
      final account = await _open(t);
      final held = account.gate = Completer<void>();
      await _typeEmail(t);
      await t.tap(_submit(false));
      await t.pump();
      await t.binding.handlePopRoute();
      await t.pump(const Duration(milliseconds: 350));
      expect(find.byType(AnimeWitcherChangeEmailScreen), findsOneWidget);
      held.complete();
      await t.pumpAndSettle();
      expect(find.text('فتح').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    '1103 a rejected request restores email editing without losing the draft',
    (t) async {
      final account = await _open(t);
      final held = account.gate = Completer<void>();
      await _typeEmail(t);
      await t.tap(_submit(false));
      await t.pump();
      expect(t.widget<TextField>(_field(_email)).readOnly, isTrue);
      expect(t.widget<TextField>(_field(_current)).readOnly, isTrue);
      held.completeError(
        const AnimeWitcherAccountException(
          'network-or-server-error',
          'fixture',
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(t.widget<TextField>(_field(_email)).readOnly, isFalse);
      expect(
        t.widget<TextField>(_field(_email)).controller!.text,
        'new@example.test',
      );
      expect(t.widget<FilledButton>(_submit(false)).onPressed, isNotNull);
      expect(
        find.text('تعذّر الاتصال بخادم AnimeWitcher. حاول مرة ثانية.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    '1104 new password fields are eligible for generation instead of current-password autofill',
    (t) async {
      await _open(t, password: true);
      expect(t.widget<TextField>(_field(_current)).autofillHints, [
        AutofillHints.password,
      ]);
      expect(t.widget<TextField>(_field(_new)).autofillHints, [
        AutofillHints.newPassword,
      ]);
      expect(t.widget<TextField>(_field(_confirm)).autofillHints, [
        AutofillHints.newPassword,
      ]);
    },
  );

  testWidgets('1105 rapid taps start only one password mutation', (t) async {
    final account = await _open(t, password: true);
    final held = account.gate = Completer<void>();
    await _typePassword(t);
    final point = t.getCenter(_submit(true));
    await t.tapAt(point);
    await t.tapAt(point);
    await t.pump();
    expect(account.passwordRequests, 1);
    held.complete();
    await t.pumpAndSettle();
    expect(find.text('فتح').hitTestable(), findsOneWidget);
  });

  testWidgets(
    '1106 a missing current password is caught before dispatching a mutation',
    (t) async {
      final account = await _open(t, password: true);
      await _typePassword(t, enterCurrent: false);
      await t.tap(_submit(true));
      await t.pumpAndSettle();
      expect(account.passwordRequests, 0);
      expect(find.byType(AnimeWitcherChangePasswordScreen), findsOneWidget);
    },
  );

  testWidgets('1107 malformed email does not start account verification', (
    t,
  ) async {
    final account = await _open(t);
    await _typeEmail(t, address: 'invalid-account');
    await t.tap(_submit(false));
    await t.pumpAndSettle();
    expect(account.mailRequests, isEmpty);
    expect(find.byType(AnimeWitcherChangeEmailScreen), findsOneWidget);
  });

  testWidgets(
    '1108 a mismatched confirmation still cannot change the password',
    (t) async {
      final account = await _open(t, password: true);
      await _typePassword(t, confirm: 'different-dummy');
      await t.tap(_submit(true));
      await t.pumpAndSettle();
      expect(account.passwordRequests, 0);
      expect(find.byType(AnimeWitcherChangePasswordScreen), findsOneWidget);
    },
  );

  testWidgets(
    '1109 the unchanged address does not start another email verification',
    (t) async {
      final account = await _open(t);
      await _typeEmail(t, address: ' Previous@Example.Test ');
      await t.tap(_submit(false));
      await t.pumpAndSettle();
      expect(account.mailRequests, isEmpty);
      expect(find.byType(AnimeWitcherChangeEmailScreen), findsOneWidget);
    },
  );
}
