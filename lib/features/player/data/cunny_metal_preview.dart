import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import 'cunny_metal_ffi.dart';
import 'adaptive_line_source.dart';
import 'cunny_model_assets.dart';
import 'upscaling_preferences.dart';

typedef _PreviewNative = Int32 Function(Pointer<Utf8>);
typedef _PreviewDart = int Function(Pointer<Utf8>);

bool _renderPreview(String request) {
  final preview = DynamicLibrary.process()
      .lookupFunction<_PreviewNative, _PreviewDart>(
        'animewitcher_cunny_metal_preview',
      );
  final json = request.toNativeUtf8();
  try {
    return preview(json) == 1;
  } finally {
    malloc.free(json);
  }
}

/// Test-sample only: render a 1024×1024-or-smaller local PNG with the real
/// Hybrid Metal inference path (Restore S → NVL) at 2×.
/// Hybrid at 1× uses the classic restore-only renderer instead of loading NVL.
/// No synchronisation with, or edits to, a player.
///
/// Request owners serialize/coalesce previews and keep their private temp
/// directory alive until this completes. Unsupported devices/transforms
/// return false so the UI can report what's unavailable.
Future<bool> renderCunnyMetalPreview({
  required String inputPath,
  required String outputPath,
  required CunnyPreset preset,
  AdaptiveLines adaptiveLines = AdaptiveLines.off,
}) async {
  if ((!Platform.isIOS && !Platform.isMacOS) ||
      inputPath.isEmpty ||
      outputPath.isEmpty) {
    return false;
  }
  try {
    // A previous plugin version accepts unknown JSON keys. Reject it before
    // opening model assets; otherwise standalone NVL could be mislabeled.
    if (!cunnyMetalHybridSupported(
      DynamicLibrary.process(),
      withAdaptiveLines: adaptiveLines != AdaptiveLines.off,
    )) {
      return false;
    }
    final path = await resolveCunnyMetalModel(preset);
    if (path == null) return false;
    final json = jsonEncode(<String, Object>{
      'inputPath': inputPath,
      'outputPath': outputPath,
      'modelPath': path,
      'hybridRestore': true,
      if (adaptiveLines != AdaptiveLines.off)
        'adaptiveLines': adaptiveLines.index,
    });
    return await compute(_renderPreview, json);
  } catch (_) {
    return false;
  }
}
