import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'cunny_legacy_gl.dart';
import 'cunny_model_profiles.dart';
import 'upscaling_preferences.dart';
import 'verified_video_asset.dart';

export 'cunny_legacy_gl.dart' show cunnyLegacyGlSource;

const _root = 'assets/cunny';
const _upstreamRevision = '906031bb00c15dd6a6bbbaa21c0eb0b724ca8437';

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
    final value = jsonDecode(
      await _bundle.loadString('$_root/nvl/models.json'),
    );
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
    final precision = legacyGl ? 'gl32-v1' : 'native-v1';
    final dst = p.join(
      cache,
      'cunny',
      _upstreamRevision,
      'nvl-$precision',
      p.basename(asset),
    );
    return Isolate.run(() => _publish(dst, digest, bytes, legacyGl));
  }

  /// Only the Hybrid upscaler's verified NVL model can be materialized.
  Future<String> shader(CunnyPreset preset, {required bool legacyGl}) => _file(
    '$_root/nvl/float/${cunnyAssetStem(preset)}.glsl',
    legacyGl: legacyGl,
  );

  Future<String> metal(CunnyPreset preset) async {
    // The native renderer opens the adjacent witness by basename. Both use
    // the same versioned cache directory; never install archived DS fixtures.
    await _file('$_root/nvl/metal/goldens.json');
    return _file('$_root/metal/${cunnyAssetStem(preset)}.cny');
  }
}

String _publish(String path, String digest, Uint8List original, bool legacyGl) {
  if (sha256.convert(original).toString() != digest) {
    throw const FormatException('CuNNy asset checksum mismatch');
  }
  if (!legacyGl) return publishVerifiedVideoAsset(path, original, digest);
  final fp32 = utf8.encode(cunnyLegacyGlSource(utf8.decode(original)));
  return publishVerifiedVideoAsset(path, fp32, sha256.convert(fp32).toString());
}

Future<String?> resolveCunnyMetalModel(CunnyPreset preset) async {
  try {
    return await CunnyModelAssets().metal(preset);
  } on Exception {
    return null;
  }
}
