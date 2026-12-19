import 'package:flutter/material.dart';

import '../../../../core/domain/entity/manga.dart';
import '../manga_reader_settings.dart';
import 'manga_chapter_transition_page.dart';
import 'manga_page_image.dart';
import 'manga_paged_double_layout.dart';
import 'manga_paged_preloader.dart';
import 'manga_paged_split_layout.dart';
import 'manga_zoomable_page.dart';

/// For keyboard and edge-tap turns, use the actual split halves rather
/// than skipping directly to the next numbered source page.
class MangaPagedSplitNavigator {
  _MangaPagedReaderState? _reader;

  bool turn(bool forward) => _reader?._turnSplitPage(forward) ?? false;

  /// Keep the current viewport only for an instant turn to a warm neighbor.
  bool jumpIfReady(List<MangaPage> pages, int from, int target) =>
      _reader?._jumpIfReady(pages, from, target) ?? false;
}

class MangaPagedReader extends StatefulWidget {
  const MangaPagedReader({
    super.key,
    required this.pages,
    required this.initialPage,
    required this.rtl,
    required this.onPageChanged,
    this.pageBuilder,
    this.scrollDirection = Axis.horizontal,
    this.doublePage = false,
    this.settings = const MangaReaderSettings(),
    this.trailingPage,
    this.onTrailingAdvance,
    this.navigationController,
    this.splitNavigator,
    this.onDoubleTap,
    this.resumeArtwork,
  });

  final List<MangaPage> pages;
  final int initialPage;
  final bool rtl;
  final ValueChanged<int> onPageChanged;
  final MangaPageBuilder? pageBuilder;
  final Axis scrollDirection;
  final bool doublePage;
  final MangaReaderSettings settings;
  final Widget? trailingPage;
  final VoidCallback? onTrailingAdvance;
  final MangaZoomNavigationController? navigationController;
  final MangaPagedSplitNavigator? splitNavigator;
  final VoidCallback? onDoubleTap;
  final ({
    MangaPage page,
    int pageIndex,
    int generation,
    VoidCallback onVisible,
  })?
  resumeArtwork;

  @override
  State<MangaPagedReader> createState() => _MangaPagedReaderState();
}

class _MangaPagedReaderState extends State<MangaPagedReader> {
  late final PageController _controller;
  final Set<int> _widePages = <int>{};
  late int _currentSpreadIndex;
  bool _onTrailingPage = false;
  bool _trailingAdvanceRequested = false;
  final _preloader = MangaPagedPreloader();
  MangaReadyPages? _ready;
  bool _turning = false;
  bool _needsReset = false;
  bool _preloadScheduled = false;
  bool _splitReanchorScheduled = false;
  ({MangaPage page, int generation})? _decodedResumeArtwork;
  bool _resumeArtworkCheckScheduled = false;

  int _splitWidePageCount = -1;
  MangaPagedSplitLayout? _cachedSplitLayout;
  MangaPagedDoubleLayout? _cachedDoubleLayout;

  MangaPagedDoubleLayout? get _doublePageLayout {
    if (!widget.doublePage) return null;
    final pageCount = widget.pages.length;
    final singleFirst = widget.settings.doublePageSingleFirstPage;
    final cached = _cachedDoubleLayout;
    if (cached != null &&
        cached.pageCount == pageCount &&
        cached.singleFirst == singleFirst) {
      return cached;
    }
    return _cachedDoubleLayout = MangaPagedDoubleLayout(
      pageCount: pageCount,
      singleFirst: singleFirst,
    );
  }

  MangaPagedSplitLayout? get _splitLayout {
    if (widget.doublePage || !widget.settings.splitWidePages) {
      _cachedSplitLayout = null;
      return null;
    }
    final pageCount = widget.pages.length;
    final widePageCount = _widePages.length;
    final cached = _cachedSplitLayout;
    // The set only grows, so its count tracks revisions. RTL/invert changes
    // flip which half is painted but do not change the page-to-row mapping.
    if (cached != null &&
        cached.pageCount == pageCount &&
        _splitWidePageCount == widePageCount) {
      return cached;
    }
    _splitWidePageCount = widePageCount;
    return _cachedSplitLayout = MangaPagedSplitLayout(
      pageCount: pageCount,
      widePages: _widePages,
    );
  }

