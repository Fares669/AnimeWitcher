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

typedef _NvlProfile = ({String name, List<int> channels});

// The first three pinned checkpoints are luma, not smaller RGB variants.
// Channel sequences also identify the exact upstream pass names to measure.
_NvlProfile _nvlProfile(CunnyPreset preset) => switch (preset) {
  CunnyPreset.ultraPerformance => (
    name: 'veryfast',
    channels: const [1, 8, 8, 4, 4],
  ),
  CunnyPreset.performance => (name: 'faster', channels: const [1, 8, 8, 8, 4]),
  CunnyPreset.balanced => (name: 'fast', channels: const [1, 12, 12, 8, 4]),
  CunnyPreset.quality => (
    name: '4x12',
    channels: const [3, 12, 12, 12, 12, 12, 12],
  ),
  CunnyPreset.ultraQuality => (
    name: '4x16',
    channels: const [3, 16, 16, 16, 16, 16, 12],
  ),
};

String cunny2ModelDisplayName(CunnyPreset preset) =>
    'CuNNy2 ${_nvlProfile(preset).name.replaceFirst('x', '×')} NVL';

Set<String> cunny2UpstreamPasses(CunnyPreset preset) {
  final (name: model, :channels) = _nvlProfile(preset);
  return {
    for (var i = 0; i + 1 < channels.length; i++)
      'CuNNy-$model-NVL : ${i == 0
          ? 'in'
          : i + 2 == channels.length
          ? 'out-shuffle'
          : 'conv$i'} (${channels[i]}x${channels[i + 1]})',
  };
}

String cunnyAssetStem(CunnyFamily family, CunnyPreset preset) =>
    family == CunnyFamily.nvl
    ? 'CuNNy2-${_nvlProfile(preset).name}-NVL'
    : cunnyModelStem(preset, ds: family == CunnyFamily.ds);

String cunnyModelStem(CunnyPreset preset, {bool ds = false}) =>
    'CuNNy-${cunnyModelForPreset(preset, ds: ds)}-${ds ? 'DS' : 'SOFT'}';
