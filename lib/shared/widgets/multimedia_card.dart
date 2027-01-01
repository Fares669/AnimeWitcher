import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_hooks/flutter_hooks.dart';

import 'poster_plate.dart';

import 'package:animewitcher/l10n/generated/app_localizations.dart';

import '../../core/domain/entity/multimedia_item.dart';
import '../../core/router/app_router.dart';
import '../../features/details/presentation/widgets/anime_quick_preview.dart';
import 'native_details_warmup.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/artwork_quality.dart';
import '../../core/utils/catalog_rating.dart';
import '../../core/utils/airing_time.dart';
import '../../core/utils/catalog_label.dart';
import '../../core/utils/catalog_title.dart';
import '../../core/utils/catalog_vocabulary.dart';
import '../../core/utils/catalog_episode_display.dart';
import '../../core/utils/image_fallbacks.dart';
import '../../core/utils/localized_text.dart';
import '../../core/utils/responsive_breakpoints.dart';
import 'card_flight.dart';
import 'cards_wrapper.dart';
import 'fallback_poster_image.dart';
import 'thumbnail_error_placeholder.dart';
import 'touch_long_press_feedback.dart';

/// Shared poster + caption metrics so rails and grids reserve the same space.
/// Hero tag for a card keyed by the item's url:
/// '<scope>_<url>_<index>'. Every catalogue builds its tags through
/// one of these two helpers so the formats stay consistent.
String heroTagWithUrl(String scope, MultimediaItem item, int index) =>
    '${scope}_${item.url}_$index';

/// Hero tag for a card keyed by the item's id:
/// '<scope>_<id>_<index>', or '<scope>-<id>-<index>' when [dashed].
String heroTagWithId(
  String scope,
  MultimediaItem item,
  int index, {
  bool dashed = false,
}) => dashed ? '$scope-${item.id}-$index' : '${scope}_${item.id}_$index';

Object multimediaCardFlightIdentity(MultimediaItem item) =>
    (item.provider, item.url, item.contentType);

class MultimediaCardLayout {
  static const double captionHeight = 46;
  static const double posterRadius = 12;
  static const double portraitGridAspectRatio = 0.52;
  static const double landscapeGridAspectRatio = 1.12;
  static const double desktopPortraitGridAspectRatio = 0.54;
  static const double airingBadgeFontSize = 12;
  static const double largeAiringBadgeFontSize = 24;
  static const captionPadding = EdgeInsetsDirectional.only(
    top: 6,
    start: 2,
    end: 2,
  );
  static const double captionGap = 2;
  static const double animeCaptionLineHeight = 1.2;

  /// Character cards reserve less room below the poster because they only
  /// render one name line, while anime cards reserve title + type space.
  static const double characterGridAspectRatio = 0.58;

  /// Search is the mobile catalog reference: every portrait anime grid uses
  /// these metrics so the same poster has the same physical size everywhere.
  static const int handsetPortraitGridColumns = 3;
  static const double handsetPortraitGridHorizontalPadding = 12;
  static const double handsetPortraitGridCrossAxisSpacing = 10;
  static const double handsetPortraitGridMainAxisSpacing = 14;
  static const double handsetLandscapeGridHorizontalPadding = 8;

  static double catalogGridHorizontalPadding(
    BuildContext context, {
    double fallback = 16,
  }) {
    if (context.isHandsetLandscape)
      return handsetLandscapeGridHorizontalPadding;
    if (context.isHandset) return handsetPortraitGridHorizontalPadding;
    return fallback;
  }

  static double catalogGridCrossAxisSpacing(
    BuildContext context, {
    double fallback = 16,
  }) {
    if (context.isHandsetLandscape) {
      return ResponsiveBreakpoints.handsetLandscapeGridMaxSpacing;
    }
    if (context.isHandset) return handsetPortraitGridCrossAxisSpacing;
    return fallback;
  }

  static double catalogGridMainAxisSpacing(
    BuildContext context, {
    double fallback = 16,
  }) {
    if (context.isHandsetLandscape) {
      return ResponsiveBreakpoints.handsetLandscapeGridMaxSpacing;
    }
    if (context.isHandset) return handsetPortraitGridMainAxisSpacing;
    return fallback;
  }

  /// Standard portrait catalogue tracks, with explicit poster variants.
  static SliverGridDelegate portraitCatalogGridDelegate(
    BuildContext context, {
    required double horizontalPadding,
    double? maxCrossAxisExtent,
    double? childAspectRatio,
  }) {
    late final isDesktop = context.isDesktop;
    return ResponsiveBreakpoints.animeGridDelegate(
      context,
      maxCrossAxisExtent: maxCrossAxisExtent ?? (isDesktop ? 240 : 150),
      childAspectRatio:
          childAspectRatio ??
          gridAspectRatio(isPortrait: true, isDesktop: isDesktop),
      crossAxisSpacing: catalogGridCrossAxisSpacing(context),
      mainAxisSpacing: catalogGridMainAxisSpacing(context),
      handsetPortraitCrossAxisCount: handsetPortraitGridColumns,
      horizontalPadding: horizontalPadding,
    );
  }

