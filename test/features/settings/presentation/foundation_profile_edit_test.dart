import 'dart:async';
import 'dart:typed_data';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/features/settings/presentation/account_management_screens.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _LocalAccount extends AnimeWitcherAccountController {
  static const profile = AnimeWitcherProfile(
    documentId: 'fixture-only',
    uid: 'fixture-only',
    signInMethod: AnimeWitcherSignInMethod.email,
    userName: 'Viewer Name',
    bio: 'بيانات تجريبية',
    country: 'الأردن',
    birthYear: '2000',
  );

  final saves = <(String, String, String, String)>[];
  Completer<void>? hold;
  Object? failure;

  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot(profile: profile);

  @override
  Future<void> updateProfile({
    required String userName,
    required String bio,
    required String country,
    required String birthYear,
    Uint8List? avatarBytes,
    Uint8List? coverBytes,
  }) async {
    saves.add((userName, bio, country, birthYear));
    final wait = hold;
    if (wait != null) await wait.future;
    final error = failure;
    if (error != null) throw error;
  }
}

class _LocalNotices extends NotificationService {
  @override
  void showError(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = NotificationService.defaultDuration,
  }) {}
}

const _name = 'اسم المستخدم';
const _bio = 'النبذة';
const _year = 'سنة الميلاد';
const _country = 'الدولة';
const _leave = 'تجاهل التغييرات؟';
final _editor = find.byType(AnimeWitcherProfileEditScreen);
final _save = find.widgetWithText(FilledButton, 'حفظ التغييرات');

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

Future<_LocalAccount> _open(WidgetTester t) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    t.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  final account = _LocalAccount();
  final notices = _LocalNotices();
  addTearDown(notices.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountControllerProvider.overrideWith(() => account),
        notificationServiceProvider.overrideWithValue(notices),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<bool>(
                  builder: (_) => const AnimeWitcherProfileEditScreen(
                    profile: _LocalAccount.profile,
                  ),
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
  return account;
}

Future<void> _type(WidgetTester t, String label, String value) async {
  final control = _field(label);
  await Scrollable.ensureVisible(t.element(control), alignment: 0.5);
  await t.pump();
  await t.enterText(control, value);
  await t.pumpAndSettle();
}

Future<void> _revealSave(WidgetTester t) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await t.pumpAndSettle();
  await Scrollable.ensureVisible(t.element(_save), alignment: 0.5);
  await t.pump();
}

Future<void> _submit(WidgetTester t) async {
  await _revealSave(t);
  await t.tap(_save);
  await t.pump();
}

void main() {
  testWidgets(
    '1151 unchanged profile leaves without warning and cannot write redundant data',
    (t) async {
      final auth = await _open(t);
      await _revealSave(t);
      final noWrite = t.widget<FilledButton>(_save).onPressed == null;
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(noWrite, isTrue);
      expect(_editor, findsNothing);
      expect(find.text(_leave), findsNothing);
      expect(auth.saves, isEmpty);
    },
  );

  testWidgets(
    '1152 Back offers explicit discard for an unsaved profile without losing its draft',
    (t) async {
      final auth = await _open(t);
      await _type(t, _bio, 'نبذة جديدة');
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text(_leave), findsOneWidget);
      await t.tap(find.text('متابعة التعديل'));
      await t.pumpAndSettle();
      expect(t.widget<TextField>(_field(_bio)).controller?.text, 'نبذة جديدة');
      expect(auth.saves, isEmpty);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await t.tap(find.text('تجاهل'));
      await t.pumpAndSettle();
      expect(_editor, findsNothing);
      expect(auth.saves, isEmpty);
    },
  );

  testWidgets(
    '1153 profile gesture storm only starts one update before repaint',
    (t) async {
      final auth = await _open(t);
      await _type(t, _bio, 'نبذة جديدة');
      final gate = auth.hold = Completer<void>();
      await _revealSave(t);
      final at = t.getCenter(_save);
      await t.tapAt(at);
      await t.tapAt(at);
      await t.pump();
      gate.complete();
      await t.pumpAndSettle();
      expect(auth.saves, hasLength(1));
    },
  );

  testWidgets(
    '1154 account profile fields and route are stable while a save is pending',
    (t) async {
      final auth = await _open(t);
      await _type(t, _bio, 'نبذة جديدة');
      final gate = auth.hold = Completer<void>();
      await _submit(t);
      final readOnly = t.widget<TextField>(_field(_bio)).readOnly;
      await t.binding.handlePopRoute();
      await t.pump();
      await t.pump(const Duration(milliseconds: 350));
      final stayed = _editor.evaluate().isNotEmpty;
      gate.complete();
      await t.pumpAndSettle();
      expect(readOnly, isTrue);
      expect(stayed, isTrue);
      expect(auth.saves, hasLength(1));
      expect(_editor, findsNothing);
    },
  );

  testWidgets(
    '1155 profile update failure leaves a readable error and the actual editable draft',
    (t) async {
      final auth = await _open(t);
      await _type(t, _bio, 'نبذة جديدة');
      auth.failure = StateError('fixture-secret');
      await _submit(t);
      await t.pumpAndSettle();
      expect(find.text('تعذر إكمال العملية. حاول مرة ثانية.'), findsOneWidget);
      expect(find.textContaining('fixture-secret'), findsNothing);
      expect(t.widget<TextField>(_field(_bio)).controller?.text, 'نبذة جديدة');
      expect(t.widget<TextField>(_field(_bio)).readOnly, isFalse);
      auth.failure = null;
      await _submit(t);
      await t.pumpAndSettle();
      expect(auth.saves, hasLength(2));
      expect(_editor, findsNothing);
    },
  );

  testWidgets(
    '1156 Arabic-Indic birth-year input is normalized before profile submission',
    (t) async {
      final auth = await _open(t);
      await _type(t, _year, '١٩٩٩');
      await _submit(t);
      await t.pumpAndSettle();
      expect(auth.saves.single.$4, '1999');
    },
  );

  testWidgets(
    '1157 invalid year is explained locally and never calls profile update',
    (t) async {
      final auth = await _open(t);
      await _type(t, _year, '2026');
      await _submit(t);
      await t.pumpAndSettle();
      expect(
        find.text('يجب أن تكون سنة الميلاد بين 1970 و2020.'),
        findsOneWidget,
      );
      expect(auth.saves, isEmpty);
      expect(_editor, findsOneWidget);
    },
  );

  testWidgets(
    '1158 a healthy edit still sends the chosen country and retains the other facts',
    (t) async {
      final auth = await _open(t);
      await _type(t, _country, 'فلسطين');
      await _submit(t);
      await t.pumpAndSettle();
      expect(auth.saves, [('Viewer Name', 'بيانات تجريبية', 'فلسطين', '2000')]);
      expect(_editor, findsNothing);
    },
  );

  testWidgets(
    '1159 a short profile name is explained locally and never calls profile update',
    (t) async {
      final auth = await _open(t);
      await _type(t, _name, 'ABC');
      await _submit(t);
      await t.pumpAndSettle();
      expect(
        find.text('يجب أن يتكون اسم المستخدم من 5 إلى 25 حرفًا.'),
        findsOneWidget,
      );
      expect(auth.saves, isEmpty);
      expect(_editor, findsOneWidget);
    },
  );
}
