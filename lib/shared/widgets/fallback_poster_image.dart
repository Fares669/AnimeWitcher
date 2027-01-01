import 'dart:async';

import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/shared/widgets/poster_plate.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart'
    show SynchronousFuture, TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:octo_image/octo_image.dart';

import '../../core/services/artwork_fallback_service.dart';
import '../../core/utils/artwork_host_fallback.dart';
import '../../core/utils/artwork_quality.dart';
import '../../core/utils/image_utils.dart';

/// A poster that looks elsewhere when its artwork will not load.
///
/// Catalog artwork mostly lives on MyAnimeList's CDN, which some networks
/// block. The failure is what triggers the search, so this covers any
/// unreachable host rather than a hardcoded list of them: when the image
/// errors and the anime has a MyAnimeList id, AniZip and Kitsu are asked for
/// a copy and the result is reused for every other card showing that title.
class FallbackPosterImage extends ConsumerStatefulWidget {
  const FallbackPosterImage({
    super.key,
    required this.imageUrl,
    required this.malId,
    this.title,
    this.preferBanner = false,
    this.manga = false,
    required this.placeholder,
    required this.errorWidget,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.width,
    this.height,
    this.memCacheWidth,
    this.coverDecodeSize,
    this.queueStaticPosterDecode = false,
    this.quietNativeDisk = false,
    this.reuseDecodedCache = false,
    this.showLoadingWhileResolvingEmpty = false,
    this.filterQuality = FilterQuality.medium,
    this.fadeInDuration = const Duration(milliseconds: 120),
  });

  final String imageUrl;

  /// Identifies the anime for the lookup. Not every catalog entry carries
  /// one, which is what [title] is for.
  final int? malId;

  /// Searched for when there is no [malId]. Less certain than an id, so it is
  /// only used when there is no id to use.
  final String? title;

  /// Looks for wide artwork rather than a poster.
  ///
  /// A hero shows a banner, and the poster the lookup would otherwise return
  /// is the wrong shape for it — cropped to a sliver and blown up past its
  /// own resolution. Only the id path can answer this; a title search knows
  /// no banner.
  final bool preferBanner;

  /// Looks the artwork up as a manga. MyAnimeList numbers manga and anime
  /// separately, so a manga's id asked about as an anime finds the wrong
  /// picture or none. A manga can also look its banner up by title.
  final bool manga;

  final WidgetBuilder placeholder;
  final WidgetBuilder errorWidget;
  final BoxFit fit;

  /// Which part of a picture survives the crop. A banner is anchored to its
  /// top so faces are not cut off by the frame's own proportions.
  final Alignment alignment;
  final double? width;
  final double? height;
  final int? memCacheWidth;

  /// Physical-pixel cover target for a fixed slot, including any headroom.
  /// [memCacheWidth] remains an upper bound if supplied.
  final Size? coverDecodeSize;

  /// Opt-in for catalog cards that use a bounded native decode budget, not
  /// heroes or the player.
  final bool queueStaticPosterDecode;

  /// Uses the native disk-file loader for a resized static placeholder.
  /// Windows, web and full-source keys retain their existing providers.
  /// This does not queue the first frame.
  final bool quietNativeDisk;

  /// When true and a resized [memCacheWidth] is requested, reuse an already
  /// decoded compatible entry (same URL, >= requested width and <= 2x) from
  /// Flutter's [imageCache] instead of re-decoding a nearly identical width.
  final bool reuseDecodedCache;

  /// Open details can have no primary URL while an allowed artwork fallback
  /// still has a lookup to finish. Only details opts into keeping that slot
  /// visibly loading; catalog cards retain their existing missing-art state.
  final bool showLoadingWhileResolvingEmpty;
  final FilterQuality filterQuality;
  final Duration fadeInDuration;

  @override
  ConsumerState<FallbackPosterImage> createState() =>
      _FallbackPosterImageState();
}

/// Size an image to cover its slot without distorting it. A landscape fallback
/// in a portrait frame needs enough height, not just the frame's width.
@immutable
class _DisplayCoverPoster extends ImageProvider<_DisplayCoverPoster> {
  const _DisplayCoverPoster(
    this.source,
    this.width,
    this.height,
    this.maxWidth,
  );