  /// Grid geometry for ready character catalogs in Characters and Search.
  static SliverGridDelegate characterCatalogGridDelegate(
    BuildContext context, {
    required double horizontalPadding,
  }) => ResponsiveBreakpoints.animeGridDelegate(
    context,
    maxCrossAxisExtent: 140,
    childAspectRatio: characterGridAspectRatio,
    crossAxisSpacing: catalogGridCrossAxisSpacing(context, fallback: 12),
    mainAxisSpacing: catalogGridMainAxisSpacing(context, fallback: 14),
    handsetPortraitCrossAxisCount: handsetPortraitGridColumns,
    horizontalPadding: horizontalPadding,
  );

  /// Single source of truth for the poster width used by horizontal rails.
  ///
  /// Rails, their shimmer placeholders and the cards themselves must all
  /// agree on this number, otherwise the reserved row height does not match
  /// the painted card and the rail jitters as posters load. Pass the same
  /// [horizontalPadding] / [spacing] the rail uses for its own padding and
  /// inter-card gap.
  static double cardWidth(
    BuildContext context, {
    required bool isPortrait,
    double? horizontalPadding,
    double? spacing,
  }) {
    if (context.isHandsetLandscape) {
      return ResponsiveBreakpoints.handsetLandscapeAnimeCardWidth(
        context,
        horizontalPadding: horizontalPadding ?? 16,
        spacing: spacing ?? 8,
      );
    }
    if (context.isDesktopLandscape) {
      return ResponsiveBreakpoints.desktopLandscapeAnimeCardWidth(
        context,
        horizontalPadding: horizontalPadding ?? 16,
        spacing: spacing ?? 16,
      );
    }
    if (context.isDesktop) {
      return isPortrait ? 200.0 : 300.0;
    }
    return isPortrait ? 130.0 : 200.0;
  }

  static double posterAspectRatio({required bool isPortrait}) =>
      isPortrait ? 2 / 3 : 16 / 9;

  /// Font sizes shared by ready anime captions and their loading placeholders.
  static ({double title, double subtitle}) animeCaptionFontSizes(
    BuildContext context, {
    bool compact = false,
  }) {
    if (compact || context.isDesktopLandscape) {
      return (title: 12.0, subtitle: 10.0);
    }
    return context.isDesktop
        ? (title: 15.0, subtitle: 12.0)
        : (title: 13.0, subtitle: 11.0);
  }

  /// Height reserved for the default two-line anime caption.
  static double animeCaptionExtent(BuildContext context) {
    final sizes = animeCaptionFontSizes(context);
    final scaler = MediaQuery.textScalerOf(context);
    return captionPadding.top +
        scaler.scale(sizes.title) * animeCaptionLineHeight +
        captionGap +
        scaler.scale(sizes.subtitle) * animeCaptionLineHeight;
  }

  /// Character cards only have the name line under the image.
  static double characterCaptionExtent(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall;
    final fontSize = style?.fontSize ?? 12.0;
    return captionPadding.top + (fontSize * 1.15);
  }

  /// Horizontal home rails use the same total card aspect ratio as catalog
  /// grids. This keeps the home card height identical to Search/View All for a
  /// given width and prevents the home cards from looking shorter.
  static double listHeight(
    double cardWidth, {
    required bool isPortrait,
    bool isDesktop = false,
  }) {
    return cardWidth /
        gridAspectRatio(isPortrait: isPortrait, isDesktop: isDesktop);
  }

  static double gridAspectRatio({
    required bool isPortrait,
    bool isDesktop = false,
  }) {
    if (!isPortrait) return landscapeGridAspectRatio;
    return isDesktop ? desktopPortraitGridAspectRatio : portraitGridAspectRatio;
  }
}

// Keep Hero, Image and their TickerMode listeners outside the caption's
// layout builder. A covered route or retained tab must still mute its images,
// but that notification shouldn't relayout and repaint every whole card.
class _PosterAndCaption extends MultiChildRenderObjectWidget {
  _PosterAndCaption({
    required this.aspectRatio,
    required Widget poster,
    required Widget caption,
  }) : super(children: [poster, caption]);

  final double aspectRatio;

  @override
  _RenderPosterAndCaption createRenderObject(BuildContext context) =>
      _RenderPosterAndCaption(aspectRatio);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPosterAndCaption renderObject,
  ) {
    renderObject.aspectRatio = aspectRatio;
  }
}

class _PosterParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderPosterAndCaption extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _PosterParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _PosterParentData> {
  _RenderPosterAndCaption(this._aspectRatio);

