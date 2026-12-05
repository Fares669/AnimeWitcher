import '../../../l10n/generated/app_localizations.dart';
import '../data/upscaling_preferences.dart';

extension UpscalingEngineLabel on UpscalingEngine {
  String label(AppLocalizations strings) => switch (this) {
    UpscalingEngine.off => strings.off,
    UpscalingEngine.anime4k => 'Anime4K',
    UpscalingEngine.cunny => 'CuNNy SOFT',
    UpscalingEngine.cunnyDs => 'CuNNy DS',
    UpscalingEngine.cunny2 => 'CuNNy2 NVL',
  };
}

extension CunnyPresetLabel on CunnyPreset {
  String label(AppLocalizations strings) => switch (this) {
    CunnyPreset.ultraPerformance => strings.cunnyUltraPerformance,
    CunnyPreset.performance => strings.cunnyPerformance,
    CunnyPreset.balanced => strings.cunnyBalanced,
    CunnyPreset.quality => strings.cunnyQuality,
    CunnyPreset.ultraQuality => strings.cunnyUltraQuality,
  };
}

extension CunnyDsSharpnessLabel on CunnyDsSharpness {
  String label(AppLocalizations strings) => switch (this) {
    CunnyDsSharpness.original => strings.cunnyDsSharpnessOff,
    CunnyDsSharpness.light => strings.cunnyDsSharpnessLight,
    CunnyDsSharpness.medium => strings.cunnyDsSharpnessMedium,
    CunnyDsSharpness.strong => strings.cunnyDsSharpnessStrong,
    CunnyDsSharpness.veryStrong => strings.cunnyDsSharpnessVeryStrong,
  };
}
