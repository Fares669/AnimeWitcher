/// Renderer/backend currently responsible for Anime4K processing.
enum Anime4kBackend { mpvGlsl, metal }

/// Native Apple Metal availability/result used to decide whether mpv must own
/// the Anime4K pipeline instead. HDR stays explicit so the Apple safety gate
/// can fail closed without allowing both backends to process one frame.
enum Anime4kNativeMetalState { unavailable, ready, failed, unsupportedHdr }

class Anime4kBackendRoute {
  const Anime4kBackendRoute({
    required this.backend,
    required this.enableMetal,
    required this.enableMpvShaders,
  });

  final Anime4kBackend backend;
  final bool enableMetal;
  final bool enableMpvShaders;
}

Anime4kBackendRoute resolveAnime4kBackendRoute({
  required bool isApplePlatform,
  required bool anime4kEnabled,
  required bool hasResolvedPipeline,
  required Anime4kNativeMetalState metalState,
}) {
  if (!anime4kEnabled || !hasResolvedPipeline) {
    return const Anime4kBackendRoute(
      backend: Anime4kBackend.mpvGlsl,
      enableMetal: false,
      enableMpvShaders: false,
    );
  }

  if (isApplePlatform && metalState == Anime4kNativeMetalState.ready) {
    return const Anime4kBackendRoute(
      backend: Anime4kBackend.metal,
      enableMetal: true,
      enableMpvShaders: false,
    );
  }

  return const Anime4kBackendRoute(
    backend: Anime4kBackend.mpvGlsl,
    enableMetal: false,
    enableMpvShaders: true,
  );
}

/// Platform-neutral thermal state exposed by optional native telemetry.
enum Anime4kThermalLevel { nominal, fair, serious, critical }

class Anime4kProcessingDimensions {
  const Anime4kProcessingDimensions({
    required this.width,
    required this.height,
  });

  final int width;
  final int height;
}
