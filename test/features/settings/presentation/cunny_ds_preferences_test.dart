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
    'legacy CuNNy still restores opt-in SOFT and does not migrate values',
    () {
      expect(
        UpscalingEngine.fromStored('cunny', legacyAnime4kEnabled: true),
        UpscalingEngine.cunny,
      );
      expect(
        UpscalingEngine.fromStored('cunnyDs', legacyAnime4kEnabled: true),
        UpscalingEngine.cunnyDs,
      );
      expect(
        cunnyModelStem(CunnyPreset.ultraPerformance),
        'CuNNy-veryfast-SOFT',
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

  test(
    'the two qualities persist independently and legacy toggle preserves DS',
    () async {
      final storage = _Storage()
        ..settings[CunnyPreset.storageKey] = CunnyPreset.quality.name;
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
      expect(restored.cunnyPreset, CunnyPreset.quality);
      expect(restored.cunnyDsPreset, CunnyPreset.balanced);
      expect(restored.cunnyDsSharpness, CunnyDsSharpness.medium);
      expect(restored.anime4kEnabled, isFalse);
      second.dispose();
    },
  );
}