  double _aspectRatio;
  set aspectRatio(double value) {
    if (_aspectRatio == value) return;
    _aspectRatio = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _PosterParentData) {
      child.parentData = _PosterParentData();
    }
  }

  @override
  void performLayout() {
    final width = constraints.maxWidth;
    final caption = lastChild!;
    // A scaled rating may use a second line only if the slot has room.
    caption.layout(
      BoxConstraints(
        minWidth: width,
        maxWidth: width,
        maxHeight: constraints.maxHeight,
      ),
      parentUsesSize: true,
    );
    // Grids and rails fill the available slot. A shrink-wrapped card
    // instead keeps its poster's natural portrait or landscape ratio.
    final height = constraints.hasBoundedHeight
        ? constraints.maxHeight - caption.size.height
        : width / _aspectRatio;
    firstChild!.layout(BoxConstraints.tightFor(width: width, height: height));
    (caption.parentData! as BoxParentData).offset = Offset(0, height);
    size = constraints.hasBoundedHeight
        ? constraints.biggest
        : constraints.constrain(Size(width, height + caption.size.height));
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

class MultimediaCard extends StatelessWidget {
  final String? imageUrl;
  final String title;
  final String? _englishTitle;
  final DateTime? _publishedAt;
  final bool _isProviderCard;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  /// Changes selection, returning false if the action is no longer allowed.
  /// Only a genuine accepted touchscreen action earns a physical impact.
  final bool Function()? onSelectionLongPress;

  /// Non-null while selecting titles. Taps then toggle selection rather than
  /// opening details, and semantics report selected and unselected states.
  final bool? selection;

  /// Exposes the selection long press as a discrete keyboard action only in
  /// a shelf with selection controls.
  final bool enableKeyboardSelection;
  final String heroTag;
  final bool isPortrait;
  final FocusNode? focusNode;
  final bool compact;

  /// Shows the same poster shimmer used on home, view-all, and library
  /// while artwork is still downloading.
  final bool showImageLoadingShimmer;

  /// Fully formatted text supplied by the provider.
  ///
  /// This widget displays the string unchanged.
  final String? episodeBadge;

  /// Smaller gray line under the title: episode time or catalog type.
  final String? subtitle;

  /// Preferred catalog rating, using MAL -> IMDb -> AnimeWitcher priority.
  final CatalogRating? catalogRating;

  /// Release year drawn on the bottom-right of the poster.
  final int? year;

  final Object? _flightIdentity;
  // The ready catalogue item retains native identity/synopsis/banner metadata
  // for a quick preview; constructing the card never requests its artwork.
  final MultimediaItem? _previewItem;
  final CardFlightSourceRegistry? flightSourceRegistry;
  final CatalogCardAiring? _airingTiming;
  final DateTime Function() _airingClock;

  /// Optional theme-accent badge at the top-right (`مدبلج`, relation, …).
  final String? posterBadge;

  /// MyAnimeList id, used only to find replacement artwork when the
  /// catalog's poster host cannot be reached.
  final int? malId;

  /// The name to search by when there is no id: the English title where the
  /// catalog has one, since the displayed Arabic name is a transliteration
  /// that other services do not index.
  final String lookupTitle;

  /// Looks replacement artwork up as a manga rather than an anime.
  final bool manga;

  /// Marker for a confirmed Watching title in the Home release preview.
  final bool highlightWatching;

  /// Keeps the already-open franchise work visible without reopening it.
  final bool isCurrentWork;

  const MultimediaCard({
    super.key,
    required this.imageUrl,
    required this.title,
    required this.onTap,
    this.onLongPress,
    this.onSelectionLongPress,
    this.selection,
    required this.heroTag,
    this.isPortrait = true,
    this.focusNode,
    this.compact = false,
    this.episodeBadge,
    this.showImageLoadingShimmer = true,
    this.subtitle,
    this.catalogRating,
    this.year,
    this.posterBadge,
    this.malId,
    this.lookupTitle = '',
    this.manga = false,
    this.highlightWatching = false,
    this.isCurrentWork = false,
    MultimediaItem? previewItem,
  }) : enableKeyboardSelection = false,
       _englishTitle = null,
       _publishedAt = null,
       _isProviderCard = false,
       _flightIdentity = null,
       _previewItem = previewItem,
       flightSourceRegistry = null,
       _airingTiming = null,
       _airingClock = DateTime.now;

  MultimediaCard.fromItem({
    super.key,
    required MultimediaItem item,
    required this.heroTag,
    required this.onTap,
    this.onLongPress,
    this.onSelectionLongPress,
    this.selection,
    this.enableKeyboardSelection = false,
    this.focusNode,
    this.compact = false,
    this.isPortrait = true,
    this.showImageLoadingShimmer = true,
    bool showRelationBadge = false,
    MultimediaCardTiming timing = MultimediaCardTiming.catalog,
    DateTime Function() airingClock = DateTime.now,
    this.highlightWatching = false,
    this.isCurrentWork = false,
    this.flightSourceRegistry,
  }) : _previewItem = item,
       _flightIdentity = flightSourceRegistry == null
           ? (item.provider, item.url)
           : multimediaCardFlightIdentity(item),
       imageUrl = AppImageFallbacks.poster(item.posterUrl),
       malId = item.artworkLookupMalId,
       lookupTitle = item.artworkLookupTitle,
       manga = item.contentType == MultimediaContentType.manga,
       title = item.title,
       _englishTitle = catalogEnglishTitle(item),
       _publishedAt = item.publishedAt,
       _isProviderCard = true,
       episodeBadge = item.episodeBadge,
       subtitle = multimediaCardSubtitle(item),
       catalogRating = preferredCatalogRating(item),
       year = multimediaCardYear(item),
       _airingTiming = multimediaCardAiring(item, timing),
       _airingClock = airingClock,
       posterBadge = multimediaCardPosterBadge(
         item,
         showRelationBadge: showRelationBadge,
       );

  @override
  Widget build(BuildContext context) {
    final date = _airingTiming?.date;
    if (date != null && date.isAfter(_airingClock())) {
      return _AiringCardClock(
        date: date,
        now: _airingClock,
        builder: _buildWithCountdown,
      );
    }
    return _buildWithCountdown(context, null);
  }

  Widget _buildWithCountdown(BuildContext context, String? countdown) {
    final cardWidth = MultimediaCardLayout.cardWidth(
      context,
      isPortrait: isPortrait,
    );
    final english = appUsesEnglish(context);
    final displayTitle = english ? _englishTitle ?? title : title;
    final badgeText = episodeBadge == null || episodeBadge!.trim().isEmpty
        ? null
        : english
        ? englishCatalogEpisodeLabel(episodeBadge!)
        : episodeBadge;
    final normalizedPosterBadge = posterBadge?.trim();
    final cornerBadge = isCurrentWork
        ? appText(context, english: 'Current title', arabic: 'العمل الحالي')
        : normalizedPosterBadge == null || normalizedPosterBadge.isEmpty
        ? null
        : english
        ? _englishCatalogCornerBadge(normalizedPosterBadge)
        : normalizedPosterBadge;
    final rawSubtitle = subtitle?.trim();
    final normalizedSubtitle = !english || !_isProviderCard
        ? rawSubtitle
        : badgeText != null
        ? _englishCatalogueReleaseTime(context, _publishedAt)
        : rawSubtitle == null
        ? null
        : catalogEnglishLabel('types', rawSubtitle);
    final airingDirection = AppLocalizations.of(context)?.localeName == 'en'
        ? TextDirection.ltr
        : TextDirection.rtl;
    final captionIsAiring = countdown != null && _airingTiming!.inCaption;
    final caption = captionIsAiring
        ? countdown
        : normalizedSubtitle == null || normalizedSubtitle.isEmpty
        ? null
        : normalizedSubtitle;
    final posterAiring = captionIsAiring ? null : countdown;
    final yearText = _airingTiming != null || year == null || year! <= 0
        ? null
        : '$year';

    final art = (
      width: cardWidth,
      url: imageUrl?.trim() ?? '',
      malId: malId,
      lookup: lookupTitle.isNotEmpty ? lookupTitle : title,
      manga: manga,
      seed: title,
      label: displayTitle,
      shimmer: showImageLoadingShimmer,
      lowRam: artworkUsesLowRamAndroid,
      desktop: ResponsiveBreakpoints.isDesktopPlatform(),
    );
    final imageWidget = Hero(
      tag: heroTag,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(MultimediaCardLayout.posterRadius),
        // Every card goes through the poster widget, including one with no
        // catalog artwork at all: it falls back to the same placeholder this
        // used to pick directly, and it is the piece that knows how to look
        // a missing poster up and repaint when that switch is flipped.
        child: HookBuilder(
          builder: (_) => useMemoized(
            () => ArtworkDecode(
              paintedWidth: art.width,
              sizeHighQualityToDisplay: true,
              builder: (_, decodeWidth) => _buildPoster(
                art.url,
                displayTitle: art.label,
                decodeWidth: decodeWidth,
                malId: art.malId,
                lookup: art.lookup,
                manga: art.manga,
                seed: art.seed,
                shimmer: art.shimmer,
              ),
            ),
            [art],
          ),
        ),
      ),
    );

    final sizes = MultimediaCardLayout.animeCaptionFontSizes(
      context,
      compact: compact,
    );
    final isLight = Theme.of(context).brightness == Brightness.light;
    final titleTextStyle = TextStyle(
      color: isLight
          ? const Color(0xFF111111)
          : Colors.white.withValues(alpha: 0.92),
      fontSize: sizes.title,
      fontWeight: FontWeight.w600,
      height: MultimediaCardLayout.animeCaptionLineHeight,
    );
    final subtitleTextStyle = TextStyle(
      color: isLight
          ? const Color(0xFF1A1A1A)
          : Colors.white.withValues(alpha: 0.45),
      fontSize: sizes.subtitle,
      fontWeight: FontWeight.w500,
      height: MultimediaCardLayout.animeCaptionLineHeight,
    );

    final semanticParts = <String>[
      displayTitle,
      if (highlightWatching)
        appText(
          context,
          english: 'Currently watching',
          arabic: 'أشاهده حاليًا',
        ),
    ];
    if (badgeText != null) semanticParts.add(badgeText);
    if (cornerBadge != null) semanticParts.add(cornerBadge);
    if (yearText != null) semanticParts.add(yearText);
    if (posterAiring != null) semanticParts.add(posterAiring);
    if (caption != null) semanticParts.add(caption);
    if (catalogRating case final rating?) {
      final source = switch (rating.source) {
        CatalogRatingSource.mal => 'MAL',
        CatalogRatingSource.imdb => 'IMDb',
        CatalogRatingSource.animeWitcher => appText(
          context,
          english: 'AnimeWitcher rating',
          arabic: 'تقييم انمي ويتشر',
        ),
      };
      semanticParts.add('$source ${formatCatalogRatingScore(rating.score)}');
    }
    final semanticLabel = semanticParts.join(english ? ', ' : '، ');
    final card = SizedBox(
      width: cardWidth,
      child: _buildCard(
        context,
        imageWidget: imageWidget,
        displayTitle: displayTitle,
        titleTextStyle: titleTextStyle,
        subtitleTextStyle: subtitleTextStyle,
        badgeText: badgeText,
        cornerBadge: cornerBadge,
        posterAiring: posterAiring,
        airingDirection: airingDirection,
        yearText: yearText,
        caption: caption,
        captionIsAiring: captionIsAiring,
      ),
    );
    final item = _previewItem;
    Widget warm(Widget child) => item == null
        ? child
        : NativeDetailsWarmup(item: item, child: child);

    if (isCurrentWork) {
      return warm(Semantics(
        selected: true,
        label: semanticLabel,
        child: ExcludeSemantics(child: RepaintBoundary(child: card)),
      ));
    }

    // Existing selection/long-press menus own their gestures. Only an
    // ordinary native title card gets the catalogue's default quick preview.
    final preview = item != null &&
            selection == null &&
            onLongPress == null &&
            onSelectionLongPress == null &&
            canOpenAnimeQuickPreview(item)
        ? item
        : null;
    final defaultPreview = preview != null;
    final select = onSelectionLongPress;
    final VoidCallback? effectiveLongPress = preview == null
        ? select ?? onLongPress
        : () => unawaited(_openQuickPreview(context, preview));
    final VoidCallback? touchLongPress;
    if (select != null) {
      touchLongPress = () {
        if (select() && context.mounted) {
          TouchLongPressFeedback.confirm(context);
        }
      };
    } else {
      touchLongPress = preview == null
          ? null
          : () => unawaited(
              _openQuickPreview(context, preview, touchLongPress: true),
            );
    }

    // A card can move while open. Detach the captured box if another title
    // recycles its slot, but retain focus when only the index changes.
    return warm(Semantics(
      key: ValueKey(('poster', _flightIdentity ?? heroTag)),
      button: true,
      label: semanticLabel,
      hint: selection == null
          ? AppLocalizations.of(context)?.viewDetails ?? 'عرض التفاصيل'
          : appText(
              context,
              english: 'Toggle selection',
              arabic: 'تبديل التحديد',
            ),
      selected: selection,
      onTap: selection == null
          ? () => CardFlight.run(context, onTap, identity: heroTag)
          : onTap,
      onLongPress: effectiveLongPress,
      child: ExcludeSemantics(
        child: RepaintBoundary(
          child: CardsWrapper(
            onTap: onTap,
            onLongPress: effectiveLongPress,
            onTouchLongPress: touchLongPress,
            onSecondaryTap: defaultPreview ? effectiveLongPress : null,
            onKeyboardContextAction: defaultPreview || enableKeyboardSelection
                ? effectiveLongPress
                : null,
            openWithCardFlight: selection == null,
            focusNode: focusNode,
            scaleFactor: 1.05,
            retainChildOnScale: true,
            flightSourceRegistry: flightSourceRegistry,
            flightSourceIdentity: flightSourceRegistry == null
                ? null
                : _flightIdentity,
            child: card,
          ),
        ),
      ),
    ));
  }

  Future<void> _openQuickPreview(
    BuildContext context,
    MultimediaItem item, {
    bool touchLongPress = false,
  }) async {
    final navigator = Navigator.of(context, rootNavigator: true);
    final open = await CardFlight.run(
      context,
      () => showAnimeQuickPreview(
        context,
        item,
        touchLongPress: touchLongPress,
      ),
      identity: heroTag,
    );
    if (!open || !navigator.mounted) return;

    if (context.mounted) {
      final widget = context.widget;
      final card = widget is MultimediaCard
          ? widget
          : context.findAncestorWidgetOfExactType<MultimediaCard>();
      final current = card?._previewItem;
      if (card != null &&
          current != null &&
          multimediaCardFlightIdentity(current) ==
              multimediaCardFlightIdentity(item) &&
          card.selection == null) {
        // Use the exact existing card action (and the normal opening flight)
        // once the preview has left the navigation stack.
        CardFlight.run(context, card.onTap, identity: card.heroTag);
        return;
      }
    }
    // A list update can recycle/remove the source while its modal is open.
    // The selected action still belongs to the originally previewed work,
    // never to whichever tile may have reused that index.
    await item.openCatalogDetails(navigator.context);
  }

  static Widget _buildPoster(
    String imageUrl, {
    required String displayTitle,
    required int? decodeWidth,
    required int? malId,
    required String lookup,
    required bool manga,
    required String seed,
    required bool shimmer,
  }) {
    final queued = !kIsWeb &&
        (artworkUsesLowRamAndroid ||
            (ResponsiveBreakpoints.isDesktopPlatform() &&
                !highQualityArtwork.value &&
                decodeWidth != null));
    return FallbackPosterImage(
      imageUrl: imageUrl,
      malId: malId,
      title: lookup,
      manga: manga,
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
      memCacheWidth: decodeWidth,
      queueStaticPosterDecode: queued,
      // Bounded non-queued art can decode from a cached native file without
      // copying its encoded bytes into Dart. Platform guards stay in the loader.
      quietNativeDisk: decodeWidth != null && !queued,
      filterQuality: FilterQuality.medium,
      // Harbor's plate: the card's own colour, from its title, until the
      // picture is in.
      placeholder: (context) => shimmer
          ? PosterPlate(seed: seed)
          : _buildImageLoadingCard(context),
      errorWidget: (context) => ThumbnailErrorPlaceholder(label: displayTitle),
    );
  }

  static Widget _buildImageLoadingCard(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [colors.surfaceContainerHighest, colors.surface],
        ),
      ),
      child: Center(
        child: Icon(
          Icons.movie_outlined,
          size: 32,
          color: colors.onSurfaceVariant.withValues(alpha: 0.45),
        ),
      ),
    );
  }

  Widget _buildPrimaryBadge(
    BuildContext context,
    String text, {
    TextDirection? countdownDirection,
  }) {
    final colors = Theme.of(context).colorScheme;
    final countdown = countdownDirection != null;
    final enlargedCountdown =
        countdown &&
        MediaQuery.textScalerOf(context)
                .scale(MultimediaCardLayout.airingBadgeFontSize) >=
            MultimediaCardLayout.largeAiringBadgeFontSize;
    return Container(
      constraints: countdown ? null : const BoxConstraints(maxWidth: 108),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: colors.primary,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        maxLines: countdown ? (enlargedCountdown ? 3 : 2) : 1,
        overflow: TextOverflow.ellipsis,
        textDirection: countdownDirection,
        textAlign: countdown ? TextAlign.start : null,
        style: TextStyle(
          color: colors.onPrimary,
          fontSize: countdown ? MultimediaCardLayout.airingBadgeFontSize : 11,
          height: countdown ? null : 1.1,
          fontWeight: countdown ? FontWeight.w700 : FontWeight.w800,
        ),
      ),
    );
  }

  Widget _buildWatchingIndicator(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Stack(
      key: const ValueKey('watching-poster-indicator'),
      alignment: Alignment.center,
      children: [
        // Back only the play cutout, so its contrast is independent of the
        // artwork without changing the icon silhouette or poster decoration.
        SizedBox.square(
          dimension: 14,
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: colors.onPrimary,
            ),
          ),
        ),
        Icon(Icons.play_circle_fill_rounded, size: 24, color: colors.primary),
      ],
    );
  }

  Widget _buildPosterStack(
    BuildContext context, {
    required Widget imageWidget,
    required String? badgeText,
    required String? cornerBadge,
    required String? posterAiring,
    required TextDirection airingDirection,
    required String? yearText,
  }) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(MultimediaCardLayout.posterRadius),
      child: Stack(
        fit: StackFit.expand,
        children: [
          imageWidget,
          if (cornerBadge != null || highlightWatching)
            Positioned(
              top: 6,
              left: 6,
              right: 6,
              child: IgnorePointer(
                child: Row(
                  // Keep the status in the physical top-right in either
                  // direction. The ordinary tag also respects the same inset.
                  textDirection: TextDirection.ltr,
                  mainAxisAlignment: MainAxisAlignment.end,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (cornerBadge != null)
                      Flexible(child: _buildPrimaryBadge(context, cornerBadge)),
                    if (highlightWatching) ...[
                      if (cornerBadge != null) const SizedBox(width: 4),
                      _buildWatchingIndicator(context),
                    ],
                  ],
                ),
              ),
            ),
          if (badgeText != null)
            Positioned(
              right: 6,
              bottom: 6,
              child: _buildPrimaryBadge(context, badgeText),
            )
          else if (posterAiring != null)
            Positioned(
              left: 7,
              right: 7,
              bottom: 6,
              child: Align(
                alignment: Alignment.centerRight,
                child: _buildPrimaryBadge(
                  context,
                  posterAiring,
                  countdownDirection: airingDirection,
                ),
              ),
            )
          else if (yearText != null)
            Positioned(
              right: 7,
              bottom: 6,
              child: Text(
                yearText,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  shadows: [
                    Shadow(
                      color: Colors.black87,
                      blurRadius: 6,
                      offset: Offset(0, 1),
                    ),
                  ],
                ),
              ),
            ),
          if (selection case final selected?) ...[
            if (selected)
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primary
                          .withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(
                        MultimediaCardLayout.posterRadius,
                      ),
                      border: Border.all(
                        color: Theme.of(context).colorScheme.primary,
                        width: 2,
                      ),
                    ),
                  ),
                ),
              ),
            Positioned(
              top: 6,
              left: 6,
              child: IgnorePointer(
                child: _PosterSelectionMark(selected: selected),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCatalogSourceBadge({
    required Key key,
    required String label,
    required Color backgroundColor,
    required Color foregroundColor,
    required TextStyle subtitleTextStyle,
  }) {
    final sourceSize = ((subtitleTextStyle.fontSize ?? 11) - 2)
        .clamp(7.5, 10.0)
        .toDouble();
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 3.5, vertical: 1),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(3.5),
      ),
      child: Text(
        label,
        maxLines: 1,
        style: subtitleTextStyle.copyWith(
          color: foregroundColor,
          fontSize: sourceSize,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.25,
          height: 1,
        ),
      ),
    );
  }

  Widget _buildCatalogRating(TextStyle subtitleTextStyle) {
    final rating = catalogRating!;
    final score = Text(
      formatCatalogRatingScore(rating.score),
      maxLines: 1,
      style: subtitleTextStyle,
    );

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: switch (rating.source) {
        CatalogRatingSource.mal => <Widget>[
          _buildCatalogSourceBadge(
            key: const Key('catalog-rating-mal-source'),
            label: 'MAL',
            backgroundColor: const Color(0xFF2E51A2),
            foregroundColor: Colors.white,
            subtitleTextStyle: subtitleTextStyle,
          ),
          const SizedBox(width: 4),
          score,
        ],
        CatalogRatingSource.imdb => <Widget>[
          _buildCatalogSourceBadge(
            key: const Key('catalog-rating-imdb-source'),
            label: 'IMDb',
            backgroundColor: const Color(0xFFF5C518),
            foregroundColor: Colors.black,
            subtitleTextStyle: subtitleTextStyle,
          ),
          const SizedBox(width: 4),
          score,
        ],
        CatalogRatingSource.animeWitcher => <Widget>[
          Icon(
            Icons.star_rounded,
            key: const Key('catalog-rating-witcher-source'),
            size: (subtitleTextStyle.fontSize ?? 11) + 3,
            color: AppTheme.animeWitcherAccent,
          ),
          const SizedBox(width: 3),
          score,
        ],
      },
    );
  }

  Widget _buildCaption({
    required String displayTitle,
    required TextStyle titleTextStyle,
    required TextStyle subtitleTextStyle,
    required String? caption,
    required TextDirection captionDirection,
    required BoxConstraints constraints,
    required TextScaler scaler,
  }) {
    final hasRating = catalogRating != null;
    final subtitleSize = subtitleTextStyle.fontSize ?? 11;
    final scaledSize = scaler.scale(subtitleSize);
    const lineHeight = MultimediaCardLayout.animeCaptionLineHeight;
    final subtitleHeight =
        scaledSize * (subtitleTextStyle.height ?? lineHeight);
    const padding = MultimediaCardLayout.captionPadding;
    final contentWidth = (constraints.maxWidth - padding.horizontal)
        .clamp(0.0, double.infinity)
        .toDouble();

    // Leave one compact row at ordinary sizes. When a scaled source, score
    // and category compete for a narrow slot, give the rating a separate
    // line if the bounded card can still display its poster.
    final stackRating =
        hasRating &&
        caption != null &&
        scaledSize > subtitleSize &&
        contentWidth < 8 * scaledSize &&
        constraints.maxHeight >=
            padding.top +
                MultimediaCardLayout.captionGap +
                scaler.scale(titleTextStyle.fontSize!) * lineHeight +
                2 * subtitleHeight +
                24;
    final gap = contentWidth.clamp(0.0, 8.0).toDouble();
    final label = caption == null
        ? null
        : Text(
            caption,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textDirection: captionDirection,
            textAlign: TextAlign.left,
            style: subtitleTextStyle,
          );

    Widget rating(double width) => ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: _buildCatalogRating(subtitleTextStyle),
      ),
    );

    return Padding(
      padding: padding,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              displayTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.left,
              style: titleTextStyle,
            ),
            const SizedBox(height: MultimediaCardLayout.captionGap),
            if (stackRating) SizedBox(height: subtitleHeight, child: label),
            SizedBox(
              height: subtitleHeight,
              child: !hasRating
                  ? label
                  : label == null || stackRating
                  ? rating(contentWidth)
                  : Row(
                      children: [
                        Flexible(child: label),
                        SizedBox(width: gap),
                        rating((contentWidth - gap) * 0.72),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCard(
    BuildContext context, {
    required Widget imageWidget,
    required String displayTitle,
    required TextStyle titleTextStyle,
    required TextStyle subtitleTextStyle,
    required String? badgeText,
    required String? cornerBadge,
    required String? posterAiring,
    required TextDirection airingDirection,
    required String? yearText,
    required String? caption,
    required bool captionIsAiring,
  }) {
    final poster = _buildPosterStack(
      context,
      imageWidget: imageWidget,
      badgeText: badgeText,
      cornerBadge: cornerBadge,
      posterAiring: posterAiring,
      airingDirection: airingDirection,
      yearText: yearText,
    );
    return _PosterAndCaption(
      aspectRatio: MultimediaCardLayout.posterAspectRatio(
        isPortrait: isPortrait,
      ),
      poster: poster,
      caption: LayoutBuilder(
        builder: (context, constraints) => _buildCaption(
          displayTitle: displayTitle,
          titleTextStyle: titleTextStyle,
          subtitleTextStyle: subtitleTextStyle,
          caption: caption,
          captionDirection: captionIsAiring
              ? airingDirection
              : TextDirection.ltr,
          constraints: constraints,
          scaler: MediaQuery.textScalerOf(context),
        ),
      ),
    );
  }
}

class _PosterSelectionMark extends StatelessWidget {
  const _PosterSelectionMark({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? colors.primary : colors.surfaceContainerHigh,
      ),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Icon(
          selected ? Icons.check_rounded : Icons.radio_button_unchecked_rounded,
          size: 18,
          color: selected ? colors.onPrimary : colors.onSurface,
        ),
      ),
    );
  }
}

