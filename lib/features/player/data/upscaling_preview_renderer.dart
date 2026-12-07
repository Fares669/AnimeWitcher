import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;
// Reuse media_kit's resolved library, including the app's library overrides.
// ignore: implementation_imports
import 'package:media_kit/src/player/native/core/native_library.dart';
import 'package:path/path.dart' as p;

import 'anime4k.dart';
import 'adaptive_line_assets.dart';
import 'adaptive_line_source.dart';
import 'anime4k_metal_ffi.dart';
import 'anime4k_preview_assets.dart';
import 'anime4k_shader_library.dart';
import 'cunny_metal_preview.dart';
import 'cunny_pass_evidence.dart';
import 'hybrid_mpv_shader.dart';
import 'preview_lanczos.dart';
import 'upscaling_preferences.dart';
import 'upscaling_preview_mpv.dart';

final upscalingPreviewRendererProvider = Provider<UpscalingPreviewRenderer>(
  (_) => DefaultUpscalingPreviewRenderer(),
);

final class UpscalingPreviewRequest {
  const UpscalingPreviewRequest({
    required this.engine,
    required this.sourceImageBytes,
    this.anime4kShaderDirectory,
    this.installedAnime4kPipeline,
    this.anime4kMode = Anime4kMode.a,
    this.anime4kQuality = Anime4kQuality.m,
    this.cunnyPreset = CunnyPreset.hybridDefault,
    this.nativeSize = false,
    this.adaptiveLines = AdaptiveLines.off,
  });

  final UpscalingEngine engine;
  final Uint8List sourceImageBytes;
  final String? anime4kShaderDirectory;

  /// When the caller resolved the installed chain as playback does, display
  /// that exact selection (including its fallback), never a bundled substitute.
  final Anime4kPipeline? installedAnime4kPipeline;
  final Anime4kMode anime4kMode;
  final Anime4kQuality anime4kQuality;
  final CunnyPreset cunnyPreset;
  final bool nativeSize;
  final AdaptiveLines adaptiveLines;
}

enum UpscalingPreviewUnavailable {
  unsupported,
  shadersMissing,
  invalidInput,
  failed,
  cancelled,
}

final class UpscalingPreviewResult {
  const UpscalingPreviewResult.available({
    required Uint8List this.originalPng,
    required Uint8List this.enhancedPng,
    required int this.width,
    required int this.height,
  }) : unavailableReason = null;

  const UpscalingPreviewResult.unavailable(UpscalingPreviewUnavailable reason)
    : unavailableReason = reason,
      originalPng = null,
      enhancedPng = null,
      width = null,
      height = null;

  final Uint8List? originalPng;
  final Uint8List? enhancedPng;
  final int? width;
  final int? height;
  final UpscalingPreviewUnavailable? unavailableReason;
}

abstract interface class UpscalingPreviewRenderer {
  Future<UpscalingPreviewResult> render(
    UpscalingPreviewRequest request, {
    bool Function()? isCancelled,
  });
}

typedef UpscalingPreviewAppleRenderer = Future<bool> Function(
  String input,
  String output,
  List<String> shaders,
  String hash,
  int? width,
  int? height,
);

typedef UpscalingPreviewMpvRenderer = Future<Uint8List?> Function({
  required String libraryPath,
  required String inputPath,
  required String shaderChain,
  required int width,
  required int height,
  required Set<String> requiredPasses,
});

