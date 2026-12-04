import 'more_sidebar_shell.dart';

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:animewitcher/shared/widgets/mouse_drag_refresh_indicator.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:animewitcher/shared/widgets/underline_segment_tabs.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/native_provider_resolution.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../shared/widgets/anime_catalog_shimmer.dart';
import '../../../shared/widgets/catalog_direction.dart';
import '../../../shared/widgets/multimedia_card.dart';
import '../../../core/router/app_router.dart';
import 'more_catalog_grid_layout.dart';

typedef _RankingPageLoader = Future<ProviderMediaPage> Function(
  AnimeWitcherGlobalRanking ranking, {
  required int offset,
  required int limit,
});

typedef _NativeRankingInputs = ({
  AnimeWitcherNativeProvider provider,
  String? accountUid,
  String? profileDocumentId,
  ({bool hideEcchi, bool highQualityPosters}) preferences,
});

class GlobalStatisticsScreen extends ConsumerStatefulWidget {
  const GlobalStatisticsScreen({super.key});

  @override
  ConsumerState<GlobalStatisticsScreen> createState() =>
      _GlobalStatisticsScreenState();
}

class _GlobalStatisticsScreenState extends ConsumerState<GlobalStatisticsScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  _NativeRankingInputs? _inputsAtLoad;
  int _rankingGeneration = 0;
  int _pendingLoads = 0;
  final _failedRankings = <AnimeWitcherGlobalRanking>{};
  final _latestLoads = <AnimeWitcherGlobalRanking, Object>{};

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: AnimeWitcherGlobalRanking.values.length,
      vsync: this,
    );
    _inputsAtLoad = _readNativeInputs();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  _NativeRankingInputs? _readNativeInputs() {
    final provider = ref.nativeProvider;
    // Alternate implementations may use broader account-dependent inputs.
    if (provider == null ||
        provider.runtimeType != AnimeWitcherNativeProvider) {
      return null;
    }
    final profile = ref
        .read(animeWitcherAccountServiceProvider)
        .snapshot
        .profile;
    return (
      provider: provider,
      accountUid: profile?.uid,
      profileDocumentId: profile?.documentId,
      // Both native public catalogues use the same card projection settings.
      preferences: provider.broadcastScheduleInputs,
    );
  }

  Future<ProviderMediaPage> _loadPage(
    AnimeWitcherGlobalRanking ranking, {
    required int offset,
    required int limit,
  }) async {
    final provider = ref.nativeProvider;
    final request = Object();
    _latestLoads[ranking] = request;
    _pendingLoads++;
    try {
      if (provider == null) {
        throw StateError('AnimeWitcher Native provider is unavailable');
      }
      final page = await provider.getGlobalRankingPage(
        ranking,
        offset: offset,
        limit: limit,
      );
      if (mounted && identical(_latestLoads[ranking], request)) {
        _failedRankings.remove(ranking);
      }
      return page;
    } catch (_) {
      // Preserve the child's original error/retry path.
      if (mounted && identical(_latestLoads[ranking], request)) {
        _failedRankings.add(ranking);
      }
      rethrow;
    } finally {
      if (identical(_latestLoads[ranking], request)) {
        _latestLoads.remove(ranking);
      }
      _pendingLoads--;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(accountDataRevisionProvider, (_, next) {
      final inputs = _readNativeInputs();
      final sameInputs = inputs != null && inputs == _inputsAtLoad;
      if (sameInputs &&
          _pendingLoads == 0 &&
          _failedRankings.isEmpty &&
          ref
              .read(accountDataRevisionProvider.notifier)
              .isProfileUpdate(next)) {
        // Profile metadata does not change a settled native public ranking.
        return;
      }
      _inputsAtLoad = inputs;
      _failedRankings.clear();
      _latestLoads.clear();
      setState(() => _rankingGeneration++);
    });
    final rankingGeneration = _rankingGeneration;

    return buildMoreCatalogTabs(
      context,
      title: 'الإحصائيات العالمية',
      controller: _tabController,
      tabLabels: AnimeWitcherGlobalRanking.values.map(
        (ranking) => ranking.arabicTitle,
      ),
      tabChildren: () => [
        for (
          var index = 0;
          index < AnimeWitcherGlobalRanking.values.length;
          index++
        )
          LazyTabChild(
            controller: _tabController,
            index: index,
            builder: (context) {
              final ranking = AnimeWitcherGlobalRanking.values[index];
              return _RankingPage(
                key: ValueKey<String>(
                  'global-ranking-page-${ranking.queryType}-$rankingGeneration',
                ),
                ranking: ranking,
                loadPage: _loadPage,
                tabs: _tabController,
                tabIndex: index,
              );
            },
          ),
      ],
    );
  }
}

