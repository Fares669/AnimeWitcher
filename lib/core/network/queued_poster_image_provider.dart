// Preserve both public provider entry points and the legacy cache interface.
// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'dart:ui' show Codec, ImmutableBuffer;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:file/file.dart';
import 'package:file/local.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import 'poster_cache.dart';
import 'poster_decode_queue.dart';

/// The normal poster provider, with bounded first-frame work for fresh files.
///
/// Only the application's standard CacheManager stream contract is supported:
/// a valid cached file or first download is a single result; an expired cached
/// file may be followed by its refresh. Refreshing resolutions bypass the queue
/// entirely, preserving the existing completer's ordering and lifecycle.
class QueuedPosterImageProvider extends CachedNetworkImageProvider {
  QueuedPosterImageProvider(super.url, {this.reportProgress = true})
    : _queueFreshFirstFrame = true,
      super(cacheManager: posterCacheManager);

  /// Reuses native cache-file loading for a private orientation marker, not
  /// the full-resolution first-frame permit queue for displayed images.
  QueuedPosterImageProvider.orientationOnly(super.url)
    : reportProgress = false,
      _queueFreshFirstFrame = false,
      super(cacheManager: posterCacheManager);

  /// Native disk loading for a static placeholder without first-frame queuing
  /// or unused chunk progress. Leaves the poster cache namespace unchanged.
  QueuedPosterImageProvider.quietPosterDisk(
    super.url, {
    BaseCacheManager? cache,
  }) : reportProgress = false,
       _queueFreshFirstFrame = false,
       super(cacheManager: cache ?? posterCacheManager);

  /// Direct native file decoding in the existing public poster namespace,
  /// without queuing or suppressing the original cache stream's progress.
  QueuedPosterImageProvider.posterDiskWithProgress(super.url)
    : reportProgress = true,
      _queueFreshFirstFrame = false,
      super(cacheManager: posterCacheManager);

  /// The same native disk loader for artwork already using the package's
  /// default cache. No poster queue, storage namespace, or resize policy.
  const QueuedPosterImageProvider.defaultCacheDisk(
    super.url, {
    this.reportProgress = true,
  }) : _queueFreshFirstFrame = false;

  final bool _queueFreshFirstFrame;

  /// Disable chunk events when the consumer has only a static placeholder.
  final bool reportProgress;

  /// Supplies a controlled stream with the standard CacheManager contract.
  @visibleForTesting
  const QueuedPosterImageProvider.withCache(
    super.url, {
    required BaseCacheManager super.cacheManager,
    super.cacheKey,
    super.scale,
    super.headers,
    super.maxWidth,
    super.maxHeight,
    this.reportProgress = true,
  }) : _queueFreshFirstFrame = true;

  CachedNetworkImageProvider _provider(BaseCacheManager manager) =>
      CachedNetworkImageProvider(
        url,
        cacheManager: manager,
        cacheKey: cacheKey,
        scale: scale,
        headers: headers,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
      );

  @override
  ImageStreamCompleter loadImage(
    CachedNetworkImageProvider key,
    ImageDecoderCallback decode,
  ) {
    // Preserve ImageCacheManager's separate on-disk resizing route unchanged.
    if (maxWidth != null || maxHeight != null) {
      return super.loadImage(key, decode);
    }
    // Keep the package's platform-specific web loader and its existing
    // Windows cache-file I/O lifecycle. Disk resize and legacy loadBuffer
    // retain their original routes as well.
    final cache =
        cacheManager ?? CachedNetworkImageProvider.defaultCacheManager;
    if (!kIsWeb && defaultTargetPlatform != TargetPlatform.windows) {
      return _loadLocalFiles(key, cache, decode);
    }
    if (!_queueFreshFirstFrame) return super.loadImage(key, decode);
    final manager = _PosterResolutionCache(
      cache,
      reportProgress: reportProgress,
    );
    return _provider(manager).loadImage(key, (buffer, {getTargetSize}) {
      final mayQueue = manager.mayQueue;
      final codec = decode(buffer, getTargetSize: getTargetSize);
      return mayQueue ? _queued(codec) : codec;
    });
  }

