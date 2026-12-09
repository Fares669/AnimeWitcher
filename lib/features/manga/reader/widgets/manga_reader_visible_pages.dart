final class _ViewportSample {
  _ViewportSample(this.fraction, this.seenRound, this.currentFraction);

  double fraction;
  int seenRound;
  double Function()? currentFraction;
}

/// Keeps viewport samples for one reader session without scheduling callbacks.
final class MangaReaderVisiblePages {
  final _samples = <int, _ViewportSample>{};
  int _round = 0;

  bool get isEmpty => _samples.isEmpty;
  double fractionOf(int pageIndex) => _samples[pageIndex]?.fraction ?? 0;

  void record(
    int pageIndex,
    double fraction, {
    double Function()? currentFraction,
  }) {
    final present = _samples[pageIndex];
    if (present == null) {
      _samples[pageIndex] = _ViewportSample(
        fraction,
        _round + 1,
        currentFraction,
      );
    } else {
      present
        ..fraction = fraction
        ..seenRound = _round + 1
        ..currentFraction = currentFraction;
    }
  }

  // A recycled page must stop outweighing the visible pages following it.
  // Expiring a sample also drops its age; long sessions cannot retain keys
  // for every page the reader has visited.
  void advanceRound() {
    _round++;
    _samples.removeWhere((_, sample) => sample.seenRound < _round - 1);
  }

  /// Expire stale samples and pick the same first strictly-greatest sample
  /// in one insertion-order pass. Most scroll frames need both operations.
  int? advanceRoundAndPick() {
    _round++;
    int? page;
    var fraction = 0.0;
    _samples.removeWhere((index, sample) {
      if (sample.seenRound < _round - 1) return true;
      if (sample.fraction > fraction) {
        // Geometry can invalidate or reduce an old sample, but it cannot
        // make more than the originally reported portion visible.
        final live = sample.currentFraction?.call() ?? sample.fraction;
        if (live > fraction) {
          page = index;
          fraction = live < sample.fraction ? live : sample.fraction;
        }
      }
      return false;
    });
    return page;
  }

  int? get mostVisiblePage {
    int? page;
    var fraction = 0.0;
    for (final entry in _samples.entries) {
      final current = entry.value.fraction;
      if (current > fraction) {
        page = entry.key;
        fraction = current;
      }
    }
    return page;
  }
}
