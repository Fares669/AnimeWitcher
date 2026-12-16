import 'dart:ui' as ui;

import 'package:animewitcher/core/providers/anime_data_source_settings_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../support/memory_storage_service.dart';

class _Storage extends MemoryStorageService {
  int posterWrites = 0;
  bool usePosters = true;

  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      (settings[key] ?? defaultValue) as T?;

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async =>
      settings[key] = value;

  @override
  Future<void> setHighQualityPostersEnabled(bool value) async {
    posterWrites++;
    usePosters = value;
  }

  @override
  bool isHighQualityPostersEnabled() => usePosters;
}

Future<(ProviderContainer, _Storage)> _open(
  WidgetTester tester,
  SettingsSection section, {
  FocusNode? start,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    tester.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  final storage = _Storage();
  final container = ProviderContainer(
    overrides: [storageServiceProvider.overrideWithValue(storage)],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createLightTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: ListView(
              children: [
                if (start != null)
                  TextButton(
                    focusNode: start,
                    onPressed: () {},
                    child: const Text('السابق'),
                  ),
                SettingsScreen.buildSection(context, ref, section),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (container, storage);
}

bool _focusedIn(Element row) {
  var found = false;
  FocusManager.instance.primaryFocus?.context?.visitAncestorElements((element) {
    found = found || element == row;
    return !found;
  });
  return found;
}

void main() {
  testWidgets(
    '1059 automatic source switch speaks its title and current state',
    (t) async {
      final (container, _) = await _open(t, SettingsSection.sources);
      final row = find.byKey(const ValueKey('settings-auto-source-selection'));
      await t.ensureVisible(row);
      await t.pumpAndSettle();
      final toggle = find.descendant(of: row, matching: find.byType(Switch));
      final state = t.getSemantics(toggle).getSemanticsData();
      expect(state.label, contains('الاختيار التلقائي للسيرفر'));
      expect(state.flagsCollection.isToggled, ui.Tristate.isFalse);
      expect(state.hasAction(ui.SemanticsAction.tap), isTrue);
      await t.tap(find.text('الاختيار التلقائي للسيرفر').hitTestable());
      await t.pumpAndSettle();
      expect(
        container.read(generalSettingsProvider).autoSelectStreamSource,
        isTrue,
      );
    },
  );

  testWidgets(
    '1060 the required active catalog indicator is named and not actionable',
    (t) async {
      await _open(t, SettingsSection.sources);
      await t.tap(find.widgetWithText(ChoiceChip, 'Witanime'));
      await t.pumpAndSettle();
      final row = find.widgetWithText(ListTile, 'المصدر النشط');
      await t.ensureVisible(row);
      await t.pumpAndSettle();
      final toggle = find.descendant(of: row, matching: find.byType(Switch));
      final state = t.getSemantics(toggle).getSemanticsData();
      expect(state.flagsCollection.isToggled, ui.Tristate.isTrue);
      expect(state.label, contains('المصدر النشط'));
      expect(state.hasAction(ui.SemanticsAction.tap), isFalse);
    },
  );

  testWidgets(
    '1061 keyboard Tab visits each image switch once before the next setting',
    (t) async {
      final start = FocusNode();
      addTearDown(start.dispose);
      await _open(t, SettingsSection.images, start: start);
      start.requestFocus();
      await t.pumpAndSettle();
      final episode = t.element(find.widgetWithText(ListTile, 'صور الحلقات'));
      final posters = t.element(
        find.widgetWithText(ListTile, 'بوسترات بجودة عالية'),
      );
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pumpAndSettle();
      expect(_focusedIn(episode), isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pumpAndSettle();
      expect(_focusedIn(posters), isTrue);
    },
  );

  testWidgets(
    '1062 touch on image switch toggles its actual persisted setting once',
    (t) async {
      final (container, storage) = await _open(t, SettingsSection.images);
      final row = find.widgetWithText(ListTile, 'بوسترات بجودة عالية');
      final toggle = find.descendant(of: row, matching: find.byType(Switch));
      await t.tap(toggle);
      await t.pumpAndSettle();
      expect(storage.posterWrites, 1);
      expect(
        container.read(animeDataSourceSettingsProvider).highQualityPosters,
        isFalse,
      );
    },
  );
}
