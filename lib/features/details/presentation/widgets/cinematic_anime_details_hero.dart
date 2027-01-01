import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/network/poster_cache.dart';
import '../../../../core/services/artwork_fallback_service.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/utils/artwork_host_fallback.dart';
import '../../../../core/utils/artwork_quality.dart';
import '../../../../core/utils/catalog_title.dart';
import '../../../../core/utils/image_fallbacks.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../core/utils/storyblok_image.dart';
import '../../../../core/utils/window_controls_inset.dart';
import '../../../../shared/widgets/mouse_drag_refresh_indicator.dart';
import '../../../../shared/widgets/shimmer_placeholder.dart';
import 'premium_details_widgets.dart';

/// The optional full-bleed presentation. It is still the same Details route:
/// the existing episode slivers and actions are hosted, not reimplemented.
class CinematicAnimeDetailsHero extends ConsumerStatefulWidget {
  const CinematicAnimeDetailsHero({
    super.key,
    required this.item,
    this.baseItem,
    this.detailsLoading = false,
    this.provisional = false,
    required this.compact,
    required this.onRefresh,
    required this.synopsis,
    required this.actions,
    required this.slivers,
    this.nextAiring,
    this.reportAction,
  });

  final MultimediaItem item;
  final MultimediaItem? baseItem;
  final bool detailsLoading;
  final bool provisional;
  final bool compact;
  final Future<void> Function() onRefresh;
  final Widget synopsis;
  final Widget actions;
  final List<Widget> slivers;
  final Widget? nextAiring;
  final Widget? reportAction;

  @override
  ConsumerState<CinematicAnimeDetailsHero> createState() =>
      _CinematicAnimeDetailsHeroState();
}

