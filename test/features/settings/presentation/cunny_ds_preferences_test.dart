import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/player/data/cunny_model_profiles.dart';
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
  test(
    'legacy opt-in CuNNy choices resolve to Hybrid; DS still resolves to DS',
    () {
      for (final name in ['cunny', 'cunny2', 'hybrid']) {
        expect(
          UpscalingEngine.fromStored(name, legacyAnime4kEnabled: true),
          UpscalingEngine.hybrid,
        );
      }
      expect(
        UpscalingEngine.fromStored('cunnyDs', legacyAnime4kEnabled: true),
        UpscalingEngine.cunnyDs,
      );
      expect(
        CunnyPreset.values.map((preset) => cunnyModelStem(preset, ds: true)),
        [
          'CuNNy-faster-DS',
          'CuNNy-fast-DS',
          'CuNNy-2x12-DS',
          'CuNNy-4x12-DS',
          'CuNNy-4x16-DS',
        ],
      );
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
          CunnyPreset.dsStorageKey: 'performance',
          CunnyDsSharpness.storageKey: 'strong',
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
      expect(restarted.cunnyNvlPreset, expected);
      expect(restarted.cunnyDsPreset, CunnyPreset.performance);
      expect(restarted.cunnyDsSharpness, CunnyDsSharpness.strong);
      second.dispose();
    }
  });

  test('DS and Hybrid qualities persist independently; disabling old Anime4K does not stop DS', () async {
    final storage = _Storage()
      ..settings[CunnyPreset.nvlStorageKey] = CunnyPreset.quality.name;
    ProviderContainer open() => ProviderContainer(
      overrides: [storageServiceProvider.overrideWithValue(storage)],
    );

    final first = open();
    final initial = await first.read(playerSettingsProvider.future);
    expect(initial.cunnyDsPreset, CunnyPreset.ultraPerformance);
    expect(initial.cunnyDsSharpness, CunnyDsSharpness.original);
    final set = first.read(playerSettingsProvider.notifier);
    await set.setUpscalingEngine(UpscalingEngine.cunnyDs);
    await set.setCunnyDsPreset(CunnyPreset.balanced);
    await set.setCunnyDsSharpness(CunnyDsSharpness.medium);
    await set.setAnime4kEnabled(false);
    expect(
      first.read(playerSettingsProvider).requireValue.upscalingEngine,
      UpscalingEngine.cunnyDs,
    );
    first.dispose();

    final second = open();
    final restored = await second.read(playerSettingsProvider.future);
    expect(restored.upscalingEngine, UpscalingEngine.cunnyDs);
    expect(restored.cunnyNvlPreset, CunnyPreset.quality);
    expect(restored.cunnyDsPreset, CunnyPreset.balanced);
    expect(restored.cunnyDsSharpness, CunnyDsSharpness.medium);
    expect(restored.anime4kEnabled, isFalse);
    second.dispose();
  });
}
