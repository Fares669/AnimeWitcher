import 'dart:async';
import 'dart:collection';

/// Limits speculative downloads so visible images can use the cache manager
/// without waiting behind a whole set of rows.
final class PosterWarmQueue {
  PosterWarmQueue({required this.fetch, required this.isBlocked});

  static const _normalWorkers = 3;
  static const _maxPending = 72;
  // Warming is only an optimization, not the disk cache. Remember recent
  // attempts without pinning every URL ever visited by the process.
  static const _maxRemembered = 1024;

  final Future<void> Function(String url) fetch;
  final bool Function(String url) isBlocked;
  final Queue<String> _pending = Queue<String>();
  final Set<String> _admitted = <String>{};
  final Set<String> _recent = <String>{};
  int _active = 0;
  int _workerLimit = _normalWorkers;

  void configureMemoryClass({required bool lowRamAndroid}) {
    _workerLimit = lowRamAndroid ? 1 : _normalWorkers;
    _startWaitingWorkers();
  }

  void _startWaitingWorkers() {
    while (_active < _workerLimit && _pending.isNotEmpty) {
      _active++;
      unawaited(_work());
    }
  }

  void enqueue(Iterable<String> urls, {int limit = 24}) {
    var accepted = 0;
    for (final raw in urls) {
      if (accepted >= limit || _pending.length >= _maxPending) break;
      final url = raw.trim();
      // An active or queued URL will not be admitted again. Its host is
      // still checked before the original speculative fetch is dispatched.
      if (!url.startsWith('http') ||
          _admitted.contains(url) ||
          isBlocked(url)) {
        continue;
      }
      // Keep hot rows recent; no cache or network work is needed for them.
      if (_recent.remove(url)) {
        _recent.add(url);
        continue;
      }
      _admitted.add(url);
      accepted++;
      if (_active >= _workerLimit) {
        _pending.addLast(url);
        continue;
      }
      _active++;
      if (_pending.isNotEmpty) {
        _pending.addLast(url);
        unawaited(_work());
      } else {
        // An idle worker takes the URL directly instead of adding it just
        // to remove it again in the same synchronous turn.
        unawaited(_work(immediate: url));
      }
    }
  }

  /// A normal cache read already supplied a fresh raw file for this URL.
  /// A waiting speculative job is redundant, but leave active work alone.
  void noteRawFileAvailable(String url) {
    _remember(url);
    if (_admitted.contains(url) && _pending.remove(url)) {
      _admitted.remove(url);
    }
  }

  void _remember(String url) {
    _recent.remove(url);
    _recent.add(url);
    if (_recent.length > _maxRemembered) {
      _recent.remove(_recent.first);
    }
  }

  Future<void> _work({String? immediate}) async {
    try {
      // If the budget shrank during a fetch, let excess workers retire
      // rather than holding their places and starting another transfer.
      while (_active <= _workerLimit &&
          (immediate != null || _pending.isNotEmpty)) {
        final checkedThisTurn = immediate != null;
        final url = immediate ?? _pending.removeFirst();
        immediate = null;
        // Queued URLs still need a fresh check when reachability can change.
        if (!checkedThisTurn && isBlocked(url)) {
          _admitted.remove(url);
          continue;
        }
        try {
          await fetch(url);
        } catch (_) {
          // The visible card can retry and fall back independently.
        } finally {
          _admitted.remove(url);
          _remember(url);
        }
      }
    } finally {
      _active--;
      _startWaitingWorkers();
    }
  }
}
