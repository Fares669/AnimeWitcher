import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path_provider/path_provider.dart';
import 'package:crypto/crypto.dart';

import '../subsampling_image_utils.dart';

import 'coordinate_transformer.dart';
import '../ffi_image_decoder.dart';
import 'subsampling_image_painter.dart';
import 'tiling_engine.dart';

// ─── Load State ───────────────────────────────────────────────────────────────

/// Image loading state, identical to extended_image.
enum LoadState {
  /// The image is currently loading (downloading, resolving, etc.)
  loading,

  /// The image is fully loaded and ready to be displayed
  completed,

  /// Loading failed
  failed,
}

/// Represents the current state of the widget, passed to the [loadStateChanged] callback.
/// Identical interface to ExtendedImageState from extended_image.
class SubsamplingImageState {
  const SubsamplingImageState({
    required this.loadState,
    this.loadingProgress,
    required this._reLoadCallback,
  });

  /// Current loading state.
  final LoadState loadState;

  /// Loading progress (available during [LoadState.loading]).
  /// Contains the bytes received and the expected total size.
  final ImageChunkEvent? loadingProgress;

  final VoidCallback _reLoadCallback;

  /// Reloads the image from the start (useful after a failure).
  void reLoadImage() => _reLoadCallback();
}

// ─── Enums ────────────────────────────────────────────────────────────────────

/// Mode for fitting the initial minimum scale of the image.
enum ScaleType {
  /// Fits the entire image to be visible (default behavior)
  centerInside,

  /// Fits to fill the view, cropping the edges
  centerCrop,

  /// Fits to the width of the view
  fitWidth,

  /// Fits to the height of the view
  fitHeight,

  /// Displays the image at its original size (1:1 pixels)
  originalSize,

  /// fitWidth if portrait, fitHeight if landscape
  smartFit,

  /// Uses the manually provided [SubsamplingScaleImageView.minScale] value
  custom,
}

/// Mode for limiting pan to the edges of the image.
enum PanLimit {
  /// The image cannot go entirely off-screen (default behavior)
  inside,

  /// The image can go entirely off-screen
  outside,

  /// The center of the image cannot go off-screen
  center,
}

// ─── Controller ───────────────────────────────────────────────────────────────

/// Controller for programmatic control of [SubsamplingScaleImageView].
class SubsamplingScaleImageViewController extends ChangeNotifier {
  _SubsamplingScaleImageViewState? _state;

  void _attach(_SubsamplingScaleImageViewState state) {
    _state = state;
  }

  void _detach() {
    _state = null;
  }

  // ── State Getters ──────────────────────────────────────────────────────────

  bool get isReady =>
      _state?._loadState == LoadState.completed &&
      (_state?._isInitialized ?? false);

  /// Loading can complete on the first tile. A warm page turn needs the
  /// whole base image in the current grid, including after a resize.
  bool get hasBaseLayer => isReady && _state!._tilingEngine.isBaseLayerReady();

  double get scale => _state?._scale ?? 1.0;
  double get minScale => _state?._getMinScale() ?? 1.0;
  ui.Offset get translation => _state?._vTranslate ?? ui.Offset.zero;
  int get sWidth => _state?._sWidth ?? 0;
  int get sHeight => _state?._sHeight ?? 0;

  ui.Size get imageSize {
    if (_state == null) return ui.Size.zero;
    return ui.Size(_state!._sWidth.toDouble(), _state!._sHeight.toDouble());
  }

  /// Current visible center (in source coordinates)
  ui.Offset? get center {
    final s = _state;
    if (s == null || !s._isInitialized) return null;
    final transformer = CoordinateTransformer(
      scale: s._scale,
      vTranslate: s._vTranslate,
      rotation: s.widget.rotation,
      sWidth: s._sWidth,
      sHeight: s._sHeight,
    );
    return transformer.vCoordToSCoord(
      ui.Offset(s._viewSize.width / 2, s._viewSize.height / 2),
    );
  }

  // ── Commands ───────────────────────────────────────────────────────────────

  /// Resets scale and center to initial state.
  void resetScaleAndCenter() => _state?._reset();

  /// Sets scale and translation directly (without animation).
  void setScaleAndTranslation(double scale, ui.Offset translation) {
    _state?._setScaleAndTranslation(scale, translation);
  }

  /// Sets scale and centers the view on a source point (without animation).
  void setScaleAndCenter(double scale, ui.Offset sCenter) {
    _state?._setScaleAndCenter(scale, sCenter);
  }

  /// Animates to a scale and source center.
  void animateScaleAndCenter(
    double targetScale,
    ui.Offset sCenter, {
    Duration duration = const Duration(milliseconds: 300),
  }) {
    _state?._animateScaleAndCenter(targetScale, sCenter, duration);
  }

  /// Animates to a scale and translation.
  void animateScaleAndTranslation(
    double targetScale,
    ui.Offset targetTranslate, {
    Duration duration = const Duration(milliseconds: 300),
  }) {
    _state?._animateScaleAndTranslation(targetScale, targetTranslate, duration);
  }

  /// Checks if the image can be panned to the left.
  bool canPanLeft() {
    final s = _state;
    if (s == null || !s._isInitialized) return false;
    final left = max(0.0, -s._vTranslate.dx);
    return left > 1.0;
  }

  /// Checks if the image can be panned to the right.
  bool canPanRight() {
    final s = _state;
    if (s == null || !s._isInitialized) return false;
    final transformer = CoordinateTransformer(
      scale: s._scale,
      vTranslate: s._vTranslate,
      rotation: s.widget.rotation,
      sWidth: s._sWidth,
      sHeight: s._sHeight,
    );
    final double imageWidth = transformer.effectiveSWidth * s._scale;
    final right = max(0.0, (imageWidth + s._vTranslate.dx) - s._viewSize.width);
    return right > 1.0;
  }

  /// Pans the image to the left by one screen width.
  void panLeft() {
    final s = _state;
    if (s == null || !s._isInitialized) return;
    final currentCenter = center;
    if (currentCenter == null) return;
    final dx = s._viewSize.width / s._scale;
    final targetCenter = ui.Offset(currentCenter.dx - dx, currentCenter.dy);
    animateScaleAndCenter(
      s._scale,
      targetCenter,
      duration: const Duration(milliseconds: 250),
    );
  }

  /// Pans the image to the right by one screen width.
  void panRight() {
    final s = _state;
    if (s == null || !s._isInitialized) return;
    final currentCenter = center;
    if (currentCenter == null) return;
    final dx = s._viewSize.width / s._scale;
    final targetCenter = ui.Offset(currentCenter.dx + dx, currentCenter.dy);
    animateScaleAndCenter(
      s._scale,
      targetCenter,
      duration: const Duration(milliseconds: 250),
    );
  }

  // ── Coordinate Conversion ────────────────────────────────────────────────

  /// Converts a view (screen) point to image source coordinates.
  ui.Offset? viewToSourceCoord(ui.Offset viewPoint) {
    final s = _state;
    if (s == null || !s._isInitialized) return null;
    return CoordinateTransformer(
      scale: s._scale,
      vTranslate: s._vTranslate,
      rotation: s.widget.rotation,
      sWidth: s._sWidth,
      sHeight: s._sHeight,
    ).vCoordToSCoord(viewPoint);
  }