/// Renders one caller-supplied sample, not the episode. No player controller,
/// Riverpod player state, frame stream, or persistent GPU session is touched.
final class DefaultUpscalingPreviewRenderer
    implements UpscalingPreviewRenderer {
  DefaultUpscalingPreviewRenderer({
    HybridShaderAssets? hybridAssets,
    bool? useAppleMetal,
    UpscalingPreviewAppleRenderer? anime4kMetalRenderer,
    Future<String> Function()? bundledAnime4kDirectory,
    String Function()? mpvLibrary,
    Directory? tempRoot,
    UpscalingPreviewMpvRenderer? mpvRenderer,
  }) : _apple = useAppleMetal ?? (Platform.isMacOS || Platform.isIOS),
       _anime4kMetalRenderer = anime4kMetalRenderer ?? _renderAppleAnime4k,
       _hybridAssets = hybridAssets ?? HybridShaderAssets(),
       _bundledAnime4kDirectory =
           bundledAnime4kDirectory ?? resolveBundledAnime4kPreviewDirectory,
       _mpvLibrary = mpvLibrary ?? (() => NativeLibrary.path),
       _tempRoot = tempRoot ?? Directory.systemTemp,
       _mpvRenderer = mpvRenderer ?? renderUpscalingMpvPreview;

  final bool _apple;
  final UpscalingPreviewAppleRenderer _anime4kMetalRenderer;
  final HybridShaderAssets _hybridAssets;
  final Future<String> Function() _bundledAnime4kDirectory;
  final String Function() _mpvLibrary;
  final Directory _tempRoot;
  final UpscalingPreviewMpvRenderer _mpvRenderer;
  Future<void> _tail = Future<void>.value();

  @override
  Future<UpscalingPreviewResult> render(
    UpscalingPreviewRequest request, {
    bool Function()? isCancelled,
  }) {
    // Native one-shots have one render in flight. A stale selection doesn't
    // start another worker, and its temporary directory remains live until
    // the first worker releases its decoder, pixel buffers and GPU context.
    final pending = _tail.then(
      (_) => _render(request, isCancelled ?? _neverCancelled),
    );
    _tail = pending.then<void>((_) {});
    return pending;
  }

  Future<UpscalingPreviewResult> _render(
    UpscalingPreviewRequest request,
    bool Function() cancelled,
  ) async {
    Directory? scratch;
    try {
      if (cancelled()) return _cancelled;
      final hybrid = request.engine == UpscalingEngine.hybrid;
      final standalone = request.engine == UpscalingEngine.off &&
          request.adaptiveLines != AdaptiveLines.off;
      if ((request.engine == UpscalingEngine.off && !standalone) ||
          (request.engine == UpscalingEngine.anime4k &&
              request.anime4kMode == Anime4kMode.off) ||
          (request.nativeSize && !hybrid && !standalone)) {
        return const UpscalingPreviewResult.unavailable(
          UpscalingPreviewUnavailable.invalidInput,
        );
      }
      final apple = _apple;
      String? mpv;
      if (!apple) {
        if ((!Platform.isLinux && !Platform.isAndroid && !Platform.isWindows) ||
            (mpv = _findMpv()) == null) {
          return const UpscalingPreviewResult.unavailable(
            UpscalingPreviewUnavailable.unsupported,
          );
        }
      }
      final prepared = await _prepare(
        request.sourceImageBytes,
        scale: request.nativeSize || standalone ? 1 : 2,
        apple: apple,
      );
      if (cancelled()) return _cancelled;
      if (prepared == null) {
        return const UpscalingPreviewResult.unavailable(
          UpscalingPreviewUnavailable.invalidInput,
        );
      }
      final anime4k = request.engine == UpscalingEngine.anime4k;
      final chain = anime4k ? await _anime4kChain(request) : null;
      if (cancelled()) return _cancelled;
      if (anime4k && chain == null) {
        return const UpscalingPreviewResult.unavailable(
          UpscalingPreviewUnavailable.shadersMissing,
        );
      }
      final line = apple && hybrid && !request.nativeSize
          ? null
          : await adaptiveLinePath(request.adaptiveLines, cacheRoot: _tempRoot);
      if (cancelled()) return _cancelled;
      var shaders = '';
      if (!apple && (chain != null || standalone)) {
        shaders = line == null
            ? await chain!.pipeline.valueForMpv()
            : anime4kGlslShadersValue(
                insertAdaptiveLine(await chain?.pipeline.pathsForMpv() ?? const [],
                    chain?.pipeline.files ?? const [], line),
                onWindows: Platform.isWindows,
              );
      }
      String? nativeRestore;
      Set<String> requiredPasses = standalone ? {adaptiveLinePassName} : const {};
      if (hybrid && apple && request.nativeSize) {
        // At source resolution the exact model is Restore S alone. Do not
        // materialize NVL weights or run a 2× network just to downsample.
        nativeRestore = await _hybridAssets.restore();
      } else if (!apple && hybrid) {
        final shader = await _hybridAssets.shader(
          request.cunnyPreset,
          legacyGl: true,
          nativeSize: request.nativeSize,
          // Match the deterministic Y4M input, not a guessed matrix from the player.
          colorMatrix: 'bt.601',
          colorRange: 'full',
        );
        shaders = anime4kGlslShadersValue([
          if (line != null) line,
          shader,
        ], onWindows: Platform.isWindows);
        requiredPasses = hybridRequiredPasses(
          request.cunnyPreset,
          nativeSize: request.nativeSize,
        );
        if (requiredPasses.isEmpty) return _failed;
        if (line != null)
          requiredPasses = {...requiredPasses, adaptiveLinePassName};
      }
      if (cancelled()) return _cancelled;
      if (!apple && shaders.isEmpty) return _failed;

      scratch = await _tempRoot.createTemp('aw-upscaling-preview-');
      final input = File(
        p.join(scratch.path, apple ? 'sample.png' : 'sample.y4m'),
      );
      await input.writeAsBytes(prepared.input);
      if (cancelled()) return _cancelled;
      final Uint8List? filtered;
      if (apple) {
        final output = File(p.join(scratch.path, 'result.png'));
        final rendered = standalone || chain != null || nativeRestore != null
            ? await _anime4kMetalRenderer(
                input.path,
                output.path,
                chain == null
                  ? [if (line != null) line, if (nativeRestore != null) nativeRestore]
                  : classicLinePaths(chain.directory, chain.pipeline.files, line),
                adaptivePipelineIdentity(
                  chain?.pipeline.pipelineHash ?? (standalone ? 'source' : hybridRestoreShaderSha256),
                  request.adaptiveLines,
                ),
                // Native ABI: omitted dimensions mean 1×; explicitly supplied
                // dimensions must be exactly 2×, never the source size.
                request.nativeSize || standalone ? null : prepared.width,
                request.nativeSize || standalone ? null : prepared.height,
              )
            : await renderCunnyMetalPreview(
                inputPath: input.path,
                outputPath: output.path,
                preset: request.cunnyPreset,
                adaptiveLines: request.adaptiveLines,
              );
        if (cancelled()) return _cancelled;
        if (!rendered ||
            !await output.exists() ||
            await output.length() > _maxPngBytes) {
          return _failed;
        }
        filtered = await output.readAsBytes();
      } else {
        filtered = await _mpvRenderer(
          libraryPath: mpv!,
          inputPath: input.path,
          shaderChain: shaders,
          width: prepared.width,
          height: prepared.height,
          requiredPasses: requiredPasses,
        );
      }
      if (cancelled()) return _cancelled;
      final enhanced = filtered;
      if (enhanced == null) return _failed;
      final original = prepared.original;
      final width = prepared.width;
      final height = prepared.height;
      // A PNG file / echoed shader property is not evidence that the effect
      // reached the preview. Require decodable, visible output and changed
      // pixels at the expected exact extent, not merely different metadata.
      final verified = await Isolate.run(
        () => _verifyPair(original, enhanced, width, height),
      );
      if (cancelled()) return _cancelled;
      return verified
          ? UpscalingPreviewResult.available(
              originalPng: original,
              enhancedPng: enhanced,
              width: width,
              height: height,
            )
          : _failed;
    } catch (_) {
      if (cancelled()) return _cancelled;
      return _failed;
    } finally {
      if (scratch != null) {
        try {
          await scratch.delete(recursive: true);
        } on FileSystemException {
          // OS-managed temporary storage, never the media or shader folder.
        }
      }
    }
  }

  String? _findMpv() {
    try {
      final library = _mpvLibrary();
      return library.isNotEmpty ? library : null;
    } catch (_) {
      return null;
    }
  }

  Future<_Anime4kSource?> _anime4kChain(UpscalingPreviewRequest request) async {
    final installed = request.installedAnime4kPipeline;
    if (installed != null) {
      final directory = request.anime4kShaderDirectory?.trim();
      return directory == null ||
              directory.isEmpty ||
              installed.isEmpty ||
              installed.files.isEmpty
          ? null
          : (directory: directory, pipeline: installed);
    }
    Future<_Anime4kSource?> find(String path) async {
      final pipeline = await const Anime4kShaderLibrary().pipeline(
        mode: request.anime4kMode,
        quality: request.anime4kQuality,
        directory: path,
      );
      return pipeline.isEmpty || pipeline.missing.isNotEmpty
          ? null
          : (directory: path, pipeline: pipeline);
    }

    final custom = request.anime4kShaderDirectory?.trim();
    if (custom != null && custom.isNotEmpty) {
      final candidate = await find(custom);
      if (candidate != null) {
        // The player can gracefully fall down quality tiers when a user's
        // folder is incomplete. Don't label such a preview as the requested
        // preset if a cheaper early network actually ran instead.
        final suffix = '_${request.anime4kQuality.suffix}.glsl';
        var matches = true;
        for (final file in candidate.pipeline.files) {
          if (file.contains('_CNN_') && !file.endsWith(suffix)) {
            matches = false;
          }
          if (file.startsWith('Anime4K_Upscale_')) break;
        }
        if (matches) return candidate;
      }
    }
    try {
      return await find(await _bundledAnime4kDirectory());
    } catch (_) {
      return null;
    }
  }
}

