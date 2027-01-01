import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/network/home_hero_logo_disk_cache.dart';
import '../../../../core/network/poster_cache.dart';
import '../../../../core/network/queued_poster_image_provider.dart';
import '../../../../core/services/anime_clear_logo_candidates.dart';
import '../../../../core/services/artwork_fallback_service.dart';
import '../../../../core/services/home_hero_logo_cache.dart';
import '../../../../core/utils/artwork_quality.dart';
import '../../../../core/utils/layout_constants.dart';
import '../../../../shared/widgets/cinematic_logo_sequence.dart';

bool _hasLogoIdentity(AnimeHeroArtworkRequest request) =>
    request.imdbId != null ||
    request.malId != null ||
    request.aniListId != null;

/// Owns the logo work for a mounted cinematic slide. Its reserved caption
/// stays empty while lookup or decoding is pending, then reveals exactly one
/// title presentation. The banner and navigation never wait for the logo.
class HomeHeroCinematicTitle extends ConsumerStatefulWidget {
  const HomeHeroCinematicTitle({
    super.key,
    required this.item,
    required this.title,
    required this.height,
    required this.logoHeight,
    required this.maxLogoWidth,
    required this.alignment,
    required this.fallback,
  });

  final MultimediaItem item;
  final String title;
  final double height;
  final double logoHeight;
  final double maxLogoWidth;
  final AlignmentGeometry alignment;
  final Widget fallback;

  @override
  ConsumerState<HomeHeroCinematicTitle> createState() =>
      _HomeHeroCinematicTitleState();
}

const _captionTimeout = Duration(seconds: 15);

