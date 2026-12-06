/// Independent from GPU capability: a preference is not a claim that the
/// currently bound renderer can run the selected effect.
enum UpscalingEngine {
  off,
  anime4k,
  hybrid;

  static const storageKey = 'player_upscaling_engine';

  /// Migrate without writing any settings at startup. Never opt an existing
  /// viewer into CuNNy or accidentally enable shaders for an unknown value.
  static UpscalingEngine fromStored(
    Object? value, {
    required bool legacyAnime4kEnabled,
  }) => switch (value) {
    null => legacyAnime4kEnabled ? anime4k : off,
    'anime4k' => anime4k,
    'cunny' || 'cunny2' || 'hybrid' => hybrid,
    // This also disables the retired 'cunnyDs' engine, even when the
    // legacy Anime4K switch was on. Never substitute a different effect.
    _ => off,
  };
}

enum CunnyPreset {
  ultraPerformance,
  performance,
  balanced,
  quality,
  ultraQuality;

  static const storageKey = 'player_cunny_preset';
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
