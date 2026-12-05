/// Independent from GPU capability: a preference is not a claim that the
/// currently bound renderer can run the selected effect.
enum UpscalingEngine {
  off,
  anime4k,
  cunnyDs,
  hybrid;

  static const storageKey = 'player_upscaling_engine';

  CunnyFamily? get cunnyFamily => switch (this) {
    cunnyDs => CunnyFamily.ds,
    hybrid => CunnyFamily.nvl,
    off || anime4k => null,
  };

  bool get isCunny => cunnyFamily != null;

  /// Migrate without writing any settings at startup. Never opt an existing
  /// viewer into CuNNy or accidentally enable shaders for an unknown value.
  static UpscalingEngine fromStored(
    Object? value, {
    required bool legacyAnime4kEnabled,
  }) => switch (value) {
    null => legacyAnime4kEnabled ? anime4k : off,
    'anime4k' => anime4k,
    'cunnyDs' => cunnyDs,
    'cunny' || 'cunny2' || 'hybrid' => hybrid,
    _ => off,
  };
}

/// Only DS has a native-size restoration mode and an optional sharpening pass.
/// NVL variants are independently trained for 2x enlargement, not DS restoration.
enum CunnyFamily { soft, ds, nvl }

enum CunnyPreset {
  ultraPerformance,
  performance,
  balanced,
  quality,
  ultraQuality;

  static const storageKey = 'player_cunny_preset';
  static const dsStorageKey = 'player_cunny_ds_preset';
  static const nvlStorageKey = 'player_cunny_nvl_preset';

  // Preserve the model used by the first CuNNy2 preview for installations
  // selecting NVL before quality was configurable.
  static const nvlDefault = ultraQuality;
  // New Hybrid users start with the least expensive NVL architecture. This
  // is a conservative opt-in default, not a measured hardware ranking.
  static const hybridDefault = ultraPerformance;

  static CunnyPreset hybridFromStored({
    required Object? engine,
    required Object? nvl,
    required Object? soft,
  }) => fromStored(
    nvl,
    fallback: switch (engine) {
      'cunny2' => nvlDefault,
      'cunny' => fromStored(soft),
      _ => hybridDefault,
    },
  );

  static CunnyPreset fromStored(
    Object? value, {
    CunnyPreset fallback = ultraPerformance,
  }) => switch (value) {
    'ultraPerformance' => ultraPerformance,
    'performance' => performance,
    'balanced' => balanced,
    'quality' => quality,
    'ultraQuality' => ultraQuality,
    _ => fallback,
  };
}

/// Extra, bounded luma sharpening after DS; never modifies model weights.
enum CunnyDsSharpness {
  original(0.0, 0.0),
  light(0.30, 0.025),
  medium(0.55, 0.04),
  strong(0.85, 0.06),
  veryStrong(1.20, 0.085);

  const CunnyDsSharpness(this.amount, this.maxCorrection);

  static const storageKey = 'player_cunny_ds_sharpness';

  final double amount;
  final double maxCorrection;

  static CunnyDsSharpness fromStored(Object? value) => switch (value) {
    'light' => light,
    'medium' => medium,
    'strong' => strong,
    'veryStrong' => veryStrong,
    _ => original,
  };
}
