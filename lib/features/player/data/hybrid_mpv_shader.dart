import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'cunny_model_assets.dart';
import 'cunny_model_profiles.dart';
import 'hybrid_shader_source.dart';
import 'upscaling_preferences.dart';
import 'verified_video_asset.dart';

export 'hybrid_shader_source.dart' show buildHybridShaderSource, hybridUsesLuma;

const _restoreName = 'Anime4K_Restore_CNN_S.glsl';
const hybridRestoreAsset = 'assets/anime4k-preview/$_restoreName';
const hybridRestoreShaderSha256 =
    '97c24dc370ab300c108bfaa09db7f175aeff343674842c299cf3940a3d330427';

final _assets = HybridShaderAssets();

Future<String> resolveHybridRestoreShader() => _assets.restore();

Future<String> resolveHybridMpvShader(
  CunnyPreset preset, {
  required bool legacyGl,
  required bool nativeSize,
  String? colorMatrix,
  String? colorRange,
}) => _assets.shader(
  preset,
  legacyGl: legacyGl,
  nativeSize: nativeSize,
  colorMatrix: colorMatrix,
  colorRange: colorRange,
);

class HybridShaderAssets {
  HybridShaderAssets({AssetBundle? bundle, Future<Directory> Function()? cache})
    : _bundle = bundle ?? rootBundle,
      _cache = cache ?? getTemporaryDirectory,
      _nvl = CunnyModelAssets(bundle: bundle, cache: cache);

  final AssetBundle _bundle;
  final Future<Directory> Function() _cache;
  final CunnyModelAssets _nvl;

  Future<Uint8List> _loadRestore() async {
    final data = await _bundle.load(hybridRestoreAsset);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  /// Unedited, exact upstream bytes; Apple translates its known source format.
  Future<String> restore() async {
    final data = await _loadRestore(), base = (await _cache()).path;
    return Isolate.run(() {
      _verifyRestore(data);
      return publishVerifiedVideoAsset(
        p.join(base, 'hybrid', hybridRestoreShaderSha256, _restoreName),
        data,
        hybridRestoreShaderSha256,
      );
    });
  }

  Future<String> shader(
    CunnyPreset preset, {
    required bool legacyGl,
    required bool nativeSize,
    String? colorMatrix,
    String? colorRange,
  }) async {
    if (!nativeSize &&
        hybridUsesLuma(preset) &&
        hybridLumaCoefficients(colorMatrix, colorRange) == null) {
      // Unknown colorspace: fail closed before reading the restore or weights.
      throw const FormatException('Unsupported Hybrid luma matrix or range');
    }
    final restore = await _loadRestore();
    // In particular, never load weights (or their manifest) for restore-only.
    final model = nativeSize
        ? null
        : await _nvl.shader(
            preset,
            legacyGl: legacyGl,
            family: CunnyFamily.nvl,
          );
    final cache = (await _cache()).path;
    return Isolate.run(() {
      _verifyRestore(restore);
      final result = buildHybridShaderSource(
        utf8.decode(restore),
        preset: preset,
        nvl: model == null ? null : File(model).readAsStringSync(),
        colorMatrix: colorMatrix,
        colorRange: colorRange,
      );
      final bytes = utf8.encode(result),
          digest = sha256.convert(bytes).toString();
      final name = nativeSize
          ? 'Hybrid-RestoreS'
          : 'Hybrid-${cunnyAssetStem(CunnyFamily.nvl, preset)}';
      return publishVerifiedVideoAsset(
        p.join(cache, 'hybrid', digest, '$name.glsl'),
        bytes,
        digest,
      );
    });
  }
}

void _verifyRestore(Uint8List data) {
  if (sha256.convert(data).toString() != hybridRestoreShaderSha256) {
    throw const FormatException('Hybrid Restore S checksum mismatch');
  }
}
