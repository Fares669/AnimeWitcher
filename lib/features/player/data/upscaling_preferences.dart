/// Preview selection and the one-way migration from older renderer settings.
enum UpscalingEngine {
  off,
  anime4k;

  static const storageKey = 'player_upscaling_engine';

  /// A removed or unknown engine never activates another effect. Old installs
  /// without the engine key retain the original Anime4K switch.
  static UpscalingEngine fromStored(
    Object? value, {
    required bool legacyAnime4kEnabled,
  }) => switch (value) {
    null => legacyAnime4kEnabled ? anime4k : off,
    'anime4k' => anime4k,
    _ => off,
  };
}