class _CinematicAnimeDetailsHeroState
    extends ConsumerState<CinematicAnimeDetailsHero> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _copyTitle(BuildContext context, String title) async {
    await Clipboard.setData(ClipboardData(text: title));
    await HapticFeedback.selectionClick();
    if (!context.mounted) return;
    notificationServiceOf(context).showSuccess(
      appText(context, english: 'Title copied', arabic: 'تم نسخ العنوان'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final compact = widget.compact;
    final nextAiring = widget.nextAiring;
    final reportAction = widget.reportAction;
    final media = MediaQuery.of(context);
    final title = catalogDisplayTitle(context, item);
    final titlePending =
        widget.detailsLoading && (title.trim().isEmpty || title == item.url);
    final art = ref
        .watch(animeHeroArtworkProvider(animeHeroArtworkRequest(item)))
        .asData
        ?.value;
    final logos = <String>{
      // Only Cinemeta supplies cinematic title art. Native items may retain a
      // logo URL cached by the old AniZip integration; do not use it here.
      if (AppImageFallbacks.optional(art?.logoUrl) case final logo?) logo,
    }.toList(growable: false);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        final portrait = height > width;
        // Handsets in portrait leave room for a composition, not a strip.
        // In landscape, keep the band short enough that the controls remain
        // reachable without scrolling through an entire screen of artwork.
        // The height is independent of which network image wins the race.
        final artworkHeight =
            (compact
                    ? portrait
                          ? (width * 0.91).clamp(260.0, 420.0)
                          : (height * 0.68).clamp(154.0, 285.0)
                    : math.min(width * 0.55, height * 0.56).clamp(265.0, 520.0))
                .toDouble();
        final logoHeight = compact
            ? (portrait ? 78.0 : 62.0)
            : (portrait ? 100.0 : 118.0);
        final side = compact ? 20.0 : 48.0;
        final safe = media.viewPadding;
        final left = math.max(side, safe.left + 12);
        final right = math.max(side, safe.right + 12);
        final titleTop = math.max(
          safe.top + 52.0,
          artworkHeight - logoHeight * 0.77,
        );
        // Unlike a poster card, the backdrop expands to the whole window.
        // The rest of the route keeps a readable centred column.
        final available = math.max(0.0, width - left - right);
        final sectionGutter = compact
            ? 0.0
            : math.max(0.0, (available - 1200.0) / 2);

        final foreground = Column(
          children: [
            Stack(
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(left, titleTop, right, 0),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 660),
                      child: Semantics(
                        header: true,
                        label: titlePending
                            ? appText(
                                context,
                                english: 'Loading title',
                                arabic: 'جارٍ تحميل العنوان',
                              )
                            : title,
                        onLongPress: titlePending
                            ? null
                            : () => _copyTitle(context, title),
                        excludeSemantics: true,
                        child: GestureDetector(
                          onLongPress: titlePending
                              ? null
                              : () => _copyTitle(context, title),
                          excludeFromSemantics: true,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(minHeight: logoHeight),
                            child: Center(
                              widthFactor: 1,
                              heightFactor: 1,
                              child: _CinematicTitle(
                                title: title,
                                titlePending: titlePending,
                                urls: logos,
                                width: math.min(
                                  compact ? 330.0 : 480.0,
                                  available * 0.82,
                                ),
                                height: logoHeight,
                                compact: compact,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (reportAction != null)
                  Positioned(
                    top: safe.top + 5,
                    right: safe.right + 8 + windowControlsTrailingInset,
                    child: reportAction,
                  ),
              ],
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(left, compact ? 8 : 12, right, 0),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 660),
                child: Column(
                  children: [
                    KeyedSubtree(
                      key: const ValueKey('cinematic-anime-synopsis'),
                      child: widget.synopsis,
                    ),
                    SizedBox(height: compact ? 6 : 8),
                    MetadataBar(
                      item: item,
                      fallbackItem: widget.baseItem,
                      cinematic: true,
                      centered: true,
                      isLoading: widget.detailsLoading,
                      provisional: widget.provisional,
                    ),
                    if (nextAiring != null) ...[
                      const SizedBox(height: 12),
                      nextAiring,
                    ],
                    SizedBox(height: compact ? 12 : 16),
                    KeyedSubtree(
                      key: const ValueKey('cinematic-anime-actions'),
                      child: widget.actions,
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(height: compact ? 26 : 34),
          ],
        );

        final header = ClipRect(
          clipper: _HeroArtworkClipper(upwardBudget: media.size.height),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: ColoredBox(
                  color: Theme.of(context).scaffoldBackgroundColor,
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                // Never paint the art all the way to the section boundary.
                // Both this clip and the opaque shade overlap by many px.
                bottom: 22,
                child: IgnorePointer(
                  child: ExcludeSemantics(
                    child: ClipRect(
                      clipper: _HeroArtworkClipper(
                        upwardBudget: media.size.height,
                      ),
                      child: Flow(
                        clipBehavior: Clip.none,
                        delegate: _ArtworkParallaxDelegate(
                          _scroll,
                          reduceMotion: media.disableAnimations,
                        ),
                        children: [
                          _CinematicBackdrop(
                            key: const ValueKey('cinematic-anime-banner'),
                            item: item,
                            width: width,
                            // Track the actual viewport orientation, rather
                            // than flipping artwork when a keyboard opens.
                            portrait: media.orientation == Orientation.portrait,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                child: IgnorePointer(
                  child: _CinematicForegroundShade(
                    key: const ValueKey('cinematic-anime-parallax-gradient'),
                    titleTop: titleTop,
                    logoHeight: logoHeight,
                  ),
                ),
              ),
              // Cover the final physical edge with the exact scaffold color.
              // A fractional sliver translation cannot reveal artwork here.
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 28,
                child: IgnorePointer(
                  child: ColoredBox(
                    color: Theme.of(context).scaffoldBackgroundColor,
                  ),
                ),
              ),
              foreground,
            ],
          ),
        );

        // The route's own primary controller preserves keyboard / TV focus
        // scrolling and remains local to this one scroll view.
        return PrimaryScrollController(
          controller: _scroll,
          child: MouseDragRefreshIndicator(
            onRefresh: widget.onRefresh,
            child: CustomScrollView(
              key: const PageStorageKey<String>(
                'cinematic-anime-details-scroll',
              ),
              primary: true,
              // This route paints its own elastic response. Avoid a second
              // Android stretch/glow layered on top of the same pull.
              scrollBehavior: ScrollConfiguration.of(context)
                  .copyWith(overscroll: false),
              physics: media.disableAnimations
                  ? const ClampingScrollPhysics(
                      parent: AlwaysScrollableScrollPhysics(),
                    )
                  : const BouncingScrollPhysics(
                      parent: AlwaysScrollableScrollPhysics(),
                    ),
              slivers: [
                SliverToBoxAdapter(child: RepaintBoundary(child: header)),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    left + sectionGutter,
                    0,
                    right + sectionGutter,
                    math.max(side, safe.bottom + 12),
                  ),
                  sliver: SliverMainAxisGroup(slivers: widget.slivers),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _CinematicBackdrop extends ConsumerStatefulWidget {
  const _CinematicBackdrop({
    super.key,
    required this.item,
    required this.width,
    required this.portrait,
  });

  final MultimediaItem item;
  final double width;
  final bool portrait;

  @override
  ConsumerState<_CinematicBackdrop> createState() => _CinematicBackdropState();
}

class _CinematicBackdropState extends ConsumerState<_CinematicBackdrop> {
  String? _failedNativeBanner;
  String? _queuedNativeFailure;

  @override
  void didUpdateWidget(covariant _CinematicBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.url != widget.item.url ||
        oldWidget.item.provider != widget.item.provider ||
        oldWidget.item.bannerUrl != widget.item.bannerUrl) {
      _failedNativeBanner = null;
      _queuedNativeFailure = null;
    }
  }

  /// A native banner may have a valid URL but fail to decode. Ask AniList
  /// only then; ordinary landscape visits never require an extra fallback
  /// request while their own server artwork is working.
  void _nativeBannerFailed(String url) {
    if (_failedNativeBanner == url || _queuedNativeFailure == url) return;
    _queuedNativeFailure = url;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _queuedNativeFailure != url) return;
      _queuedNativeFailure = null;
      final request = animeCinematicImageRequest(
        widget.item,
        portrait: widget.portrait,
      );
      if (request.nativeBannerUrl != url) return;
      setState(() => _failedNativeBanner = url);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final surface = theme.scaffoldBackgroundColor;
    final artGround = Color.lerp(
      surface,
      theme.colorScheme.surfaceContainerHighest,
      0.62,
    )!;
    final item = widget.item;
    final portrait = widget.portrait;
    final nativeRequest = animeCinematicImageRequest(item, portrait: portrait);
    final nativeBanner = nativeRequest.nativeBannerUrl;
    final skipNative =
        nativeBanner != null && nativeBanner == _failedNativeBanner;
    final artwork = ref
        .watch(
          animeCinematicImageProvider(
            skipNative
                ? animeCinematicImageRequest(
                    item,
                    portrait: portrait,
                    skipNativeBanner: true,
                  )
                : nativeRequest,
          ),
        )
        .asData
        ?.value;
    final posters = <String>{
      if (AppImageFallbacks.poster(item.fullPosterUrl) case final poster?)
        poster,
      if (AppImageFallbacks.poster(item.posterUrl) case final poster?) poster,
    };
    final urls = <String>{
      if (nativeBanner != null && !skipNative) nativeBanner,
      if (AppImageFallbacks.optional(artwork) case final url?)
        if (!skipNative || url != nativeBanner) url,
      ...posters,
    };
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: artGround),
          LayoutBuilder(
            builder: (context, bounds) => ValueListenableBuilder<bool>(
              valueListenable: malArtworkUnreachable,
              builder: (context, _, _) {
                final candidates = preferReachableArtwork(urls);
                Widget at(int index) {
                  if (index >= candidates.length)
                    return const SizedBox.shrink();
                  final url = candidates[index];
                  final isPoster = portrait || posters.contains(url);
                  return ArtworkDecode(
                    // Portrait cover decoding follows its actual display
                    // width. Landscape cropping gets the additional pixels
                    // a wide still needs, without inflating the portrait.
                    paintedWidth: isPoster
                        ? widget.width
                        : math.max(widget.width, bounds.maxHeight * 16 / 9),
                    sizeHighQualityToDisplay: true,
                    builder: (context, decodeWidth) => Image(
                      key: ValueKey<String>('cinematic-anime-image:$url'),
                      image: ResizeImage.resizeIfNeeded(
                        decodeWidth,
                        null,
                        CachedNetworkImageProvider(
                          storyblokAtStoredWidth(
                            url,
                            maxWidth: storyblokBannerWidth,
                          ),
                          cacheManager: posterCacheManager,
                        ),
                      ),
                      // Minimal uniform cover scaling preserves portrait
                      // composition and never stretches the source.
                      fit: BoxFit.cover,
                      alignment: isPoster
                          ? (portrait
                                ? Alignment.topCenter
                                : const Alignment(0, -0.64))
                          : const Alignment(0, -0.12),
                      excludeFromSemantics: true,
                      gaplessPlayback: true,
                      filterQuality: FilterQuality.medium,
                      errorBuilder: (_, _, _) {
                        if (url == nativeBanner && !skipNative) {
                          _nativeBannerFailed(url);
                        }
                        return at(index + 1);
                      },
                    ),
                  );
                }

                return at(0);
              },
            ),
          ),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: [0, 0.24],
                colors: [Color(0x8A000000), Colors.transparent],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Ordinary scrolling clips the picture at the foreground's bottom. Allow
/// paint above the hero during elastic overscroll so its pinned picture can
/// cover the space revealed by the lowered foreground. The viewport itself
/// still clips anything outside the screen.
class _HeroArtworkClipper extends CustomClipper<Rect> {
  const _HeroArtworkClipper({required this.upwardBudget});

  final double upwardBudget;

  @override
  Rect getClip(Size size) => Rect.fromLTRB(
    0,
    -math.max(size.height, upwardBudget),
    size.width,
    size.height,
  );

  @override
  bool shouldReclip(covariant _HeroArtworkClipper oldClipper) =>
      oldClipper.upwardBudget != upwardBudget;
}

/// The scroll view moves the whole header upwards. Compensating just the
/// picture by half the positive offset gives it a half-rate drift, while its
/// foreground and hit targets continue to follow the actual scroll position.
/// Flow repaints from the scroll position without rebuilding or laying out
/// the hero, its network images, or any of the episode rows.
class _ArtworkParallaxDelegate extends FlowDelegate {
  _ArtworkParallaxDelegate(this.scroll, {required this.reduceMotion})
    : super(repaint: scroll);

  final ScrollController scroll;
  final bool reduceMotion;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      BoxConstraints.tight(constraints.biggest);

  @override
  void paintChildren(FlowPaintingContext context) {
    final offset = scroll.hasClients && scroll.position.hasPixels
        ? scroll.offset
        : 0.0;
    // The exact same scroll spring moves the foreground and drives the
    // artwork. No extra gesture, tween, or timer competes with the scroll.
    // During a pull the image fills the exposed top and grows from its
    // horizontal center, with a smoothly bounded ten-percent enlargement.
    final pull = !reduceMotion && offset < 0 ? -offset : 0.0;
    final scale = 1 + 0.10 * (1 - math.exp(-pull / 100));
    final compensation = reduceMotion
        ? 0.0
        : pull > 0
        ? -pull
        : offset.clamp(0.0, context.size.height).toDouble() * 0.5;
    context.paintChild(
      0,
      transform: Matrix4.diagonal3Values(scale, scale, 1)
        ..setTranslationRaw(
          context.size.width * (1 - scale) / 2,
          compensation,
          0,
        ),
    );
  }

  @override
  bool shouldRepaint(covariant _ArtworkParallaxDelegate oldDelegate) =>
      oldDelegate.scroll != scroll || oldDelegate.reduceMotion != reduceMotion;
}

/// This shade belongs to the scrolling foreground, not the slower artwork.
/// As the viewer moves through the hero, the tinted text area rises over
/// different parts of the image, finishing on the real episode surface.
class _CinematicForegroundShade extends StatelessWidget {
  const _CinematicForegroundShade({
    super.key,
    required this.titleTop,
    required this.logoHeight,
  });

  final double titleTop;
  final double logoHeight;

  @override
  Widget build(BuildContext context) {
    final surface = Theme.of(context).scaffoldBackgroundColor;
    return LayoutBuilder(
      builder: (context, bounds) {
        final height = bounds.maxHeight;
        double stop(double y) =>
            (y / math.max(1.0, height)).clamp(0.0, 1.0).toDouble();
        final beforeTitle = stop(titleTop - logoHeight);
        final titleStart = stop(titleTop);
        final titleEnd = stop(titleTop + logoHeight + 10);
        final belowCopy = math.max(titleEnd, stop(height - 72));
        final full = math.max(belowCopy, stop(height - 42));
        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: [0, beforeTitle, titleStart, titleEnd, belowCopy, full, 1],
              colors: [
                surface.withValues(alpha: 0),
                surface.withValues(alpha: 0.06),
                surface.withValues(alpha: 0.48),
                surface.withValues(alpha: 0.76),
                surface.withValues(alpha: 0.90),
                surface,
                surface,
              ],
            ),
          ),
        );
      },
    );
  }
}

class _CinematicTitle extends StatelessWidget {
  const _CinematicTitle({
    required this.title,
    required this.titlePending,
    required this.urls,
    required this.width,
    required this.height,
    required this.compact,
  });

  final String title;
  final bool titlePending;
  final List<String> urls;
  final double width;
  final double height;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fallback = titlePending
        ? ShimmerPlaceholder.rectangular(
            key: const ValueKey('cinematic-anime-title-loading'),
            width: 144,
            height: 28,
            borderRadius: 5,
          )
        : Text(
            title,
            key: const ValueKey('cinematic-anime-title'),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineMedium?.copyWith(
              color: theme.colorScheme.onSurface,
              fontSize: compact ? 28 : 44,
              height: 1.08,
              fontWeight: FontWeight.w800,
            ),
          );
    final pixelsPerPoint = MediaQuery.devicePixelRatioOf(context) * 1.25;

    Widget at(int index) {
      if (index >= urls.length) return fallback;
      return Image(
        key: ValueKey(urls[index]),
        image: ResizeImage(
          CachedNetworkImageProvider(urls[index]),
          width: (width * pixelsPerPoint).ceil().clamp(1, 2048).toInt(),
          height: (height * pixelsPerPoint).ceil().clamp(1, 768).toInt(),
          policy: ResizeImagePolicy.fit,
        ),
        width: width,
        height: height,
        fit: BoxFit.contain,
        excludeFromSemantics: true,
        filterQuality: FilterQuality.medium,
        frameBuilder: (context, child, frame, _) => frame == null
            ? fallback
            : KeyedSubtree(
                key: const ValueKey('cinematic-anime-logo'),
                child: child,
              ),
        errorBuilder: (_, _, _) => at(index + 1),
      );
    }

    return at(0);
  }
}