/// Only currently scheduled cards mount a clock. Parked screens and hidden
/// apps cancel it, and an entry stops waking as soon as its deadline elapses.
class _AiringCardClock extends StatefulWidget {
  const _AiringCardClock({
    required this.date,
    required this.now,
    required this.builder,
  });

  final DateTime date;
  final DateTime Function() now;
  final Widget Function(BuildContext, String?) builder;

  @override
  State<_AiringCardClock> createState() => _AiringCardClockState();
}

/// One binding observer serves the currently visible airing-card clocks.
/// Retained covered routes keep their widget state, but not an entry in this
/// observer. Register/unregister once for the first/last visible clock,
/// rather than removing N individual observers from Flutter's observer list.
class _AiringCardLifecycle with WidgetsBindingObserver {
  static final instance = _AiringCardLifecycle();
  final _cards = <_AiringCardClockState>{};
  WidgetsBinding? _binding;

  void add(_AiringCardClockState card) {
    if (!_cards.add(card) || _cards.length != 1) return;
    final binding = WidgetsBinding.instance;
    _binding = binding;
    binding.addObserver(this);
  }

  void remove(_AiringCardClockState card) {
    if (!_cards.remove(card) || _cards.isNotEmpty) return;
    _binding?.removeObserver(this);
    _binding = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A card may leave or join the visible subtree during a notification.
    // Newly added cards sample the binding's current state on attachment.
    for (final card in List<_AiringCardClockState>.of(_cards)) {
      if (!_cards.contains(card)) continue;
      try {
        card._onAppLifecycleState(state);
      } catch (error, stack) {
        // Preserve Flutter's per-observer error isolation: one clock must
        // not prevent another visible card from receiving this notification.
        FlutterError.reportError(FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'airing card clock',
          context: ErrorDescription('while dispatching app lifecycle state'),
        ));
      }
    }
  }
}

