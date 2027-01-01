import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/network/poster_cache.dart';
import '../../../../core/router/app_router.dart';

import '../../../../shared/widgets/card_flight.dart';
import '../../../../shared/widgets/multimedia_card.dart';
import '../view_all_screen.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/extensions/base_provider.dart';
import '../../../../core/extensions/home_section_titles.dart';
import '../../../../core/utils/catalog_label.dart';
import '../../../../core/utils/artwork_quality.dart';
import '../../../../core/utils/image_utils.dart';
import '../../../../core/utils/responsive_breakpoints.dart';
import 'home_poster_rail_layout.dart';
import 'home_shelf_rail.dart';

class MediaHorizontalList extends StatefulWidget {
  final String title;
  final List<MultimediaItem> mediaList;
  final ViewAllCategory category;
  final void Function(MultimediaItem)? onTap;
  final bool showViewAll;
  final VoidCallback? onViewAll;
  final MultimediaCardTiming? cardTiming;
  final String? heroTagPrefix;

  /// Stable section provenance, not a localized title or a hero/index tag.
  /// If omitted, a detached card cannot be reacquired by this shelf.
  final Object? flightShelfIdentity;
  final Future<ProviderMediaPage> Function(int offset)? loadViewAllPage;
  final int? initialViewAllOffset;
  final bool initialViewAllHasMore;
  final bool showWhenEmpty;
  final bool forcePortrait;
  final bool warmProviderPosters;
  final Set<MultimediaItem> highlightedWatching;
  final bool highlightWatchingInViewAll;

  /// The Home preview can pin a subset without changing View All's cursor
  /// and source order.
  final List<MultimediaItem>? viewAllSeed;

  const MediaHorizontalList({
    super.key,
    required this.title,
    required this.mediaList,
    required this.category,
    this.onTap,
    this.showViewAll = true,
    this.onViewAll,
    this.cardTiming,
    this.heroTagPrefix,
    this.flightShelfIdentity,
    this.loadViewAllPage,
    this.initialViewAllOffset,
    this.initialViewAllHasMore = true,
    this.showWhenEmpty = false,
    this.forcePortrait = false,
    this.warmProviderPosters = false,
    this.highlightedWatching = const {},
    this.highlightWatchingInViewAll = false,
    this.viewAllSeed,
  });

  @override
  State<MediaHorizontalList> createState() => _MediaHorizontalListState();
}

class _MediaHorizontalListState extends State<MediaHorizontalList> {
  bool _isPortrait = true;
  String? _aspectProbeUrl;
  int _aspectProbeGeneration = 0;
  bool _posterWarmScheduled = false;
  CardFlightSourceRegistry? _flightSources;

  bool _hasUniqueFlightSource(Object identity) {
    if (identity is! (String?, String, MultimediaContentType)) return false;
    final (provider, url, type) = identity;
    var found = false;
    for (final item in widget.mediaList) {
      if (item.provider != provider ||
          item.url != url ||
          item.contentType != type) {
        continue;
      }
      if (found) return false;
      found = true;
    }
    return found;
  }

  @override
  void dispose() {
    _flightSources?.dispose();
    super.dispose();
  }

  // Cache the aspect ratio for a given URL to prevent layout shifts
  // when the widget is destroyed and recreated during scrolling. Bounded
  // because a power user can scroll thousands of unique posters over a
  // session; LRU eviction keeps the working set bounded.
  static const int _aspectRatioCacheMax = 5000;
  static final LinkedHashMap<String, bool> _aspectRatioCache =
      LinkedHashMap<String, bool>();

  static bool? _lookupCached(String url) {
    // Remove also reports a miss; cached bools are never null.
    final cached = _aspectRatioCache.remove(url);
    if (cached != null) _aspectRatioCache[url] = cached;
    return cached;
  }

  static void _storeCached(String url, bool isPortrait) {
    _aspectRatioCache.remove(url);
    _aspectRatioCache[url] = isPortrait;
    while (_aspectRatioCache.length > _aspectRatioCacheMax) {
      _aspectRatioCache.remove(_aspectRatioCache.keys.first);
    }
  }

  bool get _shouldProbeAspectRatio =>
      !widget.forcePortrait &&
      widget.mediaList.isNotEmpty &&
      widget.mediaList.first.contentType == MultimediaContentType.livestream;

  @override
  void initState() {
    super.initState();
    _updateAspectProbe();
    _schedulePosterWarm();
  }

