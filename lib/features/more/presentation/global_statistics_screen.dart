import 'more_sidebar_shell.dart';

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../../../core/utils/localized_text.dart';

import 'package:animewitcher/shared/widgets/mouse_drag_refresh_indicator.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:animewitcher/shared/widgets/underline_segment_tabs.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../core/extensions/native_provider_resolution.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../shared/widgets/anime_catalog_shimmer.dart';
import '../../../shared/widgets/catalog_direction.dart';
import '../../../shared/widgets/multimedia_card.dart';
import '../../../core/router/app_router.dart';
import 'more_catalog_feedback.dart';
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
  AnimeWitcherNativeProvider? _source;
  final _failedRankings = <AnimeWitcherGlobalRanking>{};
  final _latestLoads = <AnimeWitcherGlobalRanking, Object>{};

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: AnimeWitcherGlobalRanking.values.length,
      vsync: this,
    );
    _source = ref.nativeProvider;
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
    try {
      if (provider == null) {
        throw StateError('AnimeWitcher Native provider is unavailable');
      }
      final page = await provider.getGlobalRankingPage(
        ranking,
        offset: offset,
        limit: limit,
      );
      if (!mounted || !identical(_latestLoads[ranking], request)) return page;
      // A populated last page can legitimately reuse the requested cursor.
      // Keep those rows once; a backwards page or empty stall needs retry.
      if (page.hasMore &&
          (page.nextOffset < offset ||
              (page.nextOffset == offset && page.items.isEmpty))) {
        throw StateError('Ranking cursor did not advance');
      }
      _failedRankings.remove(ranking);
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
    }
  }

  void _restart(_NativeRankingInputs? inputs) {
    _inputsAtLoad = inputs;
    _failedRankings.clear();
    _latestLoads.clear();
    setState(() => _rankingGeneration++);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(activeProviderProvider, (_, _) {
      final current = ref.nativeProvider;
      // Changing an unrelated active extension is not a reason to refetch a
      // public native ranking. A replacement of that native source is.
      if (identical(current, _source)) return;
      _source = current;
      _restart(_readNativeInputs());
    });
    ref.listen<int>(accountDataRevisionProvider, (_, next) {
      final inputs = _readNativeInputs();
      final sameInputs = inputs != null && inputs == _inputsAtLoad;
      if (sameInputs &&
          _latestLoads.isEmpty &&
          _failedRankings.isEmpty &&
          ref
              .read(accountDataRevisionProvider.notifier)
              .isProfileUpdate(next)) {
        // Profile metadata does not change a settled native public ranking.
        return;
      }
      _source = ref.nativeProvider;
      _restart(inputs);
    });
    final rankingGeneration = _rankingGeneration;

    return buildMoreCatalogTabs(
      context,
      title: appText(
        context,
        english: 'Global rankings',
        arabic: 'الإحصائيات العالمية',
      ),
      controller: _tabController,
      tabLabels: AnimeWitcherGlobalRanking.values.map(
        (ranking) => appUsesEnglish(context)
            ? ranking.englishTitle
            : ranking.arabicTitle,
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

  // Kept-alive tabs retain their actual position. A replacement generation
  // must not read the previous account's deep offset from PageStorage.
  final ScrollController _scrollController = ScrollController(
    keepScrollOffset: false,
  );
  final List<MultimediaItem> _items = <MultimediaItem>[];
  Set<String>? _appendKeys;
  late final ValueNotifier<bool> _tabTickerEnabled;
  int _loadGeneration = 0;
  int _nextOffset = 0;
  bool _hasMore = true;
  bool _initialLoading = false;
  bool _manualContinue = false;
  bool _deferredFill = false;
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
    if (widget.tabs.index != widget.tabIndex) {
      _appendKeys = null;
    } else if (_deferredFill) {
      _deferredFill = false;
      _maybeFillViewport();
    }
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
    if (!mounted || _initialLoading) return;
    final generation = ++_loadGeneration;
    setState(() {
      _initialLoading = true;
      _manualContinue = false;
      _deferredFill = false;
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
        _manualContinue = _hasMore && _items.isEmpty;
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
    if (!mounted ||
        _initialLoading ||
        _initialError != null ||
        _loadingMore ||
        !_hasMore) {
      return;
    }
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
      setState(() {
        final before = _items.length;
        _hasMore = page.hasMore && page.nextOffset > requestedOffset;
        _appendItems(page.items, hasMore: _hasMore);
        _nextOffset = page.nextOffset;
        // A remote filter can advance by several windows with no visible
        // change. Preserve the cursor without repeatedly fetching offscreen.
        _manualContinue = _hasMore && _items.length == before;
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

  bool get _canAutoPage =>
      _hasMore &&
      !_manualContinue &&
      !_initialLoading &&
      !_loadingMore &&
      _initialError == null &&
      _loadMoreError == null;

  void _onScroll() {
    if (!_canAutoPage ||
        widget.tabs.index != widget.tabIndex ||
        !_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    if (position.pixels > position.minScrollExtent &&
        position.extentAfter <= _loadMoreThreshold) {
      unawaited(_loadMore());
    }
  }

  void _maybeFillViewport() {
    if (!_canAutoPage) return;
    final generation = _loadGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _loadGeneration || !_canAutoPage) return;
      if (widget.tabs.index != widget.tabIndex) {
        _deferredFill = true;
        return;
      }
      if (_scrollController.hasClients &&
          _scrollController.position.maxScrollExtent < _loadMoreThreshold) {
        unawaited(_loadMore());
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_items.isEmpty) {
      if (_initialLoading || _loadingMore) {
        return _rankingShimmerTicker(
          _tabTickerEnabled,
          Semantics(
            container: true,
            liveRegion: true,
            excludeSemantics: true,
            label: _initialLoading
                ? appText(
                    context,
                    english: 'Loading ${widget.ranking.englishTitle}',
                    arabic: 'جارٍ تحميل ${widget.ranking.arabicTitle}',
                  )
                : appText(
                    context,
                    english: 'Loading more from ${widget.ranking.englishTitle}',
                    arabic:
                        'جارٍ تحميل المزيد من ${widget.ranking.arabicTitle}',
                  ),
            child: const AnimeCatalogShimmer(),
          ),
        );
      }
      if (_initialError != null || _loadMoreError != null) {
        return CatalogFirstPageError(
          message: appText(
            context,
            english: 'Could not load this ranking.',
            arabic: 'تعذر تحميل هذا التصنيف',
          ),
          onRetry: _initialError != null ? _loadInitial : _loadMore,
        );
      }
      return MouseDragRefreshIndicator(
        onRefresh: _loadInitial,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: _manualContinue
                    ? TextButton.icon(
                        onPressed: _loadMore,
                        icon: const Icon(Icons.expand_more_rounded),
                        label: Text(
                          appText(
                            context,
                            english: 'Load more',
                            arabic: 'تحميل المزيد',
                          ),
                          textAlign: TextAlign.center,
                        ),
                      )
                    : Text(
                        appText(
                          context,
                          english: 'No results in this ranking right now.',
                          arabic: 'لا توجد نتائج في هذا التصنيف حاليًا',
                        ),
                        textAlign: TextAlign.center,
                      ),
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      children: [
        Expanded(
          child: _RankingGrid(
            controller: _scrollController,
            items: _items,
            ranking: widget.ranking,
            shimmerTickerEnabled: _tabTickerEnabled,
            loadingMore: _loadingMore,
            loadMoreError: _loadMoreError != null,
            continueManually: _manualContinue,
            onLoadMoreRetry: _loadMore,
            onRefresh: _loadInitial,
          ),
        ),
        if (_initialError != null)
          CatalogRecoveryNotice(
            message: appText(
              context,
              english:
                  'Could not refresh this ranking. Showing previous results.',
              arabic: 'تعذر تحديث التصنيف، يتم عرض النتائج السابقة',
            ),
            onRetry: _loadInitial,
          ),
      ],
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
    required this.continueManually,
    required this.onLoadMoreRetry,
    required this.onRefresh,
  });

  final ScrollController controller;
  final List<MultimediaItem> items;
  final AnimeWitcherGlobalRanking ranking;

  final ValueListenable<bool> shimmerTickerEnabled;
  final bool loadingMore;
  final bool loadMoreError;
  final bool continueManually;
  final Future<void> Function() onLoadMoreRetry;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final grid = moreCatalogGridLayout(context);
    final footerCount = loadingMore
        ? AnimeCatalogShimmer.loadMoreCount
        : loadMoreError || continueManually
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
          // MultimediaCard already isolates its artwork and labels.
          addRepaintBoundaries: false,
          itemCount: items.length + footerCount,
          itemBuilder: (context, index) {
            if (index >= items.length) {
              if (loadingMore) {
                final shimmer = _rankingShimmerTicker(
                  shimmerTickerEnabled,
                  const AnimePosterShimmer(),
                );
                return RepaintBoundary(
                  child: index == items.length
                      ? Semantics(
                          container: true,
                          liveRegion: true,
                          excludeSemantics: true,
                          label: appText(
                            context,
                            english:
                                'Loading more from ${ranking.englishTitle}',
                            arabic:
                                'جارٍ تحميل المزيد من ${ranking.arabicTitle}',
                          ),
                          child: shimmer,
                        )
                      : shimmer,
                );
              }
              return Center(
                child: TextButton.icon(
                  onPressed: onLoadMoreRetry,
                  icon: Icon(
                    loadMoreError
                        ? Icons.refresh_rounded
                        : Icons.expand_more_rounded,
                  ),
                  label: Text(
                    loadMoreError
                        ? appText(
                            context,
                            english: 'Try again',
                            arabic: 'إعادة المحاولة',
                          )
                        : appText(
                            context,
                            english: 'Load more',
                            arabic: 'تحميل المزيد',
                          ),
                    textAlign: TextAlign.center,
                  ),
                ),
              );
            }
            final item = items[index];
            return MultimediaCard.fromItem(
              key: ValueKey((ranking, index, item.url)),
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
