import 'package:flutter/material.dart';

import '../../../../core/domain/entity/manga.dart';
import '../manga_reader_settings.dart';
import 'manga_chapter_transition_page.dart';
import 'manga_page_image.dart';
import 'manga_paged_preloader.dart';
import 'manga_zoomable_page.dart';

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
    this.onDoubleTap,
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
  final VoidCallback? onDoubleTap;

  @override
  State<MangaPagedReader> createState() => _MangaPagedReaderState();
}

class _MangaPageUnit {
  const _MangaPageUnit(this.pageIndex, this.slice);

  final int pageIndex;
  final MangaReaderPageSlice slice;
}

class _MangaPagedReaderState extends State<MangaPagedReader> {
  late final PageController _controller;
  final Set<int> _widePages = <int>{};
  int _lastActualPage = 0;
  late int _currentSpreadIndex;
  bool _onTrailingPage = false;
  bool _trailingAdvanceRequested = false;
  final _preloader = MangaPagedPreloader();
  bool _preloadScheduled = false;

  ({
    int pageCount,
    bool doublePage,
    bool rtl,
    bool singleFirst,
    bool splitWidePages,
    bool invertWidePages,
    int widePageCount,
  })?
  _spreadLayoutKey;
  List<List<_MangaPageUnit>>? _cachedSpreads;

  List<List<_MangaPageUnit>>? get _mappedSpreads {
    // Ordinary single pages map directly to their PageView index. In
    // this mode only mounted pages need a widget, not a chapter-sized
    // table of single-element spreads.
    if (!widget.doublePage && !widget.settings.splitWidePages) {
      _spreadLayoutKey = null;
      _cachedSpreads = null;
      return null;
    }
    // Navigation repaints the reader without changing how pages are grouped.
    // Only the layout settings, page count or newly split pages can do that.
    final key = (
      pageCount: widget.pages.length,
      doublePage: widget.doublePage,
      rtl: widget.rtl,
      singleFirst: widget.settings.doublePageSingleFirstPage,
      splitWidePages: widget.settings.splitWidePages,
      invertWidePages: widget.settings.dualPageInvert,
      // _widePages only grows, so its count also records revisions.
      widePageCount: _widePages.length,
    );
    if (_spreadLayoutKey != key) {
      _cachedSpreads = _buildSpreads();
      _spreadLayoutKey = key;
    }
    return _cachedSpreads;
  }

  List<List<_MangaPageUnit>> _buildSpreads() {
    if (!widget.doublePage) {
      final result = <List<_MangaPageUnit>>[];
      for (var index = 0; index < widget.pages.length; index++) {
        final slices = mangaReaderWidePageSlices(
          settings: widget.settings,
          isWide: _widePages.contains(index),
          isRtl: widget.rtl,
          doublePageActive: false,
        );
        for (final slice in slices) {
          result.add(<_MangaPageUnit>[_MangaPageUnit(index, slice)]);
        }
      }
      return result;
    }

    return mangaReaderPageSpreads(
          pageCount: widget.pages.length,
          singleFirst: widget.settings.doublePageSingleFirstPage,
        )
        .map(
          (spread) => <_MangaPageUnit>[
            for (final index in spread)
              _MangaPageUnit(index, MangaReaderPageSlice.full),
          ],
        )
        .toList(growable: false);
  }

  int get _safeInitialPage => widget.pages.isEmpty
      ? 0
      : widget.initialPage.clamp(0, widget.pages.length - 1).toInt();

  int _spreadForPage(int page) {
    final spreads = _mappedSpreads;
    if (spreads == null) {
      return page >= 0 && page < widget.pages.length ? page : 0;
    }
    if (page < 0 || page >= widget.pages.length) return 0;
    // Unit indices are ordered and a split page may repeat. Find the first
    // spread ending at or after this page, not its later split half.
    var lo = 0;
    var hi = spreads.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (spreads[mid].last.pageIndex < page) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo < spreads.length &&
            spreads[lo].any((unit) => unit.pageIndex == page)
        ? lo
        : 0;
  }

