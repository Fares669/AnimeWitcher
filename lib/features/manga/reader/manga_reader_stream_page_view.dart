import 'dart:collection';

/// A read-only view over frozen chapter pages. The caller publishes new
/// segment lists/end indices instead of mutating the old ones, so views
/// already held by reader delegates keep their exact previous membership.
List<E> mangaReaderStreamPageView<E>(
  List<List<E>> segments,
  List<int> exclusiveEnds,
) => UnmodifiableListView<E>(_SegmentPages(segments, exclusiveEnds));

class _SegmentPages<E> extends ListBase<E> {
  _SegmentPages(this._segments, this._ends);
  final List<List<E>> _segments;
  final List<int> _ends;
  int _last = 0;
  int _lastStart = 0;

  @override
  int get length => _ends.isEmpty ? 0 : _ends.last;

  @override
  set length(int value) => throw UnsupportedError('Chapter pages are frozen');

  @override
  void operator []=(int index, E value) =>
      throw UnsupportedError('Chapter pages are frozen');

  @override
  E operator [](int index) {
    RangeError.checkValidIndex(index, this);
    // Flutter commonly builds nearby rows of the same chapter together.
    if (index >= _lastStart && index < _ends[_last]) {
      return _segments[_last][index - _lastStart];
    }
    var low = 0;
    var high = _ends.length;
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
    return _segments[low][index - _lastStart];
  }
}
