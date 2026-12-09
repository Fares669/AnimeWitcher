import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import 'adaptive_line_source.dart' show adaptiveLinePassName;
import 'anime4k_mpv_trace.dart';

final _restoreFile = RegExp(
  r'^Anime4K_Restore_CNN_(Soft_)?(S|M|L|VL|UL)\.glsl$',
);

/// A known, unconditional final Restore stage. Do not expect a conditional
/// x2 pass at native size, or confuse a Clamp statistics pass with Restore.
@visibleForTesting
String? classicMpvAuditPass(
  Iterable<String> files, {
  bool withAdaptive = false,
}) {
  for (final file in files) {
    final match = _restoreFile.firstMatch(file);
    if (match == null) continue;
    final soft = match[1] == null ? '' : '-Soft';
    final size = match[2]!;
    final shape = switch (size) {
      'S' => '3x3x3x8',
      'M' => '3x1x1x56',
      'L' => '3x3x3x16',
      'VL' => '3x1x1x112',
      _ => '3x1x1x120',
    };
    return 'Anime4K-v4.0-Restore-CNN$soft-($size)-Conv-$shape';
  }
  return withAdaptive ? adaptiveLinePassName : null;
}

/// Opt into one short legacy-GL trace after a settings write. Property
/// readback is not evidence of rendering. No audit work occurs normally, and
/// a paused frame, unsupported timer, or custom label is not a failure.
void auditClassicMpvShader({
  required NativePlayer player,
  required String vo,
  required String requestedShaders,
  required Iterable<String> files,
  required bool Function() isCurrent,
  bool withAdaptive = false,
}) {
  if (!kDebugMode ||
      !const bool.fromEnvironment('AW_ANIME4K_GLSL_AUDIT') ||
      requestedShaders.isEmpty ||
      (vo != 'libmpv' && vo != 'gpu')) {
    return;
  }
  final label = classicMpvAuditPass(files, withAdaptive: withAdaptive);
  if (label == null) return;
  unawaited(_audit(player, requestedShaders, label, isCurrent));
}

Future<void> _audit(
  NativePlayer player,
  String expected,
  String label,
  bool Function() isCurrent,
) async {
  Anime4kMpvTrace? trace;
  try {
    if (!isCurrent()) return;
    trace = await Anime4kMpvTrace.startClassic(
      player,
      label,
      const Duration(milliseconds: 900),
    );
    if (!isCurrent()) return;
    final observed = await trace?.result ?? false;
    if (!isCurrent() ||
        (await player.getProperty('glsl-shaders')).trim() != expected ||
        !isCurrent()) {
      return;
    }
    debugPrint(
      'Anime4K GLSL: ${observed ? 'observed timed pass' : 'unverified pass'}: $label',
    );
  } catch (_) {
    // Diagnostic only; never change shaders, seek, or delay playback.
  } finally {
    trace?.cancel();
  }
}
