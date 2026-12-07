import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/player/data/adaptive_line_source.dart';
import 'package:animewitcher/features/player/data/upscaling_preferences.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _Storage extends MemoryStorageService {
  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      (settings[key] ?? defaultValue) as T?;

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    settings[key] = value;
  }
}

void main() {
  test('line strength survives toggles/reopen independently of the upscaler', () async {
    final store = _Storage();
    store.settings[AdaptiveLines.storageKey] = 'obsolete';
    ProviderContainer open() => ProviderContainer(
      overrides: [storageServiceProvider.overrideWithValue(store)],
    );
    final c = open();
    expect((await c.read(playerSettingsProvider.future)).adaptiveLines, AdaptiveLines.off);
    final settings = c.read(playerSettingsProvider.notifier);
    for (final l in AdaptiveLines.values) {
      await settings.setAdaptiveLines(l);
      expect(store.settings[AdaptiveLines.storageKey], l.name);
    }
    await settings.setUpscalingEngine(UpscalingEngine.hybrid);
    await settings.setUpscalingEngine(UpscalingEngine.off);
    c.dispose();
    final restarted = open();
    addTearDown(restarted.dispose);
    final value = await restarted.read(playerSettingsProvider.future);
    expect(value.upscalingEngine, UpscalingEngine.off);
    expect(value.adaptiveLines, AdaptiveLines.veryStrong);
  });

  test(
    'the retired DS engine stays off regardless of the older Anime4K flag',
    () async {
      for (final legacyAnime4kEnabled in [false, true]) {
        final storage = _Storage()
          ..settings.addAll({
            UpscalingEngine.storageKey: 'cunnyDs',
            'player_anime4k_enabled': legacyAnime4kEnabled,
            'player_anime4k_mode': 'b',
            'player_anime4k_quality': 'l',
            'player_cunny_ds_preset': 'quality',
            'player_cunny_ds_sharpness': 'strong',
            CunnyPreset.nvlStorageKey: 'balanced',
          });
        final before = Map.of(storage.settings);
        ProviderContainer open() => ProviderContainer(
          overrides: [storageServiceProvider.overrideWithValue(storage)],
        );
        final first = open();
        final restored = await first.read(playerSettingsProvider.future);
        expect(restored.upscalingEngine, UpscalingEngine.off);
        expect(restored.lastUpscalingEngine, isNull);
        expect(restored.anime4kEnabled, isFalse);
        expect(restored.anime4kMode.name, 'b');
        expect(restored.anime4kQuality.name, 'l');
        expect(restored.cunnyNvlPreset, CunnyPreset.balanced);
        expect(storage.settings, before, reason: 'startup is read-only');
        await first
            .read(playerSettingsProvider.notifier)
            .setUpscalingEngine(UpscalingEngine.hybrid);
        first.dispose();
        final second = open();
        final selected = await second.read(playerSettingsProvider.future);
        expect(selected.upscalingEngine, UpscalingEngine.hybrid);
        expect(selected.cunnyNvlPreset, CunnyPreset.balanced);
        expect(storage.settings['player_cunny_ds_sharpness'], 'strong');
        second.dispose();
      }
    },
  );

  test('an opt-in migration preserves the original selected tier across switching and restart', () async {
    for (final (oldEngine, nvl, soft, expected)
        in <(String, String?, String?, CunnyPreset)>[
          ('cunny', null, 'performance', CunnyPreset.performance),
          ('cunny', 'balanced', 'quality', CunnyPreset.balanced),
          ('cunny', null, null, CunnyPreset.ultraPerformance),
          ('cunny2', null, 'balanced', CunnyPreset.ultraQuality),
          ('cunny2', 'quality', null, CunnyPreset.quality),
        ]) {
      final storage = _Storage()
        ..settings.addAll({
          UpscalingEngine.storageKey: oldEngine,
          if (nvl != null) CunnyPreset.nvlStorageKey: nvl,
          if (soft != null) CunnyPreset.storageKey: soft,
        });
      final original = Map.of(storage.settings);
      ProviderContainer open() => ProviderContainer(
        overrides: [storageServiceProvider.overrideWithValue(storage)],
      );
      final first = open();
      final initial = await first.read(playerSettingsProvider.future);
      expect(initial.upscalingEngine, UpscalingEngine.hybrid);
      expect(initial.cunnyNvlPreset, expected);
      expect(
        storage.settings,
        original,
        reason: 'loading settings is read-only',
      );
      await first
          .read(playerSettingsProvider.notifier)
          .setUpscalingEngine(UpscalingEngine.off);
      first.dispose();
      final second = open();
      final restarted = await second.read(playerSettingsProvider.future);
      expect(restarted.upscalingEngine, UpscalingEngine.off);
      expect(restarted.lastUpscalingEngine, UpscalingEngine.hybrid);
      expect(restarted.cunnyNvlPreset, expected);
      second.dispose();
    }
  });

  test('an explicitly disabled Anime4K resumes its remembered controls after restart', () async {
    final storage = _Storage()
      ..settings.addAll({
        UpscalingEngine.storageKey: 'anime4k',
        'player_anime4k_mode': 'aa',
        'player_anime4k_quality': 's',
      });
    ProviderContainer open() => ProviderContainer(
      overrides: [storageServiceProvider.overrideWithValue(storage)],
    );
    final first = open();
    await first.read(playerSettingsProvider.future);
    await first
        .read(playerSettingsProvider.notifier)
        .setUpscalingEngine(UpscalingEngine.off);
    first.dispose();
    final priorPreferences = Map.of(storage.settings);

    final second = open();
    final restored = await second.read(playerSettingsProvider.future);
    expect(restored.upscalingEngine, UpscalingEngine.off);
    expect(restored.anime4kEnabled, isFalse);
    expect(restored.lastUpscalingEngine, UpscalingEngine.anime4k);
    expect(restored.anime4kMode.name, 'aa');
    expect(restored.anime4kQuality.name, 's');
    expect(storage.settings, priorPreferences);
    second.dispose();
  });
}
