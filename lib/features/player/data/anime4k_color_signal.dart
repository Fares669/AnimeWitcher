import 'dart:async';

/// Conservative color-transfer classification used by the Apple Anime4K gate.
///
/// Native Metal is currently validated for SDR only. Any HDR/extended-range or
/// unknown transfer must fail closed to the existing mpv GLSL path until the
/// native pipeline has explicit HDR color-management coverage.
enum Anime4kColorSignal { sdr, hdr, unknown }

Anime4kColorSignal classifyAnime4kColorSignal({
  String? transfer,
  String? colorSystem,
}) {
  final normalizedTransfer = _normalizeAnime4kColorValue(transfer);
  final normalizedColorSystem = _normalizeAnime4kColorValue(colorSystem);

  // mpv has used both the current and legacy names across versions. Keep the
  // aliases so upgrading libmpv cannot silently move HDR into the SDR path.
  const hdrTransfers = <String>{
    'pq',
    'st2084',
    'smpte-st-2084',
    'hlg',
    'std-b67',
    'arib-std-b67',
    'scrgb',
  };
  if (hdrTransfers.contains(normalizedTransfer) ||
      normalizedColorSystem == 'scrgb') {
    return Anime4kColorSignal.hdr;
  }

  const sdrTransfers = <String>{
    'bt.1886',
    'bt1886',
    'srgb',
    'gamma1.8',
    'gamma2.0',
    'gamma2.2',
    'gamma2.4',
    'gamma2.6',
    'gamma2.8',
  };
  if (sdrTransfers.contains(normalizedTransfer)) {
    return Anime4kColorSignal.sdr;
  }

  // Do not infer SDR/HDR from BT.2020/BT.709 matrix metadata alone. Primaries
  // and matrices do not prove transfer/range, so ambiguity deliberately keeps
  // native Metal disabled.
  return Anime4kColorSignal.unknown;
}

/// The Apple MediaKit IOSurface is BGRA8, not the decoder surface. Restore
/// BEFORE that conversion in mpv for high-depth/unknown/alpha sources. Average
/// bits per pixel is not component depth (an ordinary NV12 frame is 12 bpp).
bool anime4kCanRestoreOnBgra8({
  String? pixelFormat,
  String? hwPixelFormat,
  String? alpha,
}) {
  final mode = _normalizeAnime4kColorValue(alpha);
  if (mode.isNotEmpty && mode != 'no' && mode != 'none' && mode != 'null') {
    return false;
  }
  final hw = _normalizeAnime4kColorValue(hwPixelFormat);
  final format = hw.isEmpty || hw == 'null' || hw == 'no'
      ? _normalizeAnime4kColorValue(pixelFormat)
      : hw;
  return const <String>{
    'nv12',
    'nv21',
    'yuv420p',
    'yuv422p',
    'yuv444p',
    'yuvj420p',
    'yuvj422p',
    'yuvj444p',
    'uyvy422',
    'yuyv422',
    'rgb24',
    'bgr24',
    'rgb0',
    'bgr0',
    '0rgb',
    '0bgr',
    'gbrp',
    'gray',
  }.contains(format);
}

/// Waits briefly for mpv to publish usable color metadata after a new file is
/// opened.
///
/// `player.open` can complete before `video-params/gamma` exists. Treating that
/// transient state as a final `unknown` decision makes the Apple wrapper fall
/// back before the saved Anime4K mode can configure native Metal. The caller
/// can keep polling without blocking playback, while HDR and a permanently
/// unknown signal still fail closed.
Future<Anime4kColorSignal> waitForAnime4kColorSignal({
  required Future<Anime4kColorSignal> Function() read,
  bool Function()? isCancelled,
  int maxAttempts = 60,
  Duration retryDelay = const Duration(milliseconds: 50),
}) async {
  if (maxAttempts <= 0) return Anime4kColorSignal.unknown;

  for (var attempt = 0; attempt < maxAttempts; attempt++) {
    if (isCancelled?.call() ?? false) {
      return Anime4kColorSignal.unknown;
    }

    final signal = await read();
    if (signal != Anime4kColorSignal.unknown) return signal;

    if (attempt + 1 < maxAttempts) {
      await Future<void>.delayed(retryDelay);
    }
  }

  return Anime4kColorSignal.unknown;
}

String _normalizeAnime4kColorValue(String? value) {
  return value?.trim().toLowerCase().replaceAll('_', '-') ?? '';
}

/// Read the other color property only when transfer alone cannot prove HDR.
Future<Anime4kColorSignal> probeAnime4kColorSignal(
  Future<String?> Function(String name) readProperty,
) async {
  final transfer = await readProperty('video-params/gamma');
  final transferSignal = classifyAnime4kColorSignal(transfer: transfer);
  if (transferSignal == Anime4kColorSignal.hdr) return transferSignal;

  // scRGB still overrides a recognized SDR or unknown transfer.
  final colorSystem = await readProperty('video-params/colormatrix');
  return _normalizeAnime4kColorValue(colorSystem) == 'scrgb'
      ? Anime4kColorSignal.hdr
      : transferSignal;
}
