import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart'
    show
        SynchronousFuture,
        TargetPlatform,
        defaultTargetPlatform,
        kIsWeb,
        visibleForTesting;
import 'package:flutter/widgets.dart';

import '../network/poster_cache.dart';
import '../network/queued_poster_image_provider.dart';

/// Width-only cover decode, bounded by its source and optional memory cap.
ui.TargetImageSizeCallback coverDecodeTarget(int width, int height, int? cap) =>
    (sourceWidth, sourceHeight) {
      final widthFromHeight =
          (height * sourceWidth + sourceHeight - 1) ~/ sourceHeight;
      final bound = math.min(sourceWidth, cap ?? sourceWidth);
      return ui.TargetImageSize(
        width: math.min(math.max(width, widthFromHeight), bound),
      );
    };

class ImageUtils {
  /// Resolves the image from the given URL and determines if it is portrait (height >= width).
  /// Returns `true` by default if the URL is empty or the image fails to load.
  static final _activeProbes = <String, Future<bool>>{};

  static Future<bool> isImagePortrait(String url) {
    if (url.isEmpty) return Future.value(true);
    // Flutter shares the decode, but it hands each listener its own image
    // handle. Share the orientation result too while this URL is pending.
    return _activeProbes.putIfAbsent(
      url,
      () => _probeOrientation(url).whenComplete(() {
        _activeProbes.remove(url);
      }),
    );
  }

  /// Orientation only needs the first decoded frame. Keep that valid frame
  /// in ImageCache, but not the native decoder and its encoded source.
  @visibleForTesting
  static ui.Codec releaseProbeCodecAfterFirstFrame(ui.Codec codec) =>
      _OrientationFirstFrameCodec(codec);

  static Future<bool> _probeOrientation(String url) {
    final completer = Completer<bool>();
    final source = CachedNetworkImageProvider(
      url,
      cacheManager: posterCacheManager,
    );
    // Use a full frame only if another observer already requested it or on
    // the web, where the HTML image loader ignores the native codec callback.
    final ImageProvider<Object> provider =
        kIsWeb || imageCache.statusForKey(source).tracked
        ? source
        : _PosterOrientationProbe(
            defaultTargetPlatform == TargetPlatform.windows
                ? source
                : QueuedPosterImageProvider.orientationOnly(url),
          );
    final stream = provider.resolve(const ImageConfiguration());

    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (ImageInfo info, bool _) {
        try {
          if (!completer.isCompleted) {
            completer.complete(info.image.height >= info.image.width);
          }
        } finally {
          // The stream delivers a separately owned handle to every listener.
          info.dispose();
          stream.removeListener(listener);
        }
      },
      onError: (dynamic exception, StackTrace? stackTrace) {
        if (!completer.isCompleted) {
          completer.complete(true); // default to portrait on error
        }
        stream.removeListener(listener);
      },
    );

    stream.addListener(listener);
    return completer.future;
  }
}

/// A private cache key for an orientation-only frame, never used for display.
/// The same file-cache loader still owns encoded-byte sharing and refresh.
@immutable
class _PosterOrientationProbe extends ImageProvider<_PosterOrientationProbe> {
  const _PosterOrientationProbe(this.source);

  final CachedNetworkImageProvider source;

  @override
  Future<_PosterOrientationProbe> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _PosterOrientationProbe key,
    ImageDecoderCallback decode,
  ) {
    final stream = key.source.loadImage(key.source, (
      buffer, {
      getTargetSize,
    }) async {
      final codec = await decode(
        buffer,
        // Even a one-pixel difference between natural dimensions is retained
        // in this marker. Decode the frame to keep the existing error path.
        getTargetSize: (width, height) =>
            ui.TargetImageSize(width: width > height ? 2 : 1, height: 1),
      );
      return ImageUtils.releaseProbeCodecAfterFirstFrame(codec);
    });
    stream.addEphemeralErrorListener(
      (_, _) => scheduleMicrotask(() => imageCache.evict(key)),
    );
    return stream;
  }

  @override
  bool operator ==(Object other) =>
      other is _PosterOrientationProbe && other.source == source;

  @override
  int get hashCode => Object.hash(_PosterOrientationProbe, source);
}

/// Only private orientation markers use this codec, never displayed artwork.
/// All frames share one canvas size; don't retain an animated source or decode
/// more frames after a usable marker is cached. Keep normal first-frame errors.
class _OrientationFirstFrameCodec implements ui.Codec {
  _OrientationFirstFrameCodec(this._delegate);

  ui.Codec? _delegate;

  @override
  int get frameCount => 1;

  @override
  int get repetitionCount => 0;

  @override
  Future<ui.FrameInfo> getNextFrame() async {
    final codec = _delegate;
    if (codec == null) throw StateError('Orientation probe codec disposed.');
    final frame = await codec.getNextFrame();
    dispose();
    return frame;
  }

  @override
  void dispose() {
    final codec = _delegate;
    _delegate = null;
    codec?.dispose();
  }
}