class _HomeHeroCinematicTitleState
    extends ConsumerState<HomeHeroCinematicTitle> {
  late AnimeHeroArtworkRequest _request;
  Timer? _lookupTimeout;
  bool _lookupSettled = false;
  String? _settledLogo;
  Object? _planRevision;
  bool _cacheChecked = false;
  String? _cacheKey;
  HomeHeroLogoAnswer? _cachedAnswer;

  @override
  void initState() {
    super.initState();
    _request = animeHeroArtworkRequest(widget.item);
  }

  @override
  void didUpdateWidget(covariant HomeHeroCinematicTitle oldWidget) {
    super.didUpdateWidget(oldWidget);
    final request = animeHeroArtworkRequest(widget.item);
    if (_request != request ||
        oldWidget.item.url != widget.item.url ||
        oldWidget.item.provider != widget.item.provider ||
        animeClearLogoWork(oldWidget.item).nativeIsMovie !=
            animeClearLogoWork(widget.item).nativeIsMovie) {
      _stopTimer();
      _request = request;
      _lookupSettled = false;
      _settledLogo = null;
      _cacheChecked = false;
      _cacheKey = null;
      _cachedAnswer = null;
    }
  }

  void _stopTimer() {
    _lookupTimeout?.cancel();
    _lookupTimeout = null;
  }

  @override
  void dispose() {
    _stopTimer();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final plan = ref.watch(animeClearLogoPlanProvider);
    if (!identical(_planRevision, plan.revision)) {
      _stopTimer();
      _lookupSettled = false;
      _settledLogo = null;
      _planRevision = plan.revision;
      _cacheChecked = false;
      _cacheKey = null;
      _cachedAnswer = null;
    }
    final useExternal = plan.usesExternalSources && _hasLogoIdentity(_request);
    final work = animeClearLogoWork(widget.item);
    final cache = ref.read(homeHeroLogoCacheProvider);
    if (!plan.pending && !_cacheChecked) {
      _cacheChecked = true;
      _cacheKey = homeHeroLogoCacheKey(work, plan.sources);
      _cachedAnswer = cache.lookup(_cacheKey);
    }
    final key = _cacheKey;
    final cached = _cachedAnswer;
    final revision = plan.revision;
    bool current() =>
        mounted &&
        _cacheKey == key &&
        identical(ref.read(animeClearLogoPlanProvider).revision, revision);
    void remember(String? url) {
      if (current()) cache.remember(key, url);
    }

    void retryCached(String url) {
      if (!current()) return;
      cache.forget(key, url);
      // The image builder may report a failed disk decode during build.
      scheduleMicrotask(() {
        if (!current() || _cachedAnswer?.url != url) return;
        setState(() {
          _cachedAnswer = null;
          _lookupSettled = false;
          _settledLogo = null;
        });
      });
    }

    // The featured request carries exact catalogue IDs alongside the
    // banner. Never do a separate native request just for its logo.
    final provider = !plan.pending &&
            cached == null &&
            !useExternal &&
            _hasLogoIdentity(_request)
        ? animeHeroArtworkProvider(_request)
        : null;
    if (plan.pending || useExternal || cached != null) {
      // The configured sequence owns this work (or is waiting for keys).
    } else if (_lookupSettled) {
      // Keep the mounted caption's resolved family instance alive. The
      // carousel can remount this same caption as an outgoing slide; dropping
      // its subscription early would recompute the same lookup. Later values
      // cannot alter the terminal title, and a constant selection avoids
      // rebuilding for them. The last mounted caption releases the family.
      if (provider != null) ref.watch(provider.select((_) => false));
    } else {
      final artwork = provider == null ? null : ref.watch(provider);
      final logo = artwork?.hasValue == true ? artwork?.value?.logoUrl : null;
      if (logo == null && artwork?.isLoading == true) {
        final current = _request;
        _lookupTimeout ??= Timer(_captionTimeout, () {
          if (mounted && !_lookupSettled && _request == current) {
            setState(() => _lookupSettled = true);
            remember(null);
          }
        });
      } else {
        _stopTimer();
        _lookupSettled = true;
        _settledLogo = logo;
        if (logo == null) remember(null);
      }
    }
    // A published title presentation stays put for this request. A catalogue
    // refresh may supply a better answer on the next visit, not flash a new
    // title over one that has already been shown.
    final logo = _settledLogo;
    final caption = _CaptionReveal(
      key: ValueKey<String>('caption-text-${widget.title}'),
      child: KeyedSubtree(
        key: const ValueKey('home-hero-clear-logo-fallback'),
        child: widget.fallback,
      ),
    );
    final Widget presentation;
    if (plan.pending) {
      presentation = const SizedBox.shrink();
    } else if (cached != null) {
      final url = cached.url;
      presentation = url == null
          ? (useExternal ? ExcludeSemantics(child: caption) : caption)
          : _LogoImage(
              key: ValueKey((_request, url, 'cached')),
              logo: url,
              height: widget.logoHeight,
              maxWidth: widget.maxLogoWidth,
              alignment: widget.alignment,
              fallback: const SizedBox.shrink(),
              onUnavailable: () => retryCached(url),
            );
    } else if (useExternal) {
      presentation = CinematicLogoSequence(
        key: ObjectKey(plan.revision),
        work: work,
        plan: plan,
        showTvdbCredit: false,
        onDecoded: remember,
        onUnavailable: () => remember(null),
        fallback: (_) => ExcludeSemantics(child: caption),
        imageBuilder: (_, url, decoded, failed) => _LogoImage(
          key: ValueKey((_request, url)),
          logo: url,
          height: widget.logoHeight,
          maxWidth: widget.maxLogoWidth,
          alignment: widget.alignment,
          fallback: const SizedBox.shrink(),
          onDecoded: decoded,
          onFailed: () {
            if (current()) cache.forget(key, url);
            failed();
          },
        ),
      );
    } else {
      presentation = !_lookupSettled
          ? const SizedBox.shrink()
          : logo == null
          ? caption
          : _LogoImage(
              key: ValueKey((_request, logo)),
              logo: logo,
              height: widget.logoHeight,
              maxWidth: widget.maxLogoWidth,
              alignment: widget.alignment,
              fallback: caption,
              onDecoded: () => remember(logo),
              onUnavailable: () {
                if (current()) cache.forget(key, logo);
                remember(null);
              },
            );
    }
    return Semantics(
      container: true,
      header: true,
      label: widget.title,
      explicitChildNodes: useExternal,
      excludeSemantics: !useExternal,
      child: SizedBox(
        width: double.infinity,
        height: widget.height,
        child: Align(alignment: widget.alignment, child: presentation),
      ),
    );
  }
}

