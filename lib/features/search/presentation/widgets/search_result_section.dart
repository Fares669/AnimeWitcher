import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:animewitcher/core/utils/responsive_breakpoints.dart';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/shared/widgets/desktop_scroll_wrapper.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:animewitcher/shared/widgets/native_details_warmup.dart';
import 'package:animewitcher/shared/widgets/paged_rail.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';

import '../search_page_index.dart';

class SearchResultSection extends ConsumerStatefulWidget {
  final String providerName;
  final String providerId;
  final List<MultimediaItem> results;
  final int? maxResults;
  final bool isLoadingMore;
  final FocusNode? firstCardFocusNode;

  const SearchResultSection({
    super.key,
    required this.providerName,
    required this.providerId,
    required this.results,
    this.maxResults,
    required this.isLoadingMore,
    this.firstCardFocusNode,
  }) : assert(maxResults == null || maxResults >= 0);

  @override
  ConsumerState<SearchResultSection> createState() =>
      _SearchResultSectionState();
}

class _AppendResultIndexes {
  _AppendResultIndexes(this.generation);
  final Object generation;
  final _first = <String, int>{};
  Map<String, int>? _second;
  int _indexedLength = 0;

  int? find(List<MultimediaItem> results, int count, String url) {
    for (var index = _indexedLength; index < count; index++) {
      final raw = results[index].url;
      if (_first.containsKey(raw)) {
        final repeated = _second ??= <String, int>{};
        repeated[raw] ??= index;
      } else {
        _first[raw] = index;
      }
    }
    if (count > _indexedLength) _indexedLength = count;
    final first = _first[url];
    if (first == null || first >= count) return null;
    final second = _second?[url];
    // Older delegates and bounded previews see only their own immutable prefix.
    return second != null && second < count ? null : first;
  }
}

class _SearchResultSectionState extends ConsumerState<SearchResultSection> {
  _AppendResultIndexes? _appendIndexes;
  final ScrollController _scrollController = ScrollController();
  final FocusManager _focusManager = FocusManager.instance;
  String? _entryFocusUrl;
  bool _observingEntryBlur = false;

  int get _itemCount {
    final length = widget.results.length;
    final limit = widget.maxResults;
    return limit == null || limit >= length ? length : limit;
  }

  String? get _firstResultUrl =>
      _itemCount == 0 ? null : widget.results.first.url;

