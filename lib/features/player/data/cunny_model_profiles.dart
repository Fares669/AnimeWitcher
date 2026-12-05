import 'upscaling_preferences.dart';

/// Explicit profiles, not an automatic hardware-class detection. See the
/// benchmark report for quality data and the limits of software-renderer times.
String cunnyModelForPreset(CunnyPreset preset, {bool ds = false}) =>
    switch (preset) {
      CunnyPreset.ultraPerformance => ds ? 'faster' : 'veryfast',
      CunnyPreset.performance => ds ? 'fast' : 'faster',
      CunnyPreset.balanced => ds ? '2x12' : 'fast',
      CunnyPreset.quality => '4x12',
      CunnyPreset.ultraQuality => '4x16',
    };

String cunnyModelStem(CunnyPreset preset, {bool ds = false}) =>
    'CuNNy-${cunnyModelForPreset(preset, ds: ds)}-${ds ? 'DS' : 'SOFT'}';