class _LogoImage extends StatefulWidget {
  const _LogoImage({
    required super.key,
    required this.logo,
    required this.height,
    required this.maxWidth,
    required this.alignment,
    required this.fallback,
    this.onDecoded,
    this.onFailed,
    this.onUnavailable,
  });

  final String logo;
  final double height;
  final double maxWidth;
  final AlignmentGeometry alignment;
  final Widget fallback;
  final VoidCallback? onDecoded;
  final VoidCallback? onFailed;
  final VoidCallback? onUnavailable;

  @override
  State<_LogoImage> createState() => _LogoImageState();
}

class _LogoImageState extends State<_LogoImage> {
  Timer? _decodeTimeout;
  bool _decodeExpired = false;

  void _waitForFrame() {
    if (widget.onFailed != null) return;
    _decodeTimeout ??= Timer(_captionTimeout, () {
      if (mounted) {
        setState(() => _decodeExpired = true);
        widget.onUnavailable?.call();
      }
    });
  }

  void _stopTimer() {
    _decodeTimeout?.cancel();
    _decodeTimeout = null;
  }

  @override
  void dispose() {
    _stopTimer();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _decodeExpired
      ? widget.fallback
      : LayoutBuilder(
          builder: (context, constraints) {
            final logo = widget.logo;
            final width = math.min(widget.maxWidth, constraints.maxWidth);
            return ArtworkDecode(
              paintedWidth: width,
              sizeHighQualityToDisplay: !kIsWeb,
              builder: (_, decodeWidth) => Image(
                image: ResizeImage.resizeIfNeeded(
                  decodeWidth,
                  null,
                  !kIsWeb &&
                          defaultTargetPlatform != TargetPlatform.windows &&
                          decodeWidth != null
                      ? QueuedPosterImageProvider.quietPosterDisk(
                          logo,
                          cache: homeHeroLogoDiskCache,
                        )
                      : CachedNetworkImageProvider(
                          logo,
                          cacheManager: homeHeroLogoDiskCache,
                        ),
                ),
                width: width,
                height: widget.height,
                alignment: widget.alignment,
                fit: BoxFit.contain,
                excludeFromSemantics: true,
                gaplessPlayback: widget.onFailed != null,
                frameBuilder: (_, child, frame, _) {
                  if (_decodeExpired) return widget.fallback;
                  if (frame == null) {
                    _waitForFrame();
                    return const SizedBox.shrink();
                  }
                  _stopTimer();
                  widget.onDecoded?.call();
                  return _CaptionReveal(
                    key: ValueKey<String>('caption-logo-$logo'),
                    child: Padding(
                      key: const ValueKey('home-hero-clear-logo'),
                      padding: const EdgeInsets.only(
                        bottom: LayoutConstants.spacingXs,
                      ),
                      child: child,
                    ),
                  );
                },
                errorBuilder: (_, _, _) {
                  _stopTimer();
                  if (isPublicClearLogoUrl(logo)) {
                    unawaited(evictPosterForRetry(logo));
                  }
                  final onFailed = widget.onFailed;
                  if (onFailed != null) {
                    onFailed();
                    return const SizedBox.shrink();
                  }
                  _decodeExpired = true;
                  widget.onUnavailable?.call();
                  return widget.fallback;
                },
              ),
            );
          },
        );
}

/// Fixed-position title reveal, without leaving any active ticker once shown.
/// MediaQuery's reduced-motion/accessible-navigation preferences show the
/// settled presentation immediately, without changing its measured slot.
class _CaptionReveal extends StatelessWidget {
  const _CaptionReveal({required super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context)) {
      return child;
    }
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      child: child,
      builder: (_, opacity, child) => Opacity(
        key: const ValueKey('home-hero-caption-reveal'),
        opacity: opacity,
        child: child,
      ),
    );
  }
}
