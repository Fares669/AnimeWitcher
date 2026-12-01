import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/utils/episode_label.dart';

/// The canonical order used to choose the next episode to play, independent
/// of the viewer's sort direction. A strictly ordered catalog needs no copy.
/// Retain the prior sort path for duplicate episode numbers because those
/// need the provider-specific selection-key tie break.
List<Episode> detailsPlaybackOrder(
  List<Episode> episodes,
  String Function(Episode) selectionKey,
) {
  for (var index = 1; index < episodes.length; index++) {
    final previous = episodes[index - 1];
    final current = episodes[index];
    final season = previous.season.compareTo(current.season);
    if (season < 0 || (season == 0 && previous.episode < current.episode)) {
      continue;
    }
    return List<Episode>.of(episodes)..sort((left, right) {
      final season = left.season.compareTo(right.season);
      if (season != 0) return season;
      final episode = left.episode.compareTo(right.episode);
      return episode != 0
          ? episode
          : selectionKey(left).compareTo(selectionKey(right));
    });
  }
  return episodes;
}

/// Only mixed-language catalogs can default to subtitles. Keep movie-style
/// catalogs containing مترجم/مدبلج entries unfiltered so both rows show.
DubStatus detailsInitialDubStatus(List<Episode> episodes) {
  var hasSub = false;
  var hasDub = false;
  for (final episode in episodes) {
    switch (episode.dubStatus) {
      case DubStatus.subbed:
        hasSub = true;
      case DubStatus.dubbed:
        hasDub = true;
      case DubStatus.none:
        break;
    }
    if (hasSub && hasDub) break;
  }
  if (!hasSub || !hasDub) return DubStatus.none;
  for (final episode in episodes) {
    if (!isStandaloneEpisodeEntry(
      serverName: episode.serverName,
      name: episode.name,
    )) {
      return DubStatus.subbed;
    }
  }
  return DubStatus.none;
}
