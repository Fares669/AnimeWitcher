import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/animewitcher_character_models.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/catalog_page.dart'
    show buildCatalogRetryButton;
import '../../../../shared/widgets/shimmer_placeholder.dart';
import '../../../../shared/widgets/underline_segment_tabs.dart';
import 'details_character_rails.dart';
import 'details_extra_tab_skeleton.dart';
import 'details_poster_grid.dart';
import 'details_section_visibility.dart';

// Logical start-to-end order: Similar, Related, Characters.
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
    this.initialIndex = detailsExtraSimilarTabIndex,
    this.compactEmpty = false,
  }) : assert(initialIndex >= 0 && initialIndex < 3);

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
  final int initialIndex;

  /// A standalone overview can flow directly to its next section when an
  /// active rail has no cards; the inline design keeps its original height.
  final bool compactEmpty;

  @override
  State<DetailsExtraTabs> createState() => _DetailsExtraTabsState();
}

class _DetailsExtraTabsState extends State<DetailsExtraTabs>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  // The host stores its vertical scroll offset. Without a local boundary,
  // both the pager and each newly mounted grid restore that same number
  // as their own offset (on iOS the posters then bounce back into view).
  final _pagerStorage = PageStorageBucket();
  final Set<int> _visited = <int>{};
  // TabBarView holds its previous child list during animateTo. Keep foreground
  // selection live without rebuilding the pages on each animation tick.
  final _visibleTab = ValueNotifier<int?>(null);
  bool _visibilityCheckQueued = false;
  ScrollPosition? _scrollPosition;
  ScrollPosition? _observedPosition;
  ({List<Actor> cast, bool main, bool supporting})? _characterRoles;
  ({bool main, bool supporting, double width, double height})? _characterHeight;
  bool _listeningForFontChanges = false;
  bool _layoutShowsCharacters = false;
  bool _layoutCompactPane = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 3,
      vsync: this,
      initialIndex: widget.initialIndex,
    )..addListener(_handleTabTick);
  }

  bool _pending(int index) => switch (index) {
    detailsExtraRelatedTabIndex => _needsSkeleton(widget.related),
    detailsExtraCharactersTabIndex => _needsSkeleton(widget.cast),
    _ => _needsSkeleton(widget.similar),
  };

  bool _isEmptyOrError<T>(AsyncValue<List<T>> state) =>
      state.hasError || (!_needsSkeleton(state) && state.value?.isEmpty != false);

  bool get _compactActivePane =>
      widget.compactEmpty &&
      switch (_tabController.index) {
        detailsExtraRelatedTabIndex => _isEmptyOrError(widget.related),
        detailsExtraCharactersTabIndex => _isEmptyOrError(widget.cast),
        _ => _isEmptyOrError(widget.similar),
      };

  bool get _needsVisibilityObservation =>
      _visibleTab.value == null || _pending(_tabController.index);

  void _syncScrollObservation() {
    // Once a selected, settled pane has been discovered, the existing scroll
    // handler is a no-op. Keep the position for future visibility checks but
    // don't dispatch the empty callback on every episode-list scroll tick.
    final next = _needsVisibilityObservation ? _scrollPosition : null;
    if (identical(next, _observedPosition)) return;
    _observedPosition?.removeListener(_handleScroll);
    _observedPosition = next;
    next?.addListener(_handleScroll);
  }

  // A resize or a change to the hero can expose the rail without a scroll.
  void _queueVisibilityCheck() {
    if (_visibilityCheckQueued || !_needsVisibilityObservation) {
      return;
    }
    _visibilityCheckQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _visibilityCheckQueued = false;
      if (mounted) _handleScroll();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The title measurement registers its inherited dependencies on this
    // State's context, so theme, locale, direction and scaling invalidate it.
    _characterHeight = null;
    // A height-only viewport change need not update the scroll position.
    MediaQuery.sizeOf(context);
    _queueVisibilityCheck();
    _scrollPosition = Scrollable.maybeOf(context)?.position;
    _syncScrollObservation();
  }

  @override
  void didUpdateWidget(covariant DetailsExtraTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncScrollObservation();
    _queueVisibilityCheck();
    if (!identical(oldWidget.cast.value, widget.cast.value)) {
      _characterRoles = null;
    }
  }

  @override
  void dispose() {
    if (_listeningForFontChanges) {
      PaintingBinding.instance.systemFonts.removeListener(_handleFontChange);
    }
    _observedPosition?.removeListener(_handleScroll);
    _visibleTab.dispose();
    _tabController
      ..removeListener(_handleTabTick)
      ..dispose();
    super.dispose();
  }

  void _handleScroll() {
    if (!_needsVisibilityObservation) return;
    final index = _tabController.index;
    final visible = detailsSectionIsOnScreen(context);
    _visibleTab.value = visible ? index : null;
    // Only the initially selected rail can be activated by vertical scrolling.
    // Inline still defaults to Similar; the overview starts on Related.
    if (visible && index == widget.initialIndex) {
      _notifyTab(index);
    } else {
      _syncScrollObservation();
    }
  }

  void _handleFontChange() {
    _characterHeight = null;
    if (_tabController.index == detailsExtraCharactersTabIndex) {
      setState(() {});
    }
  }

  void _handleTabTick() {
    // The index changes before a tap animation finishes. A pending incoming
    // tab already needed the old visibility callback during that interval.
    _syncScrollObservation();
    if (_tabController.indexIsChanging) return;
    // Similar and Related share the same body geometry. The pager and
    // indicator already follow their controller; only a transition into
    // or out of Characters requires the surrounding layout to rebuild.
    final showsCharacters =
        _tabController.index == detailsExtraCharactersTabIndex;
    if (mounted &&
        (showsCharacters != _layoutShowsCharacters ||
            _compactActivePane != _layoutCompactPane)) {
      setState(() {});
    }
  }

  /// A tap selects immediately via TabBar.onTap. A drag can move the
  /// controller's index through an intervening tab and then reverse.
  /// Only the page it actually settles on has been visited.
  bool _handlePagerScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.horizontal) return false;
    if (notification.depth == 0 &&
        notification is ScrollEndNotification &&
        notification.metrics is PageMetrics &&
        !_tabController.indexIsChanging &&
        _tabController.offset == 0) {
      _notifyTab(_tabController.index);
    }
    // Keep nested horizontal overscroll out of the parent pager.
    return true;
  }

  // The tabs and swipe direction follow the UI language. Keep the
  // established preview layout, including the character rails and skeletons.
  static Widget _previewPane(Widget child) =>
      Directionality(textDirection: TextDirection.rtl, child: child);

  Widget _buildPager({required Widget child}) {
    return PageStorage(
      bucket: _pagerStorage,
      child: NotificationListener<ScrollNotification>(
        onNotification: _handlePagerScroll,
        child: child,
      ),
    );
  }

  void _notifyTab(int index) {
    _visibleTab.value = index;
    _syncScrollObservation();
    if (!_visited.add(index)) return;
    // Only the cast preview can change the panel's height.
    if (index == detailsExtraCharactersTabIndex && _pending(index) && mounted) {
      setState(() {});
    }
    widget.onTabBecameVisible(index);
  }

  /// Characters rails can be taller than the 6-poster similar/related grid.
  /// Size the shared [TabBarView] to the taller tab so characters never get
  /// their own vertical scroll inside the details page.
  double _charactersTabBodyHeight(
    double gridHeight, {
    required double maxWidth,
  }) {
    final isPending =
        _needsSkeleton(widget.cast) &&
        _visited.contains(detailsExtraCharactersTabIndex);
    var main = isPending;
    var supporting = isPending;
    if (!isPending) {
      if (widget.cast.hasError) return gridHeight;
      final cast = widget.cast.value;
      if (cast == null || cast.isEmpty) return gridHeight;
      // A sequence containing only one role may be long. Classify the
      // published cast once, independently of layout changes.
      final roles = _characterRoles;
      if (roles != null && identical(roles.cast, cast)) {
        main = roles.main;
        supporting = roles.supporting;
      } else {
        for (final actor in cast) {
          if (DetailsCharacterRails.isMainCast(actor)) {
            main = true;
          } else {
            supporting = true;
          }
          if (main && supporting) break;
        }
        _characterRoles = (cast: cast, main: main, supporting: supporting);
      }
    }
    final cached = _characterHeight;
    if (cached != null &&
        cached.main == main &&
        cached.supporting == supporting &&
        cached.width == maxWidth) {
      return cached.height;
    }

    // Nothing between this State and its LayoutBuilder changes the inherited
    // text settings. Listen on the State so a new dependency invalidates the
    // one measured height without re-reading text settings on each update.
    final height = detailsCharacterRailsHeight(
      this.context,
      hasMain: main,
      hasSupporting: supporting,
      maxWidth: maxWidth,
    );
    _characterHeight = (
      main: main,
      supporting: supporting,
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
    // At accessibility text sizes, forcing three equal slots hides the
    // Arabic labels behind ellipses and the normal 46dp header is too short.
    // Let tabs size to their labels instead of scaling the text back down.
    final largeLabels = MediaQuery.textScalerOf(context).scale(14) > 20;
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
        _layoutShowsCharacters =
            _tabController.index == detailsExtraCharactersTabIndex;
        _layoutCompactPane = _compactActivePane;
        final bodyHeight = _layoutCompactPane
            ? math.min(
                gridHeight,
                88 + MediaQuery.textScalerOf(context).scale(14) * 2,
              )
            : _layoutShowsCharacters
            ? math.max(
                gridHeight,
                _charactersTabBodyHeight(gridHeight, maxWidth: bodyWidth),
              )
            : gridHeight;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilterStyleTabBar(
              controller: _tabController,
              isScrollable: largeLabels,
              isolateFixedStrip: true,
              padding: EdgeInsets.zero,
              onTap: _notifyTab,
              tabs: [
                FilterStyleTab(
                  label: appText(
                    context,
                    english: 'Similar anime',
                    arabic: animeWitcherSimilarTabLabel,
                  ),
                  fitLabelHeight: largeLabels,
                ),
                FilterStyleTab(
                  label: appText(
                    context,
                    english: 'Related works',
                    arabic: animeWitcherRelatedTabLabel,
                  ),
                  fitLabelHeight: largeLabels,
                ),
                FilterStyleTab(
                  label: appText(
                    context,
                    english: 'Characters',
                    arabic: animeWitcherCharactersTabLabel,
                  ),
                  fitLabelHeight: largeLabels,
                ),
              ],
            ),
            const SizedBox(height: 16),
            Padding(
              padding: widget.contentPadding,
              child: SizedBox(
                height: bodyHeight,
                child: _buildPager(
                  child: TabBarView(
                    key: const ValueKey('details-extra-tab-view'),
                    controller: _tabController,
                    children: [
                      _previewPane(
                        _similarPane(
                          state: widget.similar,
                          visibleTab: _visibleTab,
                          hasMore: widget.similarHasMore,
                          onItemTap: widget.onAnimeTap,
                          onShowMore: widget.onShowMoreSimilar,
                          onRetry: widget.onRetrySimilar,
                        ),
                      ),
                      _previewPane(
                        _relatedPane(
                          state: widget.related,
                          visibleTab: _visibleTab,
                          hasMore: widget.relatedHasMore,
                          current: widget.currentWork,
                          preview: widget.relatedPreview,
                          onItemTap: widget.onAnimeTap,
                          onShowMore: widget.onShowMoreRelated,
                          onRetry: widget.onRetryRelated,
                        ),
                      ),
                      _previewPane(
                        _charactersPane(
                          state: widget.cast,
                          visibleTab: _visibleTab,
                          onCharacterTap: widget.onCharacterTap,
                          onShowMore: widget.onShowMoreCharacters,
                          onRetry: widget.onRetryCast,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

bool _needsSkeleton(AsyncValue<Object?> state) =>
    state.isLoading && !state.hasValue && !state.hasError;

// A drag can reveal the next page before it commits a visit. Paint its
// inert silhouette immediately, but only animate/announce the selected page.
// No provider callback or gesture listener is attached to a preview.
Widget _pendingTab(
  ValueListenable<int?> visibleTab,
  int index,
  Widget skeleton,
) => ValueListenableBuilder<int?>(
  valueListenable: visibleTab,
  child: skeleton,
  builder: (context, visible, child) {
    if (visible == null) return const SizedBox.expand();
    if (visible != index) return ExcludeSemantics(child: child!);
    if (!TickerMode.valuesOf(context).enabled) return child!;
    return ShimmerPlaceholder.group(child: child!);
  },
);

class _ExtraTabPane<T> extends StatelessWidget {
  const _ExtraTabPane({
    required this.state,
    required this.visibleTab,
    required this.index,
    required this.skeleton,
    required this.buildError,
    required this.buildEmpty,
    required this.buildReady,
  });

  final AsyncValue<List<T>> state;
  final ValueListenable<int?> visibleTab;
  final int index;
  final Widget skeleton;
  final WidgetBuilder buildError;
  final WidgetBuilder buildEmpty;
  final Widget Function(List<T>) buildReady;

  @override
  Widget build(BuildContext context) {
    if (_needsSkeleton(state)) return _pendingTab(visibleTab, index, skeleton);
    // A retained error still wins over an older successful projection.
    if (state.hasError) return buildError(context);
    final items = state.value;
    if (items == null || items.isEmpty) return buildEmpty(context);
    return Align(alignment: Alignment.topCenter, child: buildReady(items));
  }
}

Widget _similarPane({
  required AsyncValue<List<MultimediaItem>> state,
  required ValueListenable<int?> visibleTab,
  required bool hasMore,
  required ValueChanged<MultimediaItem> onItemTap,
  VoidCallback? onShowMore,
  VoidCallback? onRetry,
}) => _ExtraTabPane<MultimediaItem>(
  state: state,
  visibleTab: visibleTab,
  index: detailsExtraSimilarTabIndex,
  skeleton: const DetailsPosterGridSkeleton(section: 'similar'),
  buildError: (context) {
    final error = state.error;
    final disabled = error is AnimeWitcherSearchDisabledException;
    final message =
        disabled && error.message != animeWitcherSimilarSearchDisabledMessage
        ? error.message
        : appText(
            context,
            english: disabled
                ? 'Anime recommendations are temporarily unavailable.'
                : 'Could not load similar anime.',
            arabic: animeWitcherSimilarSearchDisabledMessage,
          );
    return _ExtraTabMessage(
      message: message,
      onRetry: disabled ? null : onRetry,
    );
  },
  buildEmpty: (context) => _ExtraTabMessage(
    message: appText(
      context,
      english: 'No similar anime found.',
      arabic: animeWitcherSimilarEmptyMessage,
    ),
  ),
  buildReady: (items) {
    final preview = extraTabGridPreview(items, hasMore: hasMore);
    return DetailsPosterGrid(
      keyPrefix: 'similar',
      items: preview.items,
      hasMore: preview.showMore,
      onShowMore: onShowMore,
      onItemTap: onItemTap,
    );
  },
);

Widget _relatedPane({
  required AsyncValue<List<MultimediaItem>> state,
  required ValueListenable<int?> visibleTab,
  required bool hasMore,
  required MultimediaItem? current,
  required ExtraTabGridPreview? preview,
  required ValueChanged<MultimediaItem> onItemTap,
  VoidCallback? onShowMore,
  VoidCallback? onRetry,
}) => _ExtraTabPane<MultimediaItem>(
  state: state,
  visibleTab: visibleTab,
  index: detailsExtraRelatedTabIndex,
  skeleton: const DetailsPosterGridSkeleton(section: 'related'),
  buildError: (context) => _ExtraTabMessage(
    message: appText(
      context,
      english: 'Could not load related works.',
      arabic: animeWitcherRelatedErrorMessage,
    ),
    onRetry: onRetry,
  ),
  buildEmpty: (context) => _ExtraTabMessage(
    message: appText(
      context,
      english: 'No related works.',
      arabic: animeWitcherRelatedEmptyMessage,
    ),
  ),
  buildReady: (items) {
    final projected = preview ?? extraTabGridPreview(items, hasMore: hasMore);
    return DetailsPosterGrid(
      keyPrefix: 'related',
      items: projected.items,
      showRelationBadge: true,
      currentWork: current,
      hasMore: projected.showMore,
      onShowMore: onShowMore,
      onItemTap: onItemTap,
    );
  },
);

Widget _charactersPane({
  required AsyncValue<List<Actor>> state,
  required ValueListenable<int?> visibleTab,
  required ValueChanged<Actor> onCharacterTap,
  ValueChanged<String>? onShowMore,
  VoidCallback? onRetry,
}) => _ExtraTabPane<Actor>(
  state: state,
  visibleTab: visibleTab,
  index: detailsExtraCharactersTabIndex,
  skeleton: const DetailsCharacterRailsSkeleton(),
  buildError: (context) => _ExtraTabMessage(
    message: appText(
      context,
      english: 'Could not load characters.',
      arabic: animeWitcherCharactersDataEmptyMessage,
    ),
    onRetry: onRetry,
  ),
  buildEmpty: (context) => _ExtraTabMessage(
    message: appText(
      context,
      english: 'No characters available.',
      arabic: animeWitcherCharactersEmptyMessage,
    ),
  ),
  buildReady: (cast) => DetailsCharacterRails(
    cast: cast,
    onCharacterTap: onCharacterTap,
    onShowMore: onShowMore,
  ),
);

class _ExtraTabMessage extends StatelessWidget {
  const _ExtraTabMessage({required this.message, this.onRetry});

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return SizedBox.expand(
      child: Center(
        // The tab body keeps the height of its poster preview. In landscape
        // it can be shorter than a scaled message and retry button.
        child: SingleChildScrollView(
          primary: false,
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
              if (onRetry case final retry?) ...[
                const SizedBox(height: 12),
                buildCatalogRetryButton(context, retry),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
