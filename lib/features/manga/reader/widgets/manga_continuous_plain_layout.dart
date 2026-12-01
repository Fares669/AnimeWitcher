/// Row indexes for single, unsplit pages interleaved with chapter dividers.
/// Only seams have stored rows; ordinary pages keep their arithmetic order.
final class MangaContinuousPlainLayout {
  MangaContinuousPlainLayout(this.pageCount, Iterable<int> dividerPages) {
    _dividerPages = [
      for (final page in dividerPages)
        if (page >= 0 && page < pageCount) page,
    ]..sort();
  }

  final int pageCount;
  late final List<int> _dividerPages;
  int get length => pageCount + _dividerPages.length;

  /// A negative result is the bitwise complement of the divider's page.
  int pageOrDividerAt(int row) {
    RangeError.checkValueInInterval(row, 0, length - 1, 'row');
    var low = 0;
    var high = _dividerPages.length;
    while (low < high) {
      final mid = (low + high) >>> 1;
      if (_dividerPages[mid] + mid < row) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    if (low < _dividerPages.length && _dividerPages[low] + low == row) {
      return ~_dividerPages[low];
    }
    return row - low;
  }

  int rowForPage(int page) {
    if (page < 0 || page >= pageCount) return 0;
    var low = 0;
    var high = _dividerPages.length;
    while (low < high) {
      final mid = (low + high) >>> 1;
      if (_dividerPages[mid] <= page) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return page + low;
  }
}
