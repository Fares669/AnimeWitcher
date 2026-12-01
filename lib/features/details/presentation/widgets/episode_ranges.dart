import '../../../../core/domain/entity/multimedia_item.dart';

/// The episodes in a block: a hundred to a block, the size the streaming
/// apps' blocks come to.
const int episodeRangeSize = 100;

/// A series only gets blocks once it runs past one of them.
bool episodeRangesApply(int count) => count > episodeRangeSize;

/// [episodes] in blocks of [episodeRangeSize], first episode first,
/// whichever way the list itself is sorted.
List<List<Episode>> episodeRanges(List<Episode> episodes) {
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

  if (monotonic && !ascending) {
    return [
      for (var start = 0; start < episodes.length; start += episodeRangeSize)
        List<Episode>.generate(
          (episodes.length - start).clamp(0, episodeRangeSize),
          (offset) => episodes[episodes.length - 1 - start - offset],
        ),
    ];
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

/// "801–900", the numbers a block runs from and to.
String episodeRangeLabel(List<Episode> range) {
  if (range.isEmpty) return '';
  final first = range.first.episode;
  final last = range.last.episode;
  return first == last ? '$first' : '$first–$last';
}
