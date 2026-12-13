import '../../../core/domain/entity/multimedia_item.dart';

/// The episode drawer uses the original display order within a season and
/// defaults to ascending season groups. Single-season catalogues
/// need no group map, header list, or duplicate episode row descriptors.
List<Object> buildPlayerEpisodeRows(
  List<Episode> ordered, {
  bool seasonsAscending = true,
}) {
  if (ordered.isEmpty) return ordered;
  final firstSeason = ordered.first.season;
  for (var index = 1; index < ordered.length; index++) {
    if (ordered[index].season == firstSeason) continue;

    final groups = <int, List<Episode>>{firstSeason: ordered.sublist(0, index)};
    for (var cursor = index; cursor < ordered.length; cursor++) {
      final episode = ordered[cursor];
      (groups[episode.season] ??= <Episode>[]).add(episode);
    }
    final seasons = groups.keys.toList()..sort();
    final rows = <Object>[];
    for (final season in seasonsAscending ? seasons : seasons.reversed) {
      rows.add(season);
      rows.addAll(groups[season]!);
    }
    return rows;
  }
  return ordered;
}