  @override
  void initState() {
    super.initState();
    _lastActualPage = _safeInitialPage;
    _currentSpreadIndex = _spreadForPage(_safeInitialPage);
    _controller = PageController(initialPage: _currentSpreadIndex);
    _schedulePreload();
  }

  @override
  void dispose() {
    _preloader.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _schedulePreload() {
    if (_preloadScheduled) return;
    _preloadScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _preloadScheduled = false;
      if (!mounted) return;
      final spreads = _mappedSpreads;
      final spreadCount = spreads?.length ?? widget.pages.length;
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
      final units = spreads?[_currentSpreadIndex];
      _preloader.update(
        widget.pages,
        firstVisible: units?.first.pageIndex ?? _currentSpreadIndex,
        lastVisible: units?.last.pageIndex ?? _currentSpreadIndex,
        distance: widget.settings.pagePreloadAmount,
      );
    });
  }

  @override
  void didUpdateWidget(covariant MangaPagedReader oldWidget) {
    super.didUpdateWidget(oldWidget);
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
    setState(() => _widePages.add(pageIndex));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_controller.hasClients) return;
      final target = _spreadForPage(_lastActualPage);
      if ((_controller.page ?? target).round() != target) {
        _controller.jumpToPage(target);
      }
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
    return _MangaPagedImage(
      page: page,
      settings: widget.settings,
      rtl: widget.rtl,
      slice: slice,
      onImageSize: (size) => _handleImageSize(pageIndex, size),
      zoomable: zoomable,
      navigationController: navigationController,
      onDoubleTap: widget.onDoubleTap,
      onWheelPage: _wheelTurn,
    );
  }

  Widget _spread(
    BuildContext context,
    List<_MangaPageUnit> units,
    int spreadIndex,
  ) {
    final navigationController = spreadIndex == _currentSpreadIndex
        ? widget.navigationController
        : null;
    if (units.length == 1) {
      return _page(
        context,
        units.first.pageIndex,
        units.first.slice,
        navigationController: navigationController,
      );
    }
    return MangaZoomablePage(
      settings: widget.settings,
      navigationController: navigationController,
      rtl: widget.rtl,
      onDoubleTap: widget.onDoubleTap,
      onWheelPage: _wheelTurn,
      child: Row(
        textDirection: widget.rtl ? TextDirection.rtl : TextDirection.ltr,
        children: <Widget>[
          for (final unit in units)
            Expanded(
              child: _page(
                context,
                unit.pageIndex,
                unit.slice,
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
    if (!_onTrailingPage ||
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
    final spreads = _mappedSpreads;
    final spreadCount = spreads?.length ?? widget.pages.length;
    return NotificationListener<OverscrollNotification>(
      onNotification: _handleOverscroll,
      child: PageView.builder(
        controller: _controller,
        scrollDirection: widget.scrollDirection,
        reverse: widget.rtl && widget.scrollDirection == Axis.horizontal,
        allowImplicitScrolling: true,
        physics: widget.settings.animatePageTransitions
            ? null
            : const PageScrollPhysics(),
        itemCount: spreadCount + (widget.trailingPage == null ? 0 : 1),
        onPageChanged: (spreadIndex) {
          if (spreadIndex >= spreadCount) {
            setState(() => _onTrailingPage = true);
            _schedulePreload();
            return;
          }
          final units = spreads?[spreadIndex];
          final actual = units == null
              ? spreadIndex
              : units.isEmpty
              ? 0
              : units.first.pageIndex;
          setState(() {
            _currentSpreadIndex = spreadIndex;
            _onTrailingPage = false;
            _trailingAdvanceRequested = false;
          });
          _lastActualPage = actual;
          _schedulePreload();
          widget.onPageChanged(actual);
        },
        itemBuilder: (context, index) {
          if (index >= spreadCount) return widget.trailingPage!;
          if (spreads != null) return _spread(context, spreads[index], index);
          return _page(
            context,
            index,
            MangaReaderPageSlice.full,
            navigationController: index == _currentSpreadIndex
                ? widget.navigationController
                : null,
          );
        },
      ),
    );
  }
}

class _MangaPagedImage extends StatefulWidget {
  const _MangaPagedImage({
    required this.page,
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
