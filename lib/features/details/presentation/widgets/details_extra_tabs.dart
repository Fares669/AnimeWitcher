import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/animewitcher_character_models.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/loading_indicator.dart';
import '../../../../shared/widgets/underline_segment_tabs.dart';
import 'details_character_rails.dart';
import 'details_poster_grid.dart';
import 'details_section_visibility.dart';

/// Visual RTL order: أنميات مشابهة (right), أعمال مرتبطة (center), الشخصيات (left).
const int detailsExtraSimilarTabIndex = 0;
const int detailsExtraRelatedTabIndex = 1;
const int detailsExtraCharactersTabIndex = 2;

class DetailsExtraTabs extends StatefulWidget {
  const DetailsExtraTabs({
    super.key,
    required this.similar,
    required this.related,
    required this.relatedHasMore,
    this.currentWork,
    this.relatedPreview,
    required this.cast,
    required this.onTabBecameVisible,
    required this.onAnimeTap,
    required this.onCharacterTap,
    this.similarHasMore = false,
    this.onShowMoreSimilar,
    this.onShowMoreRelated,
    this.onShowMoreCharacters,
    this.onRetrySimilar,
    this.onRetryRelated,
    this.onRetryCast,
    this.contentPadding = const EdgeInsets.symmetric(horizontal: 16),
  });

  final AsyncValue<List<MultimediaItem>> similar;
  final AsyncValue<List<MultimediaItem>> related;
  final bool relatedHasMore;
  final MultimediaItem? currentWork;
  final ExtraTabGridPreview? relatedPreview;
  final bool similarHasMore;

  /// Published cast snapshot; replace its list when the cast changes.
  final AsyncValue<List<Actor>> cast;
  final ValueChanged<int> onTabBecameVisible;
  final void Function(MultimediaItem item) onAnimeTap;
  final void Function(Actor actor) onCharacterTap;
  final VoidCallback? onShowMoreSimilar;
  final VoidCallback? onShowMoreRelated;
  final void Function(String role)? onShowMoreCharacters;
  final VoidCallback? onRetrySimilar;
  final VoidCallback? onRetryRelated;
  final VoidCallback? onRetryCast;
  final EdgeInsetsGeometry contentPadding;

  @override
  State<DetailsExtraTabs> createState() => _DetailsExtraTabsState();
}

