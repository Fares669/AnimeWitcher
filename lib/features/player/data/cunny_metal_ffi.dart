import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import 'upscaling_preferences.dart';

typedef _ConfigureNative = Int32 Function(Uint64, Pointer<Utf8>);
typedef _ConfigureDart = int Function(int, Pointer<Utf8>);
typedef _StatusNative = Int32 Function(Uint64);
typedef _StatusDart = int Function(int handle);
typedef _DisableNative = Void Function(Uint64);
typedef _DisableDart = void Function(int handle);
typedef _MetalRequest = ({int handle, String json});

/// Pipeline compilation and model parsing must not run on the Flutter isolate.
bool _configureCunnyMetal(_MetalRequest request) {
  final fn = DynamicLibrary.process()
      .lookupFunction<_ConfigureNative, _ConfigureDart>(
        'animewitcher_cunny_metal_configure',
      );
  final json = request.json.toNativeUtf8();
  try {
    return fn(request.handle, json) == 1;
  } finally {
    malloc.free(json);
  }
}

/// Absent ABI, unsupported textures, or failed numerical self-test all leave
/// standard playback in charge. Libraries/symbols are not touched while Off.
class CunnyMetalBridge {
  const CunnyMetalBridge._(this._disable, this._status);
  final _DisableDart _disable;
  final _StatusDart _status;
  bool isReady(int handle) => handle > 0 && _status(handle) == 1;

  static CunnyMetalBridge? tryCreate() {
    if (!Platform.isIOS && !Platform.isMacOS) return null;
    try {
      final library = DynamicLibrary.process();
      final disable = library.lookupFunction<_DisableNative, _DisableDart>(
        'animewitcher_cunny_metal_disable',
      );
      final status = library.lookupFunction<_StatusNative, _StatusDart>(
        'animewitcher_cunny_metal_status',
      );
      return CunnyMetalBridge._(disable, status);
    } catch (_) {
      return null;
    }
  }

  Future<bool> configure({
    required int handle,
    required String modelPath,
    required int sourceWidth,
    required int sourceHeight,
    required int outputWidth,
    required int outputHeight,
    required String matrix,
    required String range,
    bool nativeResolutionDS = false,
    CunnyDsSharpness sharpness = CunnyDsSharpness.original,
  }) async {
    if (handle <= 0 || modelPath.isEmpty) return false;
    final json = jsonEncode(<String, Object>{
      'modelPath': modelPath,
      'sourceWidth': sourceWidth,
      'sourceHeight': sourceHeight,
      'outputWidth': outputWidth,
      'outputHeight': outputHeight,
      'colorMatrix': matrix,
      'videoRange': range,
      if (nativeResolutionDS) 'nativeResolutionDS': true,
      if (sharpness != CunnyDsSharpness.original) 'dsSharpness': sharpness.name,
    });
    try {
      return await compute(_configureCunnyMetal, (handle: handle, json: json));
    } catch (_) {
      return false;
    }
  }

  void disable(int handle) {
    if (handle > 0) _disable(handle);
  }
}
