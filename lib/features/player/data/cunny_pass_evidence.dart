import 'dart:convert';

import 'adaptive_line_source.dart' show adaptiveLinePassName;

import 'cunny_model_profiles.dart';
import 'hybrid_shader_source.dart';
import 'upscaling_preferences.dart';

/// Exact, positively timed constituent passes of a Hybrid render. Native-size
/// and pre-upscale descriptions differ so stale 2x data cannot admit a
/// restore-only switch. Two upstream middle Restore descriptions are identical;
/// portable materialization indexes each without changing its math.
Set<String> hybridRequiredPasses(
  CunnyPreset preset, {
  required bool nativeSize,
  bool withAdaptiveLines = false,
}) => {
  if (withAdaptiveLines) adaptiveLinePassName,
  for (final tag in hybridRestorePasses) nativeSize ? '$tag-Only' : tag,
  if (!nativeSize) ...cunny2UpstreamPasses(preset),
};

bool _positive(Object? value) => value is num && value.isFinite && value > 0;
final _stagePattern = RegExp(
  '${RegExp.escape(adaptiveLinePassName)}(?![a-zA-Z0-9-])|'
  r'CuNNy-(?:veryfast|faster|fast|4x12|4x16)-NVL : (?:in|conv[1-4]|out-shuffle) \(\d+x\d+\)|AWHybrid-RestoreS-[1-4](?:-Only)?(?![a-zA-Z0-9-])',
);

/// Evidence must come from both networks, in order. Never fill gaps using
/// out-of-order results or unrelated passes from an earlier render.
final class HybridPassSequence {
  HybridPassSequence(Set<String> required)
    : _ordered = required.toList(growable: false),
      _required = required;
  final List<String> _ordered;
  final Set<String> _required;
  var _at = 0;
  bool get complete => _ordered.isNotEmpty && _at == _ordered.length;

  void record(String description) {
    for (final m in _stagePattern.allMatches(description)) {
      final tag = m[0]!;
      if (!_required.contains(tag) || complete) continue;
      _at = tag == _ordered[_at] ? _at + 1 : (tag == _ordered.first ? 1 : 0);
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
    final run = HybridPassSequence(requiredPasses);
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
  CunnyTraceEvidence(this.requiredPasses)
    : _run = HybridPassSequence(requiredPasses);
  final Set<String> requiredPasses;
  final HybridPassSequence _run;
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
