import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/network/poster_cache.dart';
import '../../../../core/services/anime_clear_logo_candidates.dart';
import '../../../../core/services/artwork_fallback_service.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/utils/artwork_quality.dart';
import '../../../../core/utils/catalog_title.dart';
import '../../../../core/utils/image_fallbacks.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../core/utils/storyblok_image.dart';
import '../../../../core/utils/window_controls_inset.dart';
import '../../../../shared/widgets/cinematic_logo_sequence.dart';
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
    final plan = ref.watch(animeClearLogoPlanProvider);
    final work = animeClearLogoWork(item);
    final request = work.artwork;
    final useExternal =
        plan.usesExternalSources &&
        (request.malId != null ||
            request.aniListId != null ||
            request.imdbId != null);
    final artwork = plan.pending || useExternal
        ? null
        : ref.watch(animeHeroArtworkProvider(request));
    // Keep an already decoded logo through a background catalogue refresh.
    // The title slot remains reserved until settings and artwork settle.
    final logo = AppImageFallbacks.optional(
      artwork?.hasValue == true ? artwork?.value?.logoUrl : null,
    );
    final lookupPending =
        logo == null &&
        (plan.pending ||
            (artwork?.isLoading == true && artwork?.hasError != true) ||
            widget.detailsLoading);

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
                        explicitChildNodes: useExternal,
                        excludeSemantics: !useExternal,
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
                                key: ValueKey((
                                  item.provider,
                                  item.url,
                                  plan.revision,
                                )),
                                title: title,
                                titlePending: titlePending,
                                lookupPending: lookupPending,
                                logoUrl: logo,
                                externalWork: useExternal ? work : null,
                                plan: plan,
                                width: math.min(
                                  compact ? 330.0 : 480.0,
                                  available * 0.82,
                                ),
                                fallbackWidth: math.min(660.0, available),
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

/// The cinematic design consumes only the original catalogue's own art.
/// Orientation changes reorder these URLs; they do not start a metadata
/// request or use the legacy generic poster fallback service.
class _CinematicBackdrop extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final surface = theme.scaffoldBackgroundColor;
    final artGround = Color.lerp(
      surface,
      theme.colorScheme.surfaceContainerHighest,
      0.62,
    )!;
    final candidates = animeCinematicNativeArtworkCandidates(
      item,
      portrait: portrait,
    );
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: artGround),
          LayoutBuilder(
            builder: (context, bounds) {
              Widget at(int index) {
                if (index >= candidates.length) return const SizedBox.shrink();
                final candidate = candidates[index];
                final url = candidate.url;
                final isPoster = candidate.isPoster;
                return ArtworkDecode(
                  // Retain the real artwork shape even for a missing-art
                  // fallback in the opposite orientation.
                  paintedWidth: isPoster
                      ? width
                      : math.max(width, bounds.maxHeight * 16 / 9),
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
                    fit: BoxFit.cover,
                    alignment: isPoster
                        ? (portrait
                              ? Alignment.topCenter
                              : const Alignment(0, -0.64))
                        : const Alignment(0, -0.12),
                    excludeFromSemantics: true,
                    gaplessPlayback: true,
                    filterQuality: FilterQuality.medium,
                    // Try only the next confirmed native artwork, never
                    // AniList or another external endpoint.
                    errorBuilder: (_, _, _) => at(index + 1),
                  ),
                );
              }

              return at(0);
            },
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

/// Keep the same title slot through lookup, decode and the final reveal.
/// The only content shown while a viable source is pending is blank.
class _CinematicTitle extends StatefulWidget {
  const _CinematicTitle({
    super.key,
    required this.title,
    required this.titlePending,
    required this.lookupPending,
    required this.logoUrl,
    required this.externalWork,
    required this.plan,
    required this.width,
    required this.fallbackWidth,
    required this.height,
    required this.compact,
  });

  final String title;
  final bool titlePending;
  final bool lookupPending;
  final String? logoUrl;
  final AnimeClearLogoWork? externalWork;
  final AnimeClearLogoPlan plan;
  final double width;
  final double fallbackWidth;
  final double height;
  final bool compact;

  @override
  State<_CinematicTitle> createState() => _CinematicTitleState();
}

class _CinematicTitleState extends State<_CinematicTitle> {
  static const _pendingLimit = Duration(seconds: 15);
  static const _fadeDuration = Duration(milliseconds: 220);

  Timer? _deadline;
  bool _expired = false;
  bool _titleCommitted = false;
  double? _devicePixelRatio;

  void _restartDeadline() {
    _answered();
    if (_expired ||
        _titleCommitted ||
        widget.externalWork != null ||
        (!widget.lookupPending && widget.logoUrl == null)) {
      return;
    }
    // A hung lookup or decoder is a failed attempt, not an indefinitely
    // blank title. Once the fallback is visible for this work, a late
    // response must not hide or replace it. A new work gets a new key.
    _deadline = Timer(_pendingLimit, () {
      if (mounted) setState(() => _expired = true);
    });
  }

