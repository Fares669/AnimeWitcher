import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show
        MatrixUtils,
        RenderAbstractViewport,
        RenderBox,
        RenderObject,
        ScrollCacheExtent;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:visibility_detector/visibility_detector.dart';

import '../../../../core/domain/entity/manga.dart';
import '../manga_reader_settings.dart';
import 'manga_page_image.dart';
import 'manga_reader_load_scheduler.dart';
import 'manga_reader_page_loading.dart';
import 'manga_reader_retention_window.dart';
import 'manga_reader_settled_pages.dart';
import 'manga_reader_trailing_advance.dart';
import 'manga_reader_visible_pages.dart';
import 'manga_continuous_zoom_surface.dart';
import 'manga_webtoon_double_layout.dart';

class MangaWebtoonReader extends StatefulWidget {
  const MangaWebtoonReader({
    super.key,
    required this.pages,
    required this.initialPage,
    required this.onPageChanged,
    this.pageBuilder,
    this.settings = const MangaReaderSettings(),
    this.immutablePageSnapshot = false,
    this.doublePage = false,
    this.controller,
    this.trailingPage,
    this.onTrailingAdvance,
    this.onDoubleTap,
    this.sectionDividers = const <int, Widget>{},
  });

  final List<MangaPage> pages;
  final int initialPage;
  final ValueChanged<int> onPageChanged;
  final MangaPageBuilder? pageBuilder;
  final MangaReaderSettings settings;

  /// The route publishes new identities for immutable page and divider
  /// snapshots. Only opt in when their membership and contents cannot change
  /// in place. Custom page builders always retain normal rebuild behavior.
  final bool immutablePageSnapshot;
  final bool doublePage;
  final ScrollController? controller;
  final Widget? trailingPage;
  final VoidCallback? onTrailingAdvance;
  final VoidCallback? onDoubleTap;

  /// Dividers inserted into the stream, keyed by the page index they
  /// precede — the seams of a connected chapter stream. Supply a new map
  /// when the divider positions or widgets change.
  final Map<int, Widget> sectionDividers;

  @override
  State<MangaWebtoonReader> createState() => _MangaWebtoonReaderState();
}

