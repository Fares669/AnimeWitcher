import 'dart:math' as math;
import 'dart:ui' show FilterQuality;

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:media_kit/media_kit.dart' show VideoParams;

typedef VideoDisplayGeometry = ({int? width, int? height, int? rotation});

/// Use the same geometry key when scheduling and when validating a pending
/// resize. Metadata such as pixel format and color levels can arrive later
/// without a geometry notification or invalidating the resize.
VideoDisplayGeometry videoDisplayGeometry(VideoParams params) =>
    (width: params.dw, height: params.dh, rotation: params.rotate);

/// Keep MediaKit's normal linear texture sampler on iOS. The current frame
/// may be retained at its old size during rotation, an animated resize, or
/// until libmpv publishes a matching drawable. This sampler also handles
/// fractional alignment. On a pixel-aligned 1:1 frame it leaves pixels intact.
FilterQuality videoTextureFilterQuality(TargetPlatform platform) =>
    platform == TargetPlatform.iOS ? FilterQuality.low : FilterQuality.none;

/// The video content, not the surrounding black bars, in physical pixels.
/// For cover, cropping stays at presentation: the network sees the whole image.
/// Equality is exact, including odd-sized RGB surfaces; an unchanged source
/// must not be needlessly resampled to satisfy a YUV encoder constraint.
({int width, int height})? fittedVideoPixels({
  required int videoWidth,
  required int videoHeight,
  required int viewportWidth,
  required int viewportHeight,
  required bool cover,
}) {
  if (videoWidth <= 0 ||
      videoHeight <= 0 ||
      viewportWidth <= 0 ||
      viewportHeight <= 0) {
    return null;
  }
  final x = viewportWidth / videoWidth;
  final y = viewportHeight / videoHeight;
  final scale = cover ? math.max(x, y) : math.min(x, y);
  final width = math.max(1, (videoWidth * scale).round());
  final height = math.max(1, (videoHeight * scale).round());
  // Protect against pathological anamorphic/extreme cover targets. Never
  // create a huge GPU surface just to present a narrow crop.
  if (width > 16384 || height > 16384 || width * height > 33554432) {
    return null;
  }
  return (width: width, height: height);
}

typedef VideoPixels = ({int width, int height});

/// MediaKit may report the drawable, stream dimensions and display metadata
/// at different times. Never turn missing information into a 1:1 guess, or
/// use display-corrected pixels as a substitute for decoded samples.
({VideoPixels source, VideoPixels output})? decodedGridToDisplay({
  required int? width,
  required int? height,
  required int? displayWidth,
  required int? displayHeight,
  required int? rotation,
  required ({int width, int height, bool cover})? viewport,
}) {
  if (viewport == null ||
      width == null ||
      height == null ||
      rotation != 0 ||
      displayWidth != width ||
      displayHeight != height) {
    return null;
  }
  final output = fittedVideoPixels(
    videoWidth: width,
    videoHeight: height,
    viewportWidth: viewport.width,
    viewportHeight: viewport.height,
    cover: viewport.cover,
  );
  return output == null
      ? null
      : (source: (width: width, height: height), output: output);
}