const _maxPngBytes = 2 * 1024 * 1024;
const _failed = UpscalingPreviewResult.unavailable(
  UpscalingPreviewUnavailable.failed,
);
const _cancelled = UpscalingPreviewResult.unavailable(
  UpscalingPreviewUnavailable.cancelled,
);
bool _neverCancelled() => false;

typedef _Anime4kSource = ({String directory, Anime4kPipeline pipeline});
typedef _Preparation = ({
  Uint8List input,
  Uint8List original,
  int width,
  int height,
});

Future<bool> _renderAppleAnime4k(
  String input,
  String output,
  List<String> shaderPaths,
  String pipelineHash,
  int? width,
  int? height,
) {
  return Isolate.run(
    () =>
        Anime4kMetalFfiBindings.tryCreate()?.processPreview(
          inputPath: input,
          outputPath: output,
          shaderPaths: shaderPaths,
          pipelineHash: pipelineHash,
          outputWidth: width,
          outputHeight: height,
        ) ??
        false,
    debugName: 'Anime4K still preview',
  );
}

Future<_Preparation?> _prepare(
  Uint8List bytes, {
  required int scale,
  required bool apple,
}) => Isolate.run(() {
  if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) return null;
  final decoder = img.findDecoderForData(bytes);
  final info = decoder?.startDecode(bytes);
  if (info == null ||
      info.width <= 0 ||
      info.height <= 0 ||
      info.width > 8192 ||
      info.height > 8192 ||
      info.width * info.height > 16 * 1024 * 1024) {
    return null;
  }
  final decoded = decoder?.decodeFrame(0);
  if (decoded == null) return null;
  final oriented = img.bakeOrientation(decoded);
  final max = math.max(oriented.width, oriented.height);
  final shrink = max > 256 ? 256 / max : 1.0;
  final srcW = math.max(1, (oriented.width * shrink).round());
  final srcH = math.max(1, (oriented.height * shrink).round());
  // Composite alpha onto black before either convolution. Creating RGB from
  // unassociated transparent colors first would bleed invisible color edges.
  final opaque =
      oriented.numChannels == 3 &&
          !oriented.hasPalette &&
          oriented.format == img.Format.uint8
      ? oriented
      : img.compositeImage(
          img.Image(
            width: oriented.width,
            height: oriented.height,
            numChannels: 3,
          ),
          oriented,
        );
  final rgb = previewLanczos3(opaque, srcW, srcH);
  final width = srcW * scale;
  final height = srcH * scale;
  final png = apple || scale == 1 ? img.encodePng(rgb, level: 2) : null;
  return (
    input: apple ? png! : _stillYuv444(rgb),
    // Both halves start from the same source. Off has only presentation
    // Lanczos; it is not JPEG/bilinear on one side and RGB on the other.
    original: scale == 1
        ? png!
        : img.encodePng(previewLanczos3(rgb, width, height), level: 2),
    width: width,
    height: height,
  );
}, debugName: 'Prepare upscaling sample');