  ImageStreamCompleter _loadLocalFiles(
    CachedNetworkImageProvider key,
    BaseCacheManager manager,
    ImageDecoderCallback decode,
  ) {
    final chunks = reportProgress ? StreamController<ImageChunkEvent>() : null;
    var disposed = false;
    var hasFrame = false;

    Stream<Codec> codecs() async* {
      var seenFile = false;
      String? staticCachedPath;
      try {
        await for (final response in manager.getFileStream(
          url,
          key: cacheKey,
          headers: headers,
          withProgress: reportProgress,
        )) {
          // Continue draining the cache manager even after Flutter removes its
          // final owner; the storage refresh still belongs to the disk cache.
          if (disposed) continue;
          if (response is DownloadProgress) {
            chunks?.add(
              ImageChunkEvent(
                cumulativeBytesLoaded: response.downloaded,
                expectedTotalBytes: response.totalSize,
              ),
            );
          } else if (response is FileInfo) {
            // The cache manager yields an online FileInfo for HTTP 304
            // without writing new bytes. Keep an already decoded static
            // frame instead of reopening and decoding the identical file.
            // A pending/failed frame, changed path or animated source still
            // takes the normal refresh route.
            if (hasFrame &&
                response.source == FileSource.Online &&
                response.statusCode == 304 &&
                staticCachedPath == response.file.path) {
              continue;
            }
            staticCachedPath = null;
            // Capture eligibility for this file, not a later refresh event.
            final mayQueue =
                _queueFreshFirstFrame &&
                _canQueueFile(response, seenFile: seenFile);
            final initialCache =
                !seenFile && response.source == FileSource.Cache;
            seenFile = true;
            final buffer = await _openPosterBuffer(response.file);
            if (disposed) {
              buffer.dispose();
              continue;
            }
            final pendingCodec = decode(buffer);
            final codec =
                await (mayQueue ? _queued(pendingCodec) : pendingCodec);
            if (initialCache && codec.frameCount == 1) {
              staticCachedPath = response.file.path;
            }
            yield codec;
          }
        }
      } on Object catch (error, stack) {
        // A stale cache refresh can outlive its displaying stream. An error
        // from that abandoned resolution must not evict a new image (or a
        // pending decode) that has since taken the same Flutter cache key.
        if (disposed) return;
        // Match the package loader: a failed key can be registered after the
        // stream starts, so evict after the current resolution microtask.
        scheduleMicrotask(() {
          if (!disposed) PaintingBinding.instance.imageCache.evict(key);
        });
        yield* Stream<Codec>.error(error, stack);
      } finally {
        if (chunks != null) await chunks.close();
      }
    }

    return _LocalPosterCompleter(
      onDispose: () => disposed = true,
      onFirstFrame: () => hasFrame = true,
      codec: codecs(),
      scale: key.scale,
      debugLabel: key.url,
      chunkEvents: chunks?.stream,
      informationCollector: () => [
        DiagnosticsProperty<ImageProvider>('Image provider', this),
        DiagnosticsProperty<CachedNetworkImageProvider>('Image key', key),
      ],
    );
  }

  static Future<ImmutableBuffer> _openPosterBuffer(File file) async {
    if (file.fileSystem is LocalFileSystem) {
      try {
        // The engine copies the temporary file mapping on a background task.
        // Do not also read the entire encoded image into a Dart Uint8List.
        return await ImmutableBuffer.fromFilePath(file.path);
      } on Exception {
        // Preserve the original storage error and support unusual file paths.
      }
    }
    return ImmutableBuffer.fromUint8List(await file.readAsBytes());
  }

  @override
  ImageStreamCompleter loadBuffer(
    CachedNetworkImageProvider key,
    DecoderBufferCallback decode,
  ) {
    if (!_queueFreshFirstFrame || maxWidth != null || maxHeight != null) {
      return super.loadBuffer(key, decode);
    }
    final manager = _PosterResolutionCache(
      cacheManager!,
      reportProgress: reportProgress,
    );
    return _provider(manager).loadBuffer(key, (
      buffer, {
      cacheWidth,
      cacheHeight,
      bool? allowUpscaling,
    }) {
      final mayQueue = manager.mayQueue;
      // ResizeImage distinguishes absence from an explicitly supplied option.
      final codec = allowUpscaling == null
          ? decode(buffer, cacheWidth: cacheWidth, cacheHeight: cacheHeight)
          : decode(
              buffer,
              cacheWidth: cacheWidth,
              cacheHeight: cacheHeight,
              allowUpscaling: allowUpscaling,
            );
      return mayQueue ? _queued(codec) : codec;
    });
  }

