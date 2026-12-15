import 'dart:async';
import 'dart:typed_data';

import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _asset = 'assets/anime4k-preview/Anime4K-LICENSE.txt';
const _copy = 'نسخ الترخيص';
const _close = 'إغلاق';
const _saved = 'تم نسخ نص الترخيص';
const _entry = ValueKey('component-licenses-settings');
final _dialog = find.byKey(const ValueKey('component-licenses-dialog'));

class _LocalBundle extends CachingAssetBundle {
  final document = [
    'Fixture licensing notice',
    '',
    for (var i = 0; i < 24; i++)
      'Fixture line $i with long text for a landscape viewport.',
    '',
  ].join('\n');
  int reads = 0;
  bool missing = false;
  Completer<String>? hold;

  @override
  Future<ByteData> load(String key) => rootBundle.load(key);

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    if (key != _asset) return rootBundle.loadString(key, cache: cache);
    reads++;
    if (missing) throw StateError('fixture missing notice');
    return await hold?.future ?? document;
  }
}

class _LocalClipboard {
  final values = <String>[];
  bool refused = false;
}

Future<(_LocalBundle, _LocalClipboard)> _open(
  WidgetTester t, {
  Size size = const Size(390, 844),
  double scale = 1,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    t.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  final bundle = _LocalBundle();
  final clipboard = _LocalClipboard();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method != 'Clipboard.setData') return null;
    if (clipboard.refused)
      throw PlatformException(code: 'fixture-private-clipboard');
    clipboard.values.add((call.arguments as Map)['text'] as String);
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  await t.pumpWidget(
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
        home: DefaultAssetBundle(
          bundle: bundle,
          child: Consumer(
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
    ),
  );
  await t.pumpAndSettle();
  return (bundle, clipboard);
}

Future<void> _openNotice(WidgetTester t, {bool settle = true}) async {
  final entry = find.byKey(_entry);
  await t.scrollUntilVisible(entry, 180, maxScrolls: 15);
  await Scrollable.ensureVisible(t.element(entry), alignment: 0.5);
  await t.pumpAndSettle();
  await t.tap(entry);
  if (settle) {
    await t.pumpAndSettle();
  } else {
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
  }
}

Future<void> _tapAction(WidgetTester t, String label) async {
  final control = find.descendant(
    of: _dialog,
    matching: find.widgetWithText(TextButton, label),
  );
  expect(control, findsOneWidget);
  await t.tap(control);
  await t.pumpAndSettle();
}

void main() {
  testWidgets(
    '1192 long About license notice leaves actions reachable in short Arabic landscape',
    (t) async {
      final (bundle, _) = await _open(t, size: const Size(580, 300), scale: 2);
      await _openNotice(t);
      expect(_dialog, findsOneWidget);
      expect(find.text(_close).hitTestable(), findsOneWidget);
      expect(find.text(_copy).hitTestable(), findsOneWidget);
      expect(bundle.reads, 1);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '1193 license asset can finish after early Close without retaining the dialog',
    (t) async {
      final (bundle, _) = await _open(t);
      final gate = bundle.hold = Completer<String>();
      await _openNotice(t, settle: false);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text(_copy), findsNothing);
      await _tapAction(t, _close);
      gate.complete(bundle.document);
      await t.pumpAndSettle();
      expect(_dialog, findsNothing);
      expect(bundle.reads, 1);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '1194 full case-sensitive license is copyable and its exact bytes remain intact',
    (t) async {
      final (bundle, clipboard) = await _open(t);
      await _openNotice(t);
      await _tapAction(t, _copy);
      expect(clipboard.values, [bundle.document]);
      expect(find.text(_saved), findsOneWidget);
    },
  );

  testWidgets(
    '1195 clipboard failure does not hide a selectable license or print internal details',
    (t) async {
      final (bundle, clipboard) = await _open(t);
      clipboard.refused = true;
      await _openNotice(t);
      await _tapAction(t, _copy);
      expect(find.text('تعذّر النسخ. جرّب مرة ثانية.'), findsOneWidget);
      expect(find.textContaining('fixture-private-clipboard'), findsNothing);
      expect(
        t.widget<SelectableText>(find.byType(SelectableText)).data,
        bundle.document,
      );
      expect(clipboard.values, isEmpty);
    },
  );

  testWidgets(
    '1196 missing packaged license shows its unavailable state without a copy action',
    (t) async {
      final (bundle, clipboard) = await _open(t);
      bundle.missing = true;
      await _openNotice(t);
      final l10n = AppLocalizations.of(t.element(_dialog))!;
      expect(find.text(l10n.componentLicenseUnavailable), findsOneWidget);
      expect(find.text(_copy), findsNothing);
      expect(clipboard.values, isEmpty);
    },
  );

  testWidgets(
    '1197 an English component license stays LTR in the Arabic About dialog',
    (t) async {
      final (bundle, _) = await _open(t);
      await _openNotice(t);
      final paragraph = find.byType(SelectableText);
      expect(t.widget<SelectableText>(paragraph).data, bundle.document);
      expect(Directionality.of(t.element(paragraph)), TextDirection.ltr);
    },
  );

  testWidgets(
    '1198 opening About does not silently load the optional license asset',
    (t) async {
      final (bundle, _) = await _open(t);
      expect(bundle.reads, 0);
      expect(_dialog, findsNothing);
    },
  );

  testWidgets(
    '1199 clipboard retry in the open license dialog does not reread the document',
    (t) async {
      final (bundle, clipboard) = await _open(t);
      clipboard.refused = true;
      await _openNotice(t);
      await _tapAction(t, _copy);
      clipboard.refused = false;
      await _tapAction(t, _copy);
      expect(clipboard.values, [bundle.document]);
      expect(bundle.reads, 1);
    },
  );

  testWidgets(
    '1200 revisiting component notices reads the current asset once per visit',
    (t) async {
      final (bundle, _) = await _open(t);
      await _openNotice(t);
      expect(bundle.reads, 1);
      await _tapAction(t, _close);
      bundle.missing = true;
      await _openNotice(t);
      final l10n = AppLocalizations.of(t.element(_dialog))!;
      expect(find.text(l10n.componentLicenseUnavailable), findsOneWidget);
      expect(bundle.reads, 2);
    },
  );
}
