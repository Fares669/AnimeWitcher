import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _LocalResetService extends AnimeWitcherAccountService {
  _LocalResetService(MemoryStorageService store)
    : super(storage: store, secureStorage: SecureTokenStorage(store));

  final requests = <String>[];
  Completer<void>? hold;
  Object? failure;

  @override
  Future<AnimeWitcherAccountSnapshot> restoreCachedSession() async =>
      const AnimeWitcherAccountSnapshot();

  @override
  bool get hasRestorableSession => false;

  @override
  Future<void> sendPasswordResetEmail(String email) async {
    requests.add(email);
    final waiting = hold;
    if (waiting != null) await waiting.future;
    final error = failure;
    if (error != null) throw error;
  }
}

class _LocalNotice extends NotificationService {
  final successes = <String>[];
  final errors = <String>[];

  @override
  void showSuccess(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = NotificationService.defaultDuration,
  }) => successes.add(message);

  @override
  void showError(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = NotificationService.defaultDuration,
  }) => errors.add(message);
}

const _title = 'استعادة كلمة المرور';
const _reset = 'نسيت كلمة المرور؟';
const _send = 'إرسال';
const _pending = 'جارٍ الإرسال…';
const _email = 'البريد الإلكتروني';
const _reply = 'إذا كان البريد مرتبطًا بحساب، فسيصلك رابط استعادة كلمة المرور.';

final _dialog = find.byType(AlertDialog);
final _field = find.descendant(of: _dialog, matching: find.byType(TextField));
final _screen = find.byType(AnimeWitcherAccountScreen);

