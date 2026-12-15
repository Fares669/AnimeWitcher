import 'dart:async';
import 'dart:typed_data';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_config.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/account_management_screens.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/account_notifications_button.dart';
// Match the app's Material compatibility path.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/inert_account_sections.dart';

const _owner = AnimeWitcherProfile(
  documentId: 'alpha',
  uid: 'one',
  userName: 'قارئ أصلي',
  bio: 'قراءات مصطنعة',
  country: 'الأردن',
  birthYear: '1993',
  signInMethod: AnimeWitcherSignInMethod.email,
);
final _other = _owner.copyWith(
  uid: 'two',
  userName: 'قارئ بديل',
  bio: 'نبذة مختلفة',
);
const _saved = 'تم تحديث الملف الشخصي للحساب.';
const _title = 'تعديل الملف الشخصي';
const _name = 'اسم المستخدم';
const _bio = 'النبذة';
const _country = 'الدولة';
const _year = 'سنة الميلاد';
const _draft = 'نبذة تجريبية جديدة';
const _changed = 'تغيّر الحساب. افتح تعديل الملف الشخصي من جديد.';
const _cover = 'نافذة جديدة';
const _capture = ValueKey('profile-ownership');
final _tile = find.widgetWithText(SettingsTile, _title);
final _screen = find.byType(AnimeWitcherProfileEditScreen);
final _save = find.widgetWithText(FilledButton, 'حفظ التغييرات');
final _discard = find.widgetWithText(FilledButton, 'تجاهل');
final _resume = find.widgetWithText(TextButton, 'متابعة التعديل');
Finder _field(String name) => find.byWidgetPredicate(
  (w) => w is TextField && w.decoration?.labelText == name,
);

// Only the editable display fields are recorded; all backend services and
// external account sections are disabled, and no image files are picked.
class _Profiles extends AnimeWitcherAccountController {
  final saves = <({String name, String bio, String country, String year})>[];
  final notices = NotificationService();
  Completer<void>? gate;
  final visible = ValueNotifier(true);
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot(profile: _owner);
  void publish(AnimeWitcherProfile? profile) =>
      state = AsyncData(AnimeWitcherAccountSnapshot(profile: profile));
  @override
  Future<void> updateProfile({
    required String userName,
    required String bio,
    required String country,
    required String birthYear,
    Uint8List? avatarBytes,
    Uint8List? coverBytes,
  }) async {
    expect(avatarBytes, isNull);
    expect(coverBytes, isNull);
    saves.add((name: userName, bio: bio, country: country, year: birthYear));
    await gate?.future;
  }
}

Future<void> _tap(WidgetTester t, Finder target) async {
  await t.tap(target);
  await t.pumpAndSettle();
}

Future<void> _show(WidgetTester t, Finder target) async {
  await Scrollable.ensureVisible(t.element(target), alignment: .5);
  await t.pumpAndSettle();
}

Future<void> _type(WidgetTester t, String field, String draft) async {
  final input = _field(field);
  await _show(t, input);
  await t.enterText(input, draft);
  await t.pumpAndSettle();
  FocusManager.instance.primaryFocus?.unfocus();
  await t.pumpAndSettle();
}

Future<void> _push(WidgetTester t, Finder from) async {
  unawaited(
    Navigator.of(t.element(from)).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => const Scaffold(body: Text(_cover)),
      ),
    ),
  );
  await t.pumpAndSettle();
  expect(find.text(_cover), findsOneWidget);
}

Future<_Profiles> _open(
  WidgetTester t, {
  bool edit = true,
  bool write = true,
  Size size = const Size(390, 844),
  double scale = 1,
}) async {
  final n = _Profiles();
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(t.view.reset);
  addTearDown(n.notices.clearToasts);
  addTearDown(n.visible.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountControllerProvider.overrideWith(() => n),
        ...inertAccountSections(),
        accountNotificationCountProvider.overrideWith((_) async => 0),
        notificationServiceProvider.overrideWithValue(n.notices),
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
            child: ValueListenableBuilder<bool>(
              valueListenable: n.visible,
              child: child!,
              builder: (_, active, content) =>
                  TickerMode(enabled: active, child: content!),
            ),
          ),
        ),
        home: const AnimeWitcherAccountScreen(),
      ),
    ),
  );
  await t.pumpAndSettle();
  await _show(t, _tile);
  if (!edit) return n;
  await _tap(t, _tile);
  expect(_screen, findsOneWidget);
  if (write) {
    await _type(t, _bio, _draft);
    await _show(t, _save);
  }
  return n;
}

