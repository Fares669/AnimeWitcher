import 'package:flutter/widgets.dart';

/// The warm image window for a reader strip. Register mounted rows directly;
/// keeping a row's layout does not require a separate notifier and listener
/// collection per page. Updates still touch the two changed intervals only.
final class MangaReaderRetentionWindow {
  MangaReaderRetentionWindow(this._center, this._radius);

  final _watchers = <int, _MangaReaderRetainedPageState>{};
  final _visibleOwners = <int, Object>{};
  int _center;
  int _radius;

  int get radius => _radius;
  bool _within(int page) => (page - _center).abs() <= _radius;
  bool retains(int page) => _within(page) || _visibleOwners.containsKey(page);

  /// A short page can stay on screen outside the count-based warm margin.
  /// Track its visibility independently to avoid blanking it and decoding
  /// the same image again when the reading anchor moves across that margin.
  void setVisible(int page, Object owner, bool visible) {
    final oldOwner = _visibleOwners[page];
    if (visible) {
      _visibleOwners[page] = owner;
      if (oldOwner == null && !_within(page)) _notify(page, true);
    } else if (oldOwner == owner) {
      _visibleOwners.remove(page);
      if (!_within(page)) _notify(page, false);
    }
  }

  void _watch(int page, _MangaReaderRetainedPageState row) {
    row._nextSubscription = _watchers[page];
    _watchers[page] = row;
  }

  void _unwatch(int page, _MangaReaderRetainedPageState row) {
    var previous = _watchers[page];
    final next = row._nextSubscription;
    if (identical(previous, row)) {
      if (next == null) {
        _watchers.remove(page);
        _visibleOwners.remove(page);
      } else {
        _watchers[page] = next;
      }
    } else {
      // A projection may briefly keep an old and a new row for one page.
      // Link those uncommon duplicates without allocating another collection.
      while (previous != null) {
        if (identical(previous._nextSubscription, row)) {
          previous._nextSubscription = next;
          break;
        }
        previous = previous._nextSubscription;
      }
    }
    row._nextSubscription = null;
  }

  void _notify(int page, bool retain) {
    var row = _watchers[page];
    while (row != null) {
      row._setRetained(retain);
      row = row._nextSubscription;
    }
  }

  void _update(int page, int end, bool retain) {
    for (; page <= end; page++) {
      if (retain || !_visibleOwners.containsKey(page)) _notify(page, retain);
    }
  }

  void _updateOutside(
    int fromStart,
    int fromEnd,
    int keepStart,
    int keepEnd,
    bool retain,
  ) {
    _update(fromStart, fromEnd < keepStart ? fromEnd : keepStart - 1, retain);
    _update(fromStart > keepEnd ? fromStart : keepEnd + 1, fromEnd, retain);
  }

  void move(int center, int radius) {
    final oldStart = _center - _radius;
    final oldEnd = _center + _radius;
    final newStart = center - radius;
    final newEnd = center + radius;
    _center = center;
    _radius = radius;
    _updateOutside(oldStart, oldEnd, newStart, newEnd, false);
    _updateOutside(newStart, newEnd, oldStart, oldEnd, true);
  }
}

class MangaReaderRetainedPage extends StatefulWidget {
  const MangaReaderRetainedPage({
    super.key,
    required this.window,
    required this.page,
    required this.builder,
  });

  final MangaReaderRetentionWindow window;
  final int page;
  final Widget Function(bool retained) builder;

  @override
  State<MangaReaderRetainedPage> createState() =>
      _MangaReaderRetainedPageState();
}

class _MangaReaderRetainedPageState extends State<MangaReaderRetainedPage> {
  _MangaReaderRetainedPageState? _nextSubscription;
  late bool _retained;

  void _subscribe() {
    _retained = widget.window.retains(widget.page);
    widget.window._watch(widget.page, this);
  }

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(covariant MangaReaderRetainedPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.window, widget.window) ||
        oldWidget.page != widget.page) {
      oldWidget.window._unwatch(oldWidget.page, this);
      _subscribe();
    }
  }

  void _setRetained(bool retain) {
    if (retain != _retained) setState(() => _retained = retain);
  }

  @override
  void dispose() {
    widget.window._unwatch(widget.page, this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_retained);
}
