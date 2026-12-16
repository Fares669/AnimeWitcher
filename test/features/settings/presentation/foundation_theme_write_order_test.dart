import 'dart:async';

import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _Storage extends MemoryStorageService {
  String legacy = 'dark';
  final modes = <String>[];
  final styles = <String>[];
  Completer<void>? holdFirst;
  bool failMode = false;
  bool failStyle = false;

  @override
  String? getThemeMode() => legacy;

  @override
  Future<void> saveThemeMode(String mode) async {
    modes.add(mode);
    final held = holdFirst;
    if (modes.length == 1 && held != null) await held.future;
    if (failMode) throw StateError('fixture mode write refused');
    legacy = mode;
  }

  @override
  Future<void> setString(String key, String? value) async {
    if (key == AppThemeStyleNotifier.storageKey && value != null) {
      styles.add(value);
      if (failStyle) throw StateError('fixture style write refused');
    }
    await super.setString(key, value);
  }
}

Future<_Storage> _open(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    tester.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  final storage = _Storage();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [storageServiceProvider.overrideWithValue(storage)],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: ListView(
              children: [
                SettingsScreen.buildSection(
                  context,
                  ref,
                  SettingsSection.appearance,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return storage;
}

Finder _chip(String name) => find.widgetWithText(ChoiceChip, name);

Future<void> _pick(WidgetTester tester, String title) async {
  await tester.tap(_chip(title));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    '1116 the last tapped theme survives delayed writes and reopening',
    (t) async {
      final storage = await _open(t);
      final held = storage.holdFirst = Completer<void>();
      await _pick(t, 'كهرماني');
      await _pick(t, 'فاتح');
      held.complete();
      await t.pumpAndSettle();
      expect(storage.getString(AppThemeStyleNotifier.storageKey), 'light');
      expect(storage.legacy, 'light');
      final restarted = ProviderContainer(
        overrides: [storageServiceProvider.overrideWithValue(storage)],
      );
      addTearDown(restarted.dispose);
      expect(restarted.read(appThemeStyleProvider), AppThemeStyle.light);
    },
  );

  testWidgets(
    '1117 an intervening theme choice is not written after being superseded',
    (t) async {
      final storage = await _open(t);
      final held = storage.holdFirst = Completer<void>();
      await _pick(t, 'كهرماني');
      await _pick(t, 'فاتح');
      await _pick(t, 'قرمزي');
      held.complete();
      await t.pumpAndSettle();
      expect(storage.modes, ['dark', 'dark']);
      expect(storage.styles, ['crimson']);
    },
  );

  testWidgets(
    '1118 a failed legacy color mirror does not block the current theme preference',
    (t) async {
      final storage = await _open(t);
      storage.failMode = true;
      await _pick(t, 'محيطي');
      expect(t.takeException(), isNull);
      expect(storage.getString(AppThemeStyleNotifier.storageKey), 'ocean');
      expect(t.widget<ChoiceChip>(_chip('محيطي')).selected, isTrue);
    },
  );

  testWidgets(
    '1119 a failed modern style write does not prevent choosing again',
    (t) async {
      final storage = await _open(t);
      storage.failStyle = true;
      await _pick(t, 'محيطي');
      expect(t.takeException(), isNull);
      storage.failStyle = false;
      await _pick(t, 'كهرماني');
      expect(storage.getString(AppThemeStyleNotifier.storageKey), 'amber');
    },
  );

  testWidgets(
    '1120 selected theme UI is immediate even while its storage write is pending',
    (t) async {
      final storage = await _open(t);
      final held = storage.holdFirst = Completer<void>();
      await _pick(t, 'كهرماني');
      expect(t.widget<ChoiceChip>(_chip('كهرماني')).selected, isTrue);
      expect(storage.getString(AppThemeStyleNotifier.storageKey), isNull);
      held.complete();
      await t.pumpAndSettle();
      expect(t.widget<ChoiceChip>(_chip('كهرماني')).selected, isTrue);
      expect(storage.getString(AppThemeStyleNotifier.storageKey), 'amber');
    },
  );
}