  /// Converts an image source point to view (screen) coordinates.
  ui.Offset? sourceToViewCoord(ui.Offset sourcePoint) {
    final s = _state;
    if (s == null || !s._isInitialized) return null;
    return CoordinateTransformer(
      scale: s._scale,
      vTranslate: s._vTranslate,
      rotation: s.widget.rotation,
      sWidth: s._sWidth,
      sHeight: s._sHeight,
    ).sCoordToVCoord(sourcePoint);
  }

  /// Returns the visible rectangle of the source (in source coordinates).
  ui.Rect? visibleSourceRect() {
    final s = _state;
    if (s == null || !s._isInitialized) return null;
    final transformer = CoordinateTransformer(
      scale: s._scale,
      vTranslate: s._vTranslate,
      rotation: s.widget.rotation,
      sWidth: s._sWidth,
      sHeight: s._sHeight,
    );
    final topLeft = transformer.vCoordToSCoord(ui.Offset.zero);
    final bottomRight = transformer.vCoordToSCoord(
      ui.Offset(s._viewSize.width, s._viewSize.height),
    );
    return ui.Rect.fromPoints(topLeft, bottomRight);
  }
}

// ─── Widget ───────────────────────────────────────────────────────────────────

class SubsamplingScaleImageView extends StatefulWidget {
  /// The image to display. Accepts any [ImageProvider]: [FileImage], [NetworkImage],
  /// [AssetImage], [MemoryImage], etc.
  final ImageProvider<Object> image;

  /// Optional pre-resolved local file path of the image.
  /// If provided, the widget will bypass the ImageProvider resolving pipeline
  /// and load directly from this path.
  final String? resolvedFilePath;

  /// Callback called on every loading state change.
  /// Returns a custom widget for [LoadState.loading] and [LoadState.failed] states,
  /// or null to use the default behavior.
  ///
  /// Example :
  /// ```dart
  /// loadStateChanged: (state) {
  ///   if (state.loadState == LoadState.failed) {
  ///     return GestureDetector(
  ///       onTap: state.reLoadImage,
  ///       child: const Icon(Icons.error),
  ///     );
  ///   }
  ///   if (state.loadState == LoadState.loading) {
  ///     final progress = state.loadingProgress?.expectedTotalBytes != null
  ///       ? state.loadingProgress!.cumulativeBytesLoaded /
  ///         state.loadingProgress!.expectedTotalBytes!
  ///       : 0.0;
  ///     return CircularProgressIndicator(value: progress > 0 ? progress : null);
  ///   }
  ///   return null; // standard display
  /// }
  /// ```
  final Widget? Function(SubsamplingImageState state)? loadStateChanged;

  // ── Rotation and gestures ───────────────────────────────────────────────────────

  /// Image rotation: 0, 90, 180, or 270 degrees.
  final int rotation;
  final bool panEnabled;
  final bool zoomEnabled;
  final bool quickScaleEnabled;
  final bool showDebug;
  final bool isVisible;
  final bool retainDecodedTiles;

  // ── Image processing ───────────────────────────────────────────────────────

  /// Automatically crops white/black/transparent borders.
  final bool cropBorders;
  final double parentScale;

  // ── Layout ──────────────────────────────────────────────────────────────

  /// How to fit the image into the view. Maps to [ScaleType] if provided.
  /// If null, [minimumScaleType] is used.
  final BoxFit? fit;

  /// Fit mode for the initial minimum scale (alternative to [fit]).
  final ScaleType minimumScaleType;

  /// Mode for limiting panning to the edges.
  final PanLimit panLimit;

  // ── Zoom limits ────────────────────────────────────────────────────────

  /// Maximum allowed scale. null = 8× minimum scale.
  final double? maxScale;

  /// Minimum scale (used only if [minimumScaleType] == [ScaleType.custom]).
  final double? minScale;

  // ── Double tap ────────────────────────────────────────────────────────────────

  /// Target double-tap scale. null = 2.5× minimum scale.
  final double? doubleTapZoomScale;
  final Duration doubleTapZoomDuration;

  // ── Visual rendering ─────────────────────────────────────────────────────────────

  /// If non-null, this color is blended with each pixel via [colorBlendMode].
  final Color? color;

  /// Blend mode for [color] with the image. Default: [BlendMode.srcIn].
  final BlendMode? colorBlendMode;

  /// Filtering quality when rendering. Default: [FilterQuality.medium].
  final FilterQuality filterQuality;

  // ── Controller and callbacks ────────────────────────────────────────────────

  final SubsamplingScaleImageViewController? controller;

  /// Optional. Allows coordinating image panning with page scrolling of the parent PageView.
  final PageController? pageController;

  /// Called when the image is ready to be displayed.
  final VoidCallback? onReady;

  /// Called when the image is successfully loaded, provides real dimensions of the image.
  final void Function(int width, int height)? onImageLoaded;

  /// Called when the scale changes.
  final ValueChanged<double>? onScaleChanged;

  /// Called when the visible center changes (source coordinates).
  final ValueChanged<ui.Offset>? onCenterChanged;

  /// Called in case of error loading the image.
  final ValueChanged<String>? onError;

  /// Called in case of error loading a tile.
  final ValueChanged<String>? onTileError;

  const SubsamplingScaleImageView({
    super.key,
    required this.image,
    this.resolvedFilePath,
    this.loadStateChanged,
    this.rotation = 0,
    this.panEnabled = true,
    this.zoomEnabled = true,
    this.quickScaleEnabled = true,
    this.showDebug = false,
    this.cropBorders = false,
    this.parentScale = 1.0,
    this.isVisible = true,
    this.retainDecodedTiles = true,
    this.srcRect,
    this.fit,
    this.minimumScaleType = ScaleType.centerInside,
    this.panLimit = PanLimit.inside,
    this.maxScale,
    this.minScale,
    this.doubleTapZoomScale,
    this.doubleTapZoomDuration = const Duration(milliseconds: 300),
    this.color,
    this.colorBlendMode,
    this.filterQuality = FilterQuality.medium,
    this.controller,
    this.pageController,
    this.onReady,
    this.onImageLoaded,
    this.onScaleChanged,
    this.onCenterChanged,
    this.onError,
    this.onTileError,
  });

  /// A source sub-region (srcRect) to display.
  /// If provided, the viewer will display only this sub-region and adapt all scales and translations.
  final Rect? srcRect;

  @override
  State<SubsamplingScaleImageView> createState() =>
      _SubsamplingScaleImageViewState();
}

// ─── State ────────────────────────────────────────────────────────────────────