  int get _safeInitialPage => widget.pages.isEmpty
      ? 0
      : widget.initialPage.clamp(0, widget.pages.length - 1).toInt();

  int _spreadForPage(int page) {
    final doubleLayout = _doublePageLayout;
    if (doubleLayout != null) return doubleLayout.spreadForPage(page);
    return _splitLayout?.spreadForPage(page) ??
        (page >= 0 && page < widget.pages.length ? page : 0);
  }

  @override
  void initState() {
    super.initState();
    _currentSpreadIndex = _spreadForPage(_safeInitialPage);
    _controller = PageController(initialPage: _currentSpreadIndex);
    widget.splitNavigator?._reader = this;
    _schedulePreload();
  }

  @override
  void dispose() {
    _detachSplitNavigator(widget.splitNavigator);
    _preloader.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _detachSplitNavigator(MangaPagedSplitNavigator? navigator) {
    if (identical(navigator?._reader, this)) navigator!._reader = null;
  }

  bool get _supportsWarmTurns =>
      !_needsReset &&
      widget.splitNavigator != null &&
      widget.navigationController != null &&
      widget.pageBuilder == null &&
      !widget.doublePage &&
      !widget.settings.splitWidePages &&
      !widget.settings.landscapeZoom;

  bool _jumpIfReady(List<MangaPage> pages, int from, int target) {
    // Only an aligned, idle viewport can be moved in place. A second
    // command can arrive before the first turn has even laid out its page.
    final ready = _ready;
    if (ready == null ||
        !_supportsWarmTurns ||
        _turning ||
        _onTrailingPage ||
        !identical(widget.pages, pages) ||
        widget.initialPage != from ||
        _currentSpreadIndex != from ||
        from < 0 ||
        from >= pages.length ||
        target < 0 ||
        target >= pages.length ||
        (target - from).abs() != 1 ||
        !ready.contains(pages[from]) ||
        !ready.contains(pages[target]) ||
        widget.navigationController?.canLeaveAtRest != true ||
        !_controller.hasClients ||
        !_controller.position.hasContentDimensions ||
        _controller.position.isScrollingNotifier.value ||
        _controller.page != from) {
      return false;
    }

    _turning = true;
    try {
      _controller.jumpToPage(target);
      return _currentSpreadIndex == target;
    } finally {
      _turning = false;
    }
  }

  bool _turnSplitPage(bool forward) {
    if (_widePages.isEmpty || !_controller.hasClients) return false;
    final layout = _splitLayout;
    if (layout == null) return false;
    final current = _controller.page?.round() ?? _currentSpreadIndex;
    final target = current + (forward ? 1 : -1);
    if (target < 0 || target >= layout.length) return false;
    _wheelTurn(forward);
    return true;
  }

  void _schedulePreload() {
    if (_preloadScheduled) return;
    _preloadScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _preloadScheduled = false;
      if (!mounted) return;
      final doubleLayout = _doublePageLayout;
      final splitLayout = _splitLayout;
      final spreadCount =
          doubleLayout?.length ?? splitLayout?.length ?? widget.pages.length;
      if (widget.pageBuilder != null ||
          _onTrailingPage ||
          _currentSpreadIndex >= spreadCount) {
        _preloader.update(
          const [],
          firstVisible: 0,
          lastVisible: 0,
          distance: 0,
        );
        return;
      }
      final firstPage =
          doubleLayout?.firstPage(_currentSpreadIndex) ??
          splitLayout?.at(_currentSpreadIndex).page ??
          _currentSpreadIndex;
      final lastPage =
          doubleLayout?.secondPage(_currentSpreadIndex) ?? firstPage;
      _preloader.update(
        widget.pages,
        firstVisible: firstPage,
        lastVisible: lastPage,
        distance: widget.settings.pagePreloadAmount,
      );
    });
  }

  @override
  void didUpdateWidget(covariant MangaPagedReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Switching off auto-zoom doesn't undo a transform already applied
    // to a wide neighbor. Discard that old state on the next explicit turn.
    if (oldWidget.settings.landscapeZoom && !widget.settings.landscapeZoom) {
      _needsReset = true;
    }
    if (!identical(oldWidget.splitNavigator, widget.splitNavigator)) {
      _detachSplitNavigator(oldWidget.splitNavigator);
      widget.splitNavigator?._reader = this;
    }
    if (!identical(oldWidget.pages, widget.pages) ||
        oldWidget.pageBuilder != widget.pageBuilder ||
        oldWidget.doublePage != widget.doublePage ||
        oldWidget.settings.pagePreloadAmount !=
            widget.settings.pagePreloadAmount) {
      _schedulePreload();
    }
  }

  void _handleImageSize(int pageIndex, Size size) {
    if (!widget.settings.splitWidePages ||
        widget.doublePage ||
        size.width <= size.height ||
        _widePages.contains(pageIndex)) {
      return;
    }
    // Pin the currently viewed half or trailing card before any newly
    // decoded wide pages shift the row map. More than one late result may
    // arrive in the same frame; remap that anchor just once.
    final previous = _splitLayout!;
    final row = _controller.hasClients
        ? _controller.page?.round() ?? _currentSpreadIndex
        : _currentSpreadIndex;
    final trailing = row >= previous.length;
    final anchor = trailing ? null : previous.at(row);
    setState(() => _widePages.add(pageIndex));
    if (_splitReanchorScheduled) return;
    _splitReanchorScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _splitReanchorScheduled = false;
      if (!mounted || !_controller.hasClients) return;
      final layout = _splitLayout;
      if (layout == null) return;
      final target = trailing
          ? layout.length
          : layout.spreadForPage(anchor!.page) + (anchor.part == 2 ? 1 : 0);
      if ((_controller.page ?? target).round() != target) {
        _controller.jumpToPage(target);
      }
    });
  }

  void _reportResumeArtworkAfterFrame() {
    final decoded = _decodedResumeArtwork;
    final requested = widget.resumeArtwork;
    if (_resumeArtworkCheckScheduled ||
        requested == null ||
        decoded == null ||
        !identical(decoded.page, requested.page) ||
        decoded.generation != requested.generation) {
      return;
    }
    _resumeArtworkCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _resumeArtworkCheckScheduled = false;
      if (!mounted || ModalRoute.isCurrentOf(context) == false) return;
      final current = widget.resumeArtwork;
      if (current == null ||
          current.generation != decoded.generation ||
          !identical(current.page, decoded.page) ||
          _onTrailingPage ||
          !_controller.hasClients ||
          !_controller.position.hasContentDimensions) {
        return;
      }
      final spread = _spreadForPage(current.pageIndex);
      final visible = _controller.page;
      if (visible == null || (visible - spread).abs() > 0.001) return;
      // The selected spread has now had a frame with successful image data.
      // Neither neighboring decodes nor image error placeholders count.
      _decodedResumeArtwork = null;
      current.onVisible();
    });
  }

  Widget _page(
    BuildContext context,
    int pageIndex,
    MangaReaderPageSlice slice, {
    bool zoomable = true,
    MangaZoomNavigationController? navigationController,
  }) {
    final page = widget.pages[pageIndex];
    final custom = widget.pageBuilder;
    if (custom != null) return custom(context, page);
    final resume = widget.resumeArtwork;
    return _MangaPagedImage(
      page: page,
      ready: _supportsWarmTurns && page.imageUrl.startsWith('file:')
          ? _ready ??= MangaReadyPages()
          : null,
      settings: widget.settings,
      rtl: widget.rtl,
      slice: slice,
      onImageSize: (size) {
        _handleImageSize(pageIndex, size);
        if (resume != null &&
            identical(resume.page, page) &&
            widget.resumeArtwork?.generation == resume.generation) {
          _decodedResumeArtwork = (page: page, generation: resume.generation);
          _reportResumeArtworkAfterFrame();
        }
      },
      zoomable: zoomable,
      navigationController: navigationController,
      onDoubleTap: widget.onDoubleTap,
      onWheelPage: _wheelTurn,
    );
  }

  Widget _doubleSpread(
    BuildContext context,
    int first,
    int second,
    MangaZoomNavigationController? navigationController,
  ) {
    return MangaZoomablePage(
      settings: widget.settings,
      navigationController: navigationController,
      rtl: widget.rtl,
      onDoubleTap: widget.onDoubleTap,
      onWheelPage: _wheelTurn,
      child: Row(
        textDirection: widget.rtl ? TextDirection.rtl : TextDirection.ltr,
        children: <Widget>[
          Expanded(
            child: _page(
              context,
              first,
              MangaReaderPageSlice.full,
              zoomable: false,
            ),
          ),
          Expanded(
            child: _page(
              context,
              second,
              MangaReaderPageSlice.full,
              zoomable: false,
            ),
          ),
        ],
      ),
    );
  }

  /// A mouse wheel over a page turns it, one page per flick.
  void _wheelTurn(bool forward) {
    if (!_controller.hasClients) return;
    final duration = widget.settings.animatePageTransitions
        ? const Duration(milliseconds: 220)
        : const Duration(milliseconds: 1);
    if (forward) {
      _controller.nextPage(duration: duration, curve: Curves.easeOutCubic);
    } else {
      _controller.previousPage(duration: duration, curve: Curves.easeOutCubic);
    }
  }

  bool _handleOverscroll(OverscrollNotification notification) {
    final callback = widget.onTrailingAdvance;
    // A wide-text chapter card may scroll vertically inside the last page.
    // Reaching the bottom of its text is not a horizontal page turn.
    if (notification.metrics.axis != widget.scrollDirection ||
        !_onTrailingPage ||
        _trailingAdvanceRequested ||
        callback == null ||
        !mangaReaderShouldAdvancePastTransition(
          extentAfter: notification.metrics.extentAfter,
          overscroll: notification.overscroll,
        )) {
      return false;
    }
    _trailingAdvanceRequested = true;
    callback();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    // When a route had covered the decoding reader, give the selected
    // artwork its first visible frame on return.
    if (widget.resumeArtwork != null &&
        ModalRoute.isCurrentOf(context) != false) {
      _reportResumeArtworkAfterFrame();
    }
    final doubleLayout = _doublePageLayout;
    final splitLayout = _splitLayout;
    final spreadCount =
        doubleLayout?.length ?? splitLayout?.length ?? widget.pages.length;
    return NotificationListener<ScrollNotification>(
      // Explicit turns bypass scroll-only effects (e.g. hiding the toolbar)
      // just as replacing the PageView did. Drags and wheel input still bubble.
      onNotification: (notification) =>
          _turning ||
          (notification is OverscrollNotification &&
              _handleOverscroll(notification)),
      child: PageView.builder(
        controller: _controller,
        scrollDirection: widget.scrollDirection,
        reverse: mangaReaderScrollReverse(
          context,
          widget.scrollDirection,
          reverse: widget.rtl && widget.scrollDirection == Axis.horizontal,
        ),
        allowImplicitScrolling: true,
        physics: widget.settings.animatePageTransitions
            ? null
            : const PageScrollPhysics(),
        itemCount: spreadCount + (widget.trailingPage == null ? 0 : 1),
        onPageChanged: (spreadIndex) {
          // A swipe or wheel turn may leave an off-screen zoom alive.
          if (!_turning) _needsReset = true;
          if (spreadIndex >= spreadCount) {
            setState(() => _onTrailingPage = true);
            _schedulePreload();
            return;
          }
          final actual =
              doubleLayout?.firstPage(spreadIndex) ??
              splitLayout?.at(spreadIndex).page ??
              spreadIndex;
          setState(() {
            _currentSpreadIndex = spreadIndex;
            _onTrailingPage = false;
            _trailingAdvanceRequested = false;
          });
          _schedulePreload();
          // An instant turn already updated reading progress in the screen.
          // Only a real scroll should report another change or flash.
          if (!_turning) widget.onPageChanged(actual);
        },
        itemBuilder: (context, index) {
          if (index >= spreadCount) return widget.trailingPage!;
          final navigation = index == _currentSpreadIndex
              ? widget.navigationController
              : null;
          final unit = splitLayout?.at(index);
          final first = doubleLayout?.firstPage(index) ?? unit?.page ?? index;
          final second = doubleLayout?.secondPage(index);
          if (second != null) {
            return _doubleSpread(context, first, second, navigation);
          }
          final part = unit?.part ?? 0;
          final rightFirst = widget.rtl ^ widget.settings.dualPageInvert;
          return _page(
            context,
            first,
            part == 0
                ? MangaReaderPageSlice.full
                : (part == 1) == rightFirst
                ? MangaReaderPageSlice.right
                : MangaReaderPageSlice.left,
            navigationController: navigation,
          );
        },
      ),
    );
  }
}

