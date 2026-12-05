import 'dart:convert';

import 'cunny_model_profiles.dart';
import 'hybrid_shader_source.dart';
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
  if (family == CunnyFamily.nvl) {
    return hybridRequiredPasses(preset, nativeSize: nativeSize);
  }
  if (nativeSize && !ds) return const {};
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

/// Exact, positively timed constituent passes of a Hybrid render. Native-size
/// and pre-upscale descriptions differ so stale 2x data cannot admit a
/// restore-only switch. Two upstream middle Restore descriptions are identical;
/// portable materialization indexes each without changing its math.
Set<String> hybridRequiredPasses(
  CunnyPreset preset, {
  required bool nativeSize,
}) => {
  for (final tag in hybridRestorePasses) nativeSize ? '$tag-Only' : tag,
  if (!nativeSize) ...cunny2UpstreamPasses(preset),
};

bool _positive(Object? value) => value is num && value.isFinite && value > 0;
final _stagePattern = RegExp(
  r'CuNNy-(?:veryfast|faster|fast|4x12|4x16)-NVL : (?:in|conv[1-4]|out-shuffle) \(\d+x\d+\)|CuNNy-[a-zA-Z0-9-]+|AWHybrid-RestoreS-[1-4](?:-Only)?(?![a-zA-Z0-9-])',
);

// The flat set used by independent CuNNy DS passes is not enough for Hybrid:
// a list of shaders or a trace proving both in the wrong order isn't a chain.
class _PassRun {
  _PassRun(this.required)
    : _ordered =
          required.any(hybridRestorePasses.contains) ||
              required.contains('AWHybrid-RestoreS-1-Only')
          ? required.toList()
          : null;

  final Set<String> required;
  final List<String>? _ordered;
  final _seen = <String>{};
  var _at = 0;
  bool get complete =>
      required.isNotEmpty &&
      (_ordered == null ? _seen.containsAll(required) : _at == _ordered.length);

  void record(String description) {
    for (final m in _stagePattern.allMatches(description)) {
      final tag = m[0]!;
      if (!required.contains(tag)) continue;
      final order = _ordered;
      if (order == null) {
        _seen.add(tag);
      } else if (_at < order.length) {
        // A new first pass starts a fresh frame, so missing timings cannot be
        // filled with out-of-order results from another render.
        _at = tag == order[_at] ? _at + 1 : (tag == order.first ? 1 : 0);
      }
    }
  }
}

/// mpv's string representation of its NODE property is JSON. The string
/// property glsl-shaders, in contrast, just echoes what was requested.
bool cunnyTimedPasses(String value, Set<String> requiredPasses) {
  if (value.isEmpty || requiredPasses.isEmpty) return false;
  try {
    final node = jsonDecode(value);
    if (node is! Map || node['fresh'] is! List) return false;
    final run = _PassRun(requiredPasses);
    for (final pass in node['fresh'] as List) {
      if (pass is! Map ||
          !_positive(pass['last']) ||
          !_positive(pass['count']) ||
          pass['desc'] is! String) {
        continue;
      }
      run.record(pass['desc'] as String);
    }
    return run.complete;
  } on FormatException {
    return false;
  }
}

/// Recognize measured legacy mpv passes, not "registering hook" or a compiler
/// echo. Failed shader compilation still prints the pass name with zero time.
class CunnyTraceEvidence {
  CunnyTraceEvidence(this.requiredPasses) : _run = _PassRun(requiredPasses);
  final Set<String> requiredPasses;
  final _PassRun _run;
  bool _failed = false;
  bool get accepted => !_failed && _run.complete;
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
    _run.record(match[1]!);
  }

  static bool isRenderer(String prefix) =>
      prefix == 'libmpv_render' ||
      prefix.startsWith('libmpv_render/') ||
      prefix == 'vo/gpu' ||
      prefix.startsWith('vo/gpu/');
}
