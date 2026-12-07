import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/player/data/adaptive_line_source.dart';
import 'package:animewitcher/features/player/data/anime4k.dart';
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

ProviderContainer _open(_Storage store) => ProviderContainer(
  overrides: [storageServiceProvider.overrideWithValue(store)],
);

void main() {
  test(
    'line strength survives toggles/reopen independently of Anime4K',
    () async {
      final store = _Storage();
      store.settings[AdaptiveLines.storageKey] = 'obsolete';
      final c = _open(store);
      expect(
        (await c.read(playerSettingsProvider.future)).adaptiveLines,
        AdaptiveLines.off,
      );
      final settings = c.read(playerSettingsProvider.notifier);
      for (final l in AdaptiveLines.values) {
        await settings.setAdaptiveLines(l);
        expect(store.settings[AdaptiveLines.storageKey], l.name);
      }
      await settings.setAnime4kEnabled(true);
      await settings.setAnime4kEnabled(false);
      c.dispose();
      final restarted = _open(store);
      addTearDown(restarted.dispose);
      final value = await restarted.read(playerSettingsProvider.future);
      expect(value.anime4kEnabled, isFalse);
      expect(value.adaptiveLines, AdaptiveLines.veryStrong);
    },
  );

  for (final prior in ['hybrid', 'cunny', 'cunny2', 'cunnyDs', 'cunnySoft']) {
    test(
      'removed $prior setting is Off across reload, even with a true legacy flag',
      () async {
        final storage = _Storage()
          ..settings.addAll({
            UpscalingEngine.storageKey: prior,
            'player_anime4k_enabled': true,
            'player_anime4k_mode': 'b',
            'player_anime4k_quality': 'l',
            'player_anime4k_shader_dir': '/fixture/Anime4K',
            'player_cunny2_preset': 'balanced',
            AdaptiveLines.storageKey: AdaptiveLines.medium.name,
          });
        final before = Map.of(storage.settings);
        final first = _open(storage);
        final restored = await first.read(playerSettingsProvider.future);
        expect(restored.anime4kEnabled, isFalse);
        expect(restored.anime4kMode, Anime4kMode.b);
        expect(restored.anime4kQuality, Anime4kQuality.l);
        expect(restored.anime4kShaderDirectory, '/fixture/Anime4K');
        expect(restored.adaptiveLines, AdaptiveLines.medium);
        expect(storage.settings, before, reason: 'startup is read-only');
        await first.read(playerSettingsProvider.notifier).setShowPip(false);
        expect(
          first.read(playerSettingsProvider).requireValue.anime4kEnabled,
          isFalse,
        );
        first.dispose();
        final second = _open(storage);
        expect(
          (await second.read(playerSettingsProvider.future)).anime4kEnabled,
          isFalse,
        );
        await second
            .read(playerSettingsProvider.notifier)
            .setAnime4kEnabled(true);
        second.dispose();
        final third = _open(storage);
        final selected = await third.read(playerSettingsProvider.future);
        expect(selected.anime4kEnabled, isTrue);
        expect(selected.anime4kMode, Anime4kMode.b);
        expect(selected.adaptiveLines, AdaptiveLines.medium);
        third.dispose();
      },
    );
  }

  test('old Anime4K settings are honored and disabling does not erase the selected mode', () async {
    final storage = _Storage()
      ..settings.addAll({
        'player_anime4k_enabled': true,
        'player_anime4k_mode': 'aa',
        'player_anime4k_quality': 's',
      });
    final first = _open(storage);
    expect(
      (await first.read(playerSettingsProvider.future)).anime4kEnabled,
      isTrue,
    );
    await first.read(playerSettingsProvider.notifier).setAnime4kEnabled(false);
    first.dispose();
    final priorPreferences = Map.of(storage.settings);
    final second = _open(storage);
    final restored = await second.read(playerSettingsProvider.future);
    expect(restored.anime4kEnabled, isFalse);
    expect(restored.anime4kMode, Anime4kMode.aa);
    expect(restored.anime4kQuality, Anime4kQuality.s);
    expect(storage.settings, priorPreferences);
    second.dispose();
  });
}