class _AiringCardClockState extends State<_AiringCardClock> {
  Timer? _timer;
  bool _routeVisible = false;
  late bool _appVisible;

  static bool _isVisible(AppLifecycleState? state) =>
      state == null ||
      state == AppLifecycleState.resumed ||
      state == AppLifecycleState.inactive;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    _appVisible = _isVisible(binding.lifecycleState);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    if (_routeVisible != visible) {
      _routeVisible = visible;
      if (visible) {
        // The app may have changed state while this route was covered.
        _appVisible = _isVisible(WidgetsBinding.instance.lifecycleState);
        _AiringCardLifecycle.instance.add(this);
      } else {
        _AiringCardLifecycle.instance.remove(this);
      }
    }
    _schedule();
  }

  @override
  void didUpdateWidget(covariant _AiringCardClock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.date != oldWidget.date || widget.now != oldWidget.now) {
      _schedule();
    }
  }

  void _onAppLifecycleState(AppLifecycleState state) {
    if (!mounted || !_routeVisible) return;
    final visible = _isVisible(state);
    if (visible == _appVisible) return;
    _appVisible = visible;
    if (visible && _routeVisible) setState(() {});
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = null;
    if (!_routeVisible || !_appVisible) return;
    final remaining = widget.date.difference(widget.now());
    if (remaining <= Duration.zero) return;
    _timer = Timer(nextAiringLabelChange(remaining), () {
      if (!mounted) return;
      setState(() {});
      _schedule();
    });
  }

  @override
  void dispose() {
    _AiringCardLifecycle.instance.remove(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final remaining = widget.date.difference(widget.now());
    if (remaining <= Duration.zero) return widget.builder(context, null);
    final strings = AppLocalizations.of(context);
    // Keep the original Arabic long-wait form instead of applying ICU's
    // repeated "few" category to 103–110 days (and similar intervals).
    if (strings == null ||
        (strings.localeName == 'ar' && remaining.inDays > 100)) {
      return widget.builder(context, formatAiringCountdown(remaining));
    }
    final countdown = switch (remaining) {
      Duration(inDays: final days) when days > 0 => strings.airingInDays(days),
      Duration(inHours: final hours) when hours > 0 => strings.airingInHours(
        hours,
      ),
      Duration(inMinutes: final minutes) when minutes > 0 =>
        strings.airingInMinutes(minutes),
      _ => strings.airingInUnderMinute,
    };
    return widget.builder(context, countdown);
  }
}

