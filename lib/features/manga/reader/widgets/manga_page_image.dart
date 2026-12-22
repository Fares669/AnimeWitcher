import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';

import '../../../../core/utils/localized_text.dart';

import 'package:flutter/material.dart';

import '../../../../core/domain/entity/manga.dart';
import '../../../../core/utils/manga_image_request_headers.dart';
import '../manga_reader_settings.dart';
import 'manga_reader_page_loading.dart';
import '../subsampling/manga_min_subsampling_image.dart';
import '../subsampling/subsampling_scale_image_view.dart';

typedef MangaPageBuilder = Widget Function(
  BuildContext context,
  MangaPage page,
);

enum MangaPageImageTier { pagedSubsampling, continuousSubsampling, animated }

@visibleForTesting
MangaPageImageTier mangaPageImageTier({
  required MangaPage page,
  required bool expand,
}) {
  if (_isAnimatedMangaPage(page.imageUrl, Uri.tryParse(page.imageUrl))) {
    return MangaPageImageTier.animated;
  }
  return expand
      ? MangaPageImageTier.pagedSubsampling
      : MangaPageImageTier.continuousSubsampling;
}

@visibleForTesting
ScaleType mangaReaderMinimumScaleType(MangaReaderScaleType scaleType) =>
    switch (scaleType) {
      MangaReaderScaleType.fitScreen => ScaleType.centerInside,
      MangaReaderScaleType.stretch => ScaleType.centerCrop,
      MangaReaderScaleType.fitWidth => ScaleType.fitWidth,
      MangaReaderScaleType.fitHeight => ScaleType.fitHeight,
      MangaReaderScaleType.originalSize => ScaleType.originalSize,
      MangaReaderScaleType.smartFit => ScaleType.smartFit,
    };

bool _isAnimatedMangaPage(String url, Uri? uri) =>
    (uri?.path ?? url).toLowerCase().endsWith('.gif');

File? _mangaPageFile(Uri? uri) =>
    uri != null && uri.scheme == 'file' ? File.fromUri(uri) : null;

ImageProvider<Object> mangaPageImageProvider(MangaPage page) =>
    _providerForMangaPage(page, _mangaPageFile(Uri.tryParse(page.imageUrl)));

ImageProvider<Object> _providerForMangaPage(MangaPage page, File? file) {
  return file != null
      ? FileImage(file)
      : CachedNetworkImageProvider(
          page.imageUrl,
          headers: mangaImageRequestHeaders(page.headers),
          cacheKey: mangaImageCacheKey(page.imageUrl, page.headers),
        );
}

/// Queries the current base tiles of mounted, local paged images only.
/// Does not retain images, acquire decoders, or listen for tile updates.
class MangaReadyPages {
  final _views = Map<MangaPage, SubsamplingScaleImageViewController>.identity();

  bool contains(MangaPage page) => _views[page]?.hasBaseLayer ?? false;
}

class MangaPageImage extends StatefulWidget {
  const MangaPageImage({
    super.key,
    required this.page,
    this.fit,
    this.expand = false,
    this.settings = const MangaReaderSettings(),
    this.onImageSize,
    this.onLoadSettled,
    this.readyPages,
    this.sourceRect,
    this.retainDecodedTiles = true,
    this.suspendDistantLocalGif = false,
  });

  final MangaPage page;
  final BoxFit? fit;
  final bool expand;
  final MangaReaderSettings settings;
  final ValueChanged<Size>? onImageSize;
  final VoidCallback? onLoadSettled;
  final MangaReadyPages? readyPages;
  final Rect? sourceRect;
  final bool retainDecodedTiles;

  /// A strip can keep the measured extent without pinning a distant GIF.
  /// Only local files may be suspended; a remote file may need re-fetching.
  final bool suspendDistantLocalGif;

  @override
  State<MangaPageImage> createState() => _MangaPageImageState();
}

// The reader viewport already keeps neighbouring pages ready. Retaining
// every visited image here also pins its native decoder and decoded tiles.
class _MangaPageImageState extends State<MangaPageImage> {
  ImageStream? _sizeStream;
  ImageStreamListener? _sizeListener;
  int? _activeSizeEpoch;
  Size? _imageSize;
  int _retryEpoch = 0;
  int? _retryInFlight;
  bool _loadSettledNotified = false;
  int? _scheduledSettledEpoch;
  late ImageProvider<Object> _imageProvider;
  File? _localFile;
  late bool _useSubsampling;
  bool _keepLocalGifExtent = false;
  SubsamplingScaleImageViewController? _view;

