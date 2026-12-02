import 'dart:collection';

/// A read-only view over frozen chapter pages. The caller publishes new
/// segment lists/end indices instead of mutating the old ones, so views
/// already held by reader delegates keep their exact previous membership.
List<E> mangaReaderStreamPageView<E>(
  List<List<E>> segments,
  List<int> exclusiveEnds,
) => UnmodifiableListView<E>(_SegmentPages(segments, exclusiveEnds));

class _SegmentPages<E> extends ListBase<E> {
  _SegmentPages(this._segments, this._ends)
    : _lastEnd = _ends.isEmpty ? 0 : _ends.first,
      _length = _ends.isEmpty ? 0 : _ends.last;
  final List<List<E>> _segments;
  final List<int> _ends;
  int _last = 0;
  int _lastStart = 0;
  int _lastEnd;

  final int _length;
  @override
  int get length => _length;

  @override
  set length(int value) => throw UnsupportedError('Chapter pages are frozen');

  @override
  void operator []=(int index, E value) =>
      throw UnsupportedError('Chapter pages are frozen');

  @override
  E operator [](int index) {
    // Nearby Flutter rows usually belong to the same frozen chapter.
    // Its cached interval also proves the index is in bounds.
    if (index >= _lastStart && index < _lastEnd) {
      return _segments[_last][index - _lastStart];
    }
    IndexError.check(index, _length, indexable: this);
    var low = 0;
    var high = _last;
    if (index >= _lastEnd) {
      low = _last + 1;
      high = _ends.length;
    }
    while (low < high) {
      final mid = (low + high) >>> 1;
      if (_ends[mid] <= index) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    _last = low;
    _lastStart = low == 0 ? 0 : _ends[low - 1];
    _lastEnd = _ends[low];
    return _segments[low][index - _lastStart];
  }
}