  // Stale resolutions already use the native order. Only allocate the
  // extra async codec adapter when the first frame actually needs queuing.
  static Future<Codec> _queued(Future<Codec> codec) async =>
      PosterDecodeCodec.wrap(await codec);
}

class _LocalPosterCompleter extends MultiImageStreamCompleter {
  _LocalPosterCompleter({
    required this.onDispose,
    required VoidCallback onFirstFrame,
    required super.codec,
    required super.scale,
    super.debugLabel,
    super.chunkEvents,
    super.informationCollector,
  }) : _onFirstFrame = onFirstFrame;

  final VoidCallback onDispose;
  VoidCallback? _onFirstFrame;

  @override
  void setImage(ImageInfo image) {
    _onFirstFrame?.call();
    _onFirstFrame = null;
    super.setImage(image);
  }

  @override
  void onDisposed() {
    onDispose();
    super.onDisposed();
  }
}

/// Intercepts actual stream metadata, not a racy second cache-validity lookup.
/// All storage/network operations remain owned by the original cache manager.
class _PosterResolutionCache implements BaseCacheManager {
  _PosterResolutionCache(this.delegate, {required this.reportProgress});
  final BaseCacheManager delegate;
  final bool reportProgress;
  bool _seenFile = false;
  bool mayQueue = false;

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) => delegate
      .getFileStream(
        url,
        key: key,
        headers: headers,
        withProgress: reportProgress && withProgress,
      )
      .map((response) {
        if (response is FileInfo) {
          mayQueue = _canQueueFile(response, seenFile: _seenFile);
          _seenFile = true;
        }
        return response;
      });

  @override
  Future<File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) => key == null
      ? (headers == null
            ? delegate.getSingleFile(url)
            : delegate.getSingleFile(url, headers: headers))
      : (headers == null
            ? delegate.getSingleFile(url, key: key)
            : delegate.getSingleFile(url, key: key, headers: headers));
  @override
  Stream<FileInfo> getFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) => key == null
      ? (headers == null
            ? delegate.getFile(url)
            : delegate.getFile(url, headers: headers))
      : (headers == null
            ? delegate.getFile(url, key: key)
            : delegate.getFile(url, key: key, headers: headers));
  @override
  Future<FileInfo> downloadFile(
    String url, {
    String? key,
    Map<String, String>? authHeaders,
    bool force = false,
  }) => delegate.downloadFile(
    url,
    key: key,
    authHeaders: authHeaders,
    force: force,
  );
  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) => delegate.getFileFromCache(key, ignoreMemCache: ignoreMemCache);
  @override
  Future<FileInfo?> getFileFromMemory(String key) =>
      delegate.getFileFromMemory(key);
  @override
  Future<File> putFile(
    String url,
    Uint8List fileBytes, {
    String? key,
    String? eTag,
    Duration maxAge = const Duration(days: 30),
    String fileExtension = 'file',
  }) => delegate.putFile(
    url,
    fileBytes,
    key: key,
    eTag: eTag,
    maxAge: maxAge,
    fileExtension: fileExtension,
  );
  @override
  Future<File> putFileStream(
    String url,
    Stream<List<int>> source, {
    String? key,
    String? eTag,
    Duration maxAge = const Duration(days: 30),
    String fileExtension = 'file',
  }) => delegate.putFileStream(
    url,
    source,
    key: key,
    eTag: eTag,
    maxAge: maxAge,
    fileExtension: fileExtension,
  );
  @override
  Future<void> removeFile(String key) => delegate.removeFile(key);
  @override
  Future<void> emptyCache() => delegate.emptyCache();
  @override
  Future<void> dispose() => delegate.dispose();
}

bool _canQueueFile(FileInfo response, {required bool seenFile}) =>
    !seenFile &&
    (response.source == FileSource.Cache ||
        response.source == FileSource.Online) &&
    response.validTill.isAfter(DateTime.now());