  void _releaseView(MangaPageImage owner) {
    final view = _view;
    if (view == null) return;
    final views = owner.readyPages!._views;
    if (views[owner.page] == view) views.remove(owner.page);
    view.dispose();
    _view = null;
  }

  @override
  void initState() {
    super.initState();
    _updateSource();
  }

  // A strip — webtoon, the continuous modes — is always as wide as the
  // screen, as in Mihon: the scale types are for pages turned one at a time.
  // Original size in a strip left a narrow page floating in the middle of a
  // band sized for a full-width one, with thousands of pixels of black above.
  BoxFit get _fit =>
      widget.fit ??
      (!widget.expand
          ? BoxFit.fitWidth
          : switch (widget.settings.scaleType) {
              MangaReaderScaleType.fitScreen => BoxFit.contain,
              MangaReaderScaleType.stretch => BoxFit.fill,
              MangaReaderScaleType.fitWidth => BoxFit.fitWidth,
              MangaReaderScaleType.fitHeight => BoxFit.fitHeight,
              MangaReaderScaleType.originalSize => BoxFit.none,
              MangaReaderScaleType.smartFit => BoxFit.contain,
            });

  void _updateSource() {
    _keepLocalGifExtent = false;
    // Props such as zoom and filters may rebuild an unchanged page.
    final page = widget.page;
    final uri = Uri.tryParse(page.imageUrl);
    _localFile = _mangaPageFile(uri);
    _useSubsampling = !_isAnimatedMangaPage(page.imageUrl, uri);
    _imageProvider = _providerForMangaPage(page, _localFile);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _listenForImageSize();
  }