class _RankingPage extends StatefulWidget {
  const _RankingPage({
    super.key,
    required this.ranking,
    required this.loadPage,
    required this.tabs,
    required this.tabIndex,
  });

  final AnimeWitcherGlobalRanking ranking;

  final _RankingPageLoader loadPage;
  final TabController tabs;
  final int tabIndex;

  @override
  State<_RankingPage> createState() => _RankingPageState();
}

class _RankingPageState extends State<_RankingPage>
    with AutomaticKeepAliveClientMixin<_RankingPage> {
  static const int _pageSize = animeWitcherRankingPageSize;
  static const double _loadMoreThreshold = 900;
  static const int _appendIndexMinItems = _pageSize * 4;

  final ScrollController _scrollController = ScrollController();
  final List<MultimediaItem> _items = <MultimediaItem>[];
  Set<String>? _appendKeys;
  late final ValueNotifier<bool> _tabTickerEnabled;
  int _loadGeneration = 0;
  int _nextOffset = 0;
  bool _hasMore = true;
  bool _initialLoading = true;
  bool _loadingMore = false;
  Object? _initialError;
  Object? _loadMoreError;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _tabTickerEnabled = ValueNotifier<bool>(_isTabVisible);
    widget.tabs.addListener(_onTabChange);
    widget.tabs.animation?.addListener(_updateTabTicker);
    _loadInitial();
  }

  @override
  void dispose() {
    widget.tabs.removeListener(_onTabChange);
    widget.tabs.animation?.removeListener(_updateTabTicker);
    _tabTickerEnabled.dispose();
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  String _itemKey(MultimediaItem item) {
    final url = item.url.trim();
    if (url.isNotEmpty) return url;
    return '${item.id}|${item.title}';
  }

  bool get _isTabVisible {
    final tabs = widget.tabs;
    if (tabs.indexIsChanging) {
      // TabBarView warps a multi-tab tap to just the outgoing and incoming
      // pages. Animation values between their indices aren't visible pages.
      return widget.tabIndex == tabs.previousIndex ||
          widget.tabIndex == tabs.index;
    }
    // During a gesture, leave both partially visible tabs free to animate.
    final position = tabs.animation?.value ?? tabs.index.toDouble();
    return (position - widget.tabIndex).abs() < 1;
  }

  void _updateTabTicker() {
    _tabTickerEnabled.value = _isTabVisible;
  }

  void _onTabChange() {
    if (widget.tabs.index != widget.tabIndex) _appendKeys = null;
    _updateTabTicker();
  }

  void _replaceItems(List<MultimediaItem> incoming) {
    _appendKeys = null;
    _items
      ..clear()
      ..addAll(incoming);
  }

  void _appendItems(List<MultimediaItem> incoming, {required bool hasMore}) {
    if (incoming.isEmpty) {
      // An exhausted (or short filtered) page adds no keys. Keep an existing
      // reusable index for a nonterminal page, but never build one just for it.
      if (!hasMore) _appendKeys = null;
      return;
    }
    final saved = _appendKeys;
    _appendKeys = null;
    final existing = saved ?? <String>{};
    // The index is worth retaining only for deeper scrolling on the current
    // tab. Keep the first page intact and drop the index at a fresh page zero,
    // on leaving the tab, or when no more pages can reuse it.
    var retain =
        hasMore &&
        widget.tabs.index == widget.tabIndex &&
        _items.length + incoming.length >= _appendIndexMinItems;
    if (saved == null) {
      for (final item in _items) {
        existing.add(_itemKey(item));
        // Providers can override getters on subclasses. Keep re-reading those
        // keys on later appends, exactly as the uncached path did.
        retain = retain && item.runtimeType == MultimediaItem;
      }
    }
    for (final item in incoming) {
      if (existing.add(_itemKey(item))) {
        _items.add(item);
        retain = retain && item.runtimeType == MultimediaItem;
      }
    }
    _appendKeys = retain && _items.length >= _appendIndexMinItems
        ? existing
        : null;
  }

  Future<void> _loadInitial() async {
    if (!mounted) return;
    final generation = ++_loadGeneration;
    setState(() {
      _initialLoading = true;
      // A fresh first page supersedes any append already in flight.
      _loadingMore = false;
      _initialError = null;
      _loadMoreError = null;
    });
    try {
      final page = await widget.loadPage(
        widget.ranking,
        offset: 0,
        limit: _pageSize,
      );
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _replaceItems(page.items);
        _nextOffset = page.nextOffset;
        _hasMore = page.hasMore && page.nextOffset > 0;
        _initialLoading = false;
      });
      _maybeFillViewport();
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _initialLoading = false;
        _initialError = error;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_initialLoading || _loadingMore || !_hasMore) return;
    final generation = _loadGeneration;
    final requestedOffset = _nextOffset;
    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });
    try {
      final page = await widget.loadPage(
        widget.ranking,
        offset: requestedOffset,
        limit: _pageSize,
      );
      if (!mounted || generation != _loadGeneration) return;
      final nextOffset = page.nextOffset > requestedOffset
          ? page.nextOffset
          : requestedOffset + _pageSize;
      final hasMore = page.hasMore && page.nextOffset > requestedOffset;
      setState(() {
        _appendItems(page.items, hasMore: hasMore);
        _nextOffset = nextOffset;
        _hasMore = hasMore;
        _loadingMore = false;
      });
      _maybeFillViewport();
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loadingMore = false;
        _loadMoreError = error;
      });
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients || !_hasMore || _loadingMore) return;
    if (_scrollController.position.extentAfter <= _loadMoreThreshold) {
      _loadMore();
    }
  }

  void _maybeFillViewport() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_hasMore ||
          _initialLoading ||
          _loadingMore ||
          !_scrollController.hasClients) {
        return;
      }
      if (_scrollController.position.maxScrollExtent < _loadMoreThreshold) {
        _loadMore();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_initialLoading && _items.isEmpty) {
      return _rankingShimmerTicker(
        _tabTickerEnabled,
        const AnimeCatalogShimmer(),
      );
    }
    if (_initialError != null && _items.isEmpty) {
      return _RankingError(onRetry: _loadInitial);
    }
    if (_items.isEmpty) {
      return MouseDragRefreshIndicator(
        onRefresh: _loadInitial,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            SizedBox(
              height: MediaQuery.sizeOf(context).height * 0.55,
              child: Center(child: Text('لا توجد نتائج في هذا التصنيف حاليًا')),
            ),
          ],
        ),
      );
    }

    return _RankingGrid(
      controller: _scrollController,
      items: _items,
      ranking: widget.ranking,
      shimmerTickerEnabled: _tabTickerEnabled,
      loadingMore: _loadingMore,
      loadMoreError: _loadMoreError != null,
      onLoadMoreRetry: _loadMore,
      onRefresh: _loadInitial,
    );
  }
}

