import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:animewitcher/shared/widgets/mouse_drag_refresh_indicator.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/home_section_titles.dart';

import 'package:animewitcher/core/router/app_router.dart';

import '../../../core/utils/catalog_label.dart';
import '../../../core/utils/image_utils.dart';
import '../../../core/utils/localized_text.dart';
import '../../../core/utils/responsive_breakpoints.dart';
import '../../../shared/widgets/catalog_page.dart';
import '../../../shared/widgets/multimedia_card.dart';
import 'widgets/home_watching_episodes.dart';

enum ViewAllCategory {
  popularMovies,
  popularTV,
  nowPlayingMovies,
  onTheAirTV,
  topRatedMovies,
  topRatedTV,
  airingTodayTV,
  trending,

  /// Provider-sourced content from the home screen.
  providerContent,
}

class ViewAllScreen extends StatefulWidget {
  final String title;
  final List<MultimediaItem> initialMediaList;
  final ViewAllCategory category;
  final void Function(MultimediaItem item)? onTap;

  /// Loads exactly one provider page. The page is requested only when the
  /// user approaches the bottom, so View All never downloads the full catalog.
  final Future<ProviderMediaPage> Function(int offset)? loadPage;

  /// The source cursor after the seeded items, when that page is already loaded.
  final int? initialOffset;
  final bool initialHasMore;

  /// Forces portrait cards in this View All grid. Used by sections such as
  /// Latest Added Works so mobile keeps the same compact 3-card row layout
  /// as the home section instead of switching to two landscape cards.
  final bool forcePortrait;

  /// Embedded catalog panes use their surrounding sidebar for navigation.
  final bool canPop;

  /// Keep the alphabetical catalog's fixed title readable at large text sizes.
  final bool fitHeaderTitle;

  /// Displayed for an exhausted, genuinely empty collection.
  final String? emptyMessage;

  /// Marks titles currently in the signed-in user's Watching list.
  final bool highlightWatching;
  final MultimediaCardTiming? cardTiming;

  const ViewAllScreen({
    super.key,
    required this.title,
    required this.initialMediaList,
    required this.category,
    this.onTap,
    this.loadPage,
    this.initialOffset,
    this.initialHasMore = true,
    this.forcePortrait = false,
    this.canPop = true,
    this.fitHeaderTitle = false,
    this.emptyMessage,
    this.highlightWatching = false,
    this.cardTiming,
  });

  @override
  State<ViewAllScreen> createState() => _ViewAllScreenState();
}

class _ViewAllScreenState extends State<ViewAllScreen> {
  final ScrollController _scrollController = ScrollController();
  final List<MultimediaItem> _providerItems = <MultimediaItem>[];
  Set<String>? _providerSeen;

  bool _isPortrait = true;
  bool _providerLoading = false;
  bool _providerHasMore = true;
  Object? _providerLoadError;
  int _providerOffset = 0;
  int _emptyProviderPages = 0;
  int _sourceGeneration = 0;
  int _aspectProbeGeneration = 0;
  bool _observingScroll = false;

  bool get _isProvider => widget.category == ViewAllCategory.providerContent;

  // These are the existing automatic-scroll and page-request admission
  // guards combined. A pending, failed or exhausted catalogue never needs
  // a pagination callback for each scroll tick. The controller owns the
  // position attachment; explicit retry and metrics/post-load fill remain
  // independent entry points.
  bool get _acceptsScrollDemand =>
      _isProvider &&
      widget.loadPage != null &&
      _providerHasMore &&
      !_providerLoading &&
      _providerLoadError == null;

  void _syncScrollObservation() {
    final observe = _acceptsScrollDemand;
    if (observe == _observingScroll) return;
    _observingScroll = observe;
    if (observe) {
      _scrollController.addListener(_onScroll);
    } else {
      _scrollController.removeListener(_onScroll);
    }
  }

  @override
  void initState() {
    super.initState();
    _resetSource();
    _scheduleInitialPage();
  }

