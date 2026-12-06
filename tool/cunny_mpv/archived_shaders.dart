// Offline regression tooling for the retired DS/SOFT models. This file is
// outside lib/ and these models are intentionally absent from the app bundle.
import 'dart:io';

import 'package:animewitcher/features/player/data/cunny_model_assets.dart'
    show cunnyLegacyGlSource;

enum ArchivedDsSharpness {
  original(0.0, 0.0),
  light(0.30, 0.025),
  medium(0.55, 0.04),
  strong(0.85, 0.06),
  veryStrong(1.20, 0.085);

  const ArchivedDsSharpness(this.amount, this.maxCorrection);

  final double amount;
  final double maxCorrection;
}

const _dsUpscaleWhen =
    '//!WHEN OUTPUT.w LUMA.w / 1.3 > OUTPUT.h LUMA.h / 1.3 > *\n';

Future<String> archivedSource(
  String family,
  String model, {
  required bool nativeSize,
  required ArchivedDsSharpness sharpness,
}) async {
  final path =
      'assets/cunny/$family/float/CuNNy-$model-${family.toUpperCase()}.glsl';
  var source = await File(path).readAsString();
  if (nativeSize) source = cunnyNativeSizeDsSource(source);
  source = cunnyLegacyGlSource(source);
  if (sharpness == ArchivedDsSharpness.original) return source;
  return cunnySharpenedDsSource(
    source,
    nativeSize: nativeSize,
    sharpness: sharpness,
  );
}

String cunnyOutputPass(
  String stem, {
  required bool nativeSize,
  required ArchivedDsSharpness sharpness,
}) =>
    '$stem-out-${nativeSize ? 'native' : 'shuffle'}'
    '${sharpness == ArchivedDsSharpness.original ? '' : '-sharp-input'}';

String cunnyDsSharpPass(
  String stem, {
  required bool nativeSize,
  required ArchivedDsSharpness sharpness,
}) => '$stem-sharp-${nativeSize ? 'native' : 'shuffle'}-${sharpness.name}';

/// Native-size DS is a *presentation* of the original 2x neural model, not
/// new "1x" weights. Every convolution and both the base and residual terms
/// are retained. The final workgroup writes the area average of its four
/// reconstructed phases, at the source sample coordinate. This avoids
/// rounding each phase or allocating a 2x luma image to downsample it.
/// Only our known, pinned DS templates are accepted.
String cunnyNativeSizeDsSource(String original) {
  final stages = original.replaceAll('\r\n', '\n').split('//!DESC ');
  if (stages.length < 3) {
    throw const FormatException('Unknown DS model');
  }
  final stemMatch = RegExp(r'^(CuNNy-(?:faster|fast|2x12|4x12|4x16)-DS)-in\n')
      .firstMatch(stages[1]);
  if (stemMatch == null) {
    throw const FormatException('Not a shipped CuNNy DS model');
  }
  final stem = stemMatch.group(1)!;
  final depth = stem.startsWith('CuNNy-4x') ? 4 : 2;
  if (stages.length != depth + 3) {
    throw const FormatException('Unexpected number of DS passes');
  }
  String once(String value, String from, String to) {
    if (from.allMatches(value).length != 1) {
      throw const FormatException('Unrecognized CuNNy DS shader template');
    }
    return value.replaceFirst(from, to);
  }

  for (var i = 1; i < stages.length; i++) {
    final tag = i == 1
        ? 'in'
        : i == stages.length - 1
        ? 'out-shuffle'
        : 'conv${i - 1}';
    if (!stages[i].startsWith('$stem-$tag\n//!HOOK LUMA\n')) {
      throw const FormatException('Unexpected DS shader pass order');
    }
    stages[i] = once(stages[i], _dsUpscaleWhen, '');
  }
  var last = stages.last;
  last = once(last, '$stem-out-shuffle\n', '$stem-out-native\n');
  last = once(last, '//!COMPUTE 16 16 8 8\n', '//!COMPUTE 8 8 8 8\n');
  last = once(last, '//!WIDTH LUMA.w 2 *\n', '//!WIDTH LUMA.w\n');
  last = once(last, '//!HEIGHT LUMA.h 2 *\n', '//!HEIGHT LUMA.h\n');
  // Keep the upstream 2x 'opos' and 'fpos': they address the four
  // original bilinear base samples. Only the imageStore destination changes.
  String base(int i) =>
      'LUMA_tex(fpos + vec2(${i % 2}.0, ${i ~/ 2}.0) * opt).r';
  final previous = [
    for (var i = 0; i < 4; i++)
      '\timageStore(out_image, opos + ivec2(${i % 2}, ${i ~/ 2}), '
          'vec4(r0.${'xyzw'[i]} + ${base(i)}, 0.0, 0.0, 1.0));',
  ].join('\n');
  final replacement = [
    // The local workgroup has finished its shared-memory barrier by here.
    '\tif (any(greaterThan(pos, sz))) return;',
    '\tvec4 phases = vec4(r0) + vec4(${[for (var i = 0; i < 4; i++) base(i)].join(', ')});',
    '\timageStore(out_image, pos, vec4(dot(phases, vec4(0.25)), 0.0, 0.0, 1.0));',
  ].join('\n');
  stages[stages.length - 1] = once(last, previous, replacement);
  return '// AnimeWitcher adaptation (2026-12-05): native-size DS output; '
      'fused area reduction of four luma phases.\n${stages.join('//!DESC ')}';
}

