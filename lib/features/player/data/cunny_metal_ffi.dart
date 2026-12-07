import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import 'anime4k_metal_bridge.dart';
import 'adaptive_line_assets.dart';
import 'adaptive_line_source.dart';
import 'anime4k_metal_ffi.dart';
import 'anime4k_performance.dart';
import 'hybrid_mpv_shader.dart' show hybridRestoreShaderSha256;

typedef _ConfigureNative = Int32 Function(Uint64, Pointer<Utf8>);
typedef _ConfigureDart = int Function(int, Pointer<Utf8>);
typedef _StatusNative = Int32 Function(Uint64);
typedef _StatusDart = int Function(int handle);
typedef _DisableNative = Void Function(Uint64);
typedef _DisableDart = void Function(int handle);
typedef _MetalRequest = ({int handle, String json});
typedef _RestoreRequest = ({
  int handle,
  String shader,
  int width,
  int height,
  int outputWidth,
  int outputHeight,
  String? linePath,
  AdaptiveLines lines,
});

/// Older plugins accept unknown JSON fields. Never identify their plain NVL
/// result as Hybrid, even if they report success from the CuNNy configure ABI.
bool cunnyMetalHybridSupported(
  DynamicLibrary library, {
  bool withAdaptiveLines = false,
}) {
  try {
    return library.lookupFunction<Int32 Function(), int Function()>(
          'animewitcher_cunny_metal_hybrid_version',
        )() >=
        (withAdaptiveLines ? 2 : 1);
  } catch (_) {
    return false;
  }
}

abstract interface class UpscalingMetalOwner {
  bool isReady(int handle);
  void disable(int handle);
}

/// At source size, configure precisely one verified Restore S shader in the
/// existing native Anime4K renderer. Never resolve NVL, run a 2x model, or
/// compile the shader on Flutter's UI isolate.
class HybridRestoreMetalBridge implements UpscalingMetalOwner {
  HybridRestoreMetalBridge._(this._bridge);
  final Anime4kMetalBridge _bridge;

  static HybridRestoreMetalBridge? tryCreate(int handle) {
    if (!(Platform.isIOS || Platform.isMacOS) || handle <= 0) return null;
    // The classic API can compile a shader even when media_kit selected a
    // software texture. Require the registered HW surface, without creating
    // a CuNNy runtime or touching its weights.
    try {
      final attached = DynamicLibrary.process()
          .lookupFunction<_StatusNative, _StatusDart>(
            'animewitcher_cunny_metal_hybrid_surface',
          );
      if (attached(handle) != 1) return null;
    } catch (_) {
      return null;
    }
    final bindings = Anime4kMetalFfiBindings.tryCreate();
    return bindings == null
        ? null
        : HybridRestoreMetalBridge._(Anime4kMetalBridge(bindings: bindings));
  }

  Future<bool> configure({
    required int handle,
    required String shader,
    AdaptiveLines adaptiveLines = AdaptiveLines.off,
    required int width,
    required int height,
    required int outputWidth,
    required int outputHeight,
  }) async {
    if (handle <= 0 ||
        shader.isEmpty ||
        width <= 0 ||
        height <= 0 ||
        outputWidth <= 0 ||
        outputHeight <= 0)
      return false;
    return compute(_configureHybridRestore, (
      handle: handle,
      shader: shader,
      linePath: await adaptiveLinePath(adaptiveLines),
      lines: adaptiveLines,
      width: width,
      height: height,
      outputWidth: outputWidth,
      outputHeight: outputHeight,
    ));
  }

  @override
  bool isReady(int handle) =>
      _bridge.status(handle: handle) == Anime4kNativeMetalState.ready;

  @override
  void disable(int handle) => _bridge.disable(handle: handle);
}

bool _configureHybridRestore(_RestoreRequest request) {
  final bindings = Anime4kMetalFfiBindings.tryCreate();
  if (bindings == null) return false;
  final dimensions = Anime4kProcessingDimensions(
    width: request.width,
    height: request.height,
  );
  return Anime4kMetalBridge(bindings: bindings).configure(
        handle: request.handle,
        shaderPaths: [
          if (request.linePath case final path?) path,
          request.shader,
        ],
        // resolveHybridRestoreShader pins these exact upstream bytes; no other
        // stages, weights, output scale or shader directory affect this identity.
        pipelineHash: adaptivePipelineIdentity(
          hybridRestoreShaderSha256,
          request.lines,
        ),
        source: dimensions,
        output: Anime4kProcessingDimensions(
          width: request.outputWidth,
          height: request.outputHeight,
        ),
      ) ==
      Anime4kNativeMetalState.ready;
}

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
class CunnyMetalBridge implements UpscalingMetalOwner {
  const CunnyMetalBridge._(this._disable, this._status);
  final _DisableDart _disable;
  final _StatusDart _status;
  @override
  bool isReady(int handle) => handle > 0 && _status(handle) == 1;

  static CunnyMetalBridge? tryCreate() {
    if (!Platform.isIOS && !Platform.isMacOS) return null;
    try {
      final library = DynamicLibrary.process();
      if (!cunnyMetalHybridSupported(library)) return null;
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
    AdaptiveLines adaptiveLines = AdaptiveLines.off,
    required int sourceWidth,
    required int sourceHeight,
    required int outputWidth,
    required int outputHeight,
    required String matrix,
    required String range,
  }) async {
    if (handle <= 0 || modelPath.isEmpty) return false;
    if (adaptiveLines != AdaptiveLines.off &&
        !cunnyMetalHybridSupported(
          DynamicLibrary.process(),
          withAdaptiveLines: true,
        ))
      return false;
    final json = jsonEncode(<String, Object>{
      'modelPath': modelPath,
      'sourceWidth': sourceWidth,
      'sourceHeight': sourceHeight,
      'outputWidth': outputWidth,
      'outputHeight': outputHeight,
      'colorMatrix': matrix,
      'videoRange': range,
      'hybridRestore': true,
      if (adaptiveLines != AdaptiveLines.off)
        'adaptiveLines': adaptiveLines.index,
    });
    try {
      return await compute(_configureCunnyMetal, (handle: handle, json: json));
    } catch (_) {
      return false;
    }
  }

  @override
  void disable(int handle) {
    if (handle > 0) _disable(handle);
  }
}
