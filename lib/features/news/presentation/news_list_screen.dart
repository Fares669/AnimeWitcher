import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:animewitcher/shared/widgets/mouse_drag_refresh_indicator.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';

import '../../../core/extensions/base_provider.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/utils/artwork_quality.dart';
import '../../../core/utils/catalog_request_window.dart';
import '../../../core/utils/localized_text.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../home/presentation/widgets/news_card.dart';
import 'news_utils.dart';

class NewsListScreen extends StatefulWidget {
  const NewsListScreen({
    super.key,
    required this.initialItems,
    required this.loadPage,
    this.title,
    this.initialNextOffset = 0,
    this.initialHasMore = true,
    this.refreshReplacesPagination = false,
    this.onOpen,
    this.onAnimeTap,
  });

  final String? title;
  final List<NewsItem> initialItems;
  final int initialNextOffset;
  final bool initialHasMore;

  /// Whether a successful refresh supersedes a pending positive-offset page.
  /// The general News feed continues to merge any already pending page.
  final bool refreshReplacesPagination;
  final Future<ProviderNewsPage> Function(int offset, int limit) loadPage;
  final void Function(NewsItem item)? onOpen;
  final void Function(NewsItem item)? onAnimeTap;

  @override
  State<NewsListScreen> createState() => _NewsListScreenState();
}

class _PendingFirstNewsPage {
  _PendingFirstNewsPage(this.loadPage, this.future);

  final Future<ProviderNewsPage> Function(int offset, int limit) loadPage;
  final Future<ProviderNewsPage> future;
}

typedef _NewsCardConfig = ({
  NewsItem item,
  int source,
  bool expandToFill,
  (int, int)? galleryCoverSize,
  bool customOpen,
  bool animeEnabled,
  Object? timeBucket,
  NewsCard child,
});

class _NewsListScreenState extends State<NewsListScreen> {
  static const _sideInset = 12.0;
  static const _columnGap = 12.0;
  static const _nearbyCardLimit = 24;
  final _nearbyCards = <int, _NewsCardConfig>{};

  late final ScrollController _scrollController;
  bool _observingScroll = false;
  final _newsArticleOpener = NewsArticleOpener();
  late AppPageAppBar _appBar;

