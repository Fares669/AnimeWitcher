import 'dart:async';
import 'dart:io';

import 'package:media_kit/media_kit.dart';

import 'anime4k.dart' show anime4kGlslShadersValue;
import 'cunny_model_assets.dart';
import 'cunny_mpv_trace.dart';
import 'cunny_pass_evidence.dart';
import 'upscaling_preferences.dart';

export 'cunny_model_assets.dart' show resolveCunnyMetalModel;

enum CunnyGlslRoute { unsupported, portableFp32, vulkanFloat }

/// current-vo and current-gpu-context describe the *active* output. In
/// particular `gpu-api=auto,vulkan` and the OS do not describe the device.
/// The embedded libmpv GL path cannot run the SPIR-V DP4A variants. An active
/// gpu-next Vulkan context alone doesn't prove shaderIntegerDotProduct is
/// enabled on its logical device (nor that signed packed dot is accelerated).
/// Current mpv does not expose that proof; never submit an unsafe Q pipeline.
CunnyGlslRoute cunnyGlslRoute(String vo, String context, String dumbMode) {
  if (dumbMode.trim().toLowerCase() == 'yes') return CunnyGlslRoute.unsupported;
  switch (vo.trim().toLowerCase()) {
    case 'gpu-next':
      if (const {
        'x11vk',
        'waylandvk',
        'displayvk',
        'winvk',
        'androidvk',
        'macvk',
      }.contains(context.trim().toLowerCase())) {
        return CunnyGlslRoute.vulkanFloat;
      }
      return CunnyGlslRoute.portableFp32;
    case 'gpu':
    case 'libmpv':
      return CunnyGlslRoute.portableFp32;
    default:
      return CunnyGlslRoute.unsupported;
  }
}

typedef CunnyGetMpvProperty = Future<String> Function(String);
typedef CunnySetMpvProperty = Future<void> Function(String, String);
typedef CunnyShaderPath = Future<String> Function(
  CunnyPreset, {
  required bool legacyGl,
  required CunnyFamily family,
  required bool nativeSize,
  required CunnyDsSharpness sharpness,
});

class CunnyMpvBackend {
  CunnyMpvBackend({
    CunnyShaderPath? shader,
    this.admissionWindow = const Duration(seconds: 3),
  }) : _shader = shader ?? CunnyModelAssets().shader;
  final CunnyShaderPath _shader;
  final Duration admissionWindow;

  /// Call under the engine's serialized session lock, after clearing the
  /// other engine. No timers, observers, GPU probes or disk reads while off.
  /// False never means "queued": the frame path either supplied evidence or
  /// the caller gets ordinary playback back.
  Future<bool> apply({
    required CunnyGetMpvProperty getProperty,
    required CunnySetMpvProperty setProperty,
    required CunnyPreset preset,
    required bool Function() isCurrent,
    NativePlayer? nativePlatform,
    CunnyFamily family = CunnyFamily.soft,
    bool nativeSize = false,
    CunnyDsSharpness sharpness = CunnyDsSharpness.original,
  }) async {
    CunnyMpvTrace? trace;
    var wrote = false;
    var accepted = false;
    try {
      // Only DS has a native-resolution reconstruction shader. Do not send
      // SOFT to the unguarded path or perform work on an invalid request.
      final ds = family == CunnyFamily.ds;
      if ((nativeSize && !ds) || !isCurrent()) return false;
      final vo = (await getProperty('current-vo')).trim();
      if (!const {'libmpv', 'gpu', 'gpu-next'}.contains(vo) || !isCurrent()) {
        return false;
      }
      final dumb = await getProperty('gpu-dumb-mode');
      final context = vo == 'gpu-next'
          ? await getProperty('current-gpu-context')
          : '';
      final route = cunnyGlslRoute(vo, context, dumb);
      if (route == CunnyGlslRoute.unsupported || !isCurrent()) return false;
      final level = ds ? sharpness : CunnyDsSharpness.original;
      final path = await _shader(
        preset,
        legacyGl: route == CunnyGlslRoute.portableFp32,
        family: family,
        nativeSize: nativeSize,
        sharpness: level,
      );
      if (path.isEmpty || !isCurrent()) return false;
      final requiredPasses = cunnyRequiredPasses(
        preset,
        family: family,
        nativeSize: nativeSize,
        sharpness: level,
      );
      if (nativePlatform != null && vo == 'libmpv') {
        trace = await CunnyMpvTrace.start(
          nativePlatform,
          requiredPasses,
          admissionWindow,
        );
        if (trace == null || !isCurrent()) return false;
      }
      final value = anime4kGlslShadersValue([
        path,
      ], onWindows: Platform.isWindows);
      wrote = true;
      await setProperty('glsl-shaders', value);
      if (!isCurrent()) return false;
      final echoed = await getProperty('glsl-shaders');
      if (!isCurrent() || (echoed != value && echoed != path)) return false;
      bool? traceResult;
      final localTrace = trace;
      if (localTrace != null) {
        unawaited(
          localTrace.result.then((v) {
            traceResult = v;
          }),
        );
      }
      final timer = Stopwatch()..start();
      while (isCurrent() && timer.elapsed < admissionWindow) {
        if (trace != null) {
          if (traceResult != null) {
            accepted = traceResult! && isCurrent();
            return accepted;
          }
        } else if (cunnyTimedPasses(
          await getProperty('vo-passes'),
          requiredPasses,
        )) {
          accepted = isCurrent();
          return accepted;
        }
        await Future<void>.delayed(const Duration(milliseconds: 65));
      }
      return false;
    } catch (_) {
      return false;
    } finally {
      trace?.cancel();
      if (wrote && !accepted && isCurrent()) {
        await clear(setProperty: setProperty);
      }
    }
  }

  Future<void> clear({required CunnySetMpvProperty setProperty}) async {
    await setProperty('glsl-shaders', '');
  }
}