  @override
  void didUpdateWidget(ViewAllScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.category == widget.category &&
        oldWidget.loadPage == widget.loadPage &&
        oldWidget.initialOffset == widget.initialOffset &&
        oldWidget.initialHasMore == widget.initialHasMore &&
        _refreshMatchingSeed(oldWidget.initialMediaList)) {
      // Neither fresh metadata nor a layout update is a new page source.
      if (oldWidget.forcePortrait != widget.forcePortrait ||
          (!widget.forcePortrait &&
              widget.initialMediaList.isNotEmpty &&
              oldWidget.initialMediaList.first.posterImageUrl !=
                  widget.initialMediaList.first.posterImageUrl)) {
        _resetAspectRatio();
      }
      return;
    }
    ++_sourceGeneration;
    _resetSource();
    _scheduleInitialPage();
  }

  // MultimediaItem equality omits route and presentation fields such as
  // media type, request headers and year. Keep fresh instances in the visible
  // seed without discarding appended rows, the cursor, or a pending request.
  bool _refreshMatchingSeed(List<MultimediaItem> previous) {
    final next = widget.initialMediaList;
    if (identical(previous, next)) return true;
    if (!_isProvider) return listEquals(previous, next);
    if (previous.length != next.length) return false;
    bool changed = false;
    for (int i = 0; i < next.length; i++) {
      if (identical(previous[i], next[i])) continue;
      if (_itemKey(previous[i]) != _itemKey(next[i])) return false;
      changed = true;
    }
    if (!changed) return true;

    // The original seed may include duplicate aliases. Only first occurrences
    // occupy slots, so never write a later alias over a continuation page.
    final seen = <String>{};
    int slot = 0;
    for (final item in next) {
      if (seen.add(_itemKey(item))) _providerItems[slot++] = item;
    }
    return true;
  }

  void _resetSource() {
    _providerItems.clear();
    _providerSeen = null;
    _providerLoading = false;
    _providerLoadError = null;
    _emptyProviderPages = 0;
    final cursor = widget.initialOffset ?? 0;
    _providerOffset = cursor < 0 ? 0 : cursor;
    _providerHasMore = widget.loadPage != null && widget.initialHasMore;

    if (_isProvider) {
      final seen = <String>{};
      for (final item in widget.initialMediaList) {
        final key = _itemKey(item);
        if (seen.add(key)) _providerItems.add(item);
      }
      if (_providerHasMore) _providerSeen = seen;
    }

    _resetAspectRatio();
    _syncScrollObservation();
  }

  void _resetAspectRatio() {
    _aspectProbeGeneration++;
    _isPortrait = true;
    if (!widget.forcePortrait && widget.initialMediaList.isNotEmpty) {
      _checkAspectRatio();
    }
  }

  void _scheduleInitialPage() {
    final generation = _sourceGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _sourceGeneration) return;
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(_scrollController.position.minScrollExtent);
      }
      if (!_isProvider || !_providerHasMore) return;
      if (widget.initialOffset == null || _providerItems.isEmpty) {
        _loadNextProviderPage();
      } else {
        _ensureProviderFill(onlyIfNotScrollable: true);
      }
    });
  }

  // Providers can reuse relative links, including identical paths for an
  // anime and its manga. Keep their spelling intact in a separate namespace
  // from normalized, globally unique native watch IDs.
  String _scopedKey(MultimediaItem item, String identity) {
    final provider = item.provider ?? '';
    return 'source:${item.contentType.index}:${provider.length}:$provider:$identity';
  }

  String _itemKey(MultimediaItem item) {
    final url = item.url.trim();
    if (url.isNotEmpty) {
      // The native catalogue emits a plain first-party watch URL per card.
      // Avoid parsing and splitting it. Unusual syntax still goes through
      // Uri so case, encoding and path normalization keep their old meaning.
      const nativeWatch = 'https://animewitcher.com/watch/';
      if (url.startsWith(nativeWatch) &&
          url.length > nativeWatch.length &&
          _hasPlainWatchId(url, nativeWatch.length)) {
        return 'animewitcher:watch:${url.substring(nativeWatch.length)}';
      }
      // These catalogue adapters supply URLs on their own exact origin.
      // Avoid another URI parse on these known external paths.
      if (url.startsWith('https://witanime.site/') ||
          url.startsWith('https://anime3rb.com/')) {
        return _scopedKey(item, url);
      }
      final uri = Uri.tryParse(url);
      if (uri != null &&
          (uri.scheme == 'https' || uri.scheme == 'http') &&
          !uri.hasPort &&
          uri.userInfo.isEmpty &&
          (uri.host == 'animewitcher.com' ||
              uri.host == 'www.animewitcher.com') &&
          uri.pathSegments.length >= 2 &&
          uri.pathSegments.first == 'watch' &&
          uri.pathSegments[1].isNotEmpty) {
        return 'animewitcher:watch:${uri.pathSegments[1]}';
      }
      return _scopedKey(item, url);
    }
    final fallback =
        '${item.id}:${item.title.length}:${item.title}:${item.posterUrl}';
    return 'missing:${_scopedKey(item, fallback)}';
  }

  static bool _hasPlainWatchId(String url, int start) {
    for (var index = start; index < url.length; index++) {
      final unit = url.codeUnitAt(index);
      if ((unit >= 0x30 && unit <= 0x39) ||
          (unit >= 0x41 && unit <= 0x5a) ||
          (unit >= 0x61 && unit <= 0x7a) ||
          unit == 0x2d ||
          unit == 0x5f ||
          unit == 0x7e) {
        continue;
      }
      return false;
    }
    return true;
  }

  Future<void> _loadNextProviderPage() async {
    final loader = widget.loadPage;
    if (!_isProvider || loader == null || _providerLoading) {
      return;
    }
    if (!_providerHasMore && _providerLoadError == null) {
      return;
    }

    final requestedOffset = _providerOffset;
    final generation = _sourceGeneration;
    setState(() {
      _providerLoading = true;
      _providerLoadError = null;
    });
    _syncScrollObservation();

    try {
      final page = await loader(requestedOffset)
          .timeout(const Duration(seconds: 30));
      if (!mounted || generation != _sourceGeneration) return;
      if (page.hasMore && page.nextOffset <= requestedOffset) {
        throw StateError('The provider page cursor did not advance.');
      }

      final previousCount = _providerItems.length;
      final seen = _providerSeen!;
      for (final item in page.items) {
        if (seen.add(_itemKey(item))) {
          _providerItems.add(item);
        }
      }

      setState(() {
        if (page.nextOffset > requestedOffset) {
          _providerOffset = page.nextOffset;
        }
        _providerHasMore = page.hasMore;
        // Keep all cards, but release their pagination index once the source
        // has no more pages. A source change builds a fresh index.
        if (!_providerHasMore) _providerSeen = null;
        _providerLoading = false;
        _emptyProviderPages = _providerItems.length == previousCount
            ? _emptyProviderPages + 1
            : 0;
        // Sparse catalogues may skip ranks, but never spin through them forever.
        if (_providerHasMore && _emptyProviderPages >= 3) {
          _providerLoadError = StateError(
            'No new titles in consecutive pages.',
          );
        }
      });
      _syncScrollObservation();

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (generation == _sourceGeneration) _ensureProviderFill();
      });
    } catch (error) {
      if (!mounted || generation != _sourceGeneration) return;
      setState(() {
        _providerLoading = false;
        _providerLoadError = error;
      });
      _syncScrollObservation();
    }
  }

  void _ensureProviderFill({bool onlyIfNotScrollable = false}) {
    if (!mounted ||
        !_providerHasMore ||
        _providerLoading ||
        _providerLoadError != null) {
      return;
    }
    if (!_scrollController.hasClients ||
        (onlyIfNotScrollable
            ? _scrollController.position.maxScrollExtent <= 0
            : _scrollController.position.extentAfter <= 500)) {
      _loadNextProviderPage();
    }
  }

  // Growing a window or dismissing the keyboard may remove the last
  // scrollable pixel without sending a scroll event. Fill the empty space
  // using the existing failure, in-flight and exhaustion guards.
  bool _onGridMetrics(ScrollMetricsNotification notification) {
    if (notification.depth == 0 &&
        notification.metrics.axis == Axis.vertical &&
        _isProvider &&
        _providerItems.isNotEmpty &&
        _scrollController.hasClients) {
      _ensureProviderFill(onlyIfNotScrollable: true);
    }
    return false;
  }

  Future<void> _retryProviderPage() {
    _emptyProviderPages = 0;
    return _loadNextProviderPage();
  }

  Future<void> _checkAspectRatio() async {
    if (widget.forcePortrait || widget.initialMediaList.isEmpty) return;
    final url = widget.initialMediaList.first.posterImageUrl;
    if (url.isEmpty) return;
    final generation = _aspectProbeGeneration;
    final isPortrait = await ImageUtils.isImagePortrait(url);
    if (mounted &&
        generation == _aspectProbeGeneration &&
        _isPortrait != isPortrait) {
      setState(() => _isPortrait = isPortrait);
    }
  }

  void _onScroll() {
    if (!_acceptsScrollDemand || !_scrollController.hasClients) {
      return;
    }
    if (_scrollController.position.pixels <
        _scrollController.position.maxScrollExtent - 500) {
      return;
    }
    _loadNextProviderPage();
  }

  @override
  void dispose() {
    if (_observingScroll) {
      _scrollController.removeListener(_onScroll);
    }
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = _isProvider ? _providerItems : widget.initialMediaList;
    final timing = widget.cardTiming ??
        (_isProvider && isLatestEpisodesSectionTitle(widget.title)
            ? MultimediaCardTiming.latestEpisode
            : MultimediaCardTiming.catalog);
    final isLoading = _isProvider && _providerLoading;
    final hasProviderLoadError = _isProvider && _providerLoadError != null;

    final isDesktop = context.isDesktop;
    final maxExtent = isDesktop
        ? (_isPortrait ? 240.0 : 340.0)
        : (_isPortrait ? 150.0 : 220.0);
    final gridHorizontalPadding = _isPortrait
        ? MultimediaCardLayout.catalogGridHorizontalPadding(context)
        : 16.0;
    final gridCrossAxisSpacing = _isPortrait
        ? MultimediaCardLayout.catalogGridCrossAxisSpacing(context)
        : 16.0;
    final gridMainAxisSpacing = _isPortrait
        ? MultimediaCardLayout.catalogGridMainAxisSpacing(context)
        : 16.0;
    final childAspectRatio = MultimediaCardLayout.gridAspectRatio(
      isPortrait: _isPortrait,
      isDesktop: isDesktop,
    );
    // At large text sizes a one-line heading can hide the provider name
    // entirely. Reflow it with the same header and inset as the catalogue.
    final fitHeaderTitle =
        widget.fitHeaderTitle ||
        MediaQuery.textScalerOf(context).scale(16) > 21;
    return CatalogPage(
      title: widget.title,
      adaptiveHeader: true,
      fitHeaderTitle: fitHeaderTitle,
      canPop: widget.canPop,
      onBack: () => Navigator.of(context).maybePop(),
      background: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Theme.of(context).scaffoldBackgroundColor.withValues(alpha: 0.8),
              Theme.of(context).scaffoldBackgroundColor,
            ],
            stops: const [0, 0.3],
          ),
        ),
        child: const SizedBox.expand(),
      ),
      builder: (context, topInset) {
        final colors = Theme.of(context).colorScheme;
        // At accessibility text sizes the retry can't fit in one poster
        // cell. Keep a single full-width recovery panel outside the grid.
        final useWideRetry = MediaQuery.textScalerOf(context).scale(14) > 22;
        Widget buildCatalogBody(Set<MultimediaItem> watching) => CatalogBody(
          topInset: topInset,
          isLoading: isLoading,
          emptyMessage: !_providerHasMore
              ? widget.emptyMessage ??
                    appText(
                      context,
                      english: 'No titles in this collection.',
                      arabic: 'لا توجد عناوين في هذه المجموعة.',
                    )
              : null,
          errorMessage: hasProviderLoadError && items.isEmpty ? '' : null,
          errorWidget: hasProviderLoadError && items.isEmpty
              ? MouseDragRefreshIndicator(
                  onRefresh: _retryProviderPage,
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      SizedBox(height: MediaQuery.sizeOf(context).height * 0.2),
                      _ProviderPageLoadError(
                        isEmptyCatalog: true,
                        onRetry: _retryProviderPage,
                      ),
                    ],
                  ),
                )
              : null,
          scrollController: _scrollController,
          footer: isLoading
              ? CatalogFooter.loading
              : hasProviderLoadError && !useWideRetry
              ? CatalogFooter.retry
              : CatalogFooter.none,
          footerBuilder: hasProviderLoadError && !isLoading && !useWideRetry
              ? (context, _) => _ProviderPageLoadError(
                  compact: true,
                  onRetry: _retryProviderPage,
                )
              : null,
          isPortrait: _isPortrait,
          maxCrossAxisExtent: maxExtent,
          childAspectRatio: childAspectRatio,
          horizontalPadding: gridHorizontalPadding,
          crossAxisSpacing: gridCrossAxisSpacing,
          mainAxisSpacing: gridMainAxisSpacing,
          handsetPortraitColumns: _isPortrait
              ? MultimediaCardLayout.handsetPortraitGridColumns
              : null,
          bottomPadding: 16,
          itemCount: items.length,
          itemBuilder: (context, index) {
            final item = items[index];
            final uniqueTag = heroTagWithId(
              'view_all_${widget.category.name}',
              item,
              index,
            );
            return MultimediaCard.fromItem(
              key: ValueKey(_itemKey(item)),
              item: item,
              timing: timing,
              heroTag: uniqueTag,
              isPortrait: _isPortrait,
              highlightWatching: watching.contains(item),
              onTap: () {
                if (widget.onTap != null) {
                  widget.onTap!(item);
                } else {
                  item.openDetails(context);
                }
              },
            );
          },
        );
        final body = widget.highlightWatching && items.isNotEmpty
            ? HomeWatchingEpisodes(
                items: items,
                builder: (_, watching) => buildCatalogBody(watching),
              )
            : buildCatalogBody(const {});
        return NotificationListener<ScrollMetricsNotification>(
          onNotification: _onGridMetrics,
          child: SafeArea(
            // CatalogPage already gives the grid its header offset.
            top: false,
            bottom: false,
            child: useWideRetry
                ? Column(
                    children: [
                      Expanded(child: body),
                      if (hasProviderLoadError && items.isNotEmpty)
                        Material(
                          color: colors.surfaceContainerHigh,
                          child: SafeArea(
                            top: false,
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxHeight:
                                    MediaQuery.sizeOf(context).height * 0.47,
                              ),
                              child: SingleChildScrollView(
                                primary: false,
                                child: _ProviderPageLoadError(
                                  compact: true,
                                  onRetry: _retryProviderPage,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  )
                : body,
          ),
        );
      },
    );
  }
}