  // Feed page updates do not change the progressive header. Keep the same
  // header widget so its theme-aware tree only rebuilds for its own inputs.
  AppPageAppBar _makeAppBar() => AppPageAppBar.adaptive(
    context,
    title: widget.title ?? appText(context, english: 'News', arabic: 'الأخبار'),
    onBack: () => Navigator.of(context).maybePop(),
  );
  late List<NewsItem> _items;
  bool _canAppendInPlace = false;
  bool _hasMore = true;
  bool _isLoading = false;
  bool _refreshFailed = false;
  bool _pageLoadFailed = false;
  bool _loadScheduled = false;
  int _nextOffset = 0;
  int _sourceGeneration = 0;
  // A pull and a continuation are independent. Only page zero is shared,
  // and switching feeds must release both waiters, not their shared source.
  final _firstWindow = CatalogRequestWindow();
  final _appendWindow = CatalogRequestWindow();
  _PendingFirstNewsPage? _pendingFirstPage;
  Future<ProviderNewsPage>? _pendingSnapshotAppend;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    _installPreview();
  }

  void _installPreview() {
    _canAppendInPlace = false;
    _items = List<NewsItem>.from(widget.initialItems);
    _nextOffset = widget.initialNextOffset;
    _hasMore = widget.initialHasMore;
    _syncScrollObservation();
    if (_items.isEmpty && _hasMore) {
      _scheduleLoad();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _nearbyCards.clear();
    // Refresh on theme, locale or text-scale changes, not on article appends.
    _appBar = _makeAppBar();
  }

  @override
  void didUpdateWidget(NewsListScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title) {
      _appBar = _makeAppBar();
    }
    // Method tear-offs can be equal without being identical. Re-reading
    // one is not a source switch. A changed seed or cursor, however, is a
    // new snapshot, even if the same provider still owns it.
    if (oldWidget.loadPage != widget.loadPage ||
        oldWidget.initialNextOffset != widget.initialNextOffset ||
        oldWidget.initialHasMore != widget.initialHasMore ||
        oldWidget.refreshReplacesPagination !=
            widget.refreshReplacesPagination ||
        !listEquals(oldWidget.initialItems, widget.initialItems)) {
      _retireRequests();
      _isLoading = false;
      _loadScheduled = false;
      _pageLoadFailed = false;
      _refreshFailed = false;
      _installPreview();
    }
  }

  void _retireRequests() {
    _sourceGeneration++;
    _nearbyCards.clear();
    _pendingFirstPage = null;
    _pendingSnapshotAppend = null;
    _firstWindow.cancel();
    _appendWindow.cancel();
  }

  void _scheduleLoad() {
    _loadScheduled = true;
    final generation = _sourceGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _sourceGeneration) return;
      _loadScheduled = false;
      _loadMore();
    });
  }

  @override
  void dispose() {
    _retireRequests();
    if (_observingScroll) _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  // When the current cursor cannot admit an automatic page, do not inspect
  // scroll metrics for every offset change. Re-arm on the existing state
  // transitions, without synthesizing a scroll or changing explicit retries.
  void _syncScrollObservation() {
    final observe = _canLoadMore();
    if (_observingScroll == observe) return;
    _observingScroll = observe;
    if (observe) {
      _scrollController.addListener(_onScroll);
    } else {
      _scrollController.removeListener(_onScroll);
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.extentAfter < 500 && _canLoadMore()) {
      _loadMore();
    }
  }

  // Near the end, a fling can notify on every frame even when the current
  // cursor is held, exhausted or waiting for an explicit retry. Reject those
  // events before entering the async loader, using its same admission rule.
  bool _canLoadMore({bool retry = false}) =>
      mounted && !_isLoading && _hasMore && (!_pageLoadFailed || retry);

  Future<ProviderNewsPage> _requestPage(int offset) async {
    final loadPage = widget.loadPage;
    if (offset != 0) {
      return _appendWindow.run(() => loadPage(offset, 20));
    }

    // An initial load and a pull can request the same first page. Share only
    // the pending fetch; each caller still decides how to apply the result.
    final pending = _pendingFirstPage;
    if (pending != null && pending.loadPage == loadPage) {
      return pending.future;
    }

    final request = _PendingFirstNewsPage(
      loadPage,
      _firstWindow.run(() => loadPage(0, 20)),
    );
    _pendingFirstPage = request;
    try {
      return await request.future;
    } finally {
      if (identical(_pendingFirstPage, request)) _pendingFirstPage = null;
    }
  }

  Future<void> _loadMore({bool retry = false}) async {
    // A scroll notification can fire again when the footer changes size.
    // After an error only an explicit retry or refresh may issue another call.
    if (!_canLoadMore(retry: retry)) return;
    final generation = _sourceGeneration;
    final offset = _nextOffset;
    final snapshotAppend = widget.refreshReplacesPagination && offset > 0;
    setState(() {
      _pageLoadFailed = false;
      _isLoading = true;
    });
    _syncScrollObservation();
    final request = _requestPage(offset);
    if (snapshotAppend) _pendingSnapshotAppend = request;
    bool isCurrent() =>
        mounted &&
        generation == _sourceGeneration &&
        (!snapshotAppend || identical(_pendingSnapshotAppend, request));
    try {
      final page = await request;
      if (!isCurrent()) return;
      if (page.hasMore && page.nextOffset <= offset) {
        // Stop automatic scrolling at a stuck cursor, but keep this page
        // explicitly retryable. A broken response is not a genuinely empty feed.
        setState(() {
          if (page.items.isNotEmpty) _appendItems(page.items);
          _pageLoadFailed = true;
        });
        _syncScrollObservation();
        return;
      }
      setState(() {
        _appendItems(page.items);
        _nextOffset = page.nextOffset;
        _hasMore = page.hasMore;
      });
      _syncScrollObservation();
    } catch (_) {
      if (isCurrent()) {
        setState(() => _pageLoadFailed = true);
        _syncScrollObservation();
      }
    } finally {
      if (isCurrent()) {
        setState(() {
          if (snapshotAppend) _pendingSnapshotAppend = null;
          _isLoading = false;
        });
        _syncScrollObservation();
      }
    }
  }

  void _appendItems(List<NewsItem> incoming) {
    if (!_canAppendInPlace) {
      // A Home seed or refresh result may contain duplicate IDs. Keep it
      // visible as delivered until pagination, then keep the first position
      // and latest payload, just as for duplicates in subsequent pages.
      final merged = <String, NewsItem>{
        for (final item in _items) item.id: item,
        for (final item in incoming) item.id: item,
      };
      _items = merged.values.toList();
      _canAppendInPlace = true;
      return;
    }

    if (incoming.isEmpty) return;
    // Index only the new page. Keep the owned list across appends rather than
    // temporarily indexing and copying the entire accumulated feed.
    final pending = <String, NewsItem>{
      for (final item in incoming) item.id: item,
    };
    List<(int, NewsItem)>? replacements;
    for (var i = 0; i < _items.length && pending.isNotEmpty; i++) {
      final item = pending.remove(_items[i].id);
      if (item != null) (replacements ??= []).add((i, item));
    }
    if (replacements != null) {
      for (final (index, item) in replacements) {
        _items[index] = item;
      }
    }
    _items.addAll(pending.values);
  }

  Future<void> _refresh() async {
    final generation = _sourceGeneration;
    if (_refreshFailed) setState(() => _refreshFailed = false);
    try {
      final page = await _requestPage(0);
      // The callback can change while a pull is pending. Its old result
      // cannot replace the selected source's list or pagination state.
      if (!mounted || generation != _sourceGeneration) return;
      if (page.hasMore && page.nextOffset <= 0) {
        throw StateError('The news page cursor did not advance.');
      }
      setState(() {
        if (_pendingSnapshotAppend != null) {
          // The old positive-offset page may still complete, but only the
          // newly refreshed cursor can own the next append and its spinner.
          _pendingSnapshotAppend = null;
          _appendWindow.cancel();
          _isLoading = false;
        }
        _nearbyCards.clear();
        _items = page.items;
        _pageLoadFailed = false;
        _refreshFailed = false;
        _canAppendInPlace = false;
        _nextOffset = page.nextOffset;
        _hasMore = page.hasMore;
      });
      _syncScrollObservation();
    } catch (_) {
      if (!mounted || generation != _sourceGeneration) return;
      if (_items.isNotEmpty) {
        // Preserve the articles and their pagination cursor. Only an explicit
        // refresh can retry this request; scrolling still owns page appends.
        if (!_refreshFailed) setState(() => _refreshFailed = true);
        return;
      }
      setState(() {
        _nextOffset = 0;
        _hasMore = true;
        _pageLoadFailed = true;
      });
      _syncScrollObservation();
    }
  }

  @override
  Widget build(BuildContext context) {
    final generation = _sourceGeneration;
    final size = MediaQuery.sizeOf(context);
    final safe = MediaQuery.paddingOf(context);
    final columns = newsListColumnCount(size);
    final galleryCoverSize = _galleryCoverSize(size);
    final resize = MediaQuery.textScalerOf(context);
    // The grid needs room for its three-line title, date and image actions.
    // Grow only at accessibility sizes; the standard two-column extent stays.
    final toolbarHeight = _appBar.preferredSize.height;
    final landscapeExtent = math.max(
      newsListLandscapeMainAxisExtent(
        size: size,
        padding: safe,
        toolbarHeight: toolbarHeight,
      ),
      64 + resize.scale(15) * 3 * 1.35 + resize.scale(11) * 1.55,
    );
    final headerTop = safe.top + toolbarHeight;
    final feedPadding = EdgeInsets.fromLTRB(
      _sideInset + safe.left,
      headerTop + 12,
      _sideInset + safe.right,
      28 + safe.bottom,
    );
    final itemCount =
        _items.length + (_hasMore || _isLoading || _pageLoadFailed ? 1 : 0);
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: _appBar,
      bottomNavigationBar: _refreshFailed && _items.isNotEmpty
          ? Semantics(
              liveRegion: true,
              child: SafeArea(
                top: false,
                child: ListTile(
                  key: const ValueKey('news-refresh-notice'),
                  tileColor: Theme.of(context).colorScheme.surfaceContainerHigh,
                  title: Text(
                    appText(
                      context,
                      english: 'Could not refresh the news',
                      arabic: 'تعذّر تحديث الأخبار',
                    ),
                  ),
                  trailing: IconButton(
                    tooltip: AppLocalizations.of(context)!.retry,
                    icon: const Icon(Icons.refresh_rounded),
                    onPressed: () async {
                      if (mounted &&
                          generation == _sourceGeneration &&
                          _refreshFailed) {
                        await _refresh();
                      }
                    },
                  ),
                ),
              ),
            )
          : null,
      body: MouseDragRefreshIndicator(
        // Reset scroll and any active pull when replacing the visible feed.
        key: ValueKey(generation),
        onRefresh: () async {
          if (mounted && generation == _sourceGeneration) await _refresh();
        },
        child: _items.isEmpty
            ? CustomScrollView(
                controller: _scrollController,
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      24 + safe.left,
                      headerTop + 16,
                      24 + safe.right,
                      24 + safe.bottom,
                    ),
                    sliver: SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                        child: _isLoading || _loadScheduled
                            ? const CircularProgressIndicator()
                            : _NewsMessage(
                                failed: _pageLoadFailed,
                                hasMore: _hasMore,
                                onRetry: _pageAction(retry: _pageLoadFailed),
                              ),
                      ),
                    ),
                  ),
                ],
              )
            : columns == 1
            ? ListView.separated(
                controller: _scrollController,
                padding: feedPadding,
                physics: const AlwaysScrollableScrollPhysics(),
                itemCount: itemCount,
                separatorBuilder: (_, index) {
                  if (index >= _items.length - 1) {
                    return const SizedBox.shrink();
                  }
                  return const SizedBox(height: 12);
                },
                itemBuilder: (context, index) => _newsItem(
                  index,
                  expandToFill: false,
                  galleryCoverSize: galleryCoverSize,
                ),
              )
            : GridView.builder(
                controller: _scrollController,
                padding: feedPadding,
                physics: const AlwaysScrollableScrollPhysics(),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: _columnGap,
                  mainAxisExtent: landscapeExtent,
                ),
                itemCount: itemCount,
                itemBuilder: (context, index) => _newsItem(
                  index,
                  expandToFill: true,
                  galleryCoverSize: galleryCoverSize,
                ),
              ),
      ),
    );
  }

  (int, int)? _galleryCoverSize(Size size) {
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android ||
        !artworkUsesLowRamAndroid) {
      return null;
    }
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final shortSide = size.shortestSide;
    final longSide = size.longestSide;
    // Keep high-density screens and larger windows on the original path.
    if (!dpr.isFinite ||
        dpr <= 0 ||
        dpr > 2.5 ||
        !longSide.isFinite ||
        shortSide <= _sideInset * 2 ||
        shortSide >= 600) {
      return null;
    }
    final paintWidth = math.max(
      shortSide - _sideInset * 2,
      (longSide - _sideInset * 2 - _columnGap) / 2,
    );
    // The full grid tile height bounds its image. Use zero safe-area padding
    // so cutouts and 90° rotation don't change these cover cache keys.
    final paintHeight = math.max(
      NewsCard.fullImageHeight,
      newsListLandscapeMainAxisExtent(
        size: Size(longSide, shortSide),
        padding: EdgeInsets.zero,
      ),
    );
    int bucket(double paint) => (paint * dpr * 1.375 / 32).ceil() * 32;
    return (bucket(paintWidth), bucket(paintHeight));
  }

  VoidCallback _pageAction({bool retry = false}) {
    final generation = _sourceGeneration;
    final cursor = _nextOffset;
    return () async {
      if (generation == _sourceGeneration &&
          cursor == _nextOffset &&
          retry == _pageLoadFailed) {
        await _loadMore(retry: retry);
      }
    };
  }

  Widget _newsItem(
    int index, {
    required bool expandToFill,
    required (int, int)? galleryCoverSize,
  }) {
    if (index >= _items.length) {
      if (_pageLoadFailed) {
        return _NewsPageButton(
          retry: true,
          onPressed: _pageAction(retry: true),
        );
      }
      if (_isLoading) {
        return const Padding(
          padding: EdgeInsets.all(16),
          child: Center(child: CircularProgressIndicator()),
        );
      }

      // Also reachable by keyboard, or when the returned page is shorter than
      // the viewport and there is nothing to scroll to trigger a fetch.
      return _NewsPageButton(onPressed: _pageAction());
    }

    final item = _items[index];
    final source = _sourceGeneration;
    final cacheable = item.runtimeType == NewsItem;
    final customOpen = widget.onOpen != null;
    final animeEnabled = widget.onAnimeTap != null;
    final timeBucket = cacheable ? newsCardTimeBucket(item.publishedAt) : null;
    final previous = _nearbyCards.remove(index);
    if (cacheable &&
        previous != null &&
        identical(previous.item, item) &&
        previous.source == source &&
        previous.expandToFill == expandToFill &&
        previous.galleryCoverSize == galleryCoverSize &&
        previous.customOpen == customOpen &&
        previous.animeEnabled == animeEnabled &&
        previous.timeBucket == timeBucket) {
      _nearbyCards[index] = previous;
      return previous.child;
    }
    // Delayed pointer/assistive activation must still refer to the same
    // currently visible edition, including in-place duplicate corrections.
    bool isCurrent() =>
        mounted &&
        source == _sourceGeneration &&
        index < _items.length &&
        identical(_items[index], item);

    Future<void> open() async {
      if (!isCurrent()) return;
      final custom = widget.onOpen;
      if (custom != null) {
        custom(item);
      } else if (newsArticleUri(item) != null) {
        await _newsArticleOpener.open(context, item);
      }
    }

    final card = NewsCard(
      item: item,
      compact: false,
      expandToFill: expandToFill,
      galleryCoverSize: galleryCoverSize,
      onOpen: customOpen || newsArticleUri(item) != null ? open : null,
      onAnimeTap: !animeEnabled
          ? null
          : () {
              if (isCurrent()) widget.onAnimeTap?.call(item);
            },
    );
    if (cacheable) {
      if (_nearbyCards.length >= _nearbyCardLimit) {
        _nearbyCards.remove(_nearbyCards.keys.first);
      }
      _nearbyCards[index] = (
        item: item,
        source: source,
        expandToFill: expandToFill,
        galleryCoverSize: galleryCoverSize,
        customOpen: customOpen,
        animeEnabled: animeEnabled,
        timeBucket: timeBucket,
        child: card,
      );
    }
    return card;
  }
}

