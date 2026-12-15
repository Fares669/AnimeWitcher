import 'dart:async';

import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

class _Launcher extends UrlLauncherPlatform {
  final launched = <String>[];
  final modes = <PreferredLaunchMode>[];
  Completer<bool>? gate;
  bool success = true;
  bool fail = false;

  @override
  Null get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    launched.add(url);
    modes.add(options.mode);
    if (fail) throw PlatformException(code: 'fixture-private-system-detail');
    return await gate?.future ?? success;
  }
}

class _Clipboard {
  final copied = <String>[];
  bool fail = false;
}

Future<(_Launcher, _Clipboard)> _open(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double scale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final previous = UrlLauncherPlatform.instance;
  final launcher = _Launcher();
  UrlLauncherPlatform.instance = launcher;
  addTearDown(() => UrlLauncherPlatform.instance = previous);
  final clipboard = _Clipboard();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method != 'Clipboard.setData') return null;
    if (clipboard.fail)
      throw PlatformException(code: 'fixture-clipboard-disabled');
    clipboard.copied.add((call.arguments as Map)['text'] as String);
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appVersionProvider.overrideWith((_) async => '1.6.7')],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: ListView(
              children: [
                SettingsScreen.buildSection(
                  context,
                  ref,
                  SettingsSection.about,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (launcher, clipboard);
}

const _website = 'موقع AnimeWitcher';
const _email = 'التواصل عبر البريد';
const _copyLink = 'نسخ الرابط';
const _copyMail = 'نسخ البريد';
const _channel = 'قناة التلجرام';
const _failed = 'تعذّر فتح الرابط. يمكنك نسخه وفتحه يدويًا.';

Future<void> _tap(WidgetTester t, String label) async {
  final widget = find.text(label);
  await t.ensureVisible(widget);
  await t.pump();
  await t.tap(widget);
  await t.pumpAndSettle();
}

void main() {
  testWidgets(
    '1121 missing browser gives a visible fallback and copies the full URL',
    (t) async {
      final (launcher, clipboard) = await _open(t);
      launcher.success = false;
      await _tap(t, _website);
      expect(find.text(_failed), findsOneWidget);
      await _tap(t, _copyLink);
      expect(clipboard.copied, ['https://www.animewitcher.com']);
    },
  );

  testWidgets(
    '1122 operating-system launch exceptions are rendered as safe recovery',
    (t) async {
      final (launcher, _) = await _open(t);
      launcher.fail = true;
      await _tap(t, _website);
      expect(t.takeException(), isNull);
      expect(find.text(_failed), findsOneWidget);
      expect(
        find.textContaining('fixture-private-system-detail'),
        findsNothing,
      );
      launcher.fail = false;
      await _tap(t, _website);
      expect(launcher.launched, hasLength(2));
      expect(find.text(_failed), findsNothing);
    },
  );

  testWidgets(
    '1123 repeated taps before a browser handoff yield one external request',
    (t) async {
      final (launcher, _) = await _open(t);
      final gate = launcher.gate = Completer<bool>();
      await _tap(t, _website);
      await _tap(t, _website);
      expect(launcher.launched, ['https://www.animewitcher.com']);
      gate.complete(true);
      await t.pumpAndSettle();
    },
  );

  testWidgets(
    '1124 missing mail app copies the human address without mailto query metadata',
    (t) async {
      final (launcher, clipboard) = await _open(t);
      launcher.success = false;
      await _tap(t, _email);
      expect(
        Uri.parse(launcher.launched.single).queryParameters['subject'],
        'AnimeWitcher Support',
      );
      await _tap(t, _copyMail);
      expect(clipboard.copied, ['animewitcher1@gmail.com']);
    },
  );

  testWidgets(
    '1125 a failed clipboard does not hide support fallback on narrow large-text layout',
    (t) async {
      final (launcher, clipboard) = await _open(
        t,
        size: const Size(320, 620),
        scale: 2,
      );
      launcher.success = false;
      clipboard.fail = true;
      await _tap(t, _website);
      await _tap(t, _copyLink);
      expect(t.takeException(), isNull);
      expect(find.text('تعذّر النسخ. جرّب مرة ثانية.'), findsOneWidget);
      // At 200%, scroll the stable retry back into view after the error wraps.
      clipboard.fail = false;
      await _tap(t, _copyLink);
      expect(clipboard.copied, ['https://www.animewitcher.com']);
      expect(find.text('تم النسخ'), findsOneWidget);
    },
  );

  testWidgets(
    '1126 a healthy Telegram link still uses the original URL and external mode',
    (t) async {
      final (launcher, clipboard) = await _open(t);
      await _tap(t, _channel);
      expect(launcher.launched, ['https://t.me/AnimeWitcherUpdates']);
      expect(launcher.modes, [PreferredLaunchMode.externalApplication]);
      expect(clipboard.copied, isEmpty);
      expect(find.text(_failed), findsNothing);
    },
  );
}