/// One still sample in full-range BT.601 YUV, without chroma subsampling.
/// Sending JPEG/PNG directly to mpv exposes RGB instead of its LUMA plane;
/// the Hybrid luma adapter needs known colorimetry.
Uint8List _stillYuv444(img.Image input) {
  final header = ascii.encode(
    'YUV4MPEG2 W${input.width} H${input.height} F24:1 Ip A1:1 C444 XCOLORRANGE=FULL\n',
  );
  final size = input.width * input.height;
  final frameHeader = ascii.encode('FRAME\n');
  final frame = Uint8List(frameHeader.length + size * 3)
    ..setAll(0, frameHeader);
  var i = frameHeader.length;
  for (final pixel in input) {
    final r = pixel.r;
    final g = pixel.g;
    final b = pixel.b;
    frame[i] = (0.299 * r + 0.587 * g + 0.114 * b).round().clamp(0, 255);
    frame[i + size] = (128 - 0.168736 * r - 0.331264 * g + 0.5 * b)
        .round()
        .clamp(0, 255);
    frame[i + size * 2] = (128 + 0.5 * r - 0.418688 * g - 0.081312 * b)
        .round()
        .clamp(0, 255);
    i++;
  }
  // A finite warm-up sequence of this *same* raster. Some libmpv/GL drivers
  // clear the first managed frame while the texture becomes valid. There is
  // no motion or ongoing second video; return after the first valid readback.
  const maxFrames = 5;
  final clip = Uint8List(header.length + maxFrames * frame.length)
    ..setAll(0, header);
  for (var n = 0; n < maxFrames; n++) {
    clip.setAll(header.length + n * frame.length, frame);
  }
  return clip;
}