class _ProviderPageLoadError extends StatelessWidget {
  const _ProviderPageLoadError({
    required this.onRetry,
    this.compact = false,
    this.isEmptyCatalog = false,
  });

  final Future<void> Function() onRetry;
  final bool compact;
  final bool isEmptyCatalog;

  @override
  Widget build(BuildContext context) {
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.cloud_off_rounded, size: compact ? 24 : 40),
        const SizedBox(height: 10),
        Text(
          appText(
            context,
            english: isEmptyCatalog
                ? 'Could not load results.'
                : 'Could not load more results.',
            arabic: isEmptyCatalog
                ? 'تعذر تحميل النتائج.'
                : 'تعذر تحميل المزيد من النتائج.',
          ),
          textAlign: TextAlign.center,
          style: compact ? Theme.of(context).textTheme.bodySmall : null,
        ),
        const SizedBox(height: 10),
        if (compact)
          TextButton(
            onPressed: onRetry,
            style: TextButton.styleFrom(padding: const EdgeInsets.all(4)),
            child: Text(
              appText(context, english: 'Retry', arabic: 'إعادة المحاولة'),
            ),
          )
        else
          buildCatalogRetryButton(context, onRetry),
      ],
    );

    return compact
        ? Center(
            child: Padding(padding: const EdgeInsets.all(8), child: content),
          )
        : Center(
            child: Padding(padding: const EdgeInsets.all(24), child: content),
          );
  }
}
