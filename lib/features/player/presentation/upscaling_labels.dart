import '../../../l10n/generated/app_localizations.dart';
import '../data/cunny_model_profiles.dart';
import '../data/upscaling_preferences.dart';

extension UpscalingEngineLabel on UpscalingEngine {
  String label(AppLocalizations strings) => switch (this) {
    UpscalingEngine.off => strings.off,
    UpscalingEngine.anime4k => 'Anime4K',
    UpscalingEngine.cunnyDs => 'CuNNy DS',
    UpscalingEngine.hybrid => strings.hybridEngine,
  };
}

/// The actual stages used by Hybrid, in execution order. At native size the
/// upscaler is not loaded, so don't label the frame with the selected NVL tier.
String hybridPipelineLabel(CunnyPreset preset, {bool restoreOnly = false}) =>
    restoreOnly
    ? 'Anime4K Restore CNN S'
    : 'Anime4K Restore CNN S → ${cunny2ModelDisplayName(preset)}';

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