  final CachedNetworkImageProvider source;
  final int width;
  final int height;
  final int? maxWidth;

  @override
  Future<_DisplayCoverPoster> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _DisplayCoverPoster key,
    ImageDecoderCallback decode,
  ) {
    final stream = key.source.loadImage(
      key.source,
      (buffer, {getTargetSize}) => decode(
        buffer,
        getTargetSize: coverDecodeTarget(key.width, key.height, key.maxWidth),
      ),
    );
    stream.addEphemeralErrorListener(
      (_, _) => scheduleMicrotask(() => imageCache.evict(key)),
    );
    return stream;
  }

  @override
  bool operator ==(Object other) =>
      other is _DisplayCoverPoster &&
      other.source == source &&
      other.width == width &&
      other.height == height &&
      other.maxWidth == maxWidth;

  @override
  int get hashCode => Object.hash(source, width, height, maxWidth);
}

class _FallbackPosterImageState extends ConsumerState<FallbackPosterImage> {
  String? _fallbackUrl;
  int _artworkGeneration = 0;
  int _lookupRevision = 0;
  String? _imageKeyUrl;
  int _imageKeyRetry = 0;
  ValueKey<String>? _imageKey;

  ValueKey<String> _keyForImage(String url) {
    // Quality, density and parent rebuilds can change the image's options
    // without changing this key. Reuse it for the one mounted image.
    if (_imageKeyUrl != url || _imageKeyRetry != _retry) {
      _imageKeyUrl = url;
      _imageKeyRetry = _retry;
      _imageKey = ValueKey<String>('$url#$_retry');
    }
    return _imageKey!;
  }

  bool _isCurrentImage(int generation, String url) =>
      mounted &&
      generation == _artworkGeneration &&
      url == (_fallbackUrl ?? widget.imageUrl);

  /// Anime look elsewhere only when the viewer turned that on. A manga
  /// always may: much of its artwork sits on MyAnimeList's CDN, which some
  /// networks cannot reach, and the switch lives in the anime settings where
  /// a manga reader would not think to look. It still only looks once the
  /// catalog's picture has failed, or when there is none to show.
  /// The lookup, where there is one. A card drawn outside the app's own
  /// provider scope (a test, a preview) has none, and simply keeps the
  /// catalog's picture rather than failing to build.
  ArtworkFallbackService? _service() {
    try {
      return ref.read(artworkFallbackServiceProvider);
    } catch (_) {
      return null;
    }
  }

  bool get _lookupAllowed =>
      artworkFallbackEnabled.value ||
      widget.manga ||
      // A poster on a host that cannot be reached here only ever fails, a
      // long DNS timeout later; looking it up elsewhere needs no setting.
      (malArtworkUnreachable.value && isMalArtworkUrl(widget.imageUrl));
  bool _primaryFailed = false;
  bool _lookedUp = false;

  /// The lookup has answered, with a picture or without one.
  bool _lookupFinished = false;

  @override
  void initState() {
    super.initState();
    if (!widget.manga) _listenToAnimeArtworkSwitches(true);
    _adoptCachedFallback();
    _resolveWhenNothingToShow();
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    if (!widget.manga) _listenToAnimeArtworkSwitches(false);
    super.dispose();
  }

  // Manga lookup has its own policy; _onSwitchChanged never acts on manga.
  void _listenToAnimeArtworkSwitches(bool listen) {
    if (listen) {
      artworkFallbackEnabled.addListener(_onSwitchChanged);
      malArtworkUnreachable.addListener(_onSwitchChanged);
    } else {
      artworkFallbackEnabled.removeListener(_onSwitchChanged);
      malArtworkUnreachable.removeListener(_onSwitchChanged);
    }
  }

