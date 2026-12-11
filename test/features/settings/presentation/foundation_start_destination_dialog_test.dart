import 'dart:async';

import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_dialogs.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Preferences extends GeneralSettingsNotifier {
  final writes = <String>[];
  Completer<void>? gate;

  @override
  GeneralSettings build() =>
      const GeneralSettings(hiddenTaskbarItems: {'downloads', 'manga'});

  String get saved => state.defaultHomeScreen;

  @override
  Future<void> setDefaultHomeScreen(String path) async {
    writes.add(path);
    final waiting = gate;
    if (waiting != null) await waiting.future;
    state = state.copyWith(defaultHomeScreen: path);
  }
}

Future<_Preferences> _open(
  WidgetTester tester, {
  String current = '/home',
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
  final notifier = _Preferences();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [generalSettingsProvider.overrideWith(() => notifier)],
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
            body: Center(
              child: TextButton(
                onPressed: () =>
                    showDefaultHomeScreenDialog(context, ref, current),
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

void main() {
  testWidgets(
    '1086 the allowed Home option is selected even if the previous tab is now hidden',
    (t) async {
      final prefs = await _open(t, current: '/downloads');
      expect(
        t
            .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
            .groupValue,
        '/home',
      );
      expect(prefs.writes, isEmpty);
    },
  );

  testWidgets(
    '1087 setting a starting page waits for its write before dismissing the picker',
    (t) async {
      final prefs = await _open(t);
      final held = prefs.gate = Completer<void>();
      await t.tap(find.text('بحث'));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('جارٍ حفظ صفحة البداية…'), findsOneWidget);
      expect(prefs.saved, '/home');
      held.complete();
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(prefs.saved, '/search');
    },
  );

  testWidgets(
    '1088 failed start page choice keeps the old selection and allows retry',
    (t) async {
      final prefs = await _open(t);
      final held = prefs.gate = Completer<void>();
      await t.tap(find.text('بحث'));
      await t.pump();
      held.completeError(StateError('settings fixture unavailable'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(
        find.text('تعذّر حفظ صفحة البداية. جرّب مرة ثانية.'),
        findsOneWidget,
      );
      expect(
        t
            .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
            .groupValue,
        '/home',
      );
      prefs.gate = null;
      await t.tap(find.text('بحث'));
      await t.pumpAndSettle();
      expect(prefs.writes, ['/search', '/search']);
      expect(prefs.saved, '/search');
    },
  );

  testWidgets('1089 only visible destinations are offered as a starting page', (
    t,
  ) async {
    final prefs = await _open(t);
    expect(
      t
          .widgetList<RadioListTile<String>>(find.byType(RadioListTile<String>))
          .map((row) => row.value),
      ['/home', '/search', '/library'],
    );
    expect(prefs.writes, isEmpty);
  });

  testWidgets(
    '1090 explicit Cancel is reachable and does not write at 200 percent',
    (t) async {
      final prefs = await _open(t, size: const Size(620, 325), scale: 2);
      expect(find.text('إلغاء').hitTestable(), findsOneWidget);
      await t.tap(find.text('إلغاء'));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(prefs.writes, isEmpty);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('1091 system Back cannot abandon a pending start-page write', (
    t,
  ) async {
    final prefs = await _open(t);
    final held = prefs.gate = Completer<void>();
    await t.tap(find.text('بحث'));
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    held.complete();
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(prefs.saved, '/search');
  });
}