  int? _entryIndex(int count) {
    final url = _entryFocusUrl;
    if (url == null) return null;
    for (var i = 0; i < count; i++) {
      if (widget.results[i].url == url) return i;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _entryFocusUrl = _firstResultUrl;
  }

  void _observeEntryBlur(bool observe) {
    if (_observingEntryBlur == observe) return;
    _observingEntryBlur = observe;
    if (observe) {
      _focusManager.addListener(_resetEntryAfterBlur);
    } else {
      _focusManager.removeListener(_resetEntryAfterBlur);
    }
  }

  @override
  void didUpdateWidget(covariant SearchResultSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final node = widget.firstCardFocusNode;
    final previous = oldWidget.firstCardFocusNode;
    if (node == null || node != previous || !node.hasPrimaryFocus) {
      _entryFocusUrl = _firstResultUrl;
      _observeEntryBlur(false);
      return;
    }
    // The entry node belongs to the active card until focus leaves it. A
    // refresh must not make Enter open a different title that became first.
    if (_entryIndex(_itemCount) != null) {
      // Only a relocated entry needs global focus changes. Keep listening to
      // the manager (not just the node) while pinned, because a detached
      // sliver child may no longer receive its own focus notifications.
      _observeEntryBlur(_entryFocusUrl != _firstResultUrl);
      return;
    }
    _entryFocusUrl = _firstResultUrl;
    _observeEntryBlur(false);
    if (_entryFocusUrl != null) _restoreEntryAfterRemoval(node);
  }

  void _resetEntryAfterBlur() {
    final node = widget.firstCardFocusNode;
    if (node == null || node.hasFocus) return;
    _observeEntryBlur(false);
    final first = _firstResultUrl;
    if (_entryFocusUrl == first) return;
    // A fresh Down from the search field should enter the new first card.
    setState(() => _entryFocusUrl = first);
  }

  void _restoreEntryAfterRemoval(FocusNode node) {
    final scope = node.enclosingScope;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Wait for the removed card's pending focus detach and the new card's
      // attachment before deciding whether the route needs a fallback.
      scheduleMicrotask(() {
        if (!mounted ||
            widget.firstCardFocusNode != node ||
            node.hasFocus ||
            !node.canRequestFocus ||
            node.context == null ||
            ModalRoute.isCurrentOf(context) == false) {
          return;
        }
        final active = _focusManager.primaryFocus;
        // Preserve any control that already took focus, even in this route.
        if (active == null ||
            active == _focusManager.rootScope ||
            active == scope) {
          node.requestFocus();
        }
      });
    });
  }

  @override
  void dispose() {
    _observeEntryBlur(false);
    _scrollController.dispose();
    super.dispose();
  }

  Widget _resultCard(
    MultimediaItem item,
    int rIndex, {
    bool compact = false,
    FocusNode? entryFocus,
  }) {
    return MultimediaCard.fromItem(
      item: item,
      heroTag: heroTagWithUrl('search_${widget.providerId}', item, rIndex),
      compact: compact,
      focusNode: entryFocus,
      onTap: () {
        item.openCatalogDetails(context);
      },
    );
  }

  Widget _warmResultCard(
    MultimediaItem item,
    int index, {
    bool compact = false,
    FocusNode? entryFocus,
  }) {
    final results = widget.results;
    final count = _itemCount;
    // Only the search chunk intersecting the viewport is eligible, never
    // every accumulated result. At most 30 already-loaded cards per chunk.
    final start =
        index ~/ NativeDetailsWarmupCoordinator.batchSize *
        NativeDetailsWarmupCoordinator.batchSize;
    final end = (start + NativeDetailsWarmupCoordinator.batchSize)
        .clamp(start, count)
        .toInt();
    return NativeDetailsWarmup(
      key: ValueKey(item.url),
      item: item,
      group: (results, start, end),
      nearbyItems: () => results.getRange(start, end),
      child: _resultCard(
        item,
        index,
        compact: compact,
        entryFocus: entryFocus,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final results = widget.results;
    final itemCount = _itemCount;
    if (itemCount == 0) {
      _appendIndexes = null;
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    final generation = searchPageGenerationOf(results);
    final previousIndexes = _appendIndexes;
    final appendIndexes = generation == null
        ? null
        : previousIndexes != null &&
              identical(previousIndexes.generation, generation) &&
              previousIndexes._indexedLength <= itemCount
        ? previousIndexes
        : _AppendResultIndexes(generation);
    _appendIndexes = appendIndexes;
    final entryNode = widget.firstCardFocusNode;
    final entryIndex = entryNode == null ? null : _entryIndex(itemCount);
    Map<String, int?>? resultIndexes;
    int? findResultIndex(Key key) {
      if (key is! ValueKey<String>) return null;
      if (appendIndexes != null) return appendIndexes.find(results, itemCount, key.value);
      // Build only when a sliver reconciles existing keyed cards.
      // A duplicated URL does not identify a unique card to move.
      final indexes = resultIndexes ??= <String, int?>{};
      if (indexes.isEmpty) {
        for (var index = 0; index < itemCount; index++) {
          final url = results[index].url;
          indexes[url] = indexes.containsKey(url) ? null : index;
        }
      }
      return indexes[key.value];
    }

    final isLarge =
        ResponsiveBreakpoints.isDesktopPlatform() || context.isTabletOrLarger;
    if (!isLarge ||
        MediaQuery.sizeOf(context).width > MediaQuery.sizeOf(context).height) {
      // Wide windows choose adaptive columns; handsets keep their own
      // portrait and landscape grid metrics.
      final columns = isLarge
          ? ResponsiveBreakpoints.desktopLandscapeColumnsForViewport(context)
          : context.isHandsetLandscape
          ? ResponsiveBreakpoints.handsetLandscapeAnimeColumns
          : MultimediaCardLayout.handsetPortraitGridColumns;
      final EdgeInsets padding;
      if (isLarge) {
        padding = const EdgeInsets.fromLTRB(16, 10, 16, 24);
      } else {
        final side = MultimediaCardLayout.catalogGridHorizontalPadding(context);
        padding = EdgeInsets.fromLTRB(side, 10, side, 24);
      }
      final crossSpacing = isLarge
          ? 12.0
          : MultimediaCardLayout.catalogGridCrossAxisSpacing(context);
      final mainSpacing = isLarge
          ? 14.0
          : MultimediaCardLayout.catalogGridMainAxisSpacing(context);
      // Lazy grid: only the visible posters need to rebuild on route return.
      return SliverPadding(
        padding: padding,
        sliver: SliverGrid(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: crossSpacing,
            mainAxisSpacing: mainSpacing,
            childAspectRatio: MultimediaCardLayout.portraitGridAspectRatio,
          ),
          delegate: SliverChildBuilderDelegate(
            (context, rIndex) {
              if (rIndex >= itemCount) {
                return const RepaintBoundary(child: AnimePosterShimmer());
              }
              return _warmResultCard(
                results[rIndex],
                rIndex,
                compact: isLarge,
                entryFocus: rIndex == entryIndex ? entryNode : null,
              );
            },
            // Reordering a visible result must move, not recreate, its
            // keyboard focus and the rest of the keyed card state.
            findChildIndexCallback: findResultIndex,
            // MultimediaCard already owns a boundary; keep one for shimmers
            // above without adding a second boundary to every real card.
            addRepaintBoundaries: false,
            childCount: itemCount + (widget.isLoadingMore ? columns : 0),
          ),
        ),
      );
    }

    const listHeight = 350.0;
    const cardWidth = 200.0;
    const spacing = 24.0;
    return SliverToBoxAdapter(
      child: SizedBox(
        height: listHeight,
        child: DesktopScrollWrapper(
          controller: _scrollController,
          child: PagedRail(
            controller: _scrollController,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            // 200 (card) + 24 (spacing) = 224 snap stride.
            itemExtent: cardWidth + spacing,
            clipBehavior: Clip.none,
            itemCount: itemCount + (widget.isLoadingMore ? 3 : 0),
            findItemIndexCallback: findResultIndex,
            itemBuilder: (context, rIndex) {
              if (rIndex >= itemCount) {
                return Padding(
                  padding: const EdgeInsets.only(right: spacing),
                  child: const AnimePosterShimmer(),
                );
              }

              final item = results[rIndex];
              return Padding(
                key: _SearchRailResultKey(item.url),
                padding: const EdgeInsets.only(right: spacing),
                child: _warmResultCard(
                  item,
                  rIndex,
                  entryFocus: rIndex == entryIndex ? entryNode : null,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _SearchRailResultKey extends ValueKey<String> {
  const _SearchRailResultKey(super.value);
}