  @override
  void didUpdateWidget(MediaHorizontalList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.flightShelfIdentity != widget.flightShelfIdentity ||
        oldWidget.category != widget.category) {
      // An element can survive while this slot starts displaying a different
      // section. Even a still-attached poster no longer owns the old launch.
      _flightSources?.dispose();
      _flightSources = null;
    }
    _updateAspectProbe();
    // A membership refresh only reorders cards; keep the existing warm
    // request for this same set of artwork. Other rails are unchanged.
    if (widget.viewAllSeed == null ||
        !identical(oldWidget.viewAllSeed, widget.viewAllSeed) ||
        oldWidget.warmProviderPosters != widget.warmProviderPosters) {
      _schedulePosterWarm();
    }
  }

  void _schedulePosterWarm() {
    if (!widget.warmProviderPosters ||
        widget.mediaList.isEmpty ||
        _posterWarmScheduled) {
      return;
    }
    _posterWarmScheduled = true;
    // The sliver mounts rails near the viewport. Let their cards start
    // normal image resolution before submitting speculative warm work.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _posterWarmScheduled = false;
      if (!widget.warmProviderPosters) return;
      warmPosters(widget.mediaList.take(12).map((item) => item.posterUrl));
    });
  }

  void _updateAspectProbe() {
    final firstUrl = _shouldProbeAspectRatio
        ? widget.mediaList.first.posterImageUrl
        : '';
    final url = firstUrl.isEmpty ? null : firstUrl;
    // Appending or replacing other items does not require a new decode probe.
    if (_aspectProbeUrl == url) return;
    _aspectProbeUrl = url;
    final generation = ++_aspectProbeGeneration;
    if (url == null) {
      _isPortrait = true;
      return;
    }
    final cached = _lookupCached(url);
    if (cached != null) {
      _isPortrait = cached;
      return;
    }
    unawaited(_checkAspectRatio(url, generation));
  }

  Future<void> _checkAspectRatio(String url, int generation) async {
    final isPortrait = await ImageUtils.isImagePortrait(url);
    // An older source can complete after a replacement or an A -> B -> A
    // transition. Only the current probe can choose the rail layout.
    if (!mounted || _aspectProbeGeneration != generation) return;
    _storeCached(url, isPortrait);
    if (_isPortrait != isPortrait) setState(() => _isPortrait = isPortrait);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.mediaList.isEmpty && !widget.showWhenEmpty) {
      return const SizedBox.shrink();
    }
    final flightSources = widget.flightShelfIdentity == null
        ? null
        : _flightSources ??= CardFlightSourceRegistry(_hasUniqueFlightSource);
    final isPortrait = widget.forcePortrait || _isPortrait;
    final timing = widget.cardTiming ??
        (widget.category == ViewAllCategory.providerContent &&
                isLatestEpisodesSectionTitle(widget.title)
            ? MultimediaCardTiming.latestEpisode
            : MultimediaCardTiming.catalog);
    final (:cardWidth, :listHeight, :spacing, :horizontalPadding) =
        homePosterRailLayout(context, isPortrait: isPortrait);
    return buildHomeShelfFrame(
      title: widget.title,
      // No arrows: the rail is dragged with the mouse and carried by
      // the wheel, and a pair of chevrons in every header was two more
      // things to look at on a page made of artwork.
      onViewAll: widget.showViewAll
          ? widget.onViewAll ?? () {
              ViewAllRoute(
                $extra: ViewAllRouteExtra(
                  title: widget.title,
                  initialMediaList: widget.viewAllSeed ?? widget.mediaList,
                  category: widget.category,
                  onTap: widget.onTap,
                  loadPage: widget.loadViewAllPage,
                  initialOffset: widget.initialViewAllOffset,
                  initialHasMore: widget.initialViewAllHasMore,
                  forcePortrait: widget.forcePortrait,
                  highlightWatching: widget.highlightWatchingInViewAll,
                ),
              ).push<void>(context);
            }
          : null,
      railHeight: listHeight,
      rail: widget.mediaList.isEmpty
          ? null
          : HomeShelfRail<MultimediaItem>(
              items: widget.mediaList,
              identity: multimediaCardFlightIdentity,
              stride: cardWidth + spacing,
              gap: spacing,
              clipBehavior: Clip.none,
              inset: horizontalPadding,
              itemBuilder: (context, index) {
                final item = widget.mediaList[index];
                final missingFlightUrl =
                    flightSources != null && item.url.trim().isEmpty;
                final itemTitle = item.title;
                final prefix = widget.heroTagPrefix ?? 'list';
                final uniqueTag =
                    '${prefix}_${widget.title}_${item.id}_${itemTitle.hashCode}_$index';

                // itemExtent hands children TIGHT width constraints, so a
                // SizedBox(width:) would be overridden and the card would
                // stretch across the whole stride (losing the inter-card
                // gap). Padding deflates the constraints instead, keeping
                // the card at [cardWidth] with [spacing] as the trailing
                // gap. The ValueKey is load-bearing: home_rails_rtl_test
                // locates rail items through it.
                return Padding(
                  key: ValueKey('${widget.title}-rail-$index'),
                  padding: EdgeInsetsDirectional.only(end: spacing),
                  child: _HomeMediaCard(
                    // A refresh can replace a pressed slot before pointer-up.
                    // A metadata-only edit still belongs to the same route.
                    // A missing URL identifies no work. Keep the exact
                    // mounted item only, within this shelf's current scope.
                    cardKey: missingFlightUrl
                        ? ValueKey((flightSources, ObjectKey(item)))
                        : ValueKey((item.provider, item.url, item.contentType)),
                    item: item,
                    flightSourceRegistry: missingFlightUrl
                        ? null
                        : flightSources,
                    timing: timing,
                    heroTag: uniqueTag,
                    highlightWatching: widget.highlightedWatching.contains(
                      item,
                    ),
                    isPortrait: isPortrait,
                    onTap: () {
                      if (widget.onTap != null) {
                        widget.onTap!(item);
                      } else {
                        item.openDetails(context);
                      }
                    },
                  ),
                );
              },
            ),
    );
  }
}

