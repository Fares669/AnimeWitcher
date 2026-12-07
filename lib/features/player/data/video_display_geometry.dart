import 'dart:math' as math;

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
