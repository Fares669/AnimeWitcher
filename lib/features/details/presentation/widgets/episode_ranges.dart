import 'dart:collection';

import '../../../../core/domain/entity/multimedia_item.dart';

/// The episodes in a block: a hundred to a block, the size the streaming
/// apps' blocks come to.
const int episodeRangeSize = 100;

/// A series only gets blocks once it runs past one of them.
bool episodeRangesApply(int count) => count > episodeRangeSize;

/// [episodes] in blocks of [episodeRangeSize], first episode first,
/// whichever way the list itself is sorted.
/// Callers owning a stable snapshot can borrow its strictly monotonic rows
/// rather than retaining a second copy of every episode reference. The
/// default remains a detached snapshot, and irregular inputs still use the
/// original comparator and copies.
List<List<Episode>> episodeRanges(
  List<Episode> episodes, {
  bool borrowUnchangedRows = false,
}) {
  if (episodes.isEmpty) return <List<Episode>>[];
  var previous = episodes.first.episode;
  final ascending = previous < episodes.last.episode;
  var monotonic = true;
  for (var index = 1; index < episodes.length; index++) {
    final current = episodes[index].episode;
    if (ascending ? previous >= current : previous <= current) {
      monotonic = false;
      break;
    }
    previous = current;
  }

  if (monotonic) {
    if (borrowUnchangedRows) {
      return _EpisodeRangeViews(episodes, descending: !ascending);
    }
    if (!ascending) {
      return [
        for (var start = 0; start < episodes.length; start += episodeRangeSize)
          List<Episode>.generate(
            (episodes.length - start).clamp(0, episodeRangeSize),
            (offset) => episodes[episodes.length - 1 - start - offset],
          ),
      ];
    }
  }
  // Sorting may reorder ties. Keep the existing comparator and copy when
  // numbers repeat or the server sent a non-monotonic list.
  final ordered = monotonic
      ? episodes
      : (List<Episode>.of(episodes)
          ..sort((a, b) => a.episode.compareTo(b.episode)));
  return [
    for (var start = 0; start < ordered.length; start += episodeRangeSize)
      ordered.sublist(
        start,
        (start + episodeRangeSize).clamp(0, ordered.length),
      ),
  ];
}

/// An ascending block index over an already-owned, unmodified catalog.
final class _EpisodeRangeViews extends ListBase<List<Episode>> {
  _EpisodeRangeViews(this._source, {required bool descending})
    : _first = descending ? _source.length - 1 : 0,
      _step = descending ? -1 : 1,
      _count = (_source.length + episodeRangeSize - 1) ~/ episodeRangeSize;

  final List<Episode> _source;
  final int _first;
  final int _step;
  final int _count;

  @override
  int get length => _count;

  @override
  set length(int value) => throw UnsupportedError('Read-only episode ranges');

  @override
  List<Episode> operator [](int index) {
    IndexError.check(index, length, indexable: this);
    final start = index * episodeRangeSize;
    final count = (_source.length - start).clamp(0, episodeRangeSize);
    return _EpisodeRangeRows(_source, _first + _step * start, _step, count);
  }

  @override
  void operator []=(int index, List<Episode> value) =>
      throw UnsupportedError('Read-only episode ranges');
}

final class _EpisodeRangeRows extends ListBase<Episode> {
  _EpisodeRangeRows(this._source, this._first, this._step, this._count);

  final List<Episode> _source;
  final int _first;
  final int _step;
  final int _count;

  @override
  int get length => _count;

  @override
  set length(int value) => throw UnsupportedError('Read-only episode rows');

  @override
  Episode operator [](int index) {
    IndexError.check(index, length, indexable: this);
    return _source[_first + _step * index];
  }

  @override
  void operator []=(int index, Episode value) =>
      throw UnsupportedError('Read-only episode rows');
}

/// "801–900", the numbers a block runs from and to.
String episodeRangeLabel(List<Episode> range) {
  if (range.isEmpty) return '';
  final first = range.first.episode;
  final last = range.last.episode;
  return first == last ? '$first' : '$first–$last';
}
