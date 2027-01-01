import 'dart:collection';

/// Incrementally deduplicates results from successive pages. Each published
/// view has a fixed length and exposes only the rows present when it was
/// created; appending does not copy all preceding rows or mutate old views.
final class SearchPageIndex<T> {
  _SearchPageSnapshot<T>? _rows;
  Set<String>? _keys;

  void reset() {
    _rows = null;
    _keys = null;
  }

  List<T> append(
    List<T> current,
    List<T> incoming,
    String Function(T) keyOf, {
    required bool hasMore,
  }) {
    final prior = _rows;
    final saved = identical(prior, current) ? _keys : null;
    late final List<T> buffer;
    late final Set<String> keys;
    if (saved == null) {
      // As before, deduplicate the initial page on its first append.
      buffer = [];
      keys = {};
      for (final item in current) {
        if (keys.add(keyOf(item))) buffer.add(item);
      }
    } else {
      buffer = prior!._buffer;
      keys = saved;
    }
    for (final item in incoming) {
      if (keys.add(keyOf(item))) buffer.add(item);
    }
    final published = saved != null && current.length == buffer.length
        ? prior!
        : _SearchPageSnapshot(buffer, saved == null ? Object() : prior!._generation);
    if (hasMore) {
      _rows = published;
      _keys = keys;
    } else {
      reset();
    }
    return published;
  }
}

final class _SearchPageSnapshot<T> extends ListBase<T> {
  _SearchPageSnapshot(this._buffer, this._generation) : _length = _buffer.length;

  final Object _generation;

  final List<T> _buffer;

  final int _length;

  @override
  int get length => _length;

  @override
  set length(int value) => throw UnsupportedError('Search page snapshot');

  @override
  T operator [](int index) {
    // The backing buffer may have continued growing since this snapshot.
    // Bounds still belong to this view, with the original error for misses.
    if (index < 0 || index >= _length) {
      RangeError.checkValidIndex(index, this);
    }
    return _buffer[index];
  }

  @override
  void operator []=(int index, T value) =>
      throw UnsupportedError('Search page snapshot');
}

/// Non-null only for a published immutable append-prefix generation, never a backing list.
Object? searchPageGenerationOf<T>(List<T> results) =>
    results is _SearchPageSnapshot<T> ? results._generation : null;
