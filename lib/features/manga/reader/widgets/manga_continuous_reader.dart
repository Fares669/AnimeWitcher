// Adapted from Mangayomi's continuous reader behavior (Apache-2.0).
import 'dart:collection';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:super_sliver_list/super_sliver_list.dart';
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
import 'manga_continuous_plain_layout.dart';
import 'manga_continuous_zoom_surface.dart';
import 'manga_paged_split_layout.dart';
import 'manga_webtoon_double_layout.dart';

class _ContinuousPagePart {
  const _ContinuousPagePart(this.pageIndex, this.slice);

  final int pageIndex;
  final MangaReaderPageSlice slice;
}

String _continuousVisibilityKey(
  int primaryIndex,
  _ContinuousPagePart first,
  _ContinuousPagePart? second,
) {
  if (second == null) {
    return 'manga-continuous-$primaryIndex-${first.pageIndex}:${first.slice.name}';
  }
  return 'manga-continuous-$primaryIndex-${first.pageIndex}:${first.slice.name}-${second.pageIndex}:${second.slice.name}';
}

class _ContinuousEntry {
  const _ContinuousEntry(this.first, [this.second])
    : divider = null,
      dividerPageIndex = null;

  const _ContinuousEntry.dividerEntry(this.divider, this.dividerPageIndex)
    : first = null,
      second = null;

  // Each projected row contains one page slice, a two-page spread, or a
  // divider. Keep the two available slots inline instead of a list per row.
  final _ContinuousPagePart? first;
  final _ContinuousPagePart? second;

  /// A between-chapters divider shown in the stream instead of pages.
  final Widget? divider;
  final int? dividerPageIndex;

  bool get isDivider => divider != null;
  int get primaryIndex => first?.pageIndex ?? dividerPageIndex!;
}

abstract class _OnDemandContinuousEntries extends ListBase<_ContinuousEntry> {
  int rowForPage(int pageIndex);

  @override
  set length(int value) => throw UnsupportedError('Reader layout is read-only');

  @override
  void operator []=(int index, _ContinuousEntry value) =>
      throw UnsupportedError('Reader layout is read-only');
}

/// Single, unsplit pages use their arithmetic row positions instead of
/// materializing and retaining a separate entry for every page.
class _PlainContinuousEntries extends _OnDemandContinuousEntries {
  _PlainContinuousEntries(int pageCount, this._dividers)
    : layout = MangaContinuousPlainLayout(pageCount, _dividers.keys);

  final MangaContinuousPlainLayout layout;
  final Map<int, Widget> _dividers;

  @override
  int get length => layout.length;

  @override
  int rowForPage(int pageIndex) => layout.rowForPage(pageIndex);

  @override
  _ContinuousEntry operator [](int index) {
    final entry = layout.pageOrDividerAt(index);
    if (entry < 0) {
      final page = ~entry;
      return _ContinuousEntry.dividerEntry(_dividers[page]!, page);
    }
    return _ContinuousEntry(
      _ContinuousPagePart(entry, MangaReaderPageSlice.full),
    );
  }
}

/// Long single-page chapters with sparse wide pages keep only split indices
/// and chapter seams. Compose the existing spread and divider projections
/// instead of retaining one row and page part for every ordinary page.
class _SplitContinuousEntries extends _OnDemandContinuousEntries {
  _SplitContinuousEntries(
    int pageCount,
    Set<int> widePages,
    this._rightFirst,
    this._dividers,
  ) : _splits = MangaPagedSplitLayout(
         pageCount: pageCount,
         widePages: widePages,
       ) {
    _rows = MangaContinuousPlainLayout(_splits.length, [
      for (final page in _dividers.keys)
        if (page >= 0 && page < pageCount) _splits.spreadForPage(page),
    ]);
  }

  final MangaPagedSplitLayout _splits;
  final bool _rightFirst;
  final Map<int, Widget> _dividers;
  late final MangaContinuousPlainLayout _rows;

  @override
  int get length => _rows.length;

