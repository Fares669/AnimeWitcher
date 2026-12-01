import 'dart:async';

/// Mounted copies of the same failed poster share a single pending cache
/// eviction. Completed (or failed) evictions never suppress a later retry.
final class PosterRetryEvictions {
  PosterRetryEvictions(this._evict);

  final Future<bool> Function(String url) _evict;
  final _inFlight = <String, Future<bool>>{};

  Future<bool> run(String url) => _inFlight.putIfAbsent(
    url,
    () => Future<bool>.sync(() => _evict(url)).whenComplete(() {
      _inFlight.remove(url);
    }),
  );
}