  void _answered() {
    _deadline?.cancel();
    _deadline = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final dpr = MediaQuery.devicePixelRatioOf(context);
    if (_devicePixelRatio != dpr) {
      _devicePixelRatio = dpr;
      _restartDeadline();
    }
  }

  @override
  void didUpdateWidget(covariant _CinematicTitle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.lookupPending != widget.lookupPending ||
        oldWidget.logoUrl != widget.logoUrl ||
        (widget.logoUrl != null &&
            (oldWidget.width != widget.width ||
                oldWidget.height != widget.height))) {
      _restartDeadline();
    }
  }

  @override
  void dispose() {
    _answered();
    super.dispose();
  }

  Widget _reveal(String identity, Widget child) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return Opacity(
        key: const ValueKey('cinematic-anime-reveal-opacity'),
        opacity: 1,
        child: child,
      );
    }
    return TweenAnimationBuilder<double>(
      key: ValueKey('cinematic-anime-reveal:$identity'),
      tween: Tween(begin: 0.0, end: 1.0),
      duration: _fadeDuration,
      curve: Curves.easeOutCubic,
      child: child,
      builder: (context, opacity, child) => Opacity(
        key: const ValueKey('cinematic-anime-reveal-opacity'),
        opacity: opacity,
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = (theme.textTheme.headlineMedium ?? const TextStyle())
        .copyWith(
          color: theme.colorScheme.onSurface,
          fontSize: widget.compact ? 28 : 44,
          height: 1.08,
          fontWeight: FontWeight.w800,
        );
    // Measure the eventual text with the real locale and accessibility
    // scale. A long title reserves its full fallback height from frame one;
    // neither the logo nor a hidden loading state can change the layout.
    final painter = TextPainter(
      text: TextSpan(
        text: widget.title,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textAlign: TextAlign.center,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 3,
      ellipsis: '\u2026',
    )..layout(maxWidth: widget.fallbackWidth);
    final slotHeight = math.max(widget.height, painter.height);
    painter.dispose();

    Widget fallback({bool commit = true}) {
      if (widget.titlePending) {
        return _reveal(
          'pending-title',
          ShimmerPlaceholder.rectangular(
            key: const ValueKey('cinematic-anime-title-loading'),
            width: 144,
            height: 28,
            borderRadius: 5,
          ),
        );
      }
      // A definitive text answer stays visible for the lifetime of this
      // work. A catalogue refresh can improve the next visit, without
      // flashing between text and a logo already after reveal.
      if (commit) {
        _titleCommitted = true;
        _answered();
      }
      return _reveal(
        'text:${widget.title}',
        Text(
          widget.title,
          key: const ValueKey('cinematic-anime-title'),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: style,
        ),
      );
    }

    Widget logoImage(
      String url, {
      VoidCallback? decoded,
      VoidCallback? failed,
    }) {
      final pixelsPerPoint = MediaQuery.devicePixelRatioOf(context) * 1.25;
      return Image(
        key: ValueKey(url),
        image: ResizeImage(
          CachedNetworkImageProvider(url),
          width: (widget.width * pixelsPerPoint).ceil().clamp(1, 2048).toInt(),
          height: (widget.height * pixelsPerPoint).ceil().clamp(1, 768).toInt(),
          policy: ResizeImagePolicy.fit,
        ),
        width: widget.width,
        height: widget.height,
        fit: BoxFit.contain,
        excludeFromSemantics: true,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: failed != null,
        frameBuilder: (context, child, frame, _) {
          if (_titleCommitted) return fallback();
          if (frame == null) return const SizedBox.shrink();
          _answered();
          decoded?.call();
          return _reveal(
            'logo:$url',
            KeyedSubtree(
              key: const ValueKey('cinematic-anime-logo'),
              child: child,
            ),
          );
        },
        errorBuilder: (_, _, _) {
          _answered();
          if (failed != null) {
            failed();
            return const SizedBox.shrink();
          }
          return fallback();
        },
      );
    }

    final work = widget.externalWork;
    final url = widget.logoUrl;
    Widget content;
    if (work != null) {
      content = CinematicLogoSequence(
        work: work,
        plan: widget.plan,
        showTvdbCredit: false,
        fallbackPending: widget.lookupPending,
        fallback: (_) => ExcludeSemantics(child: fallback(commit: false)),
        imageBuilder: (_, candidate, decoded, failed) =>
            logoImage(candidate, decoded: decoded, failed: failed),
      );
    } else if (_expired || _titleCommitted) {
      content = fallback();
    } else if (url != null) {
      content = logoImage(url);
    } else if (widget.lookupPending) {
      content = const SizedBox.shrink();
    } else {
      content = fallback();
    }

    return SizedBox(
      key: const ValueKey('cinematic-anime-title-slot'),
      width: widget.fallbackWidth,
      height: slotHeight,
      child: Center(child: content),
    );
  }
}