class _MangaWebtoonReaderState extends State<MangaWebtoonReader>
    with MangaReaderTrailingAdvance<MangaWebtoonReader> {
  ({int pageCount, Map<int, Widget> dividers, List<int> rows, int start})?
  _singlePageDividerProjection;
  final GlobalKey _centerKey = GlobalKey();
  Widget? _snapshotBody;
  final _visiblePages = MangaReaderVisiblePages();
  bool _visibilityUpdateScheduled = false;
  late int _lastReported;
  late final MangaReaderRetentionWindow _tileWindow;
  late final int _sessionInitialPage;
  final _settledPages = MangaReaderSettledPages();
  late final ScrollController _controller =
      widget.controller ?? ScrollController();
  late final bool _ownsController = widget.controller == null;
  MangaReaderLoadBatchController? _loadBatches;
  MangaReaderLoadBatchController? _deferredLoadBatchUpdate;
  ({int pageCount, bool singleFirst, Map<int, Widget> dividers})?
  _doublePageKey;
  ({MangaWebtoonDoubleLayout rows, int start})? _doublePageProjection;

  // Keep the viewport, both pages of a spread, and a margin larger than
  // the preload window warm. Layout states still live for the chapter.
  int get _configuredTileRadius =>
      8 + widget.settings.pagePreloadAmount.clamp(1, 20);

  @override
  ScrollController get trailingScrollController => _controller;

  @override
  bool get hasTrailingChapterPage => widget.trailingPage != null;

  @override
  VoidCallback? get trailingAdvanceCallback => widget.onTrailingAdvance;

  /// Double-page spreads must honor the first page and chapter boundaries.
  ({MangaWebtoonDoubleLayout rows, int start}) get _doublePageLayout {
    final key = (
      pageCount: widget.pages.length,
      singleFirst: widget.settings.doublePageSingleFirstPage,
      dividers: widget.sectionDividers,
    );
    final cached = _doublePageProjection;
    if (cached != null && _doublePageKey == key) return cached;
    _doublePageKey = key;
    final rows = MangaWebtoonDoubleLayout(
      pageCount: key.pageCount,
      singleFirst: key.singleFirst,
      dividerPages: key.dividers.keys,
    );
    return _doublePageProjection = (
      rows: rows,
      start: rows.rowForPage(_startPage),
    );
  }

  /// Only chapter dividers need entries in single-page mode. Each seam's
  /// row is its page index plus the number of earlier dividers.
  ({List<int> rows, int start}) _singlePageLayout(Map<int, Widget> dividers) {
    if (dividers.isEmpty) {
      _singlePageDividerProjection = null;
      return (rows: const <int>[], start: _startPage);
    }
    final cached = _singlePageDividerProjection;
    final pageCount = widget.pages.length;
    if (cached != null &&
        cached.pageCount == pageCount &&
        identical(cached.dividers, dividers)) {
      return (rows: cached.rows, start: cached.start);
    }
    final rows =
        dividers.keys
            .where((page) => page >= 0 && page < widget.pages.length)
            .toList()
          ..sort();
    // Count original seam pages at or before the resume target while
    // projecting them. Every later build already has the center row.
    final startPage = _startPage;
    var start = startPage;
    for (var index = 0; index < rows.length; index++) {
      if (rows[index] <= startPage) start++;
      rows[index] += index;
    }
    _singlePageDividerProjection = (
      pageCount: pageCount,
      dividers: dividers,
      rows: rows,
      start: start,
    );
    return (rows: rows, start: start);
  }

  // Find how many dividers precede the row, which is its displacement
  // from the original page index.
  int _dividersBeforeRow(List<int> dividerRows, int row) {
    var lo = 0;
    var hi = dividerRows.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (dividerRows[mid] < row) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  int get _startPage => widget.pages.isEmpty
      ? 0
      : _sessionInitialPage.clamp(0, widget.pages.length - 1).toInt();

  @override
  void initState() {
    super.initState();
    _sessionInitialPage = widget.pages.isEmpty
        ? 0
        : widget.initialPage.clamp(0, widget.pages.length - 1).toInt();
    _lastReported = _startPage;
    _tileWindow = MangaReaderRetentionWindow(
      _lastReported,
      _configuredTileRadius,
    );
    _resetLoadBatches();
    checkTrailingProximitySoon();
  }

  void _resetLoadBatches() {
    _snapshotBody = null;
    _deferredLoadBatchUpdate = null;
    _loadBatches?.removeListener(_onLoadBatchChanged);
    _loadBatches?.dispose();
    final batches = MangaReaderLoadBatchController(
      pageCount: widget.pages.length,
      initialPage: _sessionInitialPage,
      batchSize: widget.settings.pagePreloadAmount,
    );

    // A rebuild is already pending. Re-seed the scheduler before attaching
    // the listener, then check the updated tail once instead of once per batch.
    final admittedBeforeReplay = batches.admittedPageCount;
    _settledPages.visitAscending(batches.markSettled);
    _loadBatches = batches..addListener(_onLoadBatchChanged);
    if (batches.admittedPageCount != admittedBeforeReplay) {
      checkTrailingProximitySoon();
    }
  }

  void _onLoadBatchChanged() {
    if (!mounted) return;
    _snapshotBody = null;
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      setState(() {});
      checkTrailingProximitySoon();
      return;
    }

    // A cached image can settle synchronously while a sliver child is
    // being laid out. Keep its admission immediate, but invalidate this
    // ancestor once after the frame, while the same scheduler is active.
    final batches = _loadBatches;
    if (batches == null || identical(_deferredLoadBatchUpdate, batches)) {
      return;
    }
    _deferredLoadBatchUpdate = batches;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!identical(_deferredLoadBatchUpdate, batches)) return;
      _deferredLoadBatchUpdate = null;
      if (!mounted || !identical(_loadBatches, batches)) return;
      _snapshotBody = null;
      setState(() {});
      if (_controller.hasClients) {
        checkTrailingProximity(_controller.position);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _snapshotBody = null;
  }

  @override
  void didUpdateWidget(covariant MangaWebtoonReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Progress reports update initialPage in the parent, but the mounted
    // strip owns its initial anchor and scroll position. Do not rebind the
    // sliver delegates and all their already mounted rows on those reports.
    // Page/trailing callbacks read the latest widget; onDoubleTap is passed
    // directly to the zoom surface and must invalidate the subtree.
    if (!widget.immutablePageSnapshot ||
        !oldWidget.immutablePageSnapshot ||
        widget.pageBuilder != null ||
        !identical(oldWidget.pages, widget.pages) ||
        !identical(oldWidget.settings, widget.settings) ||
        !identical(oldWidget.sectionDividers, widget.sectionDividers) ||
        !identical(oldWidget.trailingPage, widget.trailingPage) ||
        !identical(oldWidget.controller, widget.controller) ||
        oldWidget.doublePage != widget.doublePage ||
        oldWidget.onDoubleTap != widget.onDoubleTap ||
        oldWidget.pageBuilder != widget.pageBuilder) {
      _snapshotBody = null;
    }
    if (_configuredTileRadius != _tileWindow.radius) {
      _tileWindow.move(_lastReported, _configuredTileRadius);
    }
    if (widget.doublePage || widget.pages.isEmpty) {
      _singlePageDividerProjection = null;
    }
    if (!widget.doublePage || widget.pages.isEmpty) {
      _doublePageKey = null;
      _doublePageProjection = null;
    }
    if (oldWidget.pages.length != widget.pages.length ||
        oldWidget.settings.pagePreloadAmount !=
            widget.settings.pagePreloadAmount) {
      _resetLoadBatches();
    }
  }

  @override
  void dispose() {
    _deferredLoadBatchUpdate = null;
    _loadBatches?.removeListener(_onLoadBatchChanged);
    _loadBatches?.dispose();
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  void _visibilityChanged(
    BuildContext rowContext,
    int pageIndex,
    int? secondPage,
    VisibilityInfo info,
  ) {
    if (!mounted) return;
    if (widget.pageBuilder == null) {
      final visible = info.visibleFraction > 0;
      void update(int index) {
        if (!visible ||
            (index < widget.pages.length &&
                widget.pages[index].imageUrl.startsWith('file:'))) {
          _tileWindow.setVisible(index, info.key, visible);
        }
      }

      update(pageIndex);
      if (secondPage != null) update(secondPage);
    }
    _visiblePages.record(
      pageIndex,
      info.visibleFraction,
      currentFraction: () => _rowViewportFraction(rowContext),
    );
    if (_visibilityUpdateScheduled) return;
    _visibilityUpdateScheduled = true;
    // VisibilityDetector delivers a batch together, often after the last
    // frame of a scroll. Coalesce that batch without waiting for a frame
    // that may not be scheduled until the reader moves again.
    scheduleMicrotask(() {
      _visibilityUpdateScheduled = false;
      if (!mounted || _visiblePages.isEmpty) return;
      final bestIndex = _visiblePages.advanceRoundAndPick();
      if (bestIndex == null || bestIndex == _lastReported) return;
      _lastReported = bestIndex;
      _tileWindow.move(bestIndex, _tileWindow.radius);
      widget.onPageChanged(bestIndex);
    });
  }

  double _rowViewportFraction(BuildContext context) {
    if (!context.mounted) return 0;
    final row = context.findRenderObject();
    if (row is! RenderBox || !row.attached || !row.hasSize) return 0;
    final viewport = RenderAbstractViewport.maybeOf(row);
    if (viewport is! RenderBox) return 0;
    final viewportBox = viewport as RenderBox;
    if (!viewportBox.hasSize) return 0;

    // Lazy slivers keep decoded rows alive after scrolling away. A row can
    // still have a mounted context and an old visibility sample while it
    // is no longer painted, and the detector need not emit a zero for it.
    RenderObject current = row;
    while (!identical(current, viewport)) {
      final parent = current.parent;
      if (parent == null || !parent.paintsChild(current)) return 0;
      current = parent;
    }
    final bounds = MatrixUtils.transformRect(
      row.getTransformTo(viewport),
      row.paintBounds,
    );
    if (bounds.isEmpty || !bounds.isFinite) return 0;
    final visible = bounds.intersect(Offset.zero & viewportBox.size);
    return visible.isEmpty
        ? 0
        : (visible.width * visible.height) / (bounds.width * bounds.height);
  }

  Widget _pageContent(BuildContext context, int index) {
    final page = widget.pages[index];
    final custom = widget.pageBuilder;
    if (custom != null) return custom(context, page);
    final batches = _loadBatches;
    if (!_settledPages.contains(index) &&
        batches != null &&
        !batches.canLoad(index)) {
      return const MangaReaderPageLoadingPlaceholder();
    }
    Widget image(bool retain) => MangaPageImage(
      page: page,
      settings: widget.settings,
      retainDecodedTiles: retain,
      suspendDistantLocalGif: true,
      onLoadSettled: () {
        _settledPages.add(index);
        _loadBatches?.markSettled(index);
      },
    );
    // Only retire explicit offline files. A remote image can lose its
    // transient cache file while its row remains mounted.
    if (!page.imageUrl.startsWith('file:')) return image(true);
    return MangaReaderRetainedPage(
      window: _tileWindow,
      page: index,
      builder: image,
    );
  }

  Widget _spread(BuildContext context, int first, int? second) {
    final child = second == null
        ? _pageContent(context, first)
        : Row(
            key: const ValueKey<String>('manga-reader-webtoon-double-page'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(child: _pageContent(context, first)),
              Expanded(child: _pageContent(context, second)),
            ],
          );
    return _row(
      first,
      second == null
          ? 'manga-webtoon-$first-$first'
          : 'manga-webtoon-$first-$first-$second',
      child,
      secondPage: second,
    );
  }

  Widget _row(int primaryIndex, String key, Widget child, {int? secondPage}) {
    if (widget.settings.showPageGaps) {
      child = Padding(
        key: const ValueKey('manga-reader-page-gap'),
        padding: const EdgeInsets.only(bottom: 8),
        child: child,
      );
    }
    BuildContext? rowContext;
    return KeepAlive(
      keepAlive: true,
      child: VisibilityDetector(
        key: ValueKey<String>(key),
        onVisibilityChanged: (info) {
          final context = rowContext;
          if (context == null) return;
          _visibilityChanged(context, primaryIndex, secondPage, info);
        },
        child: Builder(
          builder: (context) {
            rowContext = context;
            return child;
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.pages.isEmpty) return const SizedBox.shrink();
    final cached = _snapshotBody;
    if (cached != null) return cached;

    // A single-page stream stays lazy after another chapter joins it:
    // a seam adds one row, not a descriptor for every page in the stream.
    final doubleLayout = widget.doublePage ? _doublePageLayout : null;
    final dividers = widget.sectionDividers;
    final singleLayout = doubleLayout == null
        ? _singlePageLayout(dividers)
        : null;
    final dividerRows = singleLayout?.rows ?? const <int>[];
    final start = doubleLayout?.start ?? singleLayout!.start;
    final itemCount =
        doubleLayout?.rows.rowCount ?? widget.pages.length + dividerRows.length;

    Widget buildRow(BuildContext context, int index) {
      if (doubleLayout != null) {
        final row = doubleLayout.rows.rowAt(index);
        return row.divider
            ? dividers[row.first]!
            : _spread(context, row.first, row.second);
      }
      final offset = _dividersBeforeRow(dividerRows, index);
      final page = index - offset;
      if (offset < dividerRows.length && dividerRows[offset] == index) {
        return dividers[page]!;
      }
      return _row(
        page,
        'manga-webtoon-$page-$page',
        _pageContent(context, page),
      );
    }

    final viewport = MediaQuery.sizeOf(context);
    final cacheExtent = mangaReaderPreloadCacheExtent(
      settings: widget.settings,
      viewport: viewport,
      axis: Axis.vertical,
    );
    final side =
        viewport.width *
        (widget.settings.webtoonSidePadding.clamp(0, 50) / 100);
    final scrollable = Padding(
      key: const ValueKey('manga-reader-webtoon-padding'),
      padding: EdgeInsets.symmetric(horizontal: side),
      child: CustomScrollView(
        controller: _controller,
        scrollCacheExtent: ScrollCacheExtent.pixels(cacheExtent),
        center: _centerKey,
        slivers: <Widget>[
          if (start > 0)
            SliverList(
              delegate: SliverChildBuilderDelegate(
                // This sliver grows backward from the center. Its first
                // child must be the row immediately before the jump target.
                (context, localIndex) =>
                    buildRow(context, start - 1 - localIndex),
                childCount: start,
                addAutomaticKeepAlives: false,
                addRepaintBoundaries: false,
                addSemanticIndexes: false,
              ),
            ),
          SliverList(
            key: _centerKey,
            delegate: SliverChildBuilderDelegate(
              (context, localIndex) {
                final index = start + localIndex;
                return buildRow(context, index);
              },
              childCount: itemCount - start,
              addAutomaticKeepAlives: false,
              addRepaintBoundaries: false,
              addSemanticIndexes: false,
            ),
          ),
          if (widget.trailingPage != null)
            SliverToBoxAdapter(child: widget.trailingPage),
        ],
      ),
    );
    final body = MangaContinuousZoomSurface(
      scrollController: _controller,
      scrollDirection: Axis.vertical,
      settings: widget.settings,
      onDoubleTap: widget.onDoubleTap,
      child: NotificationListener<ScrollNotification>(
        onNotification: handleTrailingScrollNotification,
        child: scrollable,
      ),
    );
    if (widget.immutablePageSnapshot && widget.pageBuilder == null) {
      _snapshotBody = body;
    }
    return body;
  }
}
