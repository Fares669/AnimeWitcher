import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'cunny_model_profiles.dart';
import 'upscaling_preferences.dart';

const _root = 'assets/cunny';
const _upstreamRevision = '906031bb00c15dd6a6bbbaa21c0eb0b724ca8437';

/// Legacy mpv inserts hook source *after* uniforms. Some GL compilers reject
/// #extension in that position, regardless of FP16 availability. Select
/// upstream's exact FP32 fallback. Fail closed if its source template changes.
String cunnyLegacyGlSource(String original) {
  const block =
      '#extension GL_EXT_shader_explicit_arithmetic_types_float16 : enable\n'
      '#ifdef GL_EXT_shader_explicit_arithmetic_types_float16\n'
      '#\tdefine V4 f16vec4\n#\tdefine M4 f16mat4\n#\tdefine F float16_t\n'
      '#else\n#\tdefine V4 vec4\n#\tdefine M4 mat4\n#\tdefine F float\n#endif';
  final normalized = original.replaceAll('\r\n', '\n');
  final passes = RegExp(
    r'^//!COMPUTE ',
    multiLine: true,
  ).allMatches(normalized).length;
  if (passes < 1 || block.allMatches(normalized).length != passes) {
    throw const FormatException('Unknown CuNNy hook format');
  }
  final result = normalized.replaceAll(
    block,
    '#define V4 vec4\n#define M4 mat4\n#define F float',
  );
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
  const threshold =
      '//!WHEN OUTPUT.w LUMA.w / 1.3 > OUTPUT.h LUMA.h / 1.3 > *\n';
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
    stages[i] = once(stages[i], threshold, '');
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
    final group = nativeSize ? 'ds-1x-v1-$precision' : precision;
    final dst = p.join(
      cache,
      'cunny',
      _upstreamRevision,
      group,
      p.basename(asset),
    );
    return Isolate.run(
      () => _publish(dst, digest, bytes, legacyGl, nativeSize),
    );
  }

  Future<String> shader(
    CunnyPreset preset, {
    required bool legacyGl,
    bool ds = false,
    bool nativeSize = false,
  }) {
    if (nativeSize && !ds) {
      throw ArgumentError('Only DS supports native-size processing');
    }
    return _file(
      '$_root/${ds ? 'ds' : 'soft'}/float/${cunnyModelStem(preset, ds: ds)}.glsl',
      legacyGl: legacyGl,
      nativeSize: nativeSize,
    );
  }

  Future<String> metal(CunnyPreset preset, {bool ds = false}) async {
    await _file('$_root/metal/goldens.json');
    return _file('$_root/metal/${cunnyModelStem(preset, ds: ds)}.cny');
  }
}

String _publish(
  String path,
  String digest,
  Uint8List original,
  bool legacy,
  bool nativeSize,
) {
  if (sha256.convert(original).toString() != digest) {
    throw const FormatException('CuNNy asset checksum mismatch');
  }
  final List<int> bytes;
  if (nativeSize || legacy) {
    var glsl = utf8.decode(original);
    if (nativeSize) glsl = cunnyNativeSizeDsSource(glsl);
    if (legacy) glsl = cunnyLegacyGlSource(glsl);
    bytes = utf8.encode(glsl);
  } else {
    bytes = original;
  }
  final expected = legacy || nativeSize
      ? sha256.convert(bytes).toString()
      : digest;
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
  bool ds = false,
}) async {
  try {
    return await CunnyModelAssets().metal(preset, ds: ds);
  } on Exception {
    return null;
  }
}
