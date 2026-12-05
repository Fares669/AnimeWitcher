import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'cunny_model_profiles.dart';
import 'cunny_pass_evidence.dart';
import 'upscaling_preferences.dart';

const _root = 'assets/cunny';
const _upstreamRevision = '906031bb00c15dd6a6bbbaa21c0eb0b724ca8437';
const _dsUpscaleWhen =
    '//!WHEN OUTPUT.w LUMA.w / 1.3 > OUTPUT.h LUMA.h / 1.3 > *\n';

/// Legacy mpv inserts hook source *after* uniforms. Some GL compilers reject
/// #extension in that position, regardless of FP16 availability. Select
/// upstream's exact FP32 fallback. Fail closed if its source template changes.
String cunnyLegacyGlSource(String original) {
  const block =
      '#extension GL_EXT_shader_explicit_arithmetic_types_float16 : enable\n'
      '#ifdef GL_EXT_shader_explicit_arithmetic_types_float16\n'
      '#\tdefine V4 f16vec4\n#\tdefine M4 f16mat4\n#\tdefine F float16_t\n'
      '#else\n#\tdefine V4 vec4\n#\tdefine M4 mat4\n#\tdefine F float\n#endif';
  // The NVL exporter declares a 3-vector and a 3×4 matrix in its input
  // pass even when that checkpoint processes only luma. Keep those types
  // in the exact FP32 fallback without changing any coefficients.
  final rgbBlock = block
      .replaceFirst(
        '#else',
        '#\tdefine M3x4 f16mat3x4\n#\tdefine V3 f16vec3\n#else',
      )
      .replaceFirst(
        '#endif',
        '#\tdefine M3x4 mat3x4\n#\tdefine V3 vec3\n#endif',
      );
  final normalized = original.replaceAll('\r\n', '\n');
  final passes = RegExp(
    r'^//!COMPUTE ',
    multiLine: true,
  ).allMatches(normalized).length;
  final rgbInputs = rgbBlock.allMatches(normalized).length;
  final usesNvlExporter = RegExp(
    r'^//!DESC CuNNy-(?:veryfast|faster|fast|4x12|4x16)-NVL : in ',
    multiLine: true,
  ).hasMatch(normalized);
  if (passes < 1 ||
      rgbInputs !=
          (usesNvlExporter || normalized.contains('//!HOOK MAIN\n') ? 1 : 0) ||
      block.allMatches(normalized).length + rgbInputs != passes) {
    throw const FormatException('Unknown CuNNy hook format');
  }
  const fp32 = '#define V4 vec4\n#define M4 mat4\n#define F float';
  final result = normalized
      .replaceAll(rgbBlock, '$fp32\n#define M3x4 mat3x4\n#define V3 vec3')
      .replaceAll(block, fp32);
  if (result.contains('#extension')) {
    throw const FormatException('Unexpected GLSL extension directive');
  }
  return '// AnimeWitcher adaptation (2026-12-05): select upstream FP32 fallback.\n$result';
}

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
  required CunnyDsSharpness sharpness,
}) {
  if (sharpness == CunnyDsSharpness.original) return original;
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

/// Materialization is opt-in. mpv, like the Metal implementation, accepts a
/// real file path. Check both bundled bytes and cached files and publish a
/// complete file atomically. No models are read or unpacked at launch.
class CunnyModelAssets {
  CunnyModelAssets({AssetBundle? bundle, Future<Directory> Function()? cache})
    : _bundle = bundle ?? rootBundle,
      _cache = cache ?? getTemporaryDirectory;

  final AssetBundle _bundle;
  final Future<Directory> Function() _cache;
  Map<String, String>? _digests;

  Future<Map<String, String>> _manifest() async {
    final existing = _digests;
    if (existing != null) return existing;
    final value = jsonDecode(await _bundle.loadString('$_root/models.json'));
    if (value is! Map ||
        value['upstreamRevision'] != _upstreamRevision ||
        value['files'] is! Map) {
      throw const FormatException('Unexpected CuNNy manifest');
    }
    return _digests = Map<String, String>.from(value['files'] as Map);
  }

  Future<String> _file(
    String asset, {
    bool legacyGl = false,
    bool nativeSize = false,
    CunnyDsSharpness sharpness = CunnyDsSharpness.original,
  }) async {
    final digest = (await _manifest())[asset];
    if (digest == null || !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
      throw const FormatException('Unknown CuNNy asset');
    }
    final data = await _bundle.load(asset);
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    final cache = (await _cache()).path;
    final precision = legacyGl ? 'gl32-v1' : 'native-v1';
    final mode = nativeSize ? 'ds-1x-v1-$precision' : precision;
    final group = sharpness == CunnyDsSharpness.original
        ? mode
        : '$mode-ds-sharp-v1-${sharpness.name}';
    final dst = p.join(
      cache,
      'cunny',
      _upstreamRevision,
      group,
      p.basename(asset),
    );
    return Isolate.run(
      () => _publish(dst, digest, bytes, legacyGl, nativeSize, sharpness),
    );
  }

  Future<String> shader(
    CunnyPreset preset, {
    required bool legacyGl,
    CunnyFamily family = CunnyFamily.soft,
    bool nativeSize = false,
    CunnyDsSharpness sharpness = CunnyDsSharpness.original,
  }) {
    final ds = family == CunnyFamily.ds;
    if (nativeSize && !ds) {
      throw ArgumentError('Only DS supports native-size processing');
    }
    return _file(
      '$_root/${family.name}/float/${cunnyAssetStem(family, preset)}.glsl',
      legacyGl: legacyGl,
      nativeSize: nativeSize,
      sharpness: ds ? sharpness : CunnyDsSharpness.original,
    );
  }

  Future<String> metal(
    CunnyPreset preset, {
    CunnyFamily family = CunnyFamily.soft,
  }) async {
    await _file('$_root/metal/goldens.json');
    return _file('$_root/metal/${cunnyAssetStem(family, preset)}.cny');
  }
}

String _publish(
  String path,
  String digest,
  Uint8List original,
  bool legacy,
  bool nativeSize,
  CunnyDsSharpness sharpness,
) {
  if (sha256.convert(original).toString() != digest) {
    throw const FormatException('CuNNy asset checksum mismatch');
  }
  final sharpen = sharpness != CunnyDsSharpness.original;
  final adapted = legacy || nativeSize || sharpen;
  final List<int> bytes;
  if (adapted) {
    var glsl = utf8.decode(original);
    if (nativeSize) glsl = cunnyNativeSizeDsSource(glsl);
    if (legacy) glsl = cunnyLegacyGlSource(glsl);
    if (sharpen) {
      glsl = cunnySharpenedDsSource(
        glsl,
        nativeSize: nativeSize,
        sharpness: sharpness,
      );
    }
    bytes = utf8.encode(glsl);
  } else {
    bytes = original;
  }
  final expected = adapted ? sha256.convert(bytes).toString() : digest;
  final file = File(path);
  final dir = file.parent;
  dir.createSync(recursive: true);
  bool valid() =>
      file.existsSync() &&
      file.lengthSync() == bytes.length &&
      sha256.convert(file.readAsBytesSync()).toString() == expected;
  if (valid()) return path;
  // Same filesystem, unique staging directory, atomic rename, no partial
  // shader can be seen even by a second, simultaneously mounting player.
  final stage = dir.createTempSync('.staging-');
  try {
    try {
      final tmp = File(p.join(stage.path, 'asset'));
      tmp.writeAsBytesSync(bytes, flush: true);
      tmp.renameSync(path);
    } on FileSystemException {
      if (!valid()) rethrow;
    }
  } finally {
    stage.deleteSync(recursive: true);
  }
  return path;
}

Future<String?> resolveCunnyMetalModel(
  CunnyPreset preset, {
  CunnyFamily family = CunnyFamily.soft,
}) async {
  try {
    return await CunnyModelAssets().metal(preset, family: family);
  } on Exception {
    return null;
  }
}