  /// Turning the lookup on is how someone reacts to posters that are already
  /// on screen and blank, so the cards they are looking at have to answer for
  /// themselves rather than wait to be scrolled away and back.
  void _onSwitchChanged() {
    if (!mounted || widget.manga) return;
    if (!_lookupAllowed) {
      // Invalidate even when a reachability notification already reset the
      // separate presentation flags for an in-flight lookup.
      _lookupRevision++;
      // Back to the catalog's own artwork, and anything found while the
      // lookup was on is dropped so the two states cannot be told apart.
      if (_fallbackUrl == null && !_lookedUp &&
          !(widget.showLoadingWhileResolvingEmpty &&
              widget.imageUrl.trim().isEmpty)) {
        return;
      }
      setState(() {
        _artworkGeneration++;
        _useFallback(null);
        _primaryFailed = false;
        _lookedUp = false;
        _lookupFinished = false;
      });
      return;
    }
    if (_fallbackUrl != null) return;
    _lookedUp = false;
    _lookupFinished = false;
    _adoptCachedFallback();
    if (_fallbackUrl != null) {
      setState(() {});
      return;
    }
    // A poster that already failed has nothing to wait for; one that has not
    // is only worth replacing if it cannot load from here.
    if (_primaryFailed) {
      unawaited(_resolveFallback());
    } else {
      _resolveWhenNothingToShow();
      if (widget.showLoadingWhileResolvingEmpty &&
          widget.imageUrl.trim().isEmpty) {
        setState(() {});
      }
    }
  }

  @override
  void didUpdateWidget(FallbackPosterImage old) {
    super.didUpdateWidget(old);
    if (old.manga != widget.manga) _listenToAnimeArtworkSwitches(!widget.manga);
    final followsTitle = widget.manga
        ? (widget.malId ?? 0) <= 0
        : !widget.preferBanner;
    if (old.imageUrl != widget.imageUrl ||
        old.malId != widget.malId ||
        (followsTitle && old.title != widget.title) ||
        old.manga != widget.manga ||
        old.preferBanner != widget.preferBanner) {
      _artworkGeneration++;
      _lookupRevision++;
      if (old.imageUrl != widget.imageUrl) {
        _imageKeyUrl = null;
        _imageKey = null;
      }
      _fallbackUrl = null;
      _primaryFailed = false;
      _lookedUp = false;
      _lookupFinished = false;
      _resetRetry();
      _adoptCachedFallback();
      _resolveWhenNothingToShow();
    }
  }

  // Retries after Harbor's poster retry policy (see poster_plate.dart).
  int _retry = 0;
  Timer? _retryTimer;
  String? _failedUrl;