class _MangaPagedImage extends StatefulWidget {
  const _MangaPagedImage({
    required this.page,
    required this.ready,
    required this.settings,
    required this.rtl,
    required this.slice,
    required this.onImageSize,
    this.zoomable = true,
    this.navigationController,
    this.onDoubleTap,
    this.onWheelPage,
  });

  final MangaPage page;
  final MangaReadyPages? ready;
  final MangaReaderSettings settings;
  final bool rtl;
  final MangaReaderPageSlice slice;
  final ValueChanged<Size> onImageSize;
  final bool zoomable;
  final MangaZoomNavigationController? navigationController;
  final VoidCallback? onDoubleTap;
  final ValueChanged<bool>? onWheelPage;

  @override
  State<_MangaPagedImage> createState() => _MangaPagedImageState();
}

class _MangaPagedImageState extends State<_MangaPagedImage> {
  Size? _imageSize;

  @override
  Widget build(BuildContext context) {
    final size = _imageSize;
    final isSlice =
        widget.slice != MangaReaderPageSlice.full &&
        size != null &&
        size.width > size.height;

    Widget image;
    Size? contentSize = size;
    if (!isSlice) {
      image = MangaPageImage(
        page: widget.page,
        readyPages: widget.ready,
        settings: widget.settings,
        fit: BoxFit.contain,
        expand: true,
        onImageSize: _onImageSize,
      );
    } else {
      final halfWidth = size.width / 2;
      contentSize = Size(halfWidth, size.height);
      image = SizedBox.expand(
        child: FittedBox(
          fit: BoxFit.contain,
          child: SizedBox(
            width: halfWidth,
            height: size.height,
            child: ClipRect(
              child: Align(
                alignment: widget.slice == MangaReaderPageSlice.left
                    ? Alignment.centerLeft
                    : Alignment.centerRight,
                widthFactor: 0.5,
                child: SizedBox(
                  width: size.width,
                  height: size.height,
                  child: MangaPageImage(
                    page: widget.page,
                    settings: widget.settings,
                    fit: BoxFit.fill,
                    expand: true,
                    onImageSize: _onImageSize,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    if (!widget.zoomable) return image;
    return MangaZoomablePage(
      settings: widget.settings,
      contentSize: contentSize,
      rtl: widget.rtl,
      navigationController: widget.navigationController,
      onDoubleTap: widget.onDoubleTap,
      onWheelPage: widget.onWheelPage,
      child: image,
    );
  }

  void _onImageSize(Size size) {
    widget.onImageSize(size);
    if (!mounted || size == _imageSize) return;
    setState(() => _imageSize = size);
  }
}
