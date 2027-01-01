import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:animewitcher/shared/widgets/mouse_drag_refresh_indicator.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show Bidi;
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:octo_image/octo_image.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/network/queued_poster_image_provider.dart';
import '../../../../core/utils/artwork_quality.dart';
import '../../../../core/utils/storyblok_image.dart';
import '../../../../core/utils/image_fallbacks.dart';
import '../../../../core/utils/window_controls_inset.dart';
import '../../../../shared/widgets/bounded_linear_scrim_decoration.dart';
import '../../../../shared/widgets/artwork_status_bar_band.dart';
import '../../../../shared/widgets/thumbnail_error_placeholder.dart';
import '../../../../shared/widgets/fallback_poster_image.dart';
import '../../../../shared/widgets/shimmer_placeholder.dart';
import 'premium_details_widgets.dart';

import 'package:animewitcher/core/utils/localized_text.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/utils/catalog_title.dart';

/// Immersive desktop/TV hero for non-TMDB details.
///
/// The artwork is the page: it runs full width from the top of the window,
/// and the anime's name, its numbers and the row of actions sit low over it
/// where the picture has already darkened, rather than in a panel beside a
/// poster. Everything else about the page follows below in [child], reading
/// on the solid background the banner fades into.
class DetailsDesktopHero extends HookConsumerWidget {
  const DetailsDesktopHero({
    super.key,
    required this.displayItem,
    required this.details,
    required this.detailsState,
    required this.isMovie,
    required this.itemUrl,
    this.child = const SizedBox.shrink(),
    this.slivers,
    required this.onRefresh,
    this.onPosterTap,
    this.topTrailingAction,
    this.heroActions,
    this.story,
    this.nextAiring,
    this.manga = false,
    this.showPoster = false,
    this.compact = false,
    this.deferBackdrop = false,
    // Kept for backwards compatibility with callers that still pass it,
    // but it's no longer used now that [DetailsActionButtons] is removed
    // from the desktop layout.
    this.baseItem,
  });

  /// The resolved item for display (details ?? widget.item).
  final MultimediaItem displayItem;

  /// Original item, retained as an optional hook. No longer used by the
  /// desktop hero now that the Play/Resume button is intentionally
  /// excluded from wide screens.
  final MultimediaItem? baseItem;

  /// Loaded details (nullable while loading).
  final MultimediaItem? details;

  /// Async state for loading/error indicators.
  final AsyncValue<MultimediaItem?> detailsState;

  final bool isMovie;
  final String itemUrl;

  /// Content rendered below the hero section (episodes, cast, etc.).
  final Widget child;

  /// Content after [child] that is built only as it scrolls into view, such
  /// as a manga's chapters, which can run to well over a thousand rows.
  final List<Widget>? slivers;

  /// Pull-to-refresh, matching Home and the other catalog lists.
  final Future<void> Function() onRefresh;

  /// Opens the fullscreen poster viewer at the largest available artwork.
  /// Reached by tapping the poster; the title only supports copying.
  final VoidCallback? onPosterTap;

  /// Optional plain icon action placed in the physical top-right corner of the
  /// hero artwork so it scrolls away with the banner rather than staying pinned.
  final Widget? topTrailingAction;

  /// Actions for this anime, shown beneath its metadata. They used to sit in
  /// the toolbar, where the window's own caption buttons are painted over the
  /// same corner.
  final Widget? heroActions;

  /// The synopsis, which follows the actions rather than waiting in a card
  /// further down the page: it is the first thing a viewer reads to decide
  /// whether to press the button above it.
  final Widget? story;

  /// When the next episode lands, for a series still airing.
  final Widget? nextAiring;

  /// A manga: its artwork is looked up as a manga, and since the catalog
  /// keeps no banner for one, the banner AniList has is asked for before the
  /// poster is stretched across the window in its place.
  final bool manga;

  /// The poster beside the title. The anime page leaves it out; a manga,
  /// whose banner is often missing, keeps its cover in view.
  final bool showPoster;

  /// Drawn for a phone: the same page — the artwork, the poster beside the
  /// name, the actions and the story, then everything else — at a phone's
  /// size, with narrow margins and a smaller poster and title.
  final bool compact;
  /// The banner URL can already be known; mount its image loader only after
  /// the first Details frame. Never make the route wait for image decoding.
  final bool deferBackdrop;