  void _resetRetry() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _retry = 0;
    _failedUrl = null;
  }

  void _useFallback(String? fallback) {
    // A pending retry belongs to the URL that actually failed. Adopting a
    // different source must not evict the retired URL or re-key healthy art.
    // Keep the existing retry count/backoff budget; only retire stale work.
    if (_failedUrl != null && _failedUrl != (fallback ?? widget.imageUrl)) {
      _retryTimer?.cancel();
      _retryTimer = null;
      _failedUrl = null;
    }
    _fallbackUrl = fallback;
  }

  /// [url] failed: try it again a little later, longer each time, and after
  /// the last try let it rest.
  void _scheduleRetry(String url) {
    _failedUrl = url;
    if (_retryTimer?.isActive ?? false) return;
    final policy = PosterRetryPolicy.instance;
    if (!policy.canRetry(url, _retry)) {
      if (_retry >= PosterRetryPolicy.limit) policy.cool(url);
      return;
    }
    _retryTimer = Timer(policy.delayFor(_retry)!, () => _retryNow(url));
  }

  void _retryNow(String url) {
    _retryTimer?.cancel();
    _retryTimer = null;
    if (!mounted || _failedUrl != url) return;
    if (url != (_fallbackUrl ?? widget.imageUrl)) {
      _failedUrl = null;
      return;
    }
    unawaited(evictPosterForRetry(url).catchError((Object _) => false));
    setState(() {
      _failedUrl = null;
      _retry++;
    });
  }

  /// Pointing at a card that failed tries it again at once, as Harbor does.
  void _retryOnHover() {
    final url = _failedUrl;
    if (url == null || PosterRetryPolicy.instance.isCooling(url)) return;
    if (_retry >= PosterRetryPolicy.limit) return;
    _retryNow(url);
  }

  /// A title already resolved for another card is known synchronously, so its
  /// poster is used from the first frame instead of failing once more first.
  void _adoptCachedFallback() {
    if (!_lookupAllowed) return;
    final service = _service();
    if (service == null) return;
    final malId = widget.malId;
    final title = widget.title?.trim() ?? '';

    String? cached;
    if (widget.manga) {
      // The record is non-null even for a cached miss, so this single
      // lookup distinguishes unresolved manga without rebuilding its key.
      final art = service.cachedManga(malId, title);
      if (art == null) return;
      _lookedUp = true;
      _lookupFinished = true;
      cached = widget.preferBanner ? art.banner : art.cover;
      if (cached == null || cached.isEmpty) return;
      _useFallback(cached);
      return;
    }
    if (malId != null && malId > 0) {
      cached = service.cachedAnimeResolution(
        malId,
        preferBanner: widget.preferBanner,
      );
    }
    if (cached == null && !widget.preferBanner && title.isNotEmpty) {
      cached = service.cachedTitleResolution(title);
    }
    if (cached == null) return;
    _lookedUp = true;
    _lookupFinished = true;
    if (cached.isNotEmpty) _useFallback(cached);
  }

  /// Starts the lookup without waiting for a load to fail, when there is
  /// either nothing to load or the only candidate sits on a host already
  /// known to be unreachable. Waiting for that request to time out is the
  /// difference between a poster appearing at once and appearing late.
  void _resolveWhenNothingToShow() {
    // A cached miss is already an answer. Don't schedule a no-op callback
    // on every blank card in a cached row.
    if (_lookedUp || !_lookupAllowed || _fallbackUrl != null) return;
    final url = widget.imageUrl.trim();
    final doomed =
        url.isEmpty || (malArtworkUnreachable.value && isMalArtworkUrl(url));
    if (!doomed) return;
    final generation = _artworkGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && generation == _artworkGeneration) _resolveFallback();
    });
  }

  Future<void> _resolveFallback() async {
    if (!_lookupAllowed || _lookedUp) return;
    final service = _service();
    if (service == null) return;
    final malId = widget.malId;
    final title = widget.title?.trim() ?? '';
    final revision = ++_lookupRevision;

    String? url;
    try {
      if (widget.manga) {
        if ((malId == null || malId <= 0) && title.isEmpty) return;
        _lookedUp = true;
        final preferBanner = widget.preferBanner;
        final art = await service.mangaArtwork(malId: malId, title: title);
        url = preferBanner ? art.banner : art.cover;
      } else if (widget.preferBanner) {
        if (malId == null || malId <= 0) return;
        _lookedUp = true;
        url = await service.bannerFor(malId);
      } else if (malId != null && malId > 0) {
        _lookedUp = true;
        url = await service.posterFor(malId);
      } else if (title.isNotEmpty) {
        _lookedUp = true;
        url = await service.posterForTitle(title);
      } else {
        // Nothing to look up by: the card shows its error picture.
        if (mounted) {
          setState(() {
            _lookedUp = true;
            _lookupFinished = true;
          });
        }
        return;
      }
    } catch (_) {
      // An unavailable fallback is a settled lookup, not an eternal loading
      // slot. The catalog's own URL/error behavior remains the same.
      url = null;
    }

    // The service can still cache the answer for its original request, but
    // only the current artwork may install it and start an image decode.
    if (!mounted || revision != _lookupRevision || !_lookupAllowed) return;
    if (url == null || url.isEmpty) {
      setState(() => _lookupFinished = true);
      return;
    }
    setState(() {
      _lookupFinished = true;
      _useFallback(url);
    });
  }

  static final Map<(String, bool), Set<int?>> _decodedWidthsByUrl =
      <(String, bool), Set<int?>>{};
  static const int _maxTrackedUrls = 256;

  static void _recordDecodedWidth(String url, bool highQuality, int? width) {
    final key = (url, highQuality);
    final set = _decodedWidthsByUrl.remove(key) ?? <int?>{};
    set.add(width);
    if (_decodedWidthsByUrl.length >= _maxTrackedUrls) {
      _decodedWidthsByUrl.remove(_decodedWidthsByUrl.keys.first);
    }
    _decodedWidthsByUrl[key] = set;
  }

  static bool _isWidthCached(ImageProvider<Object> source, int? width) {
    final provider = ResizeImage.resizeIfNeeded(width, null, source);
    Object? key;
    provider.obtainKey(ImageConfiguration.empty).then((value) => key = value);
    if (key == null) return false;
    final status = PaintingBinding.instance.imageCache.statusForKey(key!);
    return status.keepAlive || status.live;
  }

  static int? _resolveCompatibleMemCacheWidth(
    String url,
    ImageProvider<Object> source,
    int? requested, {
    required bool reuseDecodedCache,
  }) {
    final highQuality = highQualityArtwork.value;
    if (requested == null || !reuseDecodedCache) {
      _recordDecodedWidth(url, highQuality, requested);
      return requested;
    }
    if (_isWidthCached(source, requested)) {
      _recordDecodedWidth(url, highQuality, requested);
      return requested;
    }
    final candidates = _decodedWidthsByUrl[(url, highQuality)];
    if (candidates != null && candidates.isNotEmpty) {
      int? bestSized;
      // The exact requested key was already checked. Cache status probes are
      // read-only; only a smaller compatible cached width can beat the winner.
      for (final candidate in candidates) {
        if (candidate == null ||
            candidate <= requested ||
            candidate > requested * 2 ||
            (bestSized != null && candidate >= bestSized)) {
          continue;
        }
        if (_isWidthCached(source, candidate)) bestSized = candidate;
      }
      if (bestSized != null) return bestSized;
      if (candidates.contains(null) && _isWidthCached(source, null)) return null;
    }
    _recordDecodedWidth(url, highQuality, requested);
    return requested;
  }

  ImageProvider<Object>? _displayProvider;
  bool _displayQueued = false;

  bool get _waitingForEmptyLookup {
    if (!widget.showLoadingWhileResolvingEmpty ||
        !_lookupAllowed ||
        _lookupFinished) {
      return false;
    }
    final hasId = (widget.malId ?? 0) > 0;
    final hasTitle = widget.title?.trim().isNotEmpty == true;
    final hasIdentity = widget.manga || !widget.preferBanner
        ? hasId || hasTitle
        : hasId;
    return hasIdentity && _service() != null;
  }

  ImageProvider<Object> _displayProviderFor(
    String url,
    Size? cover, {
    required bool quietDisk,
  }) {
    final limit = widget.memCacheWidth;
    final queued = widget.queueStaticPosterDecode;
    final progress = !quietDisk && cover == null && limit == null;
    final width = cover?.width.ceil();
    final height = cover?.height.ceil();
    final previous = _displayProvider;
    final oldCover = previous is _DisplayCoverPoster ? previous : null;
    final oldSource = oldCover?.source ?? previous;
    if (oldSource is CachedNetworkImageProvider &&
        oldSource.url == url &&
        _displayQueued == queued &&
        (queued || quietDisk
            ? oldSource is QueuedPosterImageProvider &&
                  oldSource.reportProgress == progress
            : oldSource is! QueuedPosterImageProvider) &&
        (cover == null
            ? oldCover == null
            : oldCover?.width == width &&
                  oldCover?.height == height &&
                  oldCover?.maxWidth == limit)) {
      return previous!;
    }

    final source = queued
        ? QueuedPosterImageProvider(url, reportProgress: progress)
        : quietDisk
        ? QueuedPosterImageProvider.quietPosterDisk(url)
        : CachedNetworkImageProvider(url, cacheManager: posterCacheManager);
    final ImageProvider<Object> next = cover == null
        ? source
        : _DisplayCoverPoster(source, width!, height!, limit);
    _displayProvider = next;
    _displayQueued = queued;
    return next;
  }

  @override
  Widget build(BuildContext context) {
    final url = _fallbackUrl ?? widget.imageUrl;
    if (url.trim().isEmpty) {
      _displayProvider = null;
      return _waitingForEmptyLookup
          ? widget.placeholder(context)
          : widget.errorWidget(context);
    }
    // A host known to be blocked here is not asked at all: the request would
    // hang for twenty seconds holding one of the few download slots, and
    // every other poster would queue behind it. The lookup started in
    // initState replaces the picture.
    if (_fallbackUrl == null &&
        malArtworkUnreachable.value &&
        isMalArtworkUrl(url)) {
      _displayProvider = null;
      return _lookedUp && _lookupFinished
          ? widget.errorWidget(context)
          : widget.placeholder(context);
    }

    final generation = _artworkGeneration;
    Widget errorBuilder(BuildContext context, Object error, StackTrace? stack) {
      if (_isCurrentImage(generation, url)) {
        // Only the catalog's own URL is worth replacing; if the replacement
        // fails too there is nothing further to try.
        if (_fallbackUrl == null && !_primaryFailed) {
          _primaryFailed = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_isCurrentImage(generation, url)) _resolveFallback();
          });
        }
        // The retry already has this failed URL. A synchronous paint
        // rebuild cannot run its timer before this frame's callbacks.
        if (_failedUrl != url || !(_retryTimer?.isActive ?? false)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_isCurrentImage(generation, url)) _scheduleRetry(url);
          });
        }
      }
      return widget.errorWidget(context);
    }

    final key = _keyForImage(url);
    final Widget image;
    final coverDecodeSize = widget.coverDecodeSize;
    final quietDisk =
        widget.quietNativeDisk &&
        !widget.queueStaticPosterDecode &&
        !kIsWeb &&
        defaultTargetPlatform != TargetPlatform.windows;
    if (widget.queueStaticPosterDecode ||
        quietDisk ||
        coverDecodeSize != null) {
      // CachedNetworkImage itself renders through OctoImage. Keep its visual
      // options and original cache provider semantics, adding only the codec
      // adapter at the public provider boundary.
      final provider = _displayProviderFor(
        url,
        coverDecodeSize,
        // A full-source key can also have listeners that need progress.
        // Change the provider, not the mounted image, across this threshold.
        quietDisk:
            quietDisk &&
            (coverDecodeSize != null || widget.memCacheWidth != null),
      );
      final effectiveMemCacheWidth = coverDecodeSize == null
          ? _resolveCompatibleMemCacheWidth(
              url,
              provider,
              widget.memCacheWidth,
              reuseDecodedCache: widget.reuseDecodedCache,
            )
          : null;
      image = OctoImage(
        key: key,
        image: provider,
        fit: widget.fit,
        alignment: widget.alignment,
        width: widget.width,
        height: widget.height,
        memCacheWidth: effectiveMemCacheWidth,
        filterQuality: widget.filterQuality,
        placeholderBuilder: widget.placeholder,
        errorBuilder: errorBuilder,
        fadeOutDuration: Duration.zero,
        fadeInDuration: widget.fadeInDuration,
        gaplessPlayback: true,
      );
    } else {
      _displayProvider = null;
      final effectiveMemCacheWidth = _resolveCompatibleMemCacheWidth(
        url,
        CachedNetworkImageProvider(url, cacheManager: posterCacheManager),
        widget.memCacheWidth,
        reuseDecodedCache: widget.reuseDecodedCache,
      );
      image = CachedNetworkImage(
        key: key,
        imageUrl: url,
        cacheManager: posterCacheManager,
        fit: widget.fit,
        alignment: widget.alignment,
        width: widget.width,
        height: widget.height,
        memCacheWidth: effectiveMemCacheWidth,
        filterQuality: widget.filterQuality,
        placeholder: (context, _) => widget.placeholder(context),
        errorWidget: (context, _, error) => errorBuilder(context, error, null),
        fadeOutDuration: Duration.zero,
        fadeInDuration: widget.fadeInDuration,
        useOldImageOnUrlChange: true,
      );
    }
    return MouseRegion(
      opaque: false,
      hitTestBehavior: HitTestBehavior.translucent,
      onEnter: (_) => _retryOnHover(),
      child: image,
    );
  }
}
