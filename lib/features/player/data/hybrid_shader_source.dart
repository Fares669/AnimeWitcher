import 'cunny_model_profiles.dart';
import 'upscaling_preferences.dart';

const hybridRestorePasses = {
  'AWHybrid-RestoreS-1',
  'AWHybrid-RestoreS-2',
  'AWHybrid-RestoreS-3',
  'AWHybrid-RestoreS-4',
};

bool hybridUsesLuma(CunnyPreset preset) => switch (preset) {
  CunnyPreset.ultraPerformance ||
  CunnyPreset.performance ||
  CunnyPreset.balanced => true,
  _ => false,
};

const _matrix709 = 'vec3(0.2126, 0.7152, 0.0722)';
const _matrix601 = 'vec3(0.299, 0.587, 0.114)';

/// RGB -> source-coded Y, not display brightness. mpv also uses tv/pc.
(String, String, String)? hybridLumaCoefficients(
  String? colorMatrix,
  String? colorRange,
) {
  final coeff = switch (colorMatrix?.trim().toLowerCase()) {
    'bt.601' => _matrix601,
    'bt.709' => _matrix709,
    _ => null,
  };
  final levels = switch (colorRange?.trim().toLowerCase()) {
    'full' || 'pc' => ('1.0', '0.0'),
    'limited' || 'tv' => ('(219.0 / 255.0)', '(16.0 / 255.0)'),
    _ => null,
  };
  return coeff == null || levels == null ? null : (coeff, levels.$1, levels.$2);
}

String _once(String s, String from, String to) {
  if (from.allMatches(s).length != 1) {
    throw const FormatException('Unknown Hybrid shader template');
  }
  return s.replaceFirst(from, to);
}

/// Use only with verified, bundled Restore S / CuNNy2 NVL shader assets.
/// Restore is always the only source-size network. Both parts hook MAIN:
/// mpv executes LUMA before MAIN, regardless of glsl-shaders list order.
/// All numerical weights, biases and phase ordering are kept unchanged.
String buildHybridShaderSource(
  String restore, {
  required CunnyPreset preset,
  String? nvl,
  String? colorMatrix,
  String? colorRange,
}) {
  final lines = restore.replaceAll('\r\n', '\n');
  const descriptions = ['4x3x3x3', '4x3x3x8', '4x3x3x8', '3x3x3x8'];
  var index = 0;
  final tagged = lines.replaceAllMapped(
    RegExp(r'^//!DESC (.+)$', multiLine: true),
    (m) {
      if (index >= descriptions.length ||
          m[1] != 'Anime4K-v4.0-Restore-CNN-(S)-Conv-${descriptions[index]}') {
        throw const FormatException('Wrong Anime4K Restore S stage');
      }
      return '//!DESC ${hybridRestorePasses.elementAt(index++)}${nvl == null ? '-Only' : ''}';
    },
  );
  if (index != descriptions.length || !tagged.contains('//!SAVE MAIN\n')) {
    throw const FormatException('Incomplete Anime4K Restore S');
  }
  const adaptation =
      '// AnimeWitcher Hybrid adaptation (2026-12-05): indexed Restore S passes; '
      'post-restore CuNNy2 when enlarging. Original licenses below.\n';
  if (nvl == null) return '$adaptation$tagged';
  var neural = nvl.replaceAll('\r\n', '\n');
  final labels = RegExp(
    r'^//!DESC (.+)$',
    multiLine: true,
  ).allMatches(neural).map((m) => m[1]!).toList();
  final expected = cunny2UpstreamPasses(preset).toList();
  final luma = hybridUsesLuma(preset);
  final hook = luma ? 'LUMA' : 'MAIN';
  final guards =
      '//!WHEN OUTPUT.w $hook.w / 1.3 > OUTPUT.h $hook.h / 1.3 > *\n';
  if (labels.join('\n') != expected.join('\n') ||
      '//!HOOK $hook\n'.allMatches(neural).length != expected.length ||
      guards.allMatches(neural).length != expected.length) {
    throw const FormatException('Unknown CuNNy2 Hybrid stages or scale guard');
  }
  if (luma) {
    final (coeff, gain, offset) =
        hybridLumaCoefficients(colorMatrix, colorRange) ??
        (throw const FormatException(
          'Unsupported Hybrid luma matrix or range',
        ));
    // Read luma directly from the restored MAIN halo in the first workgroup,
    // just like the native path. No extra conversion pass or full-size texture.
    const fetch =
        '(MAIN_mul * texelFetch(MAIN_raw, clamp(pos + ivec2(x, y), '
        'ivec2(0), sz) * ivec2(1, 1) + ivec2(0, 0), 0))';
    neural = neural.replaceAll('LUMA', 'MAIN');
    neural = _once(
      neural,
      '#define l0(x, y) F($fetch.r)',
      '#define l0(x, y) F(dot($fetch.rgb, $coeff) * $gain + $offset)',
    );
    neural = _once(neural, '//!COMPONENTS 1\n', '//!COMPONENTS 4\n');
    // Equal correction in R/G/B changes only Y. At each shuffle phase the
    // bilinear base is the *restored* MAIN sample. This is equivalent to
    // adding the residual in Y and inverting the range+matrix, without a
    // separate upscaled luma target or a chroma round trip.
    for (var i = 0; i < 4; i++) {
      final loc = 'fpos + vec2(${i % 2}.0, ${i ~/ 2}.0) * opt';
      final phase = 'r0.${'xyzw'[i]}';
      neural = _once(
        neural,
        'vec4($phase + MAIN_tex($loc).r, 0.0, 0.0, 1.0)',
        '(MAIN_tex($loc) + vec4(vec3(float($phase) / $gain), 0.0))',
      );
    }
  }
  return '$adaptation$tagged\n$neural';
}