Future<(_LocalResetService, _LocalNotice)> _open(
  WidgetTester t, {
  Size size = const Size(390, 844),
  double scale = 1,
  String? preset,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    t.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  final service = _LocalResetService(MemoryStorageService());
  final notices = _LocalNotice();
  addTearDown(notices.dispose);
  await t.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        animeWitcherAccountServiceProvider.overrideWithValue(service),
        notificationServiceProvider.overrideWithValue(notices),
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
  if (preset != null) {
    final address = find.byWidgetPredicate(
      (w) =>
          w is TextField &&
          (w.decoration?.labelText == _email ||
              w.decoration?.hintText == _email),
    );
    await Scrollable.ensureVisible(t.element(address), alignment: 0.5);
    await t.pump();
    await t.enterText(address, preset);
    await t.pumpAndSettle();
  }
  await Scrollable.ensureVisible(t.element(find.text(_reset)), alignment: 0.5);
  await t.pump();
  await t.tap(find.text(_reset));
  await t.pumpAndSettle();
  expect(_dialog, findsOneWidget);
  return (service, notices);
}

Future<void> _type(WidgetTester t, String email) async {
  await t.ensureVisible(_field);
  await t.pump();
  await t.enterText(_field, email);
  await t.pumpAndSettle();
}

Future<void> _submit(WidgetTester t) async {
  final target = find.widgetWithText(FilledButton, _send);
  await t.ensureVisible(target);
  await t.pump();
  await t.tap(target);
  await t.pump();
}

void main() {
  testWidgets(
    '1138 password-reset email preserves an existing draft and runs LTR in Arabic',
    (t) async {
      final (service, _) = await _open(t, preset: 'viewer@example.invalid');
      final shown = t.widget<TextField>(_field);
      expect(shown.controller?.text, 'viewer@example.invalid');
      expect(shown.textDirection, TextDirection.ltr);
      expect(shown.autocorrect, isFalse);
      expect(service.requests, isEmpty);
    },
  );

  testWidgets(
    '1139 malformed reset address stays in the dialog and never dispatches',
    (t) async {
      final (service, _) = await _open(t);
      await _type(t, 'bad-address');
      await _submit(t);
      await t.pumpAndSettle();
      expect(find.text('أدخل بريدًا إلكترونيًا صحيحًا.'), findsOneWidget);
      expect(t.widget<TextField>(_field).controller?.text, 'bad-address');
      expect(service.requests, isEmpty);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '1140 an in-progress password reset stays visible and blocks Back and repeat taps',
    (t) async {
      final (service, notice) = await _open(t);
      await _type(t, 'viewer@example.invalid');
      final gate = service.hold = Completer<void>();
      final at = t.getCenter(find.text(_send));
      await t.tapAt(at);
      await t.tapAt(at);
      await t.pump();
      await t.pump(const Duration(milliseconds: 350));
      await t.binding.handlePopRoute();
      await t.pump();
      await t.pump(const Duration(milliseconds: 350));
      final pendingWasVisible = find
          .text(_pending)
          .hitTestable()
          .evaluate()
          .isNotEmpty;
      final fieldDisabled =
          _field.evaluate().isNotEmpty &&
          t.widget<TextField>(_field).enabled == false;
      gate.complete();
      await t.pumpAndSettle();
      expect(pendingWasVisible, isTrue);
      expect(fieldDisabled, isTrue);
      expect(service.requests, ['viewer@example.invalid']);
      expect(notice.successes, [_reply]);
    },
  );

  testWidgets(
    '1141 password-reset transport errors remain beside the editable address for retry',
    (t) async {
      final (service, notice) = await _open(t);
      await _type(t, 'viewer@example.invalid');
      service.failure = StateError('fixture-only-private-network-info');
      await _submit(t);
      await t.pumpAndSettle();
      expect(find.text('تعذر إكمال العملية. حاول مرة ثانية.'), findsOneWidget);
      expect(
        find.textContaining('fixture-only-private-network-info'),
        findsNothing,
      );
      expect(
        t.widget<TextField>(_field).controller?.text,
        'viewer@example.invalid',
      );
      service.failure = null;
      await _submit(t);
      await t.pumpAndSettle();
      expect(service.requests, [
        'viewer@example.invalid',
        'viewer@example.invalid',
      ]);
      expect(notice.successes, [_reply]);
    },
  );

  testWidgets(
    '1142 reset does not disclose whether the address belongs to an account',
    (t) async {
      final (service, notice) = await _open(t);
      await _type(t, 'viewer@example.invalid');
      service.failure = const AnimeWitcherAccountException(
        'invalid-credentials',
        'fixture address unknown',
      );
      await _submit(t);
      await t.pumpAndSettle();
      expect(_dialog, findsNothing);
      expect(notice.successes, [_reply]);
      expect(notice.errors, isEmpty);
      final container = ProviderScope.containerOf(
        t.element(_screen),
        listen: false,
      );
      expect(
        container.read(animeWitcherAccountControllerProvider).hasError,
        isFalse,
      );
    },
  );

  testWidgets(
    '1143 cancel makes no reset request and leaves the account draft untouched',
    (t) async {
      final (service, notice) = await _open(
        t,
        preset: 'initial@example.invalid',
      );
      await _type(t, 'different@example.invalid');
      await t.tap(find.text('إلغاء'));
      await t.pumpAndSettle();
      expect(service.requests, isEmpty);
      expect(notice.successes, isEmpty);
      expect(_dialog, findsNothing);
      expect(find.text('initial@example.invalid'), findsOneWidget);
    },
  );

  testWidgets(
    '1144 both password-reset actions remain visible at 200 percent in short landscape',
    (t) async {
      final (service, _) = await _open(t, size: const Size(580, 300), scale: 2);
      expect(find.text(_title), findsOneWidget);
      expect(find.text('إلغاء').hitTestable(), findsOneWidget);
      expect(find.text(_send).hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
      expect(service.requests, isEmpty);
    },
  );

  testWidgets(
    '1145 keyboard action submits a trimmed reset address exactly once',
    (t) async {
      final (service, notice) = await _open(t);
      await _type(t, '  viewer@example.invalid  ');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(service.requests, ['viewer@example.invalid']);
      expect(notice.successes, [_reply]);
      expect(t.takeException(), isNull);
    },
  );
}