// The hidden ranking may keep its items and scroll position mounted, but its
// loading effects only need ticks when visible. Keep refresh and real grid
// animation/scroll controllers outside this private placeholder gate.
Widget _rankingShimmerTicker(ValueListenable<bool> enabled, Widget child) =>
    ValueListenableBuilder<bool>(
      valueListenable: enabled,
      child: child,
      builder: (context, value, child) =>
          TickerMode(enabled: value, child: child!),
    );

class _RankingGrid extends StatelessWidget {
  const _RankingGrid({
    required this.controller,
    required this.items,
    required this.ranking,
    required this.shimmerTickerEnabled,
    required this.loadingMore,
    required this.loadMoreError,
    required this.onLoadMoreRetry,
    required this.onRefresh,
  });

  final ScrollController controller;
  final List<MultimediaItem> items;
  final AnimeWitcherGlobalRanking ranking;

  final ValueListenable<bool> shimmerTickerEnabled;
  final bool loadingMore;
  final bool loadMoreError;
  final Future<void> Function() onLoadMoreRetry;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final grid = moreCatalogGridLayout(context);
    final footerCount = loadingMore
        ? AnimeCatalogShimmer.loadMoreCount
        : loadMoreError
        ? 1
        : 0;
    return MouseDragRefreshIndicator(
      onRefresh: onRefresh,
      child: CatalogDirection(
        child: GridView.builder(
          key: PageStorageKey<String>('global-ranking-${ranking.queryType}'),
          controller: controller,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: grid.padding,
          gridDelegate: grid.delegate,
          itemCount: items.length + footerCount,
          itemBuilder: (context, index) {
            if (index >= items.length) {
              if (loadingMore) {
                return _rankingShimmerTicker(
                  shimmerTickerEnabled,
                  const AnimePosterShimmer(),
                );
              }
              return Center(
                child: TextButton.icon(
                  onPressed: () => onLoadMoreRetry(),
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text('إعادة المحاولة'),
                ),
              );
            }
            final item = items[index];
            return MultimediaCard.fromItem(
              key: ValueKey('${ranking.queryType}-${item.url}'),
              item: item,
              heroTag: heroTagWithId(
                'global-ranking-${ranking.queryType}',
                item,
                index,
                dashed: true,
              ),
              onTap: () => item.openDetails(context),
            );
          },
        ),
      ),
    );
  }
}

class _RankingError extends StatelessWidget {
  const _RankingError({required this.onRetry});

  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, size: 42),
            const SizedBox(height: 12),
            Text('تعذر تحميل هذا التصنيف', textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: () => onRetry(),
              icon: const Icon(Icons.refresh_rounded),
              label: Text('إعادة المحاولة'),
            ),
          ],
        ),
      ),
    );
  }
}
