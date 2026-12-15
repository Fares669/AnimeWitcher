import 'dart:async';

import 'package:animewitcher/core/services/download_concurrency.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_dialogs.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Preferences extends GeneralSettingsNotifier {
  _Preferences(this.initial);

  final DownloadNotificationPrefs initial;
  DownloadNotificationPrefs get saved => state.downloadNotifications;
  int writes = 0;
  Completer<void>? gate;

  @override
  GeneralSettings build() => GeneralSettings(downloadNotifications: initial);

  @override
  Future<void> setDownloadNotificationPrefs(
    DownloadNotificationPrefs prefs,
  ) async {
    writes++;
    final pending = gate;
    if (pending != null) await pending.future;
    state = state.copyWith(downloadNotifications: prefs);
  }
}

Future<_Preferences> _open(
  WidgetTester tester, {
  DownloadNotificationPrefs initial = const DownloadNotificationPrefs(),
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
  final notifier = _Preferences(initial);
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
                onPressed: () => showDownloadNotificationsDialog(context, ref),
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

Finder _toggle(String name) => find.widgetWithText(SwitchListTile, name);

void main() {
  testWidgets(
    '1067 rapid notification edits cannot overtake the current write',
    (t) async {
      final prefs = await _open(t);
      final gate = prefs.gate = Completer<void>();
      await t.tap(_toggle('البدء'));
      await t.pumpAndSettle();
      expect(find.text('جارٍ تحديث الإشعارات…'), findsOneWidget);
      expect(t.widget<SwitchListTile>(_toggle('الانتهاء')).onChanged, isNull);
      expect(prefs.writes, 1);
      gate.complete();
      await t.pumpAndSettle();
      await t.tap(_toggle('الانتهاء'));
      await t.pumpAndSettle();
      expect(prefs.saved.running, isFalse);
      expect(prefs.saved.complete, isFalse);
      expect(prefs.writes, 2);
    },
  );

  testWidgets(
    '1068 closing during a live notification write leaves no late setState',
    (t) async {
      final prefs = await _open(t);
      final gate = prefs.gate = Completer<void>();
      await t.tap(_toggle('البدء'));
      await t.pumpAndSettle();
      await t.tap(find.text('إغلاق'));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      gate.complete();
      await t.pumpAndSettle();
      expect(prefs.saved.running, isFalse);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('1069 failed live notification edit is visible and retryable', (
    t,
  ) async {
    final prefs = await _open(t);
    final gate = prefs.gate = Completer<void>();
    await t.tap(_toggle('البدء'));
    await t.pump();
    gate.completeError(StateError('settings fixture write refused'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.text('تعذّر تحديث الإشعارات. جرّب مرة ثانية.'), findsOneWidget);
    expect(t.widget<SwitchListTile>(_toggle('البدء')).value, isTrue);
    prefs.gate = null;
    await t.tap(_toggle('البدء'));
    await t.pumpAndSettle();
    expect(prefs.saved.running, isFalse);
    expect(find.text('تعذّر تحديث الإشعارات. جرّب مرة ثانية.'), findsNothing);
  });

  testWidgets(
    '1070 a mixed notification selection is visibly distinct from all off',
    (t) async {
      await _open(
        t,
        initial: const DownloadNotificationPrefs(running: false, error: false),
      );
      final master = _toggle('كل الإشعارات');
      expect(t.widget<SwitchListTile>(master).value, isFalse);
      expect(
        find.descendant(of: master, matching: find.text('مفعّلة: 3 من 5')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    '1071 master switch still enables and disables every notification category',
    (t) async {
      final prefs = await _open(t, initial: DownloadNotificationPrefs.disabled);
      final master = _toggle('كل الإشعارات');
      await t.tap(master);
      await t.pumpAndSettle();
      expect(prefs.saved.allEnabled, isTrue);
      await t.tap(master);
      await t.pumpAndSettle();
      expect(prefs.saved.noneEnabled, isTrue);
      expect(prefs.writes, 2);
    },
  );

  testWidgets(
    '1072 the dialog footer and final choice remain reachable together at 200 percent',
    (t) async {
      await _open(t, size: const Size(620, 325), scale: 2);
      final target = _toggle('التوقف أو الفشل');
      await t.ensureVisible(target);
      await t.pumpAndSettle();
      expect(target.hitTestable(), findsOneWidget);
      expect(find.text('إغلاق').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
