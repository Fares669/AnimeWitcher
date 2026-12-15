import 'dart:async';

import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _LocalClipboard {
  final values = <String>[];
  int reads = 0;
  bool blocked = false;
}

const _number = '1.6.7 +1024';
const _copy = 'نسخ رقم الإصدار';

Future<_LocalClipboard> _open(
  WidgetTester t, {
  Completer<String>? hold,
  Size size = const Size(390, 844),
  double scale = 1,
  bool fails = false,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    t.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  final local = _LocalClipboard();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method != 'Clipboard.setData') return null;
    if (local.blocked) throw PlatformException(code: 'fixture-private');
    local.values.add((call.arguments as Map)['text'] as String);
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  await t.pumpWidget(
    ProviderScope(
      retry: (_, _) => null,
      overrides: [
        appVersionProvider.overrideWith((_) async {
          local.reads++;
          if (fails) throw StateError('fixture-package-metadata');
          return await hold?.future ?? _number;
        }),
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
  await t.pumpAndSettle();
  return local;
}

Future<void> _reveal(WidgetTester t, Finder target) async {
  await t.scrollUntilVisible(target, 180, maxScrolls: 15);
  await Scrollable.ensureVisible(t.element(target), alignment: 0.5);
  await t.pumpAndSettle();
}

void main() {
  testWidgets(
    '1180 About copies the whole installed version and build in one action',
    (t) async {
      final local = await _open(t);
      final copy = find.byTooltip(_copy);
      expect(copy, findsOneWidget);
      await _reveal(t, copy);
      await t.tap(copy);
      await t.pumpAndSettle();
      expect(local.values, [_number]);
      expect(local.reads, 1);
      expect(find.text('تم نسخ رقم الإصدار'), findsOneWidget);
    },
  );

  testWidgets(
    '1181 pending version lookup does not copy placeholder text and enables copy on data',
    (t) async {
      final gate = Completer<String>();
      final local = await _open(t, hold: gate);
      expect(find.byTooltip(_copy), findsNothing);
      expect(local.values, isEmpty);
      gate.complete(_number);
      await t.pumpAndSettle();
      expect(find.byTooltip(_copy), findsOneWidget);
      expect(local.reads, 1);
    },
  );

  testWidgets(
    '1182 package metadata failure does not offer a fake version to copy',
    (t) async {
      final local = await _open(t, fails: true);
      expect(find.byTooltip(_copy), findsNothing);
      expect(find.text(_number), findsNothing);
      expect(local.values, isEmpty);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '1183 clipboard write refusal leaves a reachable next attempt without raw error',
    (t) async {
      final local = await _open(t);
      final copy = find.byTooltip(_copy);
      expect(copy, findsOneWidget);
      local.blocked = true;
      await _reveal(t, copy);
      await t.tap(copy);
      await t.pumpAndSettle();
      expect(find.text('تعذّر النسخ. جرّب مرة ثانية.'), findsOneWidget);
      expect(find.textContaining('fixture-private'), findsNothing);
      expect(local.values, isEmpty);
      local.blocked = false;
      await _reveal(t, copy);
      await t.tap(copy);
      await t.pumpAndSettle();
      expect(local.values, [_number]);
      expect(local.reads, 1);
    },
  );

  testWidgets(
    '1184 narrow high-text About displays version left-to-right before copying',
    (t) async {
      final local = await _open(t, size: const Size(320, 620), scale: 2);
      final value = find.text(_number);
      await _reveal(t, value);
      expect(t.widget<Text>(value).textDirection, TextDirection.ltr);
      expect(t.getRect(value).right, lessThanOrEqualTo(320));
      final copy = find.byTooltip(_copy);
      await _reveal(t, copy);
      await t.tap(copy);
      await t.pumpAndSettle();
      expect(local.values, [_number]);
      expect(t.takeException(), isNull);
    },
  );
}