  double get _side => compact ? 16 : 60;

  bool get _rightAlignedHeader =>
      compact || (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows);

  double _posterWidthFor(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return compact && size.height > size.width
        ? 120
        : compact
        ? 104
        : 170;
  }

  double _posterHeightFor(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return compact && size.height > size.width
        ? 174
        : compact
        ? 150
        : 245;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scaffoldColor = theme.scaffoldBackgroundColor;
    final textColor = theme.colorScheme.onSurface;

    final providedBannerUrl = AppImageFallbacks.optional(displayItem.bannerUrl);
    final posterUrl = AppImageFallbacks.poster(displayItem.posterUrl);
    final logoUrl = AppImageFallbacks.optional(displayItem.logoUrl);
    // Asked for at its stored size; the catalog's own URL requests a
    // thumbnail-sized copy of it.
    final backdropUrl =
        AppImageFallbacks.banner(
          bannerUrl: displayItem.bannerUrl,
          posterUrl: displayItem.posterUrl,
        ) ??
        '';
    final backdrop = storyblokAtStoredWidth(
      manga && providedBannerUrl == null ? '' : backdropUrl,
      maxWidth: storyblokBannerWidth,
    );
    final pendingMetadata = detailsState.isLoading;
    final awaitingBanner = pendingMetadata && backdrop.isEmpty;
    final awaitingPoster = pendingMetadata && posterUrl == null;
    // Remember which slots opened without artwork. After URLs arrive they
    // keep the same loading treatment until decode, while warm cards retain
    // the cheap static placeholder and decoded image reuse.
    final coldArtwork = useMemoized(_ColdHeroArtwork.new, [itemUrl, manga]);
    coldArtwork.banner |= awaitingBanner;
    coldArtwork.poster |= awaitingPoster;
    final coldBanner = coldArtwork.banner;
    final coldPoster = coldArtwork.poster;

    // A phone sizes this header from width, not the scroll viewport's
    // available height. Let the live viewport resize with the keyboard, but
    // don't rebuild the refresh and scroll widgets for each inset tick.
    // This only lives for one hero build: new data, theme and actions win.
    ({double width, Size viewport, double top, Widget view})? phone;
    return LayoutBuilder(
      builder: (context, constraints) {
        // How far down the actions sit. Enough of the picture is left above
        // them to read as a frame from the show rather than a header image,
        // and enough room below for the synopsis to start on the same screen.
        // With the poster beside the name the block is taller, so it starts
        // higher and the synopsis still begins on the first screen.
        final viewport = MediaQuery.sizeOf(context);
        final isPortraitPhone = compact && viewport.height > viewport.width;
        final mediaTopInset = MediaQuery.viewPaddingOf(context).top;
        final last = phone;
        if (last != null &&
            last.width == constraints.maxWidth &&
            last.viewport == viewport &&
            last.top == mediaTopInset) {
          return last.view;
        }
        final portraitBannerHeight = isPortraitPhone
            ? constraints.maxWidth * 9 / 16
            : 0.0;
        final portraitPosterHeight = isPortraitPhone
            ? _posterHeightFor(context)
            : 0.0;

        final heroBand = isPortraitPhone
            // Match Home's protected status-bar band, keep the artwork itself
            // in a true wide frame, then overlap the poster into the fade.
            ? portraitBannerHeight - portraitPosterHeight * 0.58
            : compact
            ? (constraints.maxWidth * 0.5).clamp(150.0, 280.0)
            : showPoster
            ? (constraints.maxHeight * 0.56 - 150).clamp(160.0, 410.0)
            : (constraints.maxHeight * 0.56).clamp(300.0, 560.0);

        // How far the picture runs on below the name and the buttons, under
        // the first lines of the synopsis, fading out as it goes. A fixed
        // run rather than the synopsis's own height: tied to that, "show
        // more" made the box taller and the picture, filling it, zoomed in.
        final pictureRunOn = isPortraitPhone
            ? 0.0
            : compact
            ? 150.0
            : 200.0;

        final artworkMalId = displayItem.artworkLookupMalId;
        final artworkTitle = displayItem.artworkLookupTitle;
        final artworkLabel = catalogDisplayTitle(context, displayItem);
        final artworkIsManga = manga;
        final artworkWidth = viewport.width;
        final artworkPlaceholder = theme.colorScheme.surfaceContainerHighest;
        final artworkErrorPoster =
            (providedBannerUrl != null || artworkIsManga) &&
                providedBannerUrl != posterUrl
            ? posterUrl
            : null;

        Widget bannerLoading() => _heroArtworkLoading(
          artworkPlaceholder,
          backdrop: true,
          shimmer: coldBanner,
        );
        final waitOnBannerMetadata = coldBanner && pendingMetadata;

        Widget backdropArtwork() => awaitingBanner
            ? bannerLoading()
            : ArtworkDecode(
          paintedWidth: artworkWidth,
          sizeHighQualityToDisplay: true,
          builder: (BuildContext context, int? decodeWidth) =>
              FallbackPosterImage(
                imageUrl: backdrop,
                // Both hero images use static placeholders. Read cached files
                // natively, without queuing the first visible frame.
                quietNativeDisk: true,
                reuseDecodedCache: true,
                preferBanner: true,
                showLoadingWhileResolvingEmpty: true,
                manga: artworkIsManga,
                malId: artworkMalId,
                title: artworkTitle,
                fit: BoxFit.cover,
                alignment: Alignment.topCenter,
                memCacheWidth: decodeWidth,
                filterQuality: FilterQuality.medium,
                placeholder: (_) => bannerLoading(),
                errorWidget: (_) {
                  if (waitOnBannerMetadata) return bannerLoading();
                  if (artworkErrorPoster != null) {
                    return OctoImage(
                      // A confirmed missing manga banner can also reach this
                      // path. Keep its existing default-cache namespace and
                      // display budget, without a full encoded Dart copy.
                      image: !kIsWeb && defaultTargetPlatform != TargetPlatform.windows && decodeWidth != null
                          ? QueuedPosterImageProvider.defaultCacheDisk(artworkErrorPoster)
                          : CachedNetworkImageProvider(artworkErrorPoster),
                      fit: BoxFit.cover,
                      alignment: Alignment.topCenter,
                      memCacheWidth: decodeWidth,
                      filterQuality: FilterQuality.medium,
                      placeholderBuilder: (_) => coldBanner ? bannerLoading() : Container(),
                      errorBuilder: (_, _, _) => ThumbnailErrorPlaceholder(
                        label: artworkLabel,
                        isBackdrop: true,
                      ),
                    );
                  }
                  return ThumbnailErrorPlaceholder(
                    label: artworkLabel,
                    isBackdrop: true,
                  );
                },
              ),
        );

        // Library state, selection and synopsis changes can rebuild the hero
        // without changing either layout's artwork.
        final backdropImage = HookBuilder(
          builder: (_) => useMemoized(backdropArtwork, [
            backdrop,
            artworkMalId,
            artworkTitle,
            artworkLabel,
            artworkIsManga,
            artworkWidth,
            artworkPlaceholder,
            artworkErrorPoster,
            awaitingBanner,
            coldBanner,
            waitOnBannerMetadata,
          ]),
        );
        final stableBackdrop = deferBackdrop
            ? _AfterFirstDetailsFrame(
                placeholder: bannerLoading(),
                child: backdropImage,
              )
            : backdropImage;

        Positioned positionScrim(LinearGradient gradient) => Positioned(
          left: 0,
          top: 0,
          right: 0,
          height: isPortraitPhone ? portraitBannerHeight : null,
          bottom: isPortraitPhone ? null : -pictureRunOn,
          child: DecoratedBox(decoration: BoundedLinearScrimDecoration(gradient)),
        );

        final lazy = slivers;
        final page = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isPortraitPhone)
              const ArtworkStatusBarBand(
                key: ValueKey<String>('details-hero-top-isolation'),
              ),
            // The artwork and what sits on it are one piece of the page,
            // so they leave together as it is scrolled. Pinned behind the
            // scroll the picture never went anywhere, and the synopsis
            // and episodes read as if they were sliding over a window.
            Stack(
              // The picture runs on past this block, under the synopsis.
              clipBehavior: Clip.none,
              children: [
                // The picture, behind the words and as tall as they make
                // this section plus the run-on — short of its foot by a
                // hair, so the fade below is the last thing drawn there.
                // Ending on the same edge, a fractional pixel row let a line
                // of the picture show through under the fade.
                if (isPortraitPhone) ...[
                  Positioned(
                    left: 0,
                    top: 0,
                    right: 0,
                    height: portraitBannerHeight,
                    child: SizedBox(
                      key: const ValueKey<String>(
                        'details-hero-portrait-banner',
                      ),
                      child: stableBackdrop,
                    ),
                  ),
                ] else
                  Positioned(
                    left: 0,
                    top: 0,
                    right: 0,
                    bottom: 3 - pictureRunOn,
                    child: stableBackdrop,
                  ),

                // The picture goes to ground before the page's own
                // content starts, so nothing below is read against art.
                positionScrim(
                  LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Colors.transparent,
                      scaffoldColor.withValues(
                        alpha: isPortraitPhone ? 0.62 : 0.15,
                      ),
                      scaffoldColor,
                    ],
                    stops: isPortraitPhone
                        ? const [0.0, 0.50, 0.78, 1.0]
                        : const [0.0, 0.34, 0.62, 0.9],
                  ),
                ),

                // A lean toward the side the words are on, so a title
                // over a pale frame keeps its contrast without dimming
                // the whole shot.
                positionScrim(
                  LinearGradient(
                    begin: AlignmentDirectional.centerStart,
                    end: AlignmentDirectional.centerEnd,
                    colors: [
                      scaffoldColor.withValues(alpha: 0.72),
                      scaffoldColor.withValues(alpha: 0.35),
                      Colors.transparent,
                    ],
                    stops: const [0.0, 0.35, 0.72],
                  ),
                ),

                // The words. This is the only child that is not
                // positioned, so it is what gives the section its size —
                // and a column is only as wide as its widest child, which
                // left the picture painted in a band the width of the
                // text with the window black either side of it. Full
                // width, so the artwork has the whole section to fill.
                SizedBox(
                  width: double.infinity,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(_side, heroBand, _side, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _withPoster(
                          context,
                          posterUrl,
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onLongPress: () => _copyAnimeTitle(context),
                                child: detailsState.isLoading &&
                                        (displayItem.title.trim().isEmpty ||
                                            displayItem.title == displayItem.url)
                                    ? ShimmerPlaceholder.rectangular(
                                        width: 144,
                                        height: 28,
                                        borderRadius: 5,
                                      )
                                    : logoUrl == null
                                    ? _buildTitle(context, textColor)
                                    : _stableLogo(logoUrl, textColor),
                              ),
                              SizedBox(height: compact ? 8 : 16),
                              // The scores ride with the metadata, in the same
                              // compact form the phone header uses: one line of
                              // "★ 7.34 · MAL 6.37" reads faster than two pills,
                              // and it keeps both layouts saying it one way.
                              MetadataBar(
                                item: displayItem,
                                isLoading: detailsState.isLoading,
                                provisional: !detailsState.hasValue,
                              ),
                            ],
                          ),
                          awaitingMetadata: awaitingPoster,
                          coldArtwork: coldPoster,
                          pendingMetadata: pendingMetadata,
                        ),
                        if (heroActions != null) ...[
                          SizedBox(height: compact ? 18 : 24),
                          // Keep the stationary glass controls out of repaints
                          // as the synopsis below expands or collapses.
                          RepaintBoundary(child: heroActions!),
                        ],
                        if (nextAiring != null) ...[
                          const SizedBox(height: 16),
                          nextAiring!,
                        ],
                      ],
                    ),
                  ),
                ),
                if (topTrailingAction != null)
                  Positioned(
                    top: isPortraitPhone ? 5 : mediaTopInset + 5,
                    right: 8 + windowControlsTrailingInset,
                    child: topTrailingAction!,
                  ),
              ],
            ),

            // The synopsis, below the block whose height sizes the picture,
            // so opening it lengthens the page rather than the picture.
            if (story != null)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  _side,
                  compact ? 18 : 28,
                  _side,
                  0,
                ),
                // Held to a readable measure rather than run to the width
                // of the window, where the eye loses its way back to the
                // start of the next line.
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 880),
                  child: story!,
                ),
              ),

            SizedBox(height: compact ? 24 : 44),

            // Everything else about the anime, on solid ground.
            Padding(
              padding: EdgeInsets.fromLTRB(
                _side,
                0,
                _side,
                lazy == null ? _side : 0,
              ),
              child: child,
            ),
          ],
        );

        final view = MouseDragRefreshIndicator(
          onRefresh: onRefresh,
          child: lazy == null
              ? SingleChildScrollView(
                  key: const PageStorageKey<String>('desktop-details-info-tab'),
                  physics: const AlwaysScrollableScrollPhysics(),
                  child: page,
                )
              : CustomScrollView(
                  key: const PageStorageKey<String>('desktop-details-info-tab'),
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: <Widget>[
                    SliverToBoxAdapter(child: RepaintBoundary(child: page)),
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(_side, 0, _side, _side),
                      sliver: SliverMainAxisGroup(slivers: lazy),
                    ),
                  ],
                ),
        );
        if (compact) {
          phone = (
            width: constraints.maxWidth,
            viewport: viewport,
            top: mediaTopInset,
            view: view,
          );
        }
        return view;
      },
    );
  }

  /// Phones and Windows keep the poster on the right with RTL information.
  /// Other desktop platforms retain their existing left-hand layout.
  Widget _withPoster(
    BuildContext context,
    String? posterUrl,
    Widget title, {
    required bool awaitingMetadata,
    required bool coldArtwork,
    required bool pendingMetadata,
  }) {
    final direction = _rightAlignedHeader
        ? TextDirection.rtl
        : TextDirection.ltr;
    final info = Directionality(textDirection: direction, child: title);
    if (!showPoster) {
      return Align(alignment: Alignment.centerLeft, child: info);
    }
    final colors = Theme.of(context).colorScheme;
    final size = MediaQuery.sizeOf(context);
    final isPortraitPhone = compact && size.height > size.width;
    final posterWidth = _posterWidthFor(context);
    final posterHeight = _posterHeightFor(context);
    final artworkUrl = posterUrl ?? '';
    final artworkMalId = displayItem.artworkLookupMalId;
    final artworkTitle = displayItem.artworkLookupTitle;
    final artworkLabel = catalogDisplayTitle(context, displayItem);
    final artworkIsManga = manga;
    final artworkPlaceholder = colors.surfaceContainerHighest;
    Widget posterLoading() => _heroArtworkLoading(
      artworkPlaceholder,
      backdrop: false,
      shimmer: coldArtwork,
    );
    final waitOnPosterMetadata = coldArtwork && pendingMetadata;
    final poster = GestureDetector(
      key: const ValueKey<String>('details-hero-poster'),
      behavior: HitTestBehavior.opaque,
      onTap: onPosterTap,
      child: Container(
        width: posterWidth,
        height: posterHeight,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(compact ? 10 : 14),
          border: Border.all(color: colors.onSurface.withValues(alpha: 0.12)),
          boxShadow: const [
            BoxShadow(
              color: Color(0x66000000),
              blurRadius: 24,
              offset: Offset(0, 10),
            ),
          ],
        ),
        // Keep the tap handler current but retain the image subtree while
        // its inputs stay unchanged. ArtworkDecode still watches DPR and quality.
        child: HookBuilder(
          builder: (_) => useMemoized(
            () => awaitingMetadata
                ? posterLoading()
                : ArtworkDecode(
              paintedWidth: posterWidth,
              sizeHighQualityToDisplay: true,
              builder: (BuildContext context, int? decodeWidth) =>
                  FallbackPosterImage(
                    imageUrl: artworkUrl,
                    quietNativeDisk: true,
                    reuseDecodedCache: true,
                    showLoadingWhileResolvingEmpty: true,
                    malId: artworkMalId,
                    title: artworkTitle,
                    manga: artworkIsManga,
                    fit: BoxFit.cover,
                    memCacheWidth: decodeWidth,
                    placeholder: (_) => posterLoading(),
                    errorWidget: (_) =>
                        waitOnPosterMetadata
                        ? posterLoading()
                        : ThumbnailErrorPlaceholder(label: artworkLabel),
                  ),
            ),
            [
              artworkUrl,
              artworkMalId,
              artworkTitle,
              artworkLabel,
              artworkIsManga,
              artworkPlaceholder,
              posterWidth,
              awaitingMetadata,
              coldArtwork,
              waitOnPosterMetadata,
            ],
          ),
        ),
      ),
    );
    return Row(
      textDirection: direction,
      crossAxisAlignment: isPortraitPhone
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.end,
      children: [
        poster,
        SizedBox(width: compact ? 14 : 28),
        Expanded(key: const ValueKey<String>('details-hero-info'), child: info),
      ],
    );
  }

  Future<void> _copyAnimeTitle(BuildContext context) async {
    await Clipboard.setData(
      ClipboardData(text: catalogDisplayTitle(context, displayItem)),
    );
    await HapticFeedback.selectionClick();

    if (!context.mounted) {
      return;
    }

    notificationServiceOf(context).showSuccess(
      appText(context, english: 'Title copied', arabic: 'تم نسخ العنوان'),
    );
  }

  Widget _stableLogo(String url, Color textColor) => HookBuilder(
    builder: (context) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      // Metadata, sync events and synopsis layout need not recreate OctoImage
      // or its image handler. Retain every input used by its text fallback.
      final name = catalogDisplayTitle(context, displayItem);
      return useMemoized(() => _buildLogo(url, textColor, dpr), [
        url,
        textColor,
        compact,
        name,
        _rightAlignedHeader,
        dpr,
        defaultTargetPlatform,
      ]);
    },
  );

  Widget _buildLogo(String url, Color textColor, double dpr) {
    final height = compact ? 56.0 : 96.0;
    final decodeHeight = (height * dpr * 1.25).ceil();
    return OctoImage(
      image: !kIsWeb && defaultTargetPlatform != TargetPlatform.windows
          ? QueuedPosterImageProvider.defaultCacheDisk(url)
          : CachedNetworkImageProvider(url),
      // A contain-fit logo cannot paint taller than this. Keep 25% physical
      // pixel headroom and its aspect ratio, including unusually wide logos.
      height: height,
      memCacheHeight: decodeHeight,
      alignment: AlignmentDirectional.centerStart,
      fit: BoxFit.contain,
      fadeInDuration: const Duration(milliseconds: 500),
      fadeOutDuration: const Duration(milliseconds: 1000),
      // The fallback remains unconstrained by the logo's height so a long
      // title never loses its last line. Do not use CachedNetworkImage's
      // imageBuilder: it hands back the original, not the resized image.
      placeholderBuilder: (context) => _buildTitle(context, textColor),
      errorBuilder: (context, _, _) => _buildTitle(context, textColor),
    );
  }

  Widget _buildTitle(BuildContext context, Color textColor) {
    final name = catalogDisplayTitle(context, displayItem);
    return Text(
      name,
      maxLines: compact ? 3 : 2,
      overflow: TextOverflow.ellipsis,
      textDirection: _rightAlignedHeader && Bidi.detectRtlDirectionality(name)
          ? TextDirection.rtl
          : TextDirection.ltr,
      textAlign: _rightAlignedHeader ? TextAlign.right : TextAlign.start,
      style: TextStyle(
        color: textColor,
        fontSize: compact ? 22 : 44,
        fontWeight: FontWeight.bold,
        height: 1.1,
        letterSpacing: -0.5,
      ),
    );
  }
}

class _ColdHeroArtwork {
  bool banner = false;
  bool poster = false;
}

Widget _heroArtworkLoading(
  Color color, {
  required bool backdrop,
  required bool shimmer,
}) => shimmer
    ? SizedBox.expand(
        child: ShimmerPlaceholder.rectangular(
          key: ValueKey(
            backdrop ? 'details-banner-loading' : 'details-poster-loading',
          ),
        ),
      )
    : ColoredBox(color: color);

/// Keep the existing artwork geometry on frame one without initializing
/// any banner loader, decoder or fallback lookup until the route is mounted.
class _AfterFirstDetailsFrame extends StatefulWidget {
  const _AfterFirstDetailsFrame({
    required this.placeholder,
    required this.child,
  });

  final Widget placeholder;
  final Widget child;

  @override
  State<_AfterFirstDetailsFrame> createState() => _AfterFirstDetailsFrameState();
}

class _AfterFirstDetailsFrameState extends State<_AfterFirstDetailsFrame> {
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _ready = true);
    });
  }

  @override
  Widget build(BuildContext context) => _ready
      ? widget.child
      : KeyedSubtree(
          key: const ValueKey('details-banner-deferred'),
          child: widget.placeholder,
        );
}