class _SubsamplingScaleImageViewState extends State<SubsamplingScaleImageView>
    with SingleTickerProviderStateMixin {
  // Tiling
  late TilingEngine _tilingEngine;
  bool _isInitialized = false;
  bool _rebuildScheduled = false;
  int _tilesRevision = 0;
  int _tileRequestsGeneration = 0;
  int _sourceGeneration = 0;
  ui.Rect? _tileSourceRect;
  // Full dimensions in the decoder's cropped coordinate space.
  int _sourceWidth = 0;
  int _sourceHeight = 0;
  int _sWidth = 0;
  int _sHeight = 0;

  // View
  double _scale = 1.0;
  ui.Offset _vTranslate = ui.Offset.zero;
  ui.Size _viewSize = ui.Size.zero;

  // ImageProvider loading
  LoadState _loadState = LoadState.loading;
  ImageChunkEvent? _loadingProgress;
  int? _progressFrame;
  int _pendingProgressBytes = 0;
  int? _pendingProgressTotal;
  String? _resolvedFilePath;
  ImageStream? _activeImageStream;
  ImageStreamListener? _activeImageStreamListener;

  // Gestures
  double _scaleStart = 1.0;
  ui.Offset _vTranslateStart = ui.Offset.zero;
  ui.Offset _focalPointStart = ui.Offset.zero;
  ui.Offset _lastGlobalFocalPoint = ui.Offset.zero;

  // Quick scale (1-finger zoom)
  bool _isQuickScaling = false;
  double _quickScaleLastY = 0;
  double _quickScaleLastDistance = -1;
  ui.Offset? _quickScaleSCenter;

  // Animation
  AnimationController? _animationController;
  Animation<double>? _scaleAnimation;
  Animation<ui.Offset>? _translateAnimation;

  // Previous state for callbacks
  double _lastNotifiedScale = 0;
  ui.Offset _lastNotifiedCenter = ui.Offset.zero;
  Timer? _resizeTimer;

  VoidCallback? _releaseDecoderCache;
  late final void Function(Tile) _dispatchTile = _loadTile;
  bool _singleGridNeedsLoad = true;

  void _updateDecoderCacheRetention() {
    // Cold kept rows still need their initial dimensions/base tile. Once
    // settled, a layout-only row is not a consumer of native decoder state.
    if (widget.retainDecodedTiles || _loadState == LoadState.loading) {
      _releaseDecoderCache ??= ffiImageDecoder.retainRenderer();
    } else {
      _releaseDecoderCache?.call();
      _releaseDecoderCache = null;
    }
  }

  AnimationController get _animation =>
      _animationController ??= _createAnimationController();

  AnimationController _createAnimationController() {
    final animation = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );
    animation.addListener(() {
      if (_scaleAnimation != null && _translateAnimation != null) {
        setState(() {
          _scale = _scaleAnimation!.value;
          _vTranslate = _translateAnimation!.value;
        });
        _notifyStateChanged();
        _refreshTiles(load: false);
      }
    });
    animation.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        _refreshTiles(load: true);
      }
    });
    return animation;
  }

  @override
  void initState() {
    super.initState();
    _updateDecoderCacheRetention();
    _tilingEngine = TilingEngine();
    widget.controller?._attach(this);

    // Starts loading after the first frame
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadFromProvider();
    });
  }

  @override
  void dispose() {
    _resizeTimer?.cancel();
    _clearPendingProgress();
    _cancelImageStream();
    widget.controller?._detach();
    _animationController?.dispose();
    _tilingEngine.dispose();
    _releaseDecoderCache?.call();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant SubsamplingScaleImageView oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach();
      widget.controller?._attach(this);
    }

    // Reloads if the provider or critical options change
    final imageChanged =
        widget.resolvedFilePath != oldWidget.resolvedFilePath ||
        (widget.resolvedFilePath == null && widget.image != oldWidget.image);
    final cropChanged = widget.cropBorders != oldWidget.cropBorders;
    final scaleTypeChanged =
        widget.minimumScaleType != oldWidget.minimumScaleType ||
        widget.fit != oldWidget.fit;
    final geometryChanged =
        widget.rotation != oldWidget.rotation ||
        widget.srcRect != oldWidget.srcRect;

    if (imageChanged || cropChanged) {
      _invalidateSource();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadFromProvider();
      });
    } else if ((scaleTypeChanged || geometryChanged) && _isInitialized) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_isInitialized) return;
        setState(_setupInitialViewState);
      });
    }

    final parentScaleChanged = widget.parentScale != oldWidget.parentScale;
    if (parentScaleChanged && _isInitialized) {
      _refreshTiles(load: true);
    }

    if (widget.retainDecodedTiles != oldWidget.retainDecodedTiles) {
      _updateDecoderCacheRetention();
    }
    if (widget.retainDecodedTiles != oldWidget.retainDecodedTiles &&
        _loadState == LoadState.completed) {
      if (!widget.retainDecodedTiles) {
        _releaseDecodedTiles();
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && widget.retainDecodedTiles) _refreshTiles(load: true);
        });
      }
    }

    final visibilityChanged = widget.isVisible != oldWidget.isVisible;
    if (visibilityChanged) {
      if (!widget.isVisible) {
        // Visibility can return before cancellation is delivered. Re-arm
        // synchronously, scanning the shared decode queue only once.
        if (_tilingEngine.cancelPendingRegionLoads(ffiImageDecoder)) {
          _singleGridNeedsLoad = true;
        }
      } else {
        // Trigger tile refresh when it becomes visible
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _refreshTiles(load: true);
          }
        });
      }
    }
  }

  // ── ImageProvider Resolution ──────────────────────────────────────────

  void _cancelImageStream() {
    if (_activeImageStream != null && _activeImageStreamListener != null) {
      _activeImageStream!.removeListener(_activeImageStreamListener!);
      _activeImageStream = null;
      _activeImageStreamListener = null;
    }
  }

  String _md5Hash(String input) {
    return md5.convert(utf8.encode(input)).toString();
  }

  Future<File?> _findCachedFile(String url, String? cacheFolderName) async {
    try {
      final hash = _md5Hash(url);
      final foldersToCheck = [
        ?cacheFolderName,
        'cacheimagemanga',
        'cacheimage',
      ];

      File? findIn(Directory baseDir) {
        for (final folder in foldersToCheck) {
          final file = File('${baseDir.path}/$folder/$hash');
          if (file.existsSync()) return file;
        }
        return null;
      }

      Directory? primary;
      try {
        primary = await getApplicationCacheDirectory();
      } catch (_) {}
      if (primary != null) {
        final file = findIn(primary);
        if (file != null) return file;
      }

      Directory? fallback;
      try {
        fallback = await getTemporaryDirectory();
      } catch (_) {}
      if (fallback != null) return findIn(fallback);
    } catch (_) {}
    return null;
  }

  void _clearPendingProgress() {
    final frame = _progressFrame;
    if (frame == null) return;
    WidgetsBinding.instance.cancelFrameCallbackWithId(frame);
    _progressFrame = null;
  }

  /// Progress inputs are observable only when the next frame is built.
  /// Publish the most recent event before that build, not one state
  /// assignment (and allocation) for every byte-stream notification.
  void _queueProgress(int bytes, int? total) {
    _pendingProgressBytes = bytes;
    _pendingProgressTotal = total;
    if (_progressFrame != null) return;
    final generation = _sourceGeneration;
    _progressFrame = WidgetsBinding.instance.scheduleFrameCallback((_) {
      _progressFrame = null;
      if (!mounted ||
          generation != _sourceGeneration ||
          _loadState != LoadState.loading) {
        return;
      }
      setState(() {
        _loadingProgress = ImageChunkEvent(
          cumulativeBytesLoaded: _pendingProgressBytes,
          expectedTotalBytes: _pendingProgressTotal,
        );
      });
    });
  }

  void _invalidateSource() {
    _singleGridNeedsLoad = true;
    _clearPendingProgress();
    _sourceGeneration++;
    _sourceWidth = _sourceHeight = 0;
    _resolvedFilePath = null;
    _isInitialized = false;
    // An empty grid has never issued a tile request. Keep its identity
    // while the first source metadata resolves; only a populated grid
    // needs a new identity to invalidate its pending async replies.
    if (_tilingEngine.tileMap.isNotEmpty) {
      _tilingEngine.dispose();
      _tilingEngine = TilingEngine();
    }
  }

  Future<void> _loadFromProvider({bool evictCache = false}) async {
    if (!mounted) return;
    _cancelImageStream();
    // Start from no tiles. The page only reports itself loaded when a tile
    // finishes decoding, so tiles kept from before — on a retry — would
    // leave it on its loading spinner for good.
    _invalidateSource();
    final generation = _sourceGeneration;
    bool isCurrentSource() => mounted && generation == _sourceGeneration;

    setState(() {
      _loadState = LoadState.loading;
      _loadingProgress = null;
    });
    _updateDecoderCacheRetention();

    if (evictCache) {
      final provider = widget.image;
      try {
        await provider.evict();
      } catch (_) {}
    }

    if (!isCurrentSource()) return;
    if (widget.resolvedFilePath != null) {
      _resolvedFilePath = widget.resolvedFilePath;
      await _initImage();
      return;
    }

    final provider = widget.image;

    // 1. Fast path: FileImage
    if (provider is FileImage) {
      _resolvedFilePath = provider.file.path;
      await _initImage();
      return;
    }

    // The package's exact network provider has none of the legacy file,
    // byte or image-cache-folder getters. Keep duck typing for subclasses
    // and other provider types that may actually expose those properties.
    final legacyProvider = provider.runtimeType != CachedNetworkImageProvider;
    if (legacyProvider) {
      // Duck-typing for ExtendedFileImageProvider (or any provider exposing a File)
      try {
        final dynamic dynProvider = provider;
        final dynamic candidateFile = dynProvider.file;
        if (candidateFile is File) {
          _resolvedFilePath = candidateFile.path;
          await _initImage();
          return;
        }
      } catch (_) {}

      // 2. Fast path: Memory-based providers (MemoryImage, ExtendedMemoryImageProvider, etc.)
      try {
        final dynamic dynProvider = provider;
        final dynamic candidateBytes = dynProvider.bytes;
        if (candidateBytes is Uint8List) {
          final bytes = candidateBytes;
          final cacheKey = provider.hashCode.abs();
          final tempFile = await cacheImageBytesToTempFile(
            tempDir: await getTemporaryDirectory(),
            baseName: 'ssiv_cache_$cacheKey',
            extension: detectImageExtension(bytes),
            bytesProvider: () => bytes,
          );
          if (!isCurrentSource()) return;
          _resolvedFilePath = tempFile.path;
          await _initImage();
          return;
        }
      } catch (_) {}
    }

    // 3. The app's network pages: the file the cache manager downloaded,
    // as it came. Read straight from disk, a page shown before comes back
    // at once — the stream path below decodes the whole page and writes a
    // PNG copy of it before a single tile can be drawn.
    if (provider is CachedNetworkImageProvider) {
      final path = await _cachedNetworkFile(provider, isCurrentSource);
      if (!isCurrentSource()) return;
      if (path != null) {
        _resolvedFilePath = path;
        await _initImage();
        return;
      }
    }

    // 3b. Fast path: Network/Cached-based providers (CustomExtendedNetworkImageProvider)
    String? networkUrl;
    String? cacheFolderName;
    if (legacyProvider) {
      try {
        final dynamic dynProvider = provider;
        final dynamic candidateUrl = dynProvider.url;
        final dynamic candidateCacheFolderName =
            dynProvider.imageCacheFolderName;
        if (candidateUrl is String) networkUrl = candidateUrl;
        if (candidateCacheFolderName is String) {
          cacheFolderName = candidateCacheFolderName;
        }
      } catch (_) {}
    }

    if (networkUrl != null) {
      final cachedFile = await _findCachedFile(networkUrl, cacheFolderName);
      if (!isCurrentSource()) return;
      if (cachedFile != null) {
        _resolvedFilePath = cachedFile.path;
        await _initImage();
        return;
      }
    }

    // 4. General path: resolution via ImageStream
    if (!isCurrentSource()) return;
    final completer = Completer<ImageInfo>();

    final stream = provider.resolve(ImageConfiguration.empty);
    _activeImageStream = stream;

    final listener = ImageStreamListener(
      (ImageInfo info, bool _) {
        if (!completer.isCompleted) {
          completer.complete(info);
        } else {
          info.dispose();
        }
      },
      onError: (Object e, StackTrace? st) {
        if (!completer.isCompleted) {
          completer.completeError(e, st ?? StackTrace.empty);
        }
      },
      onChunk: (ImageChunkEvent chunk) {
        if (isCurrentSource()) {
          _queueProgress(chunk.cumulativeBytesLoaded, chunk.expectedTotalBytes);
        }
      },
    );

    _activeImageStreamListener = listener;
    stream.addListener(listener);

    ImageInfo? ownedFrame;
    try {
      final frame = await completer.future;
      ownedFrame = frame;
      final loadedImage = frame.image;
      if (!isCurrentSource()) return;
      _cancelImageStream();

      // If it was a network provider, it probably wrote the image to disk during loading.
      // We re-check the cache before doing the heavy re-encoding fallback.
      if (networkUrl != null) {
        final cachedFile = await _findCachedFile(networkUrl, cacheFolderName);
        if (!isCurrentSource()) return;
        if (cachedFile != null) {
          // The disk file can now supply the decoder; the fallback stream
          // clone does not need to overlap the native decode.
          frame.dispose();
          ownedFrame = null;
          _resolvedFilePath = cachedFile.path;
          await _initImage();
          return;
        }
      }

      // Fallback: Encode the image to PNG to save it to disk
      final cacheKey = provider.hashCode.abs();
      final tempFile = await cacheImageBytesToTempFile(
        tempDir: await getTemporaryDirectory(),
        baseName: 'ssiv_cache_$cacheKey',
        extension: '.png', // we control the encode below, so this is exact
        bytesProvider: () async {
          final byteData = await loadedImage.toByteData(
            format: ui.ImageByteFormat.png,
          );
          if (byteData == null) {
            throw Exception('Failed to convert image to PNG bytes');
          }
          return byteData.buffer.asUint8List();
        },
      );

      if (!isCurrentSource()) return;
      frame.dispose();
      ownedFrame = null;
      _resolvedFilePath = tempFile.path;
      await _initImage();
    } catch (e, st) {
      if (!isCurrentSource()) return;
      if (kDebugMode) {
        debugPrint('SubsamplingScaleImageView: Failed to load image: $e\n$st');
      }
      _cancelImageStream();
      setState(() => _loadState = LoadState.failed);
      _updateDecoderCacheRetention();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (isCurrentSource()) widget.onError?.call(e.toString());
      });
    } finally {
      // The first listener clone outlives the subscription during PNG
      // encoding. Release it on every exit, even if disk IO failed.
      ownedFrame?.dispose();
    }
  }

  /// Where each network page's file was found, so a page opened again —
  /// after a mode change, a resize, a new chapter and back — skips even the
  /// cache lookup.
  static final Map<String, String> _networkFiles = <String, String>{};
  static final _defaultNetworkFileKeys = <String>{};
  static const _defaultNetworkFileLimit = 512;

  String _rememberNetworkFile(
    String key,
    String path, {
    required bool bounded,
  }) {
    _networkFiles[key] = path;
    _defaultNetworkFileKeys.remove(key);
    if (bounded) {
      _defaultNetworkFileKeys.add(key);
      if (_defaultNetworkFileKeys.length > _defaultNetworkFileLimit) {
        final oldest = _defaultNetworkFileKeys.first;
        _defaultNetworkFileKeys.remove(oldest);
        _networkFiles.remove(oldest);
      }
    }
    return path;
  }

  // Split views can ask for the same uncached-on-this-view path before
  // either lookup returns. Share only that manager's exact pending lookup,
  // not progress streams, downloads, or any view's source ownership.
  static final _pendingNetworkFileLookups =
      Map<BaseCacheManager, Map<String, Future<FileInfo?>>>.identity();

  static Future<FileInfo?> _lookupNetworkFile(
    BaseCacheManager manager,
    String key,
  ) {
    final byKey = _pendingNetworkFileLookups.putIfAbsent(manager, () => {});
    final pending = byKey[key];
    if (pending != null) return pending;
    final complete = Completer<FileInfo?>();
    final shared = complete.future;
    byKey[key] = shared;
    unawaited(() async {
      try {
        complete.complete(await manager.getFileFromCache(key));
      } catch (error, stack) {
        complete.completeError(error, stack);
      } finally {
        if (identical(byKey[key], shared)) {
          byKey.remove(key);
          if (byKey.isEmpty &&
              identical(_pendingNetworkFileLookups[manager], byKey)) {
            _pendingNetworkFileLookups.remove(manager);
          }
        }
      }
    }());
    return shared;
  }

  /// The downloaded file for [provider], fetched into the cache first when
  /// it is not there yet, or null if it cannot be had.
  Future<String?> _cachedNetworkFile(
    CachedNetworkImageProvider provider,
    bool Function() isCurrentSource,
  ) async {
    final key = provider.cacheKey ?? provider.url;
    final standardProvider = provider.runtimeType == CachedNetworkImageProvider;
    final known = _networkFiles[key];
    if (known != null && File(known).existsSync()) {
      // Only the default cache promises a persisted lookup on eviction.
      // Keep externally supplied managers' previous path behavior.
      if (_defaultNetworkFileKeys.remove(key) &&
          standardProvider &&
          provider.cacheManager == null) {
        _defaultNetworkFileKeys.add(key);
      }
      return known;
    }
    final suppliedManager = provider.cacheManager;
    final bounded = standardProvider && suppliedManager == null;
    final manager = suppliedManager ?? DefaultCacheManager();
    try {
      final cached = await _lookupNetworkFile(manager, key);
      if (!isCurrentSource()) return null;
      if (cached != null && cached.file.existsSync()) {
        return _rememberNetworkFile(key, cached.file.path, bounded: bounded);
      }
      await for (final response in manager.getFileStream(
        provider.url,
        key: key,
        headers: provider.headers,
        withProgress: true,
      )) {
        if (!isCurrentSource()) return null;
        if (response is DownloadProgress) {
          _queueProgress(response.downloaded, response.totalSize);
        } else if (response is FileInfo) {
          return _rememberNetworkFile(
            key,
            response.file.path,
            bounded: bounded,
          );
        }
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('SubsamplingScaleImageView: cache manager failed: $e');
      }
    }
    return null;
  }

  SubsamplingImageState _makeImageState() => SubsamplingImageState(
    loadState: _loadState,
    loadingProgress: _loadingProgress,
    reLoadCallback: () => _loadFromProvider(evictCache: true),
  );

  // ── Internal Controller ───────────────────────────────────────────────────────

  void _reset() {
    if (!mounted || !_isInitialized) return;
    setState(_setupInitialViewState);
  }

  void _setScaleAndTranslation(double scale, ui.Offset translation) {
    if (!mounted || !_isInitialized) return;
    setState(() {
      _scale = _clampScale(scale);
      _vTranslate = _clampTranslate(translation, _scale);
    });
    _notifyStateChanged();
    _refreshTiles(load: true);
  }

  void _setScaleAndCenter(double scale, ui.Offset sCenter) {
    if (!mounted || !_isInitialized) return;
    final clampedScale = _clampScale(scale);
    final targetTranslate = _translationForScaleAndCenter(
      clampedScale,
      sCenter,
    );
    setState(() {
      _scale = clampedScale;
      _vTranslate = targetTranslate;
    });
    _notifyStateChanged();
    _refreshTiles(load: true);
  }

  ui.Offset _translationForScaleAndCenter(
    double targetScale,
    ui.Offset sCenter,
  ) {
    final transformer = CoordinateTransformer(
      scale: targetScale,
      vTranslate: ui.Offset.zero,
      rotation: widget.rotation,
      sWidth: _sWidth,
      sHeight: _sHeight,
    );
    final vPoint = transformer.sCoordToVCoord(sCenter);
    return _clampTranslate(
      ui.Offset(
        _viewSize.width / 2 - vPoint.dx,
        _viewSize.height / 2 - vPoint.dy,
      ),
      targetScale,
    );
  }

  void _animateScaleAndCenter(
    double targetScale,
    ui.Offset sCenter,
    Duration duration,
  ) {
    if (!mounted || !_isInitialized) return;
    final clampedScale = _clampScale(targetScale);
    final targetTranslate = _translationForScaleAndCenter(
      clampedScale,
      sCenter,
    );
    _startAnimation(
      _scale,
      clampedScale,
      _vTranslate,
      targetTranslate,
      duration,
    );
  }

  void _animateScaleAndTranslation(
    double targetScale,
    ui.Offset targetTranslate,
    Duration duration,
  ) {
    if (!mounted || !_isInitialized) return;
    final clampedScale = _clampScale(targetScale);
    _startAnimation(
      _scale,
      clampedScale,
      _vTranslate,
      _clampTranslate(targetTranslate, clampedScale),
      duration,
    );
  }

  void _startAnimation(
    double fromScale,
    double toScale,
    ui.Offset fromTranslate,
    ui.Offset toTranslate,
    Duration duration, {
    Curve curve = Curves.easeOutCubic,
  }) {
    final animation = _animation;
    // No reverse curve is used. Share one transformed progress value and
    // avoid CurvedAnimation status listeners accumulating across gestures.
    final progress = animation.drive(CurveTween(curve: curve));
    _scaleAnimation = Tween<double>(
      begin: fromScale,
      end: toScale,
    ).animate(progress);
    _translateAnimation = Tween<ui.Offset>(
      begin: fromTranslate,
      end: toTranslate,
    ).animate(progress);
    animation.duration = duration;
    animation.reset();
    animation.forward();
  }

  // ── State Callbacks ────────────────────────────────────────────────────────

  void _notifyStateChanged() {
    if (!mounted) return;
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    widget.controller?.notifyListeners();
    if (widget.onScaleChanged != null && _scale != _lastNotifiedScale) {
      _lastNotifiedScale = _scale;
      widget.onScaleChanged!(_scale);
    }
    if (widget.onCenterChanged != null) {
      final transformer = CoordinateTransformer(
        scale: _scale,
        vTranslate: _vTranslate,
        rotation: widget.rotation,
        sWidth: _sWidth,
        sHeight: _sHeight,
      );
      final currentCenter = transformer.vCoordToSCoord(
        ui.Offset(_viewSize.width / 2, _viewSize.height / 2),
      );
      if (currentCenter != _lastNotifiedCenter) {
        _lastNotifiedCenter = currentCenter;
        widget.onCenterChanged!(currentCenter);
      }
    }
  }

  // ── Initialization ──────────────────────────────────────────────────────────

  Future<String?> _legacyIosAvifPng(String path) async {
    if (!Platform.isIOS) return null;

    final source = File(path);
    final reader = await source.open();
    late final Uint8List header;
    try {
      header = await reader.read(256);
    } finally {
      await reader.close();
    }
    if (!isAvifImage(header)) return null;

    final stat = await source.stat();
    final key = _md5Hash(
      '$path:${stat.size}:${stat.modified.millisecondsSinceEpoch}',
    );
    // Decoding is deferred into bytesProvider so it only runs on a cache miss
    final target = await cacheImageBytesToTempFile(
      tempDir: await getTemporaryDirectory(),
      baseName: 'ssiv_avif_$key',
      extension: '.png', // decodeAvifToPng always returns PNG bytes
      bytesProvider: () async => decodeAvifToPng(await source.readAsBytes()),
    );
    return target.path;
  }

  Future<void> _initImage() async {
    final originalPath = _resolvedFilePath;
    if (originalPath == null) return;
    var path = originalPath;
    final cropBorders = widget.cropBorders;
    final generation = _sourceGeneration;
    bool isCurrentSource() =>
        mounted &&
        _sourceGeneration == generation &&
        _resolvedFilePath == path &&
        widget.cropBorders == cropBorders;

    var outSize = await ffiImageDecoder.getImageDimensionsAsync(
      path,
      cropBorders: cropBorders,
    );

    if (!isCurrentSource()) return;

    if (outSize == null || outSize[0] == 0 || outSize[1] == 0) {
      try {
        final convertedPath = await _legacyIosAvifPng(path);
        if (!isCurrentSource()) return;
        if (convertedPath != null) {
          path = convertedPath;
          _resolvedFilePath = path;
          outSize = await ffiImageDecoder.getImageDimensionsAsync(
            path,
            cropBorders: cropBorders,
          );
        }
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint(
            'SubsamplingScaleImageView: Failed to decode AVIF: $e\n$st',
          );
        }
      }
    }

    if (!isCurrentSource()) return;

    if (outSize == null || outSize[0] == 0 || outSize[1] == 0) {
      final msg = 'Failed to analyze image: $path';
      if (kDebugMode) {
        debugPrint('SubsamplingScaleImageView: $msg');
      }
      if (mounted) {
        setState(() => _loadState = LoadState.failed);
        _updateDecoderCacheRetention();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (isCurrentSource()) widget.onError?.call(msg);
        });
      }
      return;
    }

    _sourceWidth = outSize[0];
    _sourceHeight = outSize[1];
    _sWidth = widget.srcRect?.width.toInt() ?? _sourceWidth;
    _sHeight = widget.srcRect?.height.toInt() ?? _sourceHeight;

    if (mounted && _viewSize.width > 0 && _viewSize.height > 0) {
      _setupInitialViewState();
    }
  }

  void _ensureTileGrid() {
    final sourceRect = widget.srcRect;
    if (_tilingEngine.tileMap.isNotEmpty && _tileSourceRect == sourceRect) {
      return;
    }
    if (_tilingEngine.tileMap.isNotEmpty) {
      _tilingEngine.dispose();
      _tilingEngine = TilingEngine();
    }
    _singleGridNeedsLoad = true;
    _tileSourceRect = sourceRect;
    _sWidth = sourceRect?.width.toInt() ?? _sourceWidth;
    _sHeight = sourceRect?.height.toInt() ?? _sourceHeight;
    // A settled distant row still reports geometry, but it does not need
    // tile descriptors until its owner brings it back into the warm window.
    if (!widget.retainDecodedTiles && _loadState == LoadState.completed) return;
    _tilingEngine.initialiseTileMap(
      sWidth: _sWidth,
      sHeight: _sHeight,
      maxTileWidth: 4096.0,
      maxTileHeight: 4096.0,
      baseSampleSize: 1,
      viewWidth: _viewSize.width,
      viewHeight: _viewSize.height,
    );
  }

  void _setupInitialViewState() {
    // Tiles describe raw pixels; rotation, viewport size, and fit change
    // only the painter's transform. Keep both decoded and in-flight tiles.
    _ensureTileGrid();

    final swapsAxes = _swapsSourceAxes;
    final effWidth = (swapsAxes ? _sHeight : _sWidth).toDouble();
    final effHeight = (swapsAxes ? _sWidth : _sHeight).toDouble();

    _scale = _calcMinScaleForType(effWidth, effHeight);

    final double tx = (_viewSize.width - (effWidth * _scale)) / 2;
    final double ty = (_viewSize.height - (effHeight * _scale)) / 2;
    _vTranslate = ui.Offset(tx, ty);

    _isInitialized = true;
    _refreshTiles(load: true);
  }

  // ── Scale and Type Calculations ────────────────────────────────────────────

  ScaleType get _effectiveScaleType {
    if (widget.fit != null) {
      switch (widget.fit!) {
        case BoxFit.contain:
          return ScaleType.centerInside;
        case BoxFit.cover:
          return ScaleType.centerCrop;
        case BoxFit.fitWidth:
          return ScaleType.fitWidth;
        case BoxFit.fitHeight:
          return ScaleType.fitHeight;
        case BoxFit.none:
          return ScaleType.originalSize;
        case BoxFit.fill:
          return ScaleType.centerCrop;
        case BoxFit.scaleDown:
          return ScaleType.centerInside;
      }
    }
    return widget.minimumScaleType;
  }

  double _calcMinScaleForType(double effWidth, double effHeight) {
    final double scaleX = _viewSize.width / effWidth;
    final double scaleY = _viewSize.height / effHeight;

    switch (_effectiveScaleType) {
      case ScaleType.centerInside:
        return min(scaleX, scaleY);
      case ScaleType.centerCrop:
        return max(scaleX, scaleY);
      case ScaleType.fitWidth:
        return scaleX;
      case ScaleType.fitHeight:
        return scaleY;
      case ScaleType.originalSize:
        return 1.0;
      case ScaleType.smartFit:
        return effHeight > effWidth ? scaleX : scaleY;
      case ScaleType.custom:
        return widget.minScale ?? min(scaleX, scaleY);
    }
  }

  bool get _swapsSourceAxes => widget.rotation == 90 || widget.rotation == 270;

  double _getMinScale() {
    final swapsAxes = _swapsSourceAxes;
    return _calcMinScaleForType(
      (swapsAxes ? _sHeight : _sWidth).toDouble(),
      (swapsAxes ? _sWidth : _sHeight).toDouble(),
    );
  }

  double _clampScale(double scale) {
    final minimum = _getMinScale();
    return max(minimum, min(widget.maxScale ?? minimum * 8.0, scale));
  }

  // ── Pan clamping ─────────────────────────────────────────────────────────────

  ui.Offset _clampTranslate(ui.Offset translate, double scale) {
    final swapsAxes = _swapsSourceAxes;
    final double imageWidth = (swapsAxes ? _sHeight : _sWidth) * scale;
    final double imageHeight = (swapsAxes ? _sWidth : _sHeight) * scale;

    double tx = translate.dx;
    double ty = translate.dy;

    switch (widget.panLimit) {
      case PanLimit.inside:
        if (imageWidth <= _viewSize.width) {
          tx = (_viewSize.width - imageWidth) / 2;
        } else {
          tx = max(_viewSize.width - imageWidth, min(0.0, tx));
        }
        if (imageHeight <= _viewSize.height) {
          ty = (_viewSize.height - imageHeight) / 2;
        } else {
          ty = max(_viewSize.height - imageHeight, min(0.0, ty));
        }
        break;
      case PanLimit.outside:
        break;
      case PanLimit.center:
        tx = max(tx, _viewSize.width / 2 - imageWidth);
        ty = max(ty, _viewSize.height / 2 - imageHeight);
        tx = min(tx, _viewSize.width / 2);
        ty = min(ty, _viewSize.height / 2);
        break;
    }

    return ui.Offset(tx, ty);
  }

  // ── Tile loading ─────────────────────────────────────────────────────────────

  void _releaseDecodedTiles() {
    // Cancel/rescind outstanding results before clearing their Flutter
    // image handles. The render size and source bounds stay mounted.
    _tileRequestsGeneration++;
    _singleGridNeedsLoad = true;
    _tilingEngine.dispose();
    _tilesRevision++;
  }

  void _refreshTiles({required bool load}) {
    if (!_isInitialized ||
        _resolvedFilePath == null ||
        (!widget.retainDecodedTiles && _loadState == LoadState.completed)) {
      return;
    }

    if (_tilingEngine.tileMap.isEmpty) {
      if (!load) return;
      _ensureTileGrid();
    }
    final baseSampleSize = _tilingEngine.fullImageSampleSize;
    // Every tile of the single-resolution reader grid is visible and
    // admitted in one pass. Each completion can repaint without rescanning
    // the same loaded/in-flight tiles; only a failure re-arms the load pass.
    if (baseSampleSize == 1) {
      if (!load || !_singleGridNeedsLoad) return;
      _singleGridNeedsLoad = false;
    }
    final targetSampleSize = baseSampleSize == 1 ? 1 : _calculateSampleSize();

    _tilingEngine.refreshRequiredTiles(
      scale: _scale,
      vTranslate: _vTranslate,
      viewSize: _viewSize,
      rotation: widget.rotation,
      sWidth: _sWidth,
      sHeight: _sHeight,
      targetSampleSize: targetSampleSize,
      loadTileCallback: load ? _dispatchTile : null,
    );
  }

  int _calculateSampleSize() {
    final transformer = CoordinateTransformer(
      scale: _scale,
      vTranslate: _vTranslate,
      rotation: widget.rotation,
      sWidth: _sWidth,
      sHeight: _sHeight,
    );

    final effWidth = transformer.effectiveSWidth;
    final double reqWidth = effWidth * _scale * widget.parentScale;

    int sample = 1;
    if (effWidth > reqWidth) {
      sample = (effWidth / reqWidth).round();
      int power = 1;
      while (power * 2 < sample) {
        power *= 2;
      }
      sample = power;
    }
    return min(sample, _tilingEngine.fullImageSampleSize);
  }

  void _loadTile(Tile tile) {
    if (_resolvedFilePath == null) return;
    tile.loading = true;
    final engine = _tilingEngine;
    final requestsGeneration = _tileRequestsGeneration;
    bool currentGrid() =>
        mounted &&
        identical(_tilingEngine, engine) &&
        _tileRequestsGeneration == requestsGeneration;

    // TilingEngine partitions the unrotated file/region. The painter rotates
    // those tiles as it draws; inverse-rotating again here can request pixels
    // outside a non-square file and leave the rotated page blank.
    final sourceRect = _tileSourceRect;
    final fileRect = sourceRect == null
        ? tile.sRect
        : tile.sRect.translate(sourceRect.left, sourceRect.top);

    final params = DecodeParams(
      filePath: _resolvedFilePath!,
      left: fileRect.left.toInt(),
      top: fileRect.top.toInt(),
      right: fileRect.right.toInt(),
      bottom: fileRect.bottom.toInt(),
      sampleSize: tile.sampleSize,
      cropBorders: widget.cropBorders,
    );
    unawaited(() async {
      final result = await ffiImageDecoder.decodeRegionAsync(
        params,
        cancelToken: tile,
      );
      if (!currentGrid()) {
        result?.dispose();
        return;
      }
      if (result?.pointerAddress == null) {
        tile.loading = false;
        _singleGridNeedsLoad = true;
        final message = result?.error;
        if (message != null && message != 'Cancelled') {
          if (kDebugMode) {
            debugPrint(
              'SubsamplingScaleImageView: Tile decoding failed: $message',
            );
          }
          widget.onTileError?.call(message);
        }
        return;
      }
      final ui.Image image;
      try {
        image = await result!.consumeImage();
      } catch (error) {
        if (!currentGrid()) return;
        tile.loading = false;
        _singleGridNeedsLoad = true;
        widget.onTileError?.call(error.toString());
        return;
      }
      if (!currentGrid()) {
        image.dispose();
        return;
      }
      tile.image = image;
      tile.loading = false;
      _tilesRevision++;
      if (_loadState != LoadState.completed) {
        _loadState = LoadState.completed;
        _notifyStateChanged();
        widget.onReady?.call();
        widget.onImageLoaded?.call(_sWidth, _sHeight);
        // Even a cold row must finish its initial layout/admission. Only
        // discard its decoded pixels after the dimensions were reported.
        if (!widget.retainDecodedTiles) _releaseDecodedTiles();
        _updateDecoderCacheRetention();
      }
      _scheduleBatchRebuild();
    }());
  }

  // ── Batch Rebuild ──────────────────────────────────────────────────────────

  /// Coalesces multiple tile-completion setState calls into a single rebuild
  /// per microtask frame. Prevents cascading rebuilds when several tiles
  /// finish decoding within the same event loop iteration.
  void _scheduleBatchRebuild() {
    if (!_rebuildScheduled) {
      _rebuildScheduled = true;
      Future.microtask(() {
        if (!mounted) return;
        _rebuildScheduled = false;
        setState(() {});
        _refreshTiles(load: true);
      });
    }
  }

  // ── Gesture handlers ─────────────────────────────────────────────────────────

  void _handleScaleStart(ScaleStartDetails details) {
    final animation = _animationController;
    if (animation != null && animation.isAnimating) animation.stop();
    _scaleStart = _scale;
    _vTranslateStart = _vTranslate;
    _focalPointStart = details.localFocalPoint;
    _lastGlobalFocalPoint = details.focalPoint;
    _isQuickScaling = false;
    _quickScaleLastDistance = -1;
    _quickScaleSCenter = null;
  }

  void _handleScaleUpdate(ScaleUpdateDetails details) {
    if (!_isInitialized) return;

    final ui.Offset currentGlobalFocal = details.focalPoint;
    final ui.Offset globalDelta = currentGlobalFocal - _lastGlobalFocalPoint;
    _lastGlobalFocalPoint = currentGlobalFocal;

    double newScale = _scale;
    ui.Offset newTranslate = _vTranslate;

    if (widget.zoomEnabled && details.scale != 1.0) {
      _isQuickScaling = false;
      newScale = _clampScale(_scaleStart * details.scale);
    } else if (widget.quickScaleEnabled && _isQuickScaling) {
      final double dy = details.localFocalPoint.dy;
      final double dist = (dy - _focalPointStart.dy).abs() * 2 + 20;

      if (_quickScaleLastDistance < 0) _quickScaleLastDistance = dist;
      final bool isUpwards = dy < _quickScaleLastY;
      _quickScaleLastY = dy;

      final double spanDiff =
          (1 - (dist / _quickScaleLastDistance)).abs() * 0.5;
      if (spanDiff > 0.03) {
        final double multiplier = isUpwards ? (1 + spanDiff) : (1 - spanDiff);
        newScale = _clampScale(_scale * multiplier);
        if (_quickScaleSCenter != null) {
          newTranslate = _translationForScaleAndCenter(
            newScale,
            _quickScaleSCenter!,
          );
        }
      }
      _quickScaleLastDistance = dist;
    }

    if (widget.panEnabled && !_isQuickScaling) {
      if (details.pointerCount == 1) {
        // 1-finger panning / page scrolling using global coordinates delta
        final proposedTranslate = _vTranslate + globalDelta;
        final clampedTranslate = _clampTranslate(proposedTranslate, newScale);

        if (widget.pageController != null &&
            widget.pageController!.hasClients &&
            _scale <= _getMinScale() * 1.01) {
          final double excessX = proposedTranslate.dx - clampedTranslate.dx;
          if (excessX != 0) {
            final pos = widget.pageController!.position;
            pos.jumpTo(
              (pos.pixels - excessX).clamp(
                pos.minScrollExtent,
                pos.maxScrollExtent,
              ),
            );
          }
        }
        newTranslate = clampedTranslate;
      } else if (details.pointerCount > 1) {
        // Multi-finger pinch-to-zoom using standard local focal anchor
        final ui.Offset focalPoint = details.localFocalPoint;
        final ui.Offset relativeFocal = focalPoint - _vTranslateStart;
        newTranslate = focalPoint - relativeFocal * (newScale / _scaleStart);
        newTranslate = _clampTranslate(newTranslate, newScale);
      }
    }

    setState(() {
      _scale = newScale;
      _vTranslate = newTranslate;
    });
    _notifyStateChanged();
    _refreshTiles(load: false);
  }

  void _handleScaleEnd(ScaleEndDetails details) {
    if (widget.panEnabled && _isInitialized && !_isQuickScaling) {
      final velocity = details.velocity.pixelsPerSecond;
      if (velocity.distance > 400) {
        final targetTranslate = _clampTranslate(
          _vTranslate + velocity * 0.2,
          _scale,
        );
        if ((targetTranslate - _vTranslate).distance > 10) {
          _startAnimation(
            _scale,
            _scale,
            _vTranslate,
            targetTranslate,
            const Duration(seconds: 1),
          );
        }
      }
    }
    _isQuickScaling = false;
    _refreshTiles(load: true);

    // Coordinate PageController snapping
    if (widget.pageController != null &&
        widget.pageController!.hasClients &&
        _scale <= _getMinScale() * 1.01) {
      final double currentPageValue = widget.pageController!.page ?? 0.0;
      final int targetPage = currentPageValue.round();
      widget.pageController!.animateToPage(
        targetPage,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _handleDoubleTapDown(TapDownDetails details) {
    if (!_isInitialized) return;

    final double minScale = _getMinScale();
    final double dtScale = widget.doubleTapZoomScale ?? (minScale * 2.5);
    final double clampedDtScale = min(
      widget.maxScale ?? minScale * 8.0,
      dtScale,
    );
    final double targetScale = (_scale > minScale * 1.5)
        ? minScale
        : clampedDtScale;

    if (widget.quickScaleEnabled) {
      _isQuickScaling = true;
      _quickScaleLastY = details.localPosition.dy;
      _quickScaleLastDistance = -1;
      final transformer = CoordinateTransformer(
        scale: _scale,
        vTranslate: _vTranslate,
        rotation: widget.rotation,
        sWidth: _sWidth,
        sHeight: _sHeight,
      );
      _quickScaleSCenter = transformer.vCoordToSCoord(details.localPosition);
    }

    final ui.Offset tapPosition = details.localPosition;
    final ui.Offset relativeTap = tapPosition - _vTranslate;
    final ui.Offset targetTranslate = _clampTranslate(
      tapPosition - relativeTap * (targetScale / _scale),
      targetScale,
    );

    final animation = _animation;
    final progress = animation.drive(CurveTween(curve: Curves.easeInOutCubic));
    _scaleAnimation = Tween<double>(
      begin: _scale,
      end: targetScale,
    ).animate(progress);
    _translateAnimation = Tween<ui.Offset>(
      begin: _vTranslate,
      end: targetTranslate,
    ).animate(progress);
    animation.duration = widget.doubleTapZoomDuration;
    animation.forward(from: 0.0);
  }

  // ── Build ────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final double screenWidth =
            MediaQuery.maybeOf(context)?.size.width ?? 300.0;
        final double screenHeight =
            MediaQuery.maybeOf(context)?.size.height ?? 300.0;

        final double newHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : (_sHeight > 0 && _sWidth > 0 && constraints.maxWidth.isFinite)
            ? (constraints.maxWidth * _sHeight / _sWidth)
            : (constraints.minHeight > 0
                  ? constraints.minHeight
                  : screenHeight);

        final double newWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : (_sHeight > 0 && _sWidth > 0 && newHeight.isFinite)
            ? (newHeight * _sWidth / _sHeight)
            : (constraints.minWidth > 0 ? constraints.minWidth : screenWidth);

        if (_viewSize.width != newWidth || _viewSize.height != newHeight) {
          final bool isFirstLayout = _viewSize == ui.Size.zero;
          _viewSize = ui.Size(newWidth, newHeight);
          if (isFirstLayout) {
            // No debounce for initial layout — start loading immediately
            if (_sourceWidth > 0 && _sourceHeight > 0) {
              _setupInitialViewState();
            }
          } else {
            _resizeTimer?.cancel();
            _resizeTimer = Timer(const Duration(milliseconds: 150), () {
              if (!mounted) return;
              // While an alternate file is still resolving, the old page
              // dimensions remain useful for layout only, not for decoding.
              if (_sourceWidth > 0 && _sourceHeight > 0) {
                setState(_setupInitialViewState);
              }
            });
          }
        }

        // Displays custom state widget if image is not ready
        if (_loadState != LoadState.completed || !_isInitialized) {
          final stateWidget = widget.loadStateChanged?.call(_makeImageState());
          if (stateWidget != null) return stateWidget;

          // Default UI
          return switch (_loadState) {
            LoadState.loading => Center(
              child: _loadingProgress?.expectedTotalBytes != null
                  ? CircularProgressIndicator(
                      value:
                          _loadingProgress!.cumulativeBytesLoaded /
                          _loadingProgress!.expectedTotalBytes!,
                    )
                  : const CircularProgressIndicator(),
            ),
            LoadState.failed => Center(
              child: GestureDetector(
                onTap: () => _loadFromProvider(evictCache: true),
                child: const Icon(
                  Icons.broken_image_outlined,
                  color: Colors.grey,
                  size: 48,
                ),
              ),
            ),
            LoadState.completed => const SizedBox.shrink(),
          };
        }

        final content = ClipRect(
          child: SubsamplingImageRenderWidget(
            tilingEngine: _tilingEngine,
            tilesRevision: _tilesRevision,
            scale: _scale,
            vTranslate: _vTranslate,
            rotation: widget.rotation,
            sWidth: _sWidth,
            sHeight: _sHeight,
            showDebug: widget.showDebug,
            color: widget.color,
            colorBlendMode: widget.colorBlendMode,
            filterQuality: widget.filterQuality,
            preferredSize: _viewSize,
            clipToViewport: true,
          ),
        );
        // The manga reader owns gestures on both the paged and strip
        // layouts. Avoid mounting an empty recognizer around each page.
        if (!widget.zoomEnabled && !widget.panEnabled) return content;
        return GestureDetector(
          onScaleStart: _handleScaleStart,
          onScaleUpdate: _handleScaleUpdate,
          onScaleEnd: _handleScaleEnd,
          onDoubleTapDown: widget.zoomEnabled ? _handleDoubleTapDown : null,
          child: content,
        );
      },
    );
  }
}