  @override
  void didUpdateWidget(covariant MangaPageImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.page, widget.page) ||
        oldWidget.readyPages != widget.readyPages) {
      _releaseView(oldWidget);
    }
    if (oldWidget.page.imageUrl != widget.page.imageUrl ||
        !mapEquals(oldWidget.page.headers, widget.page.headers)) {
      _updateSource();
      _imageSize = null;
      _loadSettledNotified = false;
      _retryEpoch++;
      _listenForImageSize();
    }
  }

  void _stopListeningForImageSize() {
    final listener = _sizeListener;
    if (listener != null) _sizeStream?.removeListener(listener);
    _sizeStream = null;
    _sizeListener = null;
    _activeSizeEpoch = null;
  }

  void _listenForImageSize() {
    // Local GIFs have a fixed logical canvas. A hidden network page needs
    // its initial layout, but must not keep an extra animation listener
    // alive after that. Once visible, listen again for a refreshed remote
    // file whose dimensions may differ from the cached version.
    final measureOnce =
        !_useSubsampling &&
        (_imageProvider is FileImage || !TickerMode.valuesOf(context).enabled);
    if (_useSubsampling || (measureOnce && _imageSize != null)) {
      _stopListeningForImageSize();
      return;
    }
    // These built-in file/network providers ignore ImageConfiguration when
    // choosing a stream key. On a settled visible GIF, unrelated inherited
    // updates (size, DPR or locale) need not detach and resolve it again.
    // Source replacement and retry each move to a new epoch.
    if (_imageSize != null && _activeSizeEpoch == _retryEpoch) return;
    _stopListeningForImageSize();
    final ImageProvider<Object> provider = _imageProvider;
    final stream = provider.resolve(createLocalImageConfiguration(context));
    late final ImageStreamListener listener;
    listener = ImageStreamListener((info, _) {
      final Size size;
      try {
        final width = info.image.width.toDouble();
        final height = info.image.height.toDouble();
        final previous = _imageSize;
        // An animated codec usually keeps the same canvas for every frame.
        // Keep listening for a replacement codec, but only allocate changed
        // dimensions. The incoming image handle is still disposed every time.
        size =
            previous != null &&
                previous.width == width &&
                previous.height == height
            ? previous
            : Size(width, height);
      } finally {
        // Only dimensions are needed, not this cloned frame handle.
        info.dispose();
      }
      if (measureOnce && identical(_sizeListener, listener)) {
        _stopListeningForImageSize();
      }
      if (!mounted || size == _imageSize) return;
      setState(() => _imageSize = size);
      widget.onImageSize?.call(size);
      _notifyLoadSettled();
    });
    _sizeStream = stream;
    _sizeListener = listener;
    _activeSizeEpoch = _retryEpoch;
    stream.addListener(listener);
  }

  void _notifyLoadSettled() {
    if (_loadSettledNotified) return;
    _loadSettledNotified = true;
    widget.onLoadSettled?.call();
  }

  void _scheduleLoadSettled() {
    final epoch = _retryEpoch;
    if (_loadSettledNotified || _scheduledSettledEpoch == epoch) return;
    _scheduledSettledEpoch = epoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scheduledSettledEpoch == epoch) _scheduledSettledEpoch = null;
      if (mounted && _retryEpoch == epoch) _notifyLoadSettled();
    });
  }

  @override
  void dispose() {
    _releaseView(widget);
    _stopListeningForImageSize();
    super.dispose();
  }

  Future<void> _retry() async {
    final epoch = _retryEpoch;
    if (_retryInFlight == epoch) return;
    _retryInFlight = epoch;
    try {
      if (_localFile == null) {
        final provider = _imageProvider as CachedNetworkImageProvider;
        await CachedNetworkImage.evictFromCache(
          provider.url,
          cacheKey: provider.cacheKey,
        );
      } else if (!_useSubsampling) {
        // A live FileImage stream can still own the failed GIF codec. A
        // new widget key alone would reconnect to that failure; discard the
        // failed cache entry so a repaired local file can decode again.
        await _imageProvider.evict();
      }
      // An old retry must never restart the next page's decode after its
      // source changed during cache eviction.
      if (!mounted || epoch != _retryEpoch) return;
      _stopListeningForImageSize();
      setState(() {
        _imageSize = null;
        _keepLocalGifExtent = false;
        _loadSettledNotified = false;
        _retryEpoch++;
      });
      _listenForImageSize();
    } finally {
      if (_retryInFlight == epoch) _retryInFlight = null;
    }
  }

  Widget _errorView(BuildContext context) {
    _scheduleLoadSettled();
    return SizedBox(
      height: mangaReaderPageLoadingExtent(MediaQuery.sizeOf(context)),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(Icons.broken_image_outlined, size: 42),
            const SizedBox(height: 10),
            FilledButton.tonalIcon(
              onPressed: _retry,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(
                appText(context, english: 'Retry', arabic: 'إعادة المحاولة'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final localFile = _localFile;
    final holdsDormantLocalGif =
        localFile != null &&
        !_useSubsampling &&
        widget.suspendDistantLocalGif &&
        !widget.expand &&
        !widget.retainDecodedTiles &&
        _imageSize != null;
    // Dormant rows already have a stable measured extent and do not read
    // their GIF. Validate the file again before showing it on return.
    if (localFile != null && !holdsDormantLocalGif && !localFile.existsSync()) {
      return _errorView(context);
    }

    final Widget image;
    final useSubsampling = _useSubsampling;
    if (useSubsampling) {
      final imageSize = _imageSize;
      final quarterTurns = imageSize == null
          ? 0
          : mangaReaderRotateQuarterTurns(
              settings: widget.settings,
              imageSize: imageSize,
            );
      void loaded(int width, int height) {
        final size = Size(width.toDouble(), height.toDouble());
        if (!mounted || size == _imageSize) return;
        setState(() => _imageSize = size);
        widget.onImageSize?.call(size);
        _notifyLoadSettled();
      }

      if (widget.expand) {
        final pages = widget.readyPages;
        if (pages != null && localFile != null && _view == null) {
          final view = SubsamplingScaleImageViewController();
          pages._views[widget.page] = view;
          _view = view;
        }
        image = SubsamplingScaleImageView(
          controller: _view,
          key: ValueKey<String>(
            'reader-subsampling-${widget.page.imageUrl}-$_retryEpoch',
          ),
          image: _imageProvider,
          resolvedFilePath: localFile?.path,
          cropBorders: widget.settings.cropBorders,
          minimumScaleType: mangaReaderMinimumScaleType(
            widget.settings.scaleType,
          ),
          rotation: quarterTurns * 90,
          srcRect: widget.sourceRect,
          // MangaZoomablePage owns gestures in the paged reader. Leaving the
          // renderer interactive here creates two competing zoom recognizers.
          panEnabled: false,
          zoomEnabled: false,
          quickScaleEnabled: false,
          onImageLoaded: loaded,
          loadStateChanged: (state) => switch (state.loadState) {
            LoadState.loading => MangaReaderPageLoadingPlaceholder(
              progress: mangaReaderChunkProgress(state.loadingProgress),
            ),
            LoadState.failed => _errorView(context),
            LoadState.completed => null,
          },
        );
      } else {
        image = MangaMinSubsamplingImage(
          image: _imageProvider,
          resolvedFilePath: localFile?.path,
          settings: widget.settings,
          minimumScaleType: ScaleType.fitWidth,
          rotation: quarterTurns * 90,
          sourceRect: widget.sourceRect,
          retainDecodedTiles: localFile == null || widget.retainDecodedTiles,
          onImageLoaded: loaded,
          onLoadSettled: _notifyLoadSettled,
          onRetry: () {
            _retry();
          },
          retryEpoch: _retryEpoch,
        );
      }
    } else if (localFile != null) {
      // The local GIF observer already owns an equal FileImage. Reuse it
      // for display rather than constructing one on every reader rebuild.
      Widget displayGif() => Image(
        image: _imageProvider,
        key: ValueKey<String>(
          'reader-local-${widget.page.imageUrl}-$_retryEpoch',
        ),
        width: double.infinity,
        height: widget.expand ? double.infinity : null,
        fit: _fit,
        errorBuilder: (_, _, _) => _errorView(context),
      );
      final measured = _imageSize;
      if (widget.suspendDistantLocalGif &&
          !widget.expand &&
          measured != null &&
          (_keepLocalGifExtent || !widget.retainDecodedTiles)) {
        // Keep the initial Image mounted when its first dimensions arrive.
        // Only install this spacer on the first actual suspension.
        _keepLocalGifExtent = true;
        // Keep the exact fit-width extent during dormancy and while a cold
        // codec resumes. Removing Image drops its stream listener and frame
        // handle without evicting another consumer's shared Flutter cache.
        image = AspectRatio(
          aspectRatio: measured.width / measured.height,
          child: widget.retainDecodedTiles ? displayGif() : null,
        );
      } else {
        image = displayGif();
      }
    } else {
      final provider = _imageProvider as CachedNetworkImageProvider;
      image = CachedNetworkImage(
        cacheKey: provider.cacheKey,
        key: ValueKey<String>(
          'reader-network-${widget.page.imageUrl}-$_retryEpoch',
        ),
        imageUrl: widget.page.imageUrl,
        // Match the source snapshot already used by the GIF size stream.
        httpHeaders: provider.headers,
        width: double.infinity,
        height: widget.expand ? double.infinity : null,
        fit: _fit,
        progressIndicatorBuilder: (_, _, progress) =>
            MangaReaderPageLoadingPlaceholder(progress: progress.progress),
        errorWidget: (_, _, _) => _errorView(context),
      );
    }

    Widget filtered = image;

    if (widget.settings.cropBorders && !useSubsampling) {
      filtered = ClipRect(
        child: FractionallySizedBox(
          widthFactor: 1.02,
          heightFactor: 1.02,
          child: filtered,
        ),
      );
    }

    final imageSize = _imageSize;
    if (imageSize != null &&
        !useSubsampling &&
        widget.sourceRect != null &&
        imageSize.width > 0) {
      final rect = widget.sourceRect!;
      final alignment = rect.left > 0
          ? Alignment.centerRight
          : Alignment.centerLeft;
      filtered = ClipRect(
        child: Align(
          alignment: alignment,
          widthFactor: (rect.width / imageSize.width).clamp(0.0, 1.0),
          child: filtered,
        ),
      );
    }
    if (imageSize != null && !useSubsampling) {
      final quarterTurns = mangaReaderRotateQuarterTurns(
        settings: widget.settings,
        imageSize: imageSize,
      );
      if (quarterTurns != 0) {
        filtered = RotatedBox(
          key: const ValueKey('manga-reader-rotate-to-fit'),
          quarterTurns: quarterTurns,
          child: filtered,
        );
      }
    }

    return widget.expand ? SizedBox.expand(child: filtered) : filtered;
  }
}