/// Home can receive many independent section updates while the mounted
/// catalogue rows are unchanged. Keep only this lazy slot's card configuration
/// (not an additional cache of the complete shelf or its artwork).
class _HomeMediaCard extends StatefulWidget {
  const _HomeMediaCard({
    required this.cardKey,
    required this.item,
    required this.flightSourceRegistry,
    required this.timing,
    required this.heroTag,
    required this.highlightWatching,
    required this.isPortrait,
    required this.onTap,
  });

  final Key cardKey;
  final MultimediaItem item;
  final CardFlightSourceRegistry? flightSourceRegistry;
  final MultimediaCardTiming timing;
  final String heroTag;
  final bool highlightWatching;
  final bool isPortrait;
  final VoidCallback onTap;

  @override
  State<_HomeMediaCard> createState() => _HomeMediaCardState();
}

class _HomeMediaCardState extends State<_HomeMediaCard> {
  MultimediaCard? _cached;
  Object? _inputs;

  @override
  void didUpdateWidget(covariant _HomeMediaCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.item, widget.item) ||
        oldWidget.cardKey != widget.cardKey ||
        !identical(oldWidget.flightSourceRegistry, widget.flightSourceRegistry) ||
        oldWidget.timing != widget.timing ||
        oldWidget.heroTag != widget.heroTag ||
        oldWidget.highlightWatching != widget.highlightWatching ||
        oldWidget.isPortrait != widget.isPortrait) {
      _cached = null;
      _inputs = null;
    }
  }

  ProviderContainer? _container() {
    // NativeDetailsWarmup inside the card reads this scope without listening.
    // Retaining a card must not retain the marker's previous provider owner.
    try {
      return ProviderScope.containerOf(context, listen: false);
    } on StateError {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    // Latest releases consult wall time; broadcast consults the current
    // deadline. Subtypes may override catalogue getters. Keep their existing
    // fresh-construction path, including any change of timing in this slot.
    if (item.runtimeType != MultimediaItem ||
        widget.timing != MultimediaCardTiming.catalog ||
        item.episodeBadge?.trim().isNotEmpty == true) {
      _cached = null;
      _inputs = null;
      return _buildCard(widget.onTap);
    }

    // The plain item has final display/identity fields. Its syncData map can
    // nevertheless be enriched in place. Track every mutable input read by
    // fromItem, including both English-title keys, and the native manga
    // preview/warmup eligibility check. The card still listens directly to
    // inherited theme, locale, viewport and image-quality changes.
    final data = item.syncData;
    final inputs = (
      data?['malId'] ?? data?['mal_id'],
      data?['englishTitle'],
      data?['awEnglishTitle'],
      data?['awMalScore'],
      data?['awImdbScore'] ?? data?['imdbRate'] ?? data?['imdb_rate'],
      data?['awScore'],
      data?['mangaId'],
      artworkUsesLowRamAndroid,
      defaultTargetPlatform,
      ResponsiveBreakpoints.isDesktopPlatform(),
      _container(),
    );
    if (_cached case final card? when _inputs == inputs) return card;

    final key = widget.cardKey;
    final registry = widget.flightSourceRegistry;
    // A reused configuration still follows the latest route callback. A
    // retired gesture must never target a new provider or a recycled slot.
    void open() {
      if (!mounted ||
          widget.cardKey != key ||
          !identical(widget.flightSourceRegistry, registry)) {
        return;
      }
      widget.onTap();
    }

    _inputs = inputs;
    return _cached = _buildCard(open);
  }

  MultimediaCard _buildCard(VoidCallback onTap) => MultimediaCard.fromItem(
    key: widget.cardKey,
    item: widget.item,
    flightSourceRegistry: widget.flightSourceRegistry,
    timing: widget.timing,
    heroTag: widget.heroTag,
    highlightWatching: widget.highlightWatching,
    isPortrait: widget.isPortrait,
    onTap: onTap,
  );
}

/// Small arrow button used in section headers on desktop.