class _DetailsExtraTabsState extends State<DetailsExtraTabs>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final Set<int> _visited = <int>{};
  // The provider initially reports loading even while its first fetch
  // is deliberately deferred. Start idle until visibility is confirmed so an
  // offscreen section never spins a ticker on frame 0.
  final _similarTicker = ValueNotifier(false);
  bool _similarCheckQueued = false;
  ScrollPosition? _scrollPosition;
  ({List<Actor> cast, bool main, bool supporting})? _characterRoles;
  ({bool main, bool supporting, double width, double height})? _characterHeight;
  bool _listeningForFontChanges = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 3,
      vsync: this,
      initialIndex: detailsExtraSimilarTabIndex,
    )..addListener(_handleTabTick);
  }

  // A resize or a change to the hero above can expose the rail without
  // a scroll. Reuse the initial visibility check until the first visit.
  void _queueSimilarCheck() {
    if (_similarCheckQueued || _visited.contains(detailsExtraSimilarTabIndex)) {
      return;
    }
    _similarCheckQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _similarCheckQueued = false;
      if (mounted) _notifySimilarIfOnScreen();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The title measurement registers its inherited dependencies on this
    // State's context, so theme, locale, direction and scaling invalidate it.
    _characterHeight = null;
    if (widget.similar.isLoading &&
        !_visited.contains(detailsExtraSimilarTabIndex)) {
      // A height-only viewport change need not update a sliver child's
      // constraints or scroll position.
      MediaQuery.sizeOf(context);
    }
    _queueSimilarCheck();
    final position = Scrollable.maybeOf(context)?.position;
    if (identical(position, _scrollPosition)) return;
    _scrollPosition?.removeListener(_handleScroll);
    _scrollPosition = position;
    _scrollPosition?.addListener(_handleScroll);
  }

  @override
  void didUpdateWidget(covariant DetailsExtraTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_similarTicker.value && widget.similar.isLoading) {
      _queueSimilarCheck();
    }
    if (!identical(oldWidget.cast.asData?.value, widget.cast.asData?.value)) {
      _characterRoles = null;
    }
  }

  @override
  void dispose() {
    if (_listeningForFontChanges) {
      PaintingBinding.instance.systemFonts.removeListener(_handleFontChange);
    }
    _scrollPosition?.removeListener(_handleScroll);
    _similarTicker.dispose();
    _tabController
      ..removeListener(_handleTabTick)
      ..dispose();
    super.dispose();
  }

  void _handleScroll() => _notifySimilarIfOnScreen();

  void _handleFontChange() {
    _characterHeight = null;
    if (_tabController.index == detailsExtraCharactersTabIndex) {
      setState(() {});
    }
  }

  void _handleTabTick() {
    if (_tabController.indexIsChanging) return;
    // The body is as tall as the tab being read, so a change of tab is a
    // change of height.
    if (mounted) setState(() {});
    _notifyTab(_tabController.index);
  }

  /// Similar is the default extra tab, but the details page builds this
  /// section below the hero even when it is off-screen. Fetch Algolia
  /// `series_similar` only once the rail is actually in the viewport.
  void _notifySimilarIfOnScreen() {
    if (_visited.contains(detailsExtraSimilarTabIndex)) return;
    if (_tabController.index != detailsExtraSimilarTabIndex) return;
    if (!detailsSectionIsOnScreen(context)) {
      _similarTicker.value = false;
      return;
    }
    _notifyTab(detailsExtraSimilarTabIndex);
  }

  void _notifyTab(int index) {
    if (!_visited.add(index)) return;
    if (index == detailsExtraSimilarTabIndex) _similarTicker.value = true;
    widget.onTabBecameVisible(index);
  }

  /// Characters rails can be taller than the 6-poster similar/related grid.
  /// Size the shared [TabBarView] to the taller tab so characters never get
  /// their own vertical scroll inside the details page.
  double _charactersTabBodyHeight(
    double gridHeight, {
    required double maxWidth,
  }) {
    final cast = widget.cast.asData?.value;
    if (cast == null || cast.isEmpty) return gridHeight;
    // A sequence containing only one role may be long. Classify the
    // published cast once, independently of layout changes.
    var roles = _characterRoles;
    if (roles == null || !identical(roles.cast, cast)) {
      var main = false;
      var supporting = false;
      for (final actor in cast) {
        if (DetailsCharacterRails.isMainCast(actor)) {
          main = true;
        } else {
          supporting = true;
        }
        if (main && supporting) break;
      }
      roles = (cast: cast, main: main, supporting: supporting);
      _characterRoles = roles;
    }
    final cached = _characterHeight;
    if (cached != null &&
        cached.main == roles.main &&
        cached.supporting == roles.supporting &&
        cached.width == maxWidth) {
      return cached.height;
    }

    // Nothing between this State and its LayoutBuilder changes the inherited
    // text settings. Listen on the State so a new dependency invalidates the
    // one measured height without re-reading text settings on each update.
    final height = detailsCharacterRailsHeight(
      this.context,
      hasMain: roles.main,
      hasSupporting: roles.supporting,
      maxWidth: maxWidth,
    );
    _characterHeight = (
      main: roles.main,
      supporting: roles.supporting,
      width: maxWidth,
      height: height,
    );
    if (!_listeningForFontChanges) {
      PaintingBinding.instance.systemFonts.addListener(_handleFontChange);
      _listeningForFontChanges = true;
    }
    return height;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final padding = widget.contentPadding.resolve(
          Directionality.of(context),
        );
        final bodyWidth = (constraints.maxWidth - padding.horizontal).clamp(
          0.0,
          double.infinity,
        );
        // Always reserve the full preview-slot height (two rows on 3-column
        // phones, one row on wide desktop grids where all six slots fit in one
        // row) so tabs with 0–3 items or a single character rail keep a fixed
        // distance above the Reviews section instead of collapsing.
        final columns = detailsExtraTabRenderedColumns(context, bodyWidth);
        final rows = (animeWitcherExtraTabPreviewSlots / columns).ceil().clamp(
          1,
          2,
        );
        final gridHeight = detailsExtraTabBodyHeight(
          context,
          bodyWidth,
          rows: rows,
        );
        final bodyHeight =
            _tabController.index == detailsExtraCharactersTabIndex
            ? math.max(
                gridHeight,
                _charactersTabBodyHeight(gridHeight, maxWidth: bodyWidth),
              )
            : gridHeight;
        return Directionality(
          textDirection: TextDirection.rtl,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FilterStyleTabBar(
                controller: _tabController,
                isScrollable: false,
                isolateFixedStrip: true,
                padding: EdgeInsets.zero,
                onTap: _notifyTab,
                tabs: [
                  const FilterStyleTab(label: animeWitcherSimilarTabLabel),
                  FilterStyleTab(
                    label: appText(
                      context,
                      english: 'Related works',
                      arabic: animeWitcherRelatedTabLabel,
                    ),
                  ),
                  const FilterStyleTab(label: animeWitcherCharactersTabLabel),
                ],
              ),
              const SizedBox(height: 16),
              Padding(
                padding: widget.contentPadding,
                child: SizedBox(
                  height: bodyHeight,
                  child: _NestedExtraTabPager(
                    child: TabBarView(
                      key: const ValueKey('details-extra-tab-view'),
                      controller: _tabController,
                      children: [
                        _SimilarTab(
                          state: widget.similar,
                          ticker: _similarTicker,
                          hasMore: widget.similarHasMore,
                          onItemTap: widget.onAnimeTap,
                          onShowMore: widget.onShowMoreSimilar,
                          onRetry: widget.onRetrySimilar,
                        ),
                        _RelatedTab(
                          state: widget.related,
                          hasMore: widget.relatedHasMore,
                          current: widget.currentWork,
                          preview: widget.relatedPreview,
                          onItemTap: widget.onAnimeTap,
                          onShowMore: widget.onShowMoreRelated,
                          onRetry: widget.onRetryRelated,
                        ),
                        _CharactersTab(
                          state: widget.cast,
                          onCharacterTap: widget.onCharacterTap,
                          onShowMore: widget.onShowMoreCharacters,
                          onRetry: widget.onRetryCast,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Absorbs horizontal overscroll so a nested extra-tabs [TabBarView]
/// does not hand the gesture to the parent details/episodes pager.
class _NestedExtraTabPager extends StatelessWidget {
  const _NestedExtraTabPager({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        return notification.metrics.axis == Axis.horizontal;
      },
      child: child,
    );
  }
}

class _SimilarTab extends StatelessWidget {
  const _SimilarTab({
    required this.state,
    required this.ticker,
    required this.hasMore,
    required this.onItemTap,
    this.onShowMore,
    this.onRetry,
  });

  final AsyncValue<List<MultimediaItem>> state;
  final ValueNotifier<bool> ticker;
  final bool hasMore;
  final void Function(MultimediaItem item) onItemTap;
  final VoidCallback? onShowMore;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    if (state.isLoading) {
      return ValueListenableBuilder<bool>(
        valueListenable: ticker,
        builder: (_, enabled, child) =>
            TickerMode(enabled: enabled, child: child!),
        child: const _ExtraTabLoading(),
      );
    }
    if (state.hasError) {
      final error = state.error;
      final message = error is AnimeWitcherSearchDisabledException
          ? error.message
          : animeWitcherSimilarSearchDisabledMessage;
      return _ExtraTabMessage(
        message: message,
        onRetry: error is AnimeWitcherSearchDisabledException ? null : onRetry,
      );
    }
    final items = state.asData?.value ?? const <MultimediaItem>[];
    if (items.isEmpty) {
      return const _ExtraTabMessage(message: animeWitcherSimilarEmptyMessage);
    }
    final preview = extraTabGridPreview(items, hasMore: hasMore);
    return Align(
      alignment: Alignment.topCenter,
      child: DetailsPosterGrid(
        keyPrefix: 'similar',
        items: preview.items,
        hasMore: preview.showMore,
        onShowMore: onShowMore,
        onItemTap: onItemTap,
      ),
    );
  }
}

class _RelatedTab extends StatelessWidget {
  const _RelatedTab({
    required this.state,
    required this.hasMore,
    required this.current,
    required this.preview,
    required this.onItemTap,
    this.onShowMore,
    this.onRetry,
  });

  final AsyncValue<List<MultimediaItem>> state;
  final bool hasMore;
  final MultimediaItem? current;
  final ExtraTabGridPreview? preview;
  final void Function(MultimediaItem item) onItemTap;
  final VoidCallback? onShowMore;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    if (state.isLoading) return const _ExtraTabLoading();
    if (state.hasError) {
      return _ExtraTabMessage(
        message: appText(
          context,
          english: 'Could not load related works.',
          arabic: animeWitcherRelatedErrorMessage,
        ),
        onRetry: onRetry,
      );
    }
    final items = state.asData?.value ?? const <MultimediaItem>[];
    if (items.isEmpty) {
      return _ExtraTabMessage(
        message: appText(
          context,
          english: 'No related works.',
          arabic: animeWitcherRelatedEmptyMessage,
        ),
      );
    }
    final work = current;
    final projected = preview ?? extraTabGridPreview(items, hasMore: hasMore);
    return Align(
      alignment: Alignment.topCenter,
      child: DetailsPosterGrid(
        keyPrefix: 'related',
        items: projected.items,
        showRelationBadge: true,
        currentWork: work,
        hasMore: projected.showMore,
        onShowMore: onShowMore,
        onItemTap: onItemTap,
      ),
    );
  }
}

class _CharactersTab extends StatelessWidget {
  const _CharactersTab({
    required this.state,
    required this.onCharacterTap,
    this.onShowMore,
    this.onRetry,
  });

  final AsyncValue<List<Actor>> state;
  final void Function(Actor actor) onCharacterTap;
  final void Function(String role)? onShowMore;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    if (state.isLoading) return const _ExtraTabLoading();
    if (state.hasError) {
      return _ExtraTabMessage(
        message: animeWitcherCharactersDataEmptyMessage,
        onRetry: onRetry,
      );
    }
    final cast = state.asData?.value ?? const <Actor>[];
    if (cast.isEmpty) {
      return const _ExtraTabMessage(
        message: animeWitcherCharactersEmptyMessage,
      );
    }
    return Align(
      alignment: Alignment.topCenter,
      child: DetailsCharacterRails(
        cast: cast,
        onCharacterTap: onCharacterTap,
        onShowMore: onShowMore,
      ),
    );
  }
}

class _ExtraTabLoading extends StatelessWidget {
  const _ExtraTabLoading();

  @override
  Widget build(BuildContext context) {
    // A spinner tick dirties its nearest LayoutBuilder. Give it a local
    // build scope inside the pager's tightly constrained, isolated page
    // instead of relaying every tick up to the whole details viewport.
    return LayoutBuilder(
      builder: (_, _) =>
          const SizedBox.expand(child: Center(child: AppLoadingIndicator())),
    );
  }
}

class _ExtraTabMessage extends StatelessWidget {
  const _ExtraTabMessage({required this.message, this.onRetry});

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return SizedBox.expand(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                message,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              if (onRetry != null) ...[
                const SizedBox(height: 12),
                FilledButton.tonalIcon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('إعادة المحاولة'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