/// Opt-in postprocessing after the checksum-verified DS reconstruction. Save
/// that luma temporarily so the extra pass runs on the model's grid, not the
/// display grid. Ordinary 2x retains the original guard on *unmodified* LUMA;
/// no hook can sharpen a video when the neural model was skipped.
String cunnySharpenedDsSource(
  String original, {
  required bool nativeSize,
  required ArchivedDsSharpness sharpness,
}) {
  if (sharpness == ArchivedDsSharpness.original) return original;
  final normalized = original.replaceAll('\r\n', '\n');
  final finalStage = normalized.lastIndexOf('//!DESC ');
  if (finalStage < 0) throw const FormatException('Unknown DS shader');
  final last = normalized.substring(finalStage);
  final match = RegExp(
    r'^//!DESC (CuNNy-(?:faster|fast|2x12|4x12|4x16)-DS)-out-(native|shuffle)\n//!HOOK LUMA\n',
  ).firstMatch(last);
  if (match == null ||
      (match[2] == 'native') != nativeSize ||
      last.contains('//!SAVE ') ||
      last.contains(_dsUpscaleWhen) == nativeSize) {
    throw const FormatException('Unexpected DS output shader');
  }
  final stem = match[1]!;
  final output = cunnyOutputPass(
    stem,
    nativeSize: nativeSize,
    sharpness: sharpness,
  );
  final sharpen = cunnyDsSharpPass(
    stem,
    nativeSize: nativeSize,
    sharpness: sharpness,
  );
  return '''// AnimeWitcher adaptation (2026-12-05): optional DS luma sharpening.
${normalized.substring(0, finalStage)}//!DESC $output
//!HOOK LUMA
//!SAVE CUNNY_DS_RECON
${last.substring(match.end).trimRight()}

//!DESC $sharpen
//!HOOK LUMA
//!BIND LUMA
//!BIND CUNNY_DS_RECON
//!WIDTH CUNNY_DS_RECON.w
//!HEIGHT CUNNY_DS_RECON.h
//!COMPONENTS 1
${nativeSize ? '' : _dsUpscaleWhen}float ds_luma(ivec2 pos, ivec2 last) {
    return CUNNY_DS_RECON_mul * texelFetch(
        CUNNY_DS_RECON_raw, clamp(pos, ivec2(0), last), 0).r;
}
vec4 hook() {
    ivec2 pos = ivec2(CUNNY_DS_RECON_pos * CUNNY_DS_RECON_size);
    ivec2 last = ivec2(CUNNY_DS_RECON_size) - ivec2(1);
    float c = ds_luma(pos, last);
    float n = ds_luma(pos + ivec2(0, -1), last);
    float s = ds_luma(pos + ivec2(0, 1), last);
    float w = ds_luma(pos + ivec2(-1, 0), last);
    float e = ds_luma(pos + ivec2(1, 0), last);
    float low = min(c, min(min(n, s), min(w, e)));
    float high = max(c, max(max(n, s), max(w, e)));
    float correction = ${sharpness.amount} * (c - (n + s + w + e) * 0.25);
    float y = clamp(c + clamp(correction, -${sharpness.maxCorrection}, ${sharpness.maxCorrection}), low, high);
    return vec4(y, 0.0, 0.0, 1.0);
}
''';
}