  @override
  int rowForPage(int pageIndex) =>
      pageIndex < 0 || pageIndex >= _splits.pageCount
      ? 0
      : _rows.rowForPage(_splits.spreadForPage(pageIndex));

  @override
  _ContinuousEntry operator [](int index) {
    final spread = _rows.pageOrDividerAt(index);
    if (spread < 0) {
      final page = _splits.at(~spread).page;
      return _ContinuousEntry.dividerEntry(_dividers[page]!, page);
    }
    final part = _splits.at(spread);
    final slice = part.part == 0
        ? MangaReaderPageSlice.full
        : (part.part == 1) == _rightFirst
        ? MangaReaderPageSlice.right
        : MangaReaderPageSlice.left;
    return _ContinuousEntry(_ContinuousPagePart(part.page, slice));
  }
}

/// Long paired chapters retain only their section boundaries and create each
/// visible spread from the same arithmetic used by the Webtoon reader.
class _DoubleContinuousEntries extends _OnDemandContinuousEntries {
  _DoubleContinuousEntries(int pageCount, bool singleFirst, this._dividers)
    : layout = MangaWebtoonDoubleLayout(
        pageCount: pageCount,
        singleFirst: singleFirst,
        dividerPages: _dividers.keys,
      );

  final MangaWebtoonDoubleLayout layout;
  final Map<int, Widget> _dividers;

  @override
  int get length => layout.rowCount;

  @override
  int rowForPage(int pageIndex) => layout.rowForPage(pageIndex);

  @override
  _ContinuousEntry operator [](int index) {
    final row = layout.rowAt(index);
    if (row.divider) {
      return _ContinuousEntry.dividerEntry(_dividers[row.first]!, row.first);
    }
    final second = row.second;
    return _ContinuousEntry(
      _ContinuousPagePart(row.first, MangaReaderPageSlice.full),
      second == null
          ? null
          : _ContinuousPagePart(second, MangaReaderPageSlice.full),
    );
  }
}

bool _isWideContinuousPage(Size? size) =>
    size != null &&
    size.width > 0 &&
    size.height > 0 &&
    size.width > size.height * 1.2;

List<MangaReaderPageSlice> mangaContinuousPageSlices({
  required MangaReaderSettings settings,
  required Size? imageSize,
  required bool isRtl,
  required bool doublePageActive,
  required bool hasCustomPageBuilder,
}) {
  if (hasCustomPageBuilder) {
    return const <MangaReaderPageSlice>[MangaReaderPageSlice.full];
  }
  return mangaReaderWidePageSlices(
    settings: settings,
    isWide: _isWideContinuousPage(imageSize),
    isRtl: isRtl,
    doublePageActive: doublePageActive,
  );
}

typedef _ContinuousEntryKey = ({
  int pageCount,
  bool doublePage,
  bool? singleFirst,
  bool? splitRightFirst,
  int splitRevision,
});

class MangaContinuousReader extends StatefulWidget {
  const MangaContinuousReader({
    super.key,
    required this.pages,
    required this.initialPage,
    required this.scrollDirection,
    required this.reverse,
    required this.settings,
    required this.onPageChanged,
    this.doublePage = false,
    this.controller,
    this.pageBuilder,
    this.trailingPage,
    this.onTrailingAdvance,
    this.onDoubleTap,
    this.sectionDividers = const <int, Widget>{},
  });

  final List<MangaPage> pages;
  final int initialPage;
  final Axis scrollDirection;
  final bool reverse;
  final MangaReaderSettings settings;
  final ValueChanged<int> onPageChanged;
  final bool doublePage;
  final ScrollController? controller;
  final MangaPageBuilder? pageBuilder;
  final Widget? trailingPage;
  final VoidCallback? onTrailingAdvance;
  final VoidCallback? onDoubleTap;

  /// Dividers inserted into the stream, keyed by the page index they
  /// precede — the seams of a connected chapter stream.
  final Map<int, Widget> sectionDividers;

  @override
  State<MangaContinuousReader> createState() => _MangaContinuousReaderState();
}

