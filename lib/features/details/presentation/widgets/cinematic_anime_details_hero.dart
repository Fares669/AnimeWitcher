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
import '../../../../l10n/generated/app_localizations.dart';
import '../../../../shared/widgets/mouse_drag_refresh_indicator.dart';
import 'premium_details_widgets.dart';

/// The optional full-bleed presentation. It is still the same Details route:
/// the existing episode slivers and actions are hosted, not reimplemented.
class CinematicAnimeDetailsHero extends ConsumerWidget {
  const CinematicAnimeDetailsHero({
    super.key,
    required this.item,
    required this.compact,
    required this.onRefresh,
    required this.onMore,
    required this.synopsis,
    required this.actions,
    required this.slivers,
    this.nextAiring,
    this.reportAction,
    this.onViewArtwork,
  });

  final MultimediaItem item;
  final bool compact;
  final Future<void> Function() onRefresh;
  final VoidCallback onMore;
  final Widget? synopsis;
  final Widget actions;
  final List<Widget> slivers;
  final Widget? nextAiring;
  final Widget? reportAction;
  final VoidCallback? onViewArtwork;

  Future<void> _copyTitle(BuildContext context, String title) async {
    await Clipboard.setData(ClipboardData(text: title));
    await HapticFeedback.selectionClick();
    if (!context.mounted) return;
    notificationServiceOf(context).showSuccess(
      appText(context, english: 'Title copied', arabic: 'تم نسخ العنوان'),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final color = theme.colorScheme;
    final media = MediaQuery.of(context);
    final title = catalogDisplayTitle(context, item);
    final art = ref
        .watch(
          animeHeroArtworkProvider(
            animeHeroArtworkRequest(item, includeBanner: true),
          ),
        )
        .asData
        ?.value;
    final poster = AppImageFallbacks.poster(item.posterUrl);
    final inlineBanner = AppImageFallbacks.optional(item.bannerUrl);
    final banners = <String>{
      if (inlineBanner != null &&
          inlineBanner != poster &&
          inlineBanner != item.posterViewerUrl.trim())
        inlineBanner,
      if (AppImageFallbacks.optional(art?.bannerUrl) case final banner?)
        if (banner != poster) banner,
    };
    final logos = <String>{
      if (AppImageFallbacks.optional(item.logoUrl) case final logo?) logo,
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

        return MouseDragRefreshIndicator(
          onRefresh: onRefresh,
          child: CustomScrollView(
            key: const PageStorageKey<String>('cinematic-anime-details-scroll'),
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                child: RepaintBoundary(
                  child: Column(
                    children: [
                      Stack(
                        children: [
                          Positioned(
                            top: 0,
                            left: 0,
                            right: 0,
                            height: artworkHeight,
                            child: _CinematicBackdrop(
                              key: const ValueKey('cinematic-anime-banner'),
                              banners: banners,
                              poster: poster,
                              width: width,
                              portrait: portrait,
                            ),
                          ),
                          Padding(
                            padding: EdgeInsets.fromLTRB(
                              left,
                              titleTop,
                              right,
                              0,
                            ),
                            child: Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 660,
                                ),
                                child: Semantics(
                                  header: true,
                                  label: title,
                                  onLongPress: () => _copyTitle(context, title),
                                  excludeSemantics: true,
                                  child: GestureDetector(
                                    onLongPress: () =>
                                        _copyTitle(context, title),
                                    excludeFromSemantics: true,
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        minHeight: logoHeight,
                                      ),
                                      child: Center(
                                        widthFactor: 1,
                                        heightFactor: 1,
                                        child: _CinematicTitle(
                                          title: title,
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
                          if (reportAction != null || onViewArtwork != null)
                            Positioned(
                              top: safe.top + 5,
                              right:
                                  safe.right + 8 + windowControlsTrailingInset,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (onViewArtwork != null)
                                    IconButton(
                                      tooltip: appText(
                                        context,
                                        english: 'View artwork',
                                        arabic: 'عرض الصورة',
                                      ),
                                      onPressed: onViewArtwork,
                                      style: IconButton.styleFrom(
                                        foregroundColor: Colors.white,
                                        backgroundColor: const Color(
                                          0x45000000,
                                        ),
                                        minimumSize: const Size.square(44),
                                      ),
                                      icon: const Icon(
                                        Icons.fullscreen_rounded,
                                      ),
                                    ),
                                  if (reportAction != null) reportAction!,
                                ],
                              ),
                            ),
                        ],
                      ),
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          left,
                          compact ? 8 : 12,
                          right,
                          0,
                        ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 660),
                          child: Column(
                            children: [
                              MetadataBar(item: item, centered: true),
                              SizedBox(height: compact ? 14 : 18),
                              actions,
                              if (nextAiring != null) ...[
                                const SizedBox(height: 12),
                                nextAiring!,
                              ],
                              if (synopsis != null) ...[
                                SizedBox(height: compact ? 16 : 22),
                                synopsis!,
                              ],
                              const SizedBox(height: 10),
                              OutlinedButton.icon(
                                key: const ValueKey('cinematic-anime-more'),
                                onPressed: onMore,
                                icon: const Icon(
                                  Icons.info_outline_rounded,
                                  size: 18,
                                ),
                                label: Text(
                                  AppLocalizations.of(context)!.showMore,
                                ),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: color.onSurface,
                                  side: BorderSide(
                                    color: color.outlineVariant.withValues(
                                      alpha: 0.68,
                                    ),
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 18,
                                  ),
                                  minimumSize: const Size(48, 44),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      SizedBox(height: compact ? 26 : 34),
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  left + sectionGutter,
                  0,
                  right + sectionGutter,
                  math.max(side, safe.bottom + 12),
                ),
                sliver: SliverMainAxisGroup(slivers: slivers),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _CinematicBackdrop extends StatelessWidget {
  const _CinematicBackdrop({
    super.key,
    required this.banners,
    required this.poster,
    required this.width,
    required this.portrait,
  });

  final Set<String> banners;
  final String? poster;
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
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: artGround),
          ArtworkDecode(
            paintedWidth: width,
            sizeHighQualityToDisplay: true,
            builder: (context, decodeWidth) => ValueListenableBuilder<bool>(
              valueListenable: malArtworkUnreachable,
              builder: (context, _, _) {
                final urls = preferReachableArtwork([
                  ...banners,
                  if (poster != null) poster!,
                ]);
                Widget at(int index) {
                  if (index >= urls.length) return const SizedBox.shrink();
                  final url = urls[index];
                  final isPoster = url == poster;
                  return Image(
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
                    // Preserve the top of the portrait when it becomes a
                    // landscape crop. A true backdrop is composed for centre.
                    alignment: isPoster
                        ? Alignment(0, portrait ? -0.45 : -0.64)
                        : const Alignment(0, -0.12),
                    excludeFromSemantics: true,
                    gaplessPlayback: true,
                    filterQuality: FilterQuality.medium,
                    errorBuilder: (_, _, _) => at(index + 1),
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
                stops: [0, 0.30],
                colors: [Color(0xA0000000), Colors.transparent],
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0.25, 0.57, 0.84, 1.0],
                colors: [
                  surface.withValues(alpha: 0),
                  surface.withValues(alpha: 0.10),
                  surface.withValues(alpha: 0.82),
                  surface,
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CinematicTitle extends StatelessWidget {
  const _CinematicTitle({
    required this.title,
    required this.urls,
    required this.width,
    required this.height,
    required this.compact,
  });

  final String title;
  final List<String> urls;
  final double width;
  final double height;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fallback = Text(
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