/// The feed completed with no articles, or failed before showing its first
/// article. These outcomes need distinct feedback; neither proves it is offline.
class _NewsMessage extends StatelessWidget {
  const _NewsMessage({
    required this.failed,
    required this.hasMore,
    required this.onRetry,
  });
  final bool failed;
  final bool hasMore;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Semantics(
      liveRegion: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Icon(
                failed ? Icons.feed_outlined : Icons.newspaper_rounded,
                color: colors.onSurfaceVariant,
                size: 32,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            appText(
              context,
              english: failed
                  ? 'Could not load the news'
                  : hasMore
                  ? 'No articles on this page'
                  : 'No news yet',
              arabic: failed
                  ? 'تعذّر تحميل الأخبار'
                  : hasMore
                  ? 'لا توجد أخبار في هذه الصفحة'
                  : 'لا توجد أخبار حاليًا',
            ),
            textAlign: TextAlign.center,
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          Text(
            appText(
              context,
              english: failed
                  ? 'Try again to see the latest news.'
                  : hasMore
                  ? 'You can load the next page.'
                  : 'New articles will appear here.',
              arabic: failed
                  ? 'أعِد المحاولة لعرض أحدث الأخبار.'
                  : hasMore
                  ? 'يمكنك الانتقال إلى الصفحة التالية.'
                  : 'ستظهر الأخبار الجديدة هنا عند توفرها.',
            ),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          if (failed || hasMore) ...[
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: onRetry,
              icon: Icon(
                failed ? Icons.refresh_rounded : Icons.expand_more_rounded,
              ),
              label: Text(
                failed
                    ? AppLocalizations.of(context)!.retry
                    : _loadMoreLabel(context),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// The realized footer, rather than a retained list or grid builder, observes
// language changes. The same request cursor and controls remain mounted.
class _NewsPageButton extends StatelessWidget {
  const _NewsPageButton({required this.onPressed, this.retry = false});

  final VoidCallback onPressed;
  final bool retry;

  @override
  Widget build(BuildContext context) => Center(
    child: TextButton.icon(
      onPressed: onPressed,
      icon: Icon(retry ? Icons.refresh_rounded : Icons.expand_more_rounded),
      label: Text(
        retry
            ? appText(
                context,
                english: 'Retry loading more',
                arabic: 'إعادة محاولة تحميل المزيد',
              )
            : _loadMoreLabel(context),
      ),
    ),
  );
}

String _loadMoreLabel(BuildContext context) =>
    appText(context, english: 'Load more', arabic: 'تحميل المزيد');