class _MangaContinuousReaderState extends State<MangaContinuousReader>
    with MangaReaderTrailingAdvance<MangaContinuousReader> {
  late final ScrollController _controller =
      widget.controller ?? ScrollController();
  late final bool _ownsController = widget.controller == null;
  final ListController _listController = ListController();
  final _visiblePages = MangaReaderVisiblePages();
  final Map<int, Size> _wideImageSizes = <int, Size>{};
  final _settledPages = MangaReaderSettledPages();
  MangaReaderRetentionWindow? _offlineTileWindow;
  late final int _sessionInitialPage;
  late int _lastReported;
  late bool _initialJumpPending;
  bool _scheduled = false;
  MangaReaderLoadBatchController? _loadBatches;
  _ContinuousEntryKey? _entryKey;
  Map<int, Widget>? _entryDividers;
  List<_ContinuousEntry>? _projectedEntries;
  int _splitRevision = 0;

  @override
  ScrollController get trailingScrollController => _controller;

  @override
  bool get hasTrailingChapterPage => widget.trailingPage != null;

  @override
  VoidCallback? get trailingAdvanceCallback => widget.onTrailingAdvance;

  bool get _doublePageActive =>
      widget.doublePage && widget.scrollDirection == Axis.vertical;

  // Restrict retention changes to vertical single pages. Horizontal pages
  // and split/double layouts keep their existing decoded-tile behavior.
  bool get _canWindowOfflineTiles =>
      widget.scrollDirection == Axis.vertical &&
      !_doublePageActive &&
      !widget.settings.splitWidePages;

  int get _offlineTileWindowRadius =>
      8 + widget.settings.pagePreloadAmount.clamp(1, 20);

  List<_ContinuousEntry> get _entries {
    final doublePage = _doublePageActive;
    final splits =
        !doublePage &&
        widget.pageBuilder == null &&
        widget.settings.splitWidePages;
    final key = (
      pageCount: widget.pages.length,
      doublePage: doublePage,
      singleFirst: doublePage
          ? widget.settings.doublePageSingleFirstPage
          : null,
      splitRightFirst: splits
          ? widget.reverse ^ widget.settings.dualPageInvert
          : null,
      splitRevision: splits ? _splitRevision : 0,
    );
    final dividers = widget.sectionDividers;
    final cached = _projectedEntries;
    if (cached != null &&
        _entryKey == key &&
        mapEquals(_entryDividers, dividers)) {
      return cached;
    }
    _entryKey = key;
    // Keep an independent snapshot in case an embedding caller mutates its map.
    _entryDividers = dividers.isEmpty
        ? const {}
        : Map<int, Widget>.of(dividers);
    // Until a wide image reports its dimensions, split mode still has one
    // full row per page. Keep long chapters lazy for that entire period.
    return _projectedEntries =
        key.pageCount >= 128 &&
            !doublePage &&
            (!splits || _wideImageSizes.isEmpty)
        ? _PlainContinuousEntries(key.pageCount, _entryDividers!)
        : key.pageCount >= 128 &&
              splits &&
              _wideImageSizes.length + _entryDividers!.length <=
                  key.pageCount ~/ 4
        ? _SplitContinuousEntries(
            key.pageCount,
            _wideImageSizes.keys.toSet(),
            key.splitRightFirst!,
            _entryDividers!,
          )
        : _buildEntries();
  }

  List<_ContinuousEntry> _buildEntries() {
    final pageCount = widget.pages.length;
    if (_doublePageActive && pageCount >= 128) {
      return _DoubleContinuousEntries(
        pageCount,
        widget.settings.doublePageSingleFirstPage,
        _entryDividers!,
      );
    }
    final entries = <_ContinuousEntry>[];
    if (_doublePageActive) {
      for (final spread in mangaReaderPageSpreads(
        pageCount: widget.pages.length,
        singleFirst: widget.settings.doublePageSingleFirstPage,
        sectionStarts: widget.sectionDividers.keys,
      )) {
        final first = spread.first;
        final divider = widget.sectionDividers[first];
        if (divider != null) {
          entries.add(_ContinuousEntry.dividerEntry(divider, first));
        }
        entries.add(
          _ContinuousEntry(
            _ContinuousPagePart(first, MangaReaderPageSlice.full),
            spread.length == 2
                ? _ContinuousPagePart(spread[1], MangaReaderPageSlice.full)
                : null,
          ),
        );
      }
      return entries;
    }

    for (var index = 0; index < widget.pages.length; index++) {
      final divider = widget.sectionDividers[index];
      if (divider != null) {
        entries.add(_ContinuousEntry.dividerEntry(divider, index));
      }
      final size = _wideImageSizes[index];
      final slices = mangaContinuousPageSlices(
        settings: widget.settings,
        imageSize: size,
        isRtl: widget.reverse,
        doublePageActive: false,
        hasCustomPageBuilder: widget.pageBuilder != null,
      );
      for (final slice in slices) {
        entries.add(_ContinuousEntry(_ContinuousPagePart(index, slice)));
      }
    }
    return entries;
  }

  @override
  void initState() {
    super.initState();
    _sessionInitialPage = widget.pages.isEmpty
        ? 0
        : widget.initialPage.clamp(0, widget.pages.length - 1).toInt();
    _lastReported = _sessionInitialPage;
    _initialJumpPending = widget.pages.isNotEmpty && _sessionInitialPage > 0;
    _resetLoadBatches();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _jumpToInitialSpread();
      checkTrailingProximitySoon();
    });
  }

  int _spreadIndexForPage(int pageIndex) {
    final entries = _entries;
    if (entries is _OnDemandContinuousEntries) {
      return entries.rowForPage(pageIndex);
    }
    var low = 0;
    var high = entries.length;
    // Row ends are ordered, even with separate left/right rows for one page.
    // A divider precedes its page: rank it just below that page so it cannot
    // block the first real row matching the requested resume index.
    while (low < high) {
      final middle = (low + high) >>> 1;
      final entry = entries[middle];
      final last =
          entry.second?.pageIndex ??
          entry.first?.pageIndex ??
          (entry.dividerPageIndex! - 1);
      if (last < pageIndex) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    if (low >= entries.length) return 0;
    final entry = entries[low];
    return entry.first?.pageIndex == pageIndex ||
            entry.second?.pageIndex == pageIndex
        ? low
        : 0;
  }

  void _jumpToInitialSpread([int attempt = 0]) {
    if (!mounted || widget.pages.isEmpty || _sessionInitialPage <= 0) return;
    final targetPage = _sessionInitialPage
        .clamp(0, widget.pages.length - 1)
        .toInt();
    final targetSpread = _spreadIndexForPage(targetPage);
    if (_listController.isAttached && _controller.hasClients) {
      _listController.jumpToItem(
        index: targetSpread,
        scrollController: _controller,
        alignment: 0,
      );
      return;
    }
    if (attempt >= 5) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _jumpToInitialSpread(attempt + 1);
    });
  }

  void _resetLoadBatches() {
    _loadBatches?.removeListener(_onLoadBatchChanged);
    _loadBatches?.dispose();
    final packed = _settledPages.prefersPackedRestore;
    final batches = MangaReaderLoadBatchController(
      pageCount: widget.pages.length,
      initialPage: _sessionInitialPage,
      batchSize: widget.settings.pagePreloadAmount,
      settledHistory: packed ? _settledPages : null,
    );

    // A rebuild is already scheduled. Replay prior completions before the
    // listener is attached so intermediate batches don't need a tail check.
    final admittedBeforeReplay = batches.initialAdmittedPageCount;
    if (!packed) _settledPages.visitAscending(batches.markSettled);
    _loadBatches = batches..addListener(_onLoadBatchChanged);
    if (batches.admittedPageCount != admittedBeforeReplay) {
      checkTrailingProximitySoon();
    }
  }

  void _onLoadBatchChanged() {
    if (mounted) setState(() {});
    // Page extents settle as images arrive; the end may have come into
    // reach without any scrolling.
    checkTrailingProximitySoon();
  }

  @override
  void didUpdateWidget(covariant MangaContinuousReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    final tileWindow = _offlineTileWindow;
    if (!_canWindowOfflineTiles || widget.pageBuilder != null) {
      _offlineTileWindow = null;
    } else if (tileWindow != null &&
        _offlineTileWindowRadius != tileWindow.radius) {
      tileWindow.move(_lastReported, _offlineTileWindowRadius);
    }
    if (oldWidget.pages.length != widget.pages.length ||
        oldWidget.settings.pagePreloadAmount !=
            widget.settings.pagePreloadAmount) {
      _resetLoadBatches();
    }
  }

  @override
  void dispose() {
    _loadBatches?.removeListener(_onLoadBatchChanged);
    _loadBatches?.dispose();
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  void _changed(int pageIndex, VisibilityInfo info) {
    if (!mounted) return;
    final tileWindow = _offlineTileWindow;
    if (tileWindow != null) {
      final visible = info.visibleFraction > 0;
      if (!visible ||
          (pageIndex < widget.pages.length &&
              widget.pages[pageIndex].imageUrl.startsWith('file:'))) {
        tileWindow.setVisible(pageIndex, info.key, visible);
      }
    }
    _visiblePages.record(pageIndex, info.visibleFraction);
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || _visiblePages.isEmpty) return;
      if (_initialJumpPending) {
        _visiblePages.advanceRound();
        final targetPage = _sessionInitialPage
            .clamp(0, widget.pages.length - 1)
            .toInt();
        final targetSpread = _spreadIndexForPage(targetPage);
        final entries = _entries;
        final targetAnchor = targetSpread < entries.length
            ? entries[targetSpread].primaryIndex
            : targetPage;
        if (_visiblePages.fractionOf(targetAnchor) <= 0) return;
        _initialJumpPending = false;
        // Keep the persisted index as the progress anchor for this frame.
        // A later user/visibility update may advance it normally.
        return;
      }
      final best = _visiblePages.advanceRoundAndPick();
      if (best != null && best != _lastReported) {
        _lastReported = best;
        final activeTileWindow = _offlineTileWindow;
        if (activeTileWindow != null) {
          activeTileWindow.move(best, activeTileWindow.radius);
        }
        widget.onPageChanged(best);
      }
    });
  }

  void _imageSizeChanged(int index, Size size) {
    if (!mounted || size.width <= 0 || size.height <= 0) return;
    final previous = _wideImageSizes[index];
    if (previous == size) return;
    final isWide = _isWideContinuousPage(size);
    if (isWide) {
      // Retain potential split dimensions even while split mode is off.
      _wideImageSizes[index] = size;
    } else if (previous != null) {
      _wideImageSizes.remove(index);
    } else {
      return; // Normal portrait dimensions only affect the child image.
    }
    if (!widget.settings.splitWidePages ||
        _doublePageActive ||
        widget.pageBuilder != null) {
      return;
    }

    if ((previous != null) != isWide) _splitRevision++;
    // One side of the change is wide, so update the spread or its crop.
    setState(() {});
  }

  Rect? _sourceRectFor(_ContinuousPagePart part) {
    if (part.slice == MangaReaderPageSlice.full) return null;
    final size = _wideImageSizes[part.pageIndex];
    if (size == null || size.width <= 0 || size.height <= 0) return null;
    final halfWidth = size.width / 2;
    return switch (part.slice) {
      MangaReaderPageSlice.left => Rect.fromLTWH(0, 0, halfWidth, size.height),
      MangaReaderPageSlice.right => Rect.fromLTWH(
        halfWidth,
        0,
        halfWidth,
        size.height,
      ),
      MangaReaderPageSlice.full => null,
    };
  }

  Widget _pageContent(BuildContext context, _ContinuousPagePart part) {
    final page = widget.pages[part.pageIndex];
    final custom = widget.pageBuilder;
    if (custom != null) return custom(context, page);
    final batches = _loadBatches;
    if (!_settledPages.contains(part.pageIndex) &&
        batches != null &&
        !batches.canLoad(part.pageIndex)) {
      return const MangaReaderPageLoadingPlaceholder();
    }
    // Remote cache files are transient. Only explicit offline files can
    // retire decoded tiles and reread them on return without a new request.
    if (!page.imageUrl.startsWith('file:') || !_canWindowOfflineTiles) {
      return _pageImage(page, part);
    }
    final tileWindow = _offlineTileWindow ??= MangaReaderRetentionWindow(
      _lastReported,
      _offlineTileWindowRadius,
    );
    return MangaReaderRetainedPage(
      window: tileWindow,
      page: part.pageIndex,
      builder: (retain) => _pageImage(page, part, retainDecodedTiles: retain),
    );
  }

  Widget _pageImage(
    MangaPage page,
    _ContinuousPagePart part, {
    bool retainDecodedTiles = true,
  }) {
    return MangaPageImage(
      page: page,
      settings: widget.settings,
      retainDecodedTiles: retainDecodedTiles,
      fit: widget.scrollDirection == Axis.horizontal ? BoxFit.contain : null,
      sourceRect: _sourceRectFor(part),
      onLoadSettled: () {
        _settledPages.add(part.pageIndex);
        _loadBatches?.markSettled(part.pageIndex);
      },
      onImageSize: part.slice == MangaReaderPageSlice.full
          ? (size) => _imageSizeChanged(part.pageIndex, size)
          : null,
    );
  }

  Widget _spread(BuildContext context, _ContinuousEntry entry) {
    if (entry.isDivider) return entry.divider!;
    final primaryIndex = entry.primaryIndex;
    final first = entry.first!;
    final second = entry.second;
    Widget child = second == null
        ? _pageContent(context, first)
        : Row(
            key: const ValueKey<String>('manga-reader-continuous-double-page'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(child: _pageContent(context, first)),
              Expanded(child: _pageContent(context, second)),
            ],
          );

    if (widget.scrollDirection == Axis.horizontal) {
      child = SizedBox(width: MediaQuery.sizeOf(context).width, child: child);
    }
    if (widget.settings.showPageGaps) {
      child = Padding(
        key: const ValueKey('manga-reader-page-gap'),
        padding: widget.scrollDirection == Axis.vertical
            ? const EdgeInsets.only(bottom: 8)
            : const EdgeInsets.only(right: 8),
        child: child,
      );
    }
    return KeepAlive(
      keepAlive: true,
      child: VisibilityDetector(
        key: ValueKey<String>(
          _continuousVisibilityKey(primaryIndex, first, second),
        ),
        onVisibilityChanged: (info) => _changed(primaryIndex, info),
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.pages.isEmpty) return const SizedBox.shrink();
    final side =
        MediaQuery.sizeOf(context).width *
        (widget.settings.webtoonSidePadding.clamp(0, 50) / 100);
    final entries = _entries;
    final viewport = MediaQuery.sizeOf(context);
    final cacheExtent = mangaReaderPreloadCacheExtent(
      settings: widget.settings,
      viewport: viewport,
      axis: widget.scrollDirection,
    );
    final scrollable = Padding(
      key: const ValueKey('manga-reader-continuous-padding'),
      padding: widget.scrollDirection == Axis.vertical
          ? EdgeInsets.symmetric(horizontal: side)
          : EdgeInsets.zero,
      child: SuperListView.builder(
        cacheExtent: cacheExtent,
        controller: _controller,
        listController: _listController,
        scrollDirection: widget.scrollDirection,
        reverse: mangaReaderScrollReverse(
          context,
          widget.scrollDirection,
          reverse: widget.reverse,
        ),
        itemCount: entries.length + (widget.trailingPage == null ? 0 : 1),
        addAutomaticKeepAlives: false,
        addRepaintBoundaries: false,
        addSemanticIndexes: false,
        itemBuilder: (context, index) {
          if (index >= entries.length) return widget.trailingPage!;
          return _spread(context, entries[index]);
        },
      ),
    );
    return MangaContinuousZoomSurface(
      scrollController: _controller,
      scrollDirection: widget.scrollDirection,
      settings: widget.settings,
      onDoubleTap: widget.onDoubleTap,
      child: NotificationListener<ScrollNotification>(
        onNotification: handleTrailingScrollNotification,
        child: scrollable,
      ),
    );
  }
}
