/// Reuses identity keys across consecutive pages of the same Library shelf.
/// The caller owns [target] and must invalidate before changing existing rows.
class LibraryPageIdentityIndex<T> {
  static const _retainedKeyLimit = 4096;

  List<T>? _target;
  Set<String>? _keys;
  int _indexedLength = 0;

  void invalidate(List<T> target) {
    if (identical(target, _target)) _clear();
  }

  void _clear() {
    _target = null;
    _keys = null;
    _indexedLength = 0;
  }

  /// Membership can reuse the most recent append's bounded set. Other
  /// shelves still scan rather than retaining a second membership index.
  bool contains(List<T> target, String key, String Function(T) keyOf) {
    final cached = identical(target, _target) && target.length == _indexedLength
        ? _keys
        : null;
    if (cached != null) return cached.contains(key);
    for (final row in target) {
      if (keyOf(row) == key) return true;
    }
    return false;
  }

  void append(
    List<T> target,
    Iterable<T> incoming,
    String Function(T) keyOf, {
    required bool hasMore,
  }) {
    final cached = identical(target, _target) && target.length == _indexedLength
        ? _keys
        : null;
    final keys = cached ?? {for (final row in target) keyOf(row)};
    for (final row in incoming) {
      if (keys.add(keyOf(row))) target.add(row);
    }
    // Keep at most one bounded set per controller, and drop it on the last page.
    if (hasMore && keys.length <= _retainedKeyLimit) {
      _target = target;
      _keys = keys;
      _indexedLength = target.length;
    } else {
      _clear();
    }
  }
}
