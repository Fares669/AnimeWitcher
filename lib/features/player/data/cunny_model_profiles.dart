import 'upscaling_preferences.dart';

/// Explicit profiles, not an automatic hardware-class detection. See the
/// benchmark report for quality data and the limits of software-renderer times.
String cunnyModelForPreset(CunnyPreset preset) => switch (preset) {
  CunnyPreset.ultraPerformance => 'veryfast',
  CunnyPreset.performance => 'faster',
  CunnyPreset.balanced => 'fast',
  CunnyPreset.quality => '4x12',
  CunnyPreset.ultraQuality => '4x16',
};

String cunnyModelStem(CunnyPreset preset) =>
    'CuNNy-${cunnyModelForPreset(preset)}-SOFT';