void main() {
  setUpAll(loadArabicSurfaceFonts);
  group(
    'Profile route safety',
    skip: !AnimeWitcherAccountConfig.firebaseConfigured,
    () {
      testWidgets(
        'A retained edit tile cannot reopen an older profile after a replacement',
        (t) async {
          final n = await _open(t, edit: false);
          final stale = t.widget<SettingsTile>(_tile).onTap!;
          n.publish(_other);
          await t.pumpAndSettle();
          stale();
          await t.pumpAndSettle();
          expect(_screen, findsNothing);
          await _tap(t, _tile);
          expect(
            t.widget<TextField>(_field(_name)).controller?.text,
            _other.userName,
          );
        },
      );
      testWidgets(
        'A covered Account page cannot navigate over another screen with a delayed edit event',
        (t) async {
          await _open(t, edit: false);
          final stale = t.widget<SettingsTile>(_tile).onTap!;
          await _push(t, _tile);
          stale();
          await t.pumpAndSettle();
          expect(find.text(_cover), findsOneWidget);
          expect(_screen, findsNothing);
        },
      );
      testWidgets(
        'A new account sees neither the former draft nor a still-enabled Save',
        (t) async {
          final n = await _open(t);
          n.publish(_other);
          await t.pumpAndSettle();
          await captureArabicSurface(t, _capture, 'profile-expired');
          expect(find.text(_draft), findsNothing);
          expect(_save, findsNothing);
          expect(find.text(_changed), findsOneWidget);
          expect(
            t.getSemantics(find.text(_changed)).flagsCollection.isLiveRegion,
            isTrue,
          );
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          expect(_screen, findsNothing);
          expect(_discard, findsNothing);
          expect(n.saves, isEmpty);
          await _tap(t, _tile);
          expect(
            t.widget<TextField>(_field(_bio)).controller?.text,
            _other.bio,
          );
        },
      );
      testWidgets(
        'A cached button cannot send a dirty draft to a different document before repaint',
        (t) async {
          final n = await _open(t);
          final stale = t.widget<FilledButton>(_save).onPressed!;
          n.publish(_owner.copyWith(documentId: 'replacement'));
          stale();
          await t.pumpAndSettle();
          expect(n.saves, isEmpty);
          expect(n.notices.toasts, isEmpty);
        },
      );
      testWidgets(
        'Sign-out followed immediately by the same owner does not revive an old draft',
        (t) async {
          final n = await _open(t);
          final stale = t.widget<FilledButton>(_save).onPressed!;
          n.publish(null);
          n.publish(_owner);
          await t.pumpAndSettle();
          stale();
          await t.pumpAndSettle();
          expect(n.saves, isEmpty);
          expect(find.text(_changed), findsOneWidget);
        },
      );
      testWidgets(
        'Keyboard Done cannot save underneath the discard confirmation',
        (t) async {
          final n = await _open(t);
          final submit = t.widget<TextField>(_field(_year)).onSubmitted!;
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          expect(_resume, findsOneWidget);
          submit('1993');
          await t.pumpAndSettle();
          expect(n.saves, isEmpty);
          expect(_resume, findsOneWidget);
          await _tap(t, _resume);
          expect(t.widget<TextField>(_field(_bio)).controller?.text, _draft);
        },
      );
      testWidgets(
        'An inactive navigation branch cannot save while its page still owns a navigator',
        (t) async {
          final n = await _open(t);
          final stale = t.widget<FilledButton>(_save).onPressed!;
          n.visible.value = false;
          await t.pump();
          stale();
          await t.pump();
          expect(n.saves, isEmpty);
          n.visible.value = true;
          await t.pumpAndSettle();
          await _tap(t, _save);
          expect(n.saves.single.bio, _draft);
        },
      );
      testWidgets(
        'A delayed Save under a covering page waits for explicit action after Back',
        (t) async {
          final n = await _open(t);
          final stale = t.widget<FilledButton>(_save).onPressed!;
          await _push(t, _save);
          stale();
          await t.pumpAndSettle();
          expect(n.saves, isEmpty);
          expect(find.text(_cover), findsOneWidget);
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          await _tap(t, _save);
          expect(n.saves.single.bio, _draft);
        },
      );
      testWidgets(
        'A completed update removes only its own covered editor without a misplaced success toast',
        (t) async {
          final n = await _open(t);
          final gate = n.gate = Completer<void>();
          await t.tap(_save);
          await t.pump();
          await _push(t, _screen);
          gate.complete();
          await t.pumpAndSettle();
          expect(find.text(_cover), findsOneWidget);
          expect(n.notices.toasts, isEmpty);
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          expect(_screen, findsNothing);
          expect(_tile, findsOneWidget);
          expect(n.saves, hasLength(1));
        },
      );
      testWidgets(
        'A mistaken late success cannot be announced to a replacement owner',
        (t) async {
          final n = await _open(t);
          final gate = n.gate = Completer<void>();
          await t.tap(_save);
          await t.pump();
          n.publish(_other);
          gate.complete();
          await t.pumpAndSettle();
          expect(n.notices.toasts, isEmpty);
          expect(find.text(_changed), findsOneWidget);
          expect(n.saves, hasLength(1));
        },
      );
      testWidgets(
        'A failed update after a switch cannot offer a retry under the wrong identity',
        (t) async {
          final n = await _open(t);
          final gate = n.gate = Completer<void>();
          await t.tap(_save);
          await t.pump();
          n.publish(_other);
          gate.completeError(StateError('fixture-only'));
          await t.pumpAndSettle();
          expect(_save, findsNothing);
          expect(find.text(_changed), findsOneWidget);
          expect(n.saves, hasLength(1));
          expect(n.notices.toasts, isEmpty);
        },
      );
      testWidgets(
        'Confirmation of discard cannot also close a route pushed during its return',
        (t) async {
          final n = await _open(t);
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          final navigator = Navigator.of(t.element(_discard));
          t.widget<FilledButton>(_discard).onPressed!();
          unawaited(
            navigator.push<bool>(
              MaterialPageRoute<bool>(
                builder: (_) => const Scaffold(body: Text(_cover)),
              ),
            ),
          );
          await t.pumpAndSettle();
          expect(find.text(_cover), findsOneWidget);
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          expect(_screen, findsOneWidget);
          expect(t.widget<TextField>(_field(_bio)).controller?.text, _draft);
          expect(n.saves, isEmpty);
        },
      );
      testWidgets(
        'Discarded editor callbacks cannot touch an unmounted ref or issue another write',
        (t) async {
          final n = await _open(t);
          final stale = t.widget<FilledButton>(_save).onPressed!;
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          await _tap(t, _discard);
          expect(_screen, findsNothing);
          stale();
          await t.pumpAndSettle();
          expect(t.takeException(), isNull);
          expect(n.saves, isEmpty);
        },
      );
      testWidgets(
        'A display-only edit keeps a simultaneous same-owner name, country and year refresh',
        (t) async {
          final n = await _open(t);
          n.publish(
            _owner.copyWith(
              userName: 'الاسم الجديد',
              country: 'المغرب',
              birthYear: '1985',
            ),
          );
          await t.pumpAndSettle();
          expect(t.widget<TextField>(_field(_bio)).controller?.text, _draft);
          await _tap(t, _save);
          expect(n.saves.single, (
            name: 'الاسم الجديد',
            bio: _draft,
            country: 'المغرب',
            year: '1985',
          ));
          expect(n.notices.toasts.single.message, _saved);
        },
      );
      testWidgets(
        'A deliberate local clearing wins over sync without silently restoring stale bio',
        (t) async {
          final n = await _open(t, write: false);
          await _type(t, _country, '');
          await _show(t, _save);
          n.publish(_owner.copyWith(country: 'مصر', bio: 'نبذة محدّثة'));
          await t.pumpAndSettle();
          await _tap(t, _save);
          expect(n.saves.single.country, isEmpty);
          expect(n.saves.single.bio, 'نبذة محدّثة');
        },
      );
      testWidgets(
        'An equivalent Arabic year is not an edit that overwrites a newer value',
        (t) async {
          final n = await _open(t);
          await _type(t, _year, '١٩٩٣');
          await _show(t, _save);
          n.publish(_owner.copyWith(birthYear: '2004'));
          await t.pumpAndSettle();
          await _tap(t, _save);
          expect(n.saves.single.year, '2004');
          expect(n.saves.single.bio, _draft);
        },
      );
      testWidgets(
        'A same-person avatar-free refresh leaves typed display facts and a normal save intact',
        (t) async {
          final n = await _open(t);
          n.publish(_owner.copyWith(bio: 'قيمة متزامنة'));
          await t.pumpAndSettle();
          await _tap(t, _save);
          expect(n.saves.single.bio, _draft);
          expect(n.notices.toasts.single.message, _saved);
          expect(_screen, findsNothing);
        },
      );
      testWidgets(
        'An unrelated cover during Save failure keeps the hidden draft recoverable on return',
        (t) async {
          final n = await _open(t);
          final gate = n.gate = Completer<void>();
          await t.tap(_save);
          await t.pump();
          await _push(t, _screen);
          gate.completeError(StateError('fixture-only'));
          await t.pumpAndSettle();
          expect(find.text(_cover), findsOneWidget);
          expect(n.notices.toasts, isEmpty);
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          expect(t.widget<TextField>(_field(_bio)).controller?.text, _draft);
          expect(t.widget<FilledButton>(_save).onPressed, isNotNull);
        },
      );
    },
  );
}