String _englishCatalogCornerBadge(String raw) => switch (raw) {
  'السابق' || 'موسم سابق' => 'Previous',
  'التالي' || 'موسم لاحق' => 'Next',
  'قصة جانبية' => 'Side story',
  'عمل مشتق' => 'Spin-off',
  'نسخة بديلة' => 'Alternative',
  'ملخص' => 'Summary',
  'العمل الأصلي' => 'Parent story',
  'تجميعة' => 'Compilation',
  'اقتباس مرتبط' => 'Adaptation',
  'عمل مرتبط بالشخصيات' || 'عمل مرتبط' => 'Related',
  'شخصية رئيسية' => 'Main',
  'شخصية ثانوية' => 'Supporting',
  'شخصية' => 'Character',
  'مدبلج' => 'Dubbed',
  _ => catalogEnglishLabel('types', raw),
};

String? _englishCatalogueReleaseTime(BuildContext context, DateTime? date) {
  if (date == null) return null;
  final elapsed = DateTime.now().difference(date);
  if (elapsed.inMinutes < 1) return 'Just now';
  final labels = MaterialLocalizations.of(context);
  if (elapsed.inDays >= 30) return labels.formatShortDate(date.toLocal());
  final (amount, unit) = elapsed.inHours < 1
      ? (elapsed.inMinutes, 'minute')
      : elapsed.inDays < 1
      ? (elapsed.inHours, 'hour')
      : (elapsed.inDays, 'day');
  return '${labels.formatDecimal(amount)} $unit${amount == 1 ? '' : 's'} ago';
}