bool _verifyPair(
  Uint8List originalPng,
  Uint8List enhancedPng,
  int width,
  int height,
) {
  img.Image? check(Uint8List png) {
    if (png.length > _maxPngBytes) return null;
    final decoder = img.PngDecoder();
    final info = decoder.startDecode(png);
    if (info == null || info.width != width || info.height != height) {
      return null;
    }
    return decoder.decodeFrame(0);
  }

  final original = check(originalPng);
  final enhanced = check(enhancedPng);
  if (original == null || enhanced == null) return false;
  var anyChanged = false;
  var min = 255;
  var max = 0;
  var originalMin = 255;
  var originalMax = 0;
  for (final pixel in enhanced) {
    if (pixel.a != 255) return false;
    final luminance = pixel.luminance.toInt();
    min = math.min(min, luminance);
    max = math.max(max, luminance);
    final before = original.getPixel(pixel.x, pixel.y);
    if (before.a != 255) return false;
    final oldLuminance = before.luminance.toInt();
    originalMin = math.min(originalMin, oldLuminance);
    originalMax = math.max(originalMax, oldLuminance);
    anyChanged |=
        pixel.r != before.r || pixel.g != before.g || pixel.b != before.b;
  }
  return anyChanged && max - min > 12 && originalMax - originalMin > 12;
}
