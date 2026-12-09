/// Only wide pages add a row. Keeping their sorted indices lets the reader
/// resolve both directions without allocating a row for every ordinary page.
class MangaPagedSplitLayout {
  MangaPagedSplitLayout({required this.pageCount, required Set<int> widePages})
    : _widePages = widePages.isEmpty
          ? const <int>[]
          : (widePages.where((page) => page >= 0 && page < pageCount).toList()
              ..sort());

  final int pageCount;
  final List<int> _widePages;

  int get length => pageCount + _widePages.length;

  int spreadForPage(int page) {
    if (page < 0 || page >= pageCount) return 0;
    var low = 0;
    var high = _widePages.length;
    while (low < high) {
      final mid = (low + high) >>> 1;
      if (_widePages[mid] < page) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return page + low;
  }

  /// A zero part is a full page; one and two are the first and second halves.
  ({int page, int part}) at(int spread) {
    final wide = _widePages;
    var low = 0;
    var high = wide.length;
    while (low < high) {
      final mid = (low + high) >>> 1;
      if (wide[mid] + mid < spread) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    final page = spread - low;
    if (low < wide.length && wide[low] == page) return (page: page, part: 1);
    if (low > 0 && wide[low - 1] == page) return (page: page, part: 2);
    return (page: page, part: 0);
  }
}
