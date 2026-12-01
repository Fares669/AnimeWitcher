final class _ViewportSample {
  _ViewportSample(this.fraction, this.seenRound);

  double fraction;
  int seenRound;
}

/// Keeps viewport samples for one reader session without scheduling callbacks.
final class MangaReaderVisiblePages {
  final _samples = <int, _ViewportSample>{};
  int _round = 0;

  bool get isEmpty => _samples.isEmpty;
  double fractionOf(int pageIndex) => _samples[pageIndex]?.fraction ?? 0;

  void record(int pageIndex, double fraction) {
    final present = _samples[pageIndex];
    if (present == null) {
      _samples[pageIndex] = _ViewportSample(fraction, _round + 1);
    } else {
      present
        ..fraction = fraction
        ..seenRound = _round + 1;
    }
  }

  // A recycled page must stop outweighing the visible pages following it.
  // Expiring a sample also drops its age; long sessions cannot retain keys
  // for every page the reader has visited.
  void advanceRound() {
    _round++;
    _samples.removeWhere((_, sample) => sample.seenRound < _round - 1);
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
