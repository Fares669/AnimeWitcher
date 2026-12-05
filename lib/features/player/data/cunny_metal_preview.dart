import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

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
/// CuNNy Metal inference path. Output is a new PNG, 2× by default or 1× for
/// explicit native-size DS. No synchronisation with, or edits to, a player.
///
/// Request owners serialize/coalesce previews and keep their private temp
/// directory alive until this completes. Unsupported devices/transforms
/// return false so the UI can report what's unavailable.
Future<bool> renderCunnyMetalPreview({
  required String inputPath,
  required String outputPath,
  required CunnyPreset preset,
  CunnyFamily family = CunnyFamily.soft,
  bool nativeResolutionDS = false,
  CunnyDsSharpness sharpness = CunnyDsSharpness.original,
}) async {
  if ((!Platform.isIOS && !Platform.isMacOS) ||
      inputPath.isEmpty ||
      outputPath.isEmpty ||
      (family != CunnyFamily.ds &&
          (nativeResolutionDS || sharpness != CunnyDsSharpness.original))) {
    return false;
  }
  try {
    final path = await resolveCunnyMetalModel(preset, family: family);
    if (path == null) return false;
    final json = jsonEncode(<String, Object>{
      'inputPath': inputPath,
      'outputPath': outputPath,
      'modelPath': path,
      'nativeResolutionDS': nativeResolutionDS,
      'dsSharpness': sharpness.name,
    });
    return await compute(_renderPreview, json);
  } catch (_) {
    return false;
  }
}
