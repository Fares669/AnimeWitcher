import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _mail = 'reader@example.test';
const _other = 'revised@example.test';

AnimeWitcherProfile _profile({
  String? name = 'قارئ',
  String? mail = _mail,
  String? country,
  String? birthYear,
}) => AnimeWitcherProfile(
  documentId: 'fixture-profile',
  uid: 'fixture-account',
  signInMethod: AnimeWitcherSignInMethod.email,
  userName: name,
  email: mail,
  country: country,
  birthYear: birthYear,
);

class _Account extends AnimeWitcherAccountController {
  _Account(this.profile);
  final AnimeWitcherProfile profile;

  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      AnimeWitcherAccountSnapshot(profile: profile);

  void publish(AnimeWitcherProfile next) {
    state = AsyncData(AnimeWitcherAccountSnapshot(profile: next));
  }
}

Future<_Account> _open(
  WidgetTester tester,
  AnimeWitcherProfile profile, {
  Size size = const Size(390, 844),
  double scale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    tester.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  final account = _Account(profile);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        animeWitcherAccountControllerProvider.overrideWith(() => account),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: const AnimeWitcherAccountScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return account;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await font.load();
  });

  testWidgets(
    '1092 an absent display name never uses the unmasked email as the banner title',
    (t) async {
      await _open(t, _profile(name: null));
      expect(find.text(_mail), findsNothing);
      expect(find.text('AnimeWitcher'), findsWidgets);
      expect(find.byTooltip('إظهار البريد').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    '1093 changing the profile email does not inherit the previous reveal consent',
    (t) async {
      final account = await _open(t, _profile());
      await t.tap(find.byTooltip('إظهار البريد'));
      await t.pumpAndSettle();
      expect(find.text(_mail), findsOneWidget);
      account.publish(_profile(mail: _other));
      await t.pumpAndSettle();
      expect(find.text(_other), findsNothing);
      expect(find.byTooltip('إظهار البريد'), findsOneWidget);
    },
  );

  testWidgets(
    '1094 the same address remains revealable and hideable without changing identity',
    (t) async {
      final account = await _open(t, _profile());
      await t.tap(find.byTooltip('إظهار البريد'));
      await t.pumpAndSettle();
      account.publish(_profile(name: 'اسم حساب محدث'));
      await t.pumpAndSettle();
      expect(find.text(_mail), findsOneWidget);
      await t.tap(find.byTooltip('إخفاء البريد'));
      await t.pumpAndSettle();
      expect(find.text(_mail), findsNothing);
    },
  );

  testWidgets(
    '1095 long email can be read and hidden on a narrow phone at 200 percent',
    (t) async {
      const mail = 'a-long-fixture-address-with-several-parts@example.invalid';
      await _open(
        t,
        _profile(mail: mail),
        size: const Size(320, 844),
        scale: 2,
      );
      expect(t.takeException(), isNull);
      final show = find.byTooltip('إظهار البريد');
      expect(show.hitTestable(), findsOneWidget);
      await t.tap(show);
      await t.pumpAndSettle();
      final text = find.text(mail);
      expect(t.renderObject<RenderParagraph>(text).didExceedMaxLines, isFalse);
      expect(t.getRect(text).left, greaterThanOrEqualTo(0));
      expect(t.getRect(text).right, lessThanOrEqualTo(320));
      final hide = find.byTooltip('إخفاء البريد');
      expect(hide.hitTestable(), findsOneWidget);
      await t.tap(hide);
      await t.pumpAndSettle();
      expect(find.text(mail), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '1096 the profile privacy eye has a reachable 48 point touch target',
    (t) async {
      await _open(t, _profile());
      final show = find.byTooltip('إظهار البريد');
      final bounds = t.getRect(show);
      expect(
        bounds.shortestSide,
        greaterThanOrEqualTo(kMinInteractiveDimension),
      );
      await t.tapAt(bounds.topLeft + const Offset(3, 3));
      await t.pumpAndSettle();
      expect(find.text(_mail), findsOneWidget);
    },
  );

  testWidgets('1097 a blank address does not present an empty reveal action', (
    t,
  ) async {
    await _open(t, _profile(mail: '  '));
    expect(find.byTooltip('إظهار البريد'), findsNothing);
    expect(find.text('قارئ'), findsOneWidget);
  });

  testWidgets(
    '1098 country and age facts wrap inside the compact large-type account banner',
    (t) async {
      const country = 'المملكة العربية السعودية';
      await _open(
        t,
        _profile(mail: null, country: country, birthYear: '2005'),
        size: const Size(320, 844),
        scale: 2,
      );
      for (final value in [country, '2005']) {
        final fact = find.text(value);
        expect(fact.hitTestable(), findsOneWidget);
        final box = t.getRect(fact);
        expect(box.left, greaterThanOrEqualTo(0));
        expect(box.right, lessThanOrEqualTo(320));
      }
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '1099 the viewer can read a long display name at accessibility text size',
    (t) async {
      const name = 'قارئ الأنمي الذي يفضل القصص الطويلة';
      await _open(
        t,
        _profile(name: name, mail: null),
        size: const Size(320, 844),
        scale: 2,
      );
      final paragraph = t.renderObject<RenderParagraph>(find.text(name));
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(t.takeException(), isNull);
    },
  );
}
