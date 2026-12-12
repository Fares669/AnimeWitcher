import 'dart:async';

import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Preferences extends PlayerSettingsNotifier {
  final restored = Completer<PlayerSettings>();
  final decoderWrites = <bool>[];

  @override
  Future<PlayerSettings> build() => restored.future;

  @override
  Future<void> setHardwareDecoding(bool value) async {
    decoderWrites.add(value);
    final loaded = state.asData?.value;
    if (loaded != null) {
      state = AsyncData(loaded.copyWith(hardwareDecoding: value));
    }
  }

  void finishRestore() {
    restored.complete(
      const PlayerSettings(hardwareDecoding: false, preferredPlayer: 'vlc'),
    );
  }
}

final _decoding = find.byKey(const ValueKey('settings-decoding'));
final _decoderSwitch = find.descendant(
  of: _decoding,
  matching: find.byType(Switch),
);
final _loadingText = find.text('جارٍ تحميل إعدادات المشغل…');

Future<void> _open(WidgetTester t, _Preferences preferences) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        playerSettingsProvider.overrideWith(() => preferences),
        storageServiceProvider.overrideWith(
          (_) => throw StateError('The fixture must not open real storage.'),
        ),
      ],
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
                  SettingsSection.player,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

FocusNode _actualRowFocus(WidgetTester t) {
  final row = t.element(_decoding);
  return FocusScope.of(row).descendants.singleWhere((node) {
    if (!node.canRequestFocus || node.skipTraversal) return false;
    var belongs = false;
    node.context?.visitAncestorElements((element) {
      belongs |= identical(element, row);
      return !belongs;
    });
    return belongs;
  });
}

void main() {
  testWidgets('F10K-038 pending settings restore cannot offer a default edit', (
    t,
  ) async {
    final preferences = _Preferences();
    await _open(t, preferences);

    // Stock renders a live "On" switch here although the saved value is
    // "Off". Tapping it must not write a preference before any was read.
    if (_decoderSwitch.evaluate().isNotEmpty) {
      await t.ensureVisible(_decoderSwitch);
      await t.pumpAndSettle();
      await t.tap(_decoderSwitch.hitTestable());
      await t.pumpAndSettle();
    }
    expect(
      preferences.decoderWrites,
      isEmpty,
      reason: 'A built-in default must not act like a loaded preference.',
    );
    expect(_decoderSwitch, findsNothing);
    expect(_loadingText, findsOneWidget);
    expect(
      t
          .getSemantics(_loadingText)
          .getSemanticsData()
          .flagsCollection
          .isLiveRegion,
      isTrue,
    );

    preferences.finishRestore();
    await t.pumpAndSettle();
    expect(_loadingText, findsNothing);
    expect(t.widget<Switch>(_decoderSwitch).value, isFalse);
    expect(find.text('VLC'), findsOneWidget);
    expect(preferences.decoderWrites, isEmpty);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'F10K-039 restored settings still show and edit their saved values',
    (t) async {
      final preferences = _Preferences()..finishRestore();
      await _open(t, preferences);
      expect(_loadingText, findsNothing);
      expect(t.widget<Switch>(_decoderSwitch).value, isFalse);
      expect(find.text('VLC'), findsOneWidget);
      expect(preferences.decoderWrites, isEmpty);

      final target = _actualRowFocus(t);
      target.requestFocus();
      FocusManager.instance.applyFocusChangesIfNeeded();
      await t.pumpAndSettle();
      expect(target.hasPrimaryFocus, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(preferences.decoderWrites, [true]);
      expect(t.widget<Switch>(_decoderSwitch).value, isTrue);
      expect(t.takeException(), isNull);
    },
  );
}
