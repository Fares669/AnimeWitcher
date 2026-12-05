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

  Future<String> _file(String asset, {bool legacyGl = false}) async {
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
    final group = legacyGl ? 'gl32-v1' : 'native-v1';
    final dst = p.join(
      cache,
      'cunny',
      _upstreamRevision,
      group,
      p.basename(asset),
    );
    return Isolate.run(() => _publish(dst, digest, bytes, legacyGl));
  }

  Future<String> shader(CunnyPreset preset, {required bool legacyGl}) => _file(
    '$_root/soft/float/${cunnyModelStem(preset)}.glsl',
    legacyGl: legacyGl,
  );

  Future<String> metal(CunnyPreset preset) async {
    await _file('$_root/metal/goldens.json');
    return _file('$_root/metal/${cunnyModelStem(preset)}.cny');
  }
}

String _publish(String path, String digest, Uint8List original, bool legacy) {
  if (sha256.convert(original).toString() != digest) {
    throw const FormatException('CuNNy asset checksum mismatch');
  }
  final bytes = legacy
      ? utf8.encode(cunnyLegacyGlSource(utf8.decode(original)))
      : original;
  final expected = legacy ? sha256.convert(bytes).toString() : digest;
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

Future<String?> resolveCunnyMetalModel(CunnyPreset preset) async {
  try {
    return await CunnyModelAssets().metal(preset);
  } on Exception {
    return null;
  }
}
