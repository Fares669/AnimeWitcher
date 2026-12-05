import 'dart:convert';

import 'cunny_model_profiles.dart';
import 'upscaling_preferences.dart';

String cunnyOutputPass(
  String stem, {
  required bool nativeSize,
  required CunnyDsSharpness sharpness,
}) =>
    '$stem-out-${nativeSize ? 'native' : 'shuffle'}'
    '${sharpness == CunnyDsSharpness.original ? '' : '-sharp-input'}';

String cunnyDsSharpPass(
  String stem, {
  required bool nativeSize,
  required CunnyDsSharpness sharpness,
}) => '$stem-sharp-${nativeSize ? 'native' : 'shuffle'}-${sharpness.name}';

Set<String> cunnyRequiredPasses(
  CunnyPreset preset, {
  CunnyFamily family = CunnyFamily.soft,
  bool nativeSize = false,
  CunnyDsSharpness sharpness = CunnyDsSharpness.original,
}) {
  final ds = family == CunnyFamily.ds;
  if (nativeSize && !ds) return const {};
  if (family == CunnyFamily.nvl) {
    // Match the exact pinned RGB exporter descriptions, not an installed
    // path, previous family’s telemetry, or a zero-time shader registration.
    return const {
      'CuNNy-4x16-NVL : in (3x16)',
      'CuNNy-4x16-NVL : conv1 (16x16)',
      'CuNNy-4x16-NVL : conv2 (16x16)',
      'CuNNy-4x16-NVL : conv3 (16x16)',
      'CuNNy-4x16-NVL : conv4 (16x16)',
      'CuNNy-4x16-NVL : out-shuffle (16x12)',
    };
  }
  final stem = cunnyModelStem(preset, ds: ds);
  final depth = cunnyModelForPreset(preset, ds: ds).startsWith('4x') ? 4 : 2;
  final level = ds ? sharpness : CunnyDsSharpness.original;
  return {
    '$stem-in',
    for (int n = 1; n <= depth; n++) '$stem-conv$n',
    cunnyOutputPass(stem, nativeSize: nativeSize, sharpness: level),
    if (level != CunnyDsSharpness.original)
      cunnyDsSharpPass(stem, nativeSize: nativeSize, sharpness: level),
  };
}

bool _positive(Object? value) => value is num && value.isFinite && value > 0;
final _stagePattern = RegExp(
  r'CuNNy-4x16-NVL : (?:in|conv[1-4]|out-shuffle) \(\d+x\d+\)|CuNNy-[a-zA-Z0-9-]+',
);

/// mpv's string representation of its NODE property is JSON. The string
/// property glsl-shaders, in contrast, just echoes what was requested.
bool cunnyTimedPasses(String value, Set<String> requiredPasses) {
  if (value.isEmpty || requiredPasses.isEmpty) return false;
  try {
    final node = jsonDecode(value);
    if (node is! Map || node['fresh'] is! List) return false;
    final found = <String>{};
    for (final pass in node['fresh'] as List) {
      if (pass is! Map ||
          !_positive(pass['last']) ||
          !_positive(pass['count']) ||
          pass['desc'] is! String) {
        continue;
      }
      found.addAll(
        _stagePattern.allMatches(pass['desc'] as String).map((m) => m[0]!),
      );
    }
    return found.containsAll(requiredPasses);
  } on FormatException {
    return false;
  }
}

/// Recognize measured legacy mpv passes, not "registering hook" or a compiler
/// echo. Failed shader compilation still prints the pass name with zero time.
class CunnyTraceEvidence {
  CunnyTraceEvidence(this.requiredPasses);
  final Set<String> requiredPasses;
  final _seen = <String>{};
  bool _failed = false;
  bool get accepted =>
      !_failed &&
      requiredPasses.isNotEmpty &&
      _seen.containsAll(requiredPasses);
  bool get failed => _failed;

  static final _timing = RegExp(r"^pass '([^']+)': last ([0-9]+)us ");
  void record({
    required String prefix,
    required int level,
    required String line,
  }) {
    if (prefix == 'overflow') {
      _failed = true;
      return;
    }
    if (!isRenderer(prefix)) return;
    if (level > 0 && level <= 20) {
      _failed = true;
      return;
    }
    if (level != 70 || !line.startsWith('pass ')) return;
    final match = _timing.firstMatch(line);
    if (match == null || int.tryParse(match[2]!) == 0) return;
    _seen.addAll(
      _stagePattern
          .allMatches(match[1]!)
          .map((m) => m[0]!)
          .where(requiredPasses.contains),
    );
  }

  static bool isRenderer(String prefix) =>
      prefix == 'libmpv_render' ||
      prefix.startsWith('libmpv_render/') ||
      prefix == 'vo/gpu' ||
      prefix.startsWith('vo/gpu/');
}
