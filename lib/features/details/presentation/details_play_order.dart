import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/utils/episode_label.dart';

/// The canonical order used to choose the next episode to play, independent
/// of the viewer's sort direction. A strictly ordered catalog needs no copy.
/// Equal season/episode numbers use the same dub/URL ordering as the
/// selection key without repeatedly allocating or splitting key strings.
List<Episode> detailsPlaybackOrder(List<Episode> episodes) {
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
      if (episode != 0) return episode;
      // The three DubStatus names are mutually prefix-free.
      final dub = left.dubStatus.name.compareTo(right.dubStatus.name);
      return dub != 0 ? dub : left.url.compareTo(right.url);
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

/// Prefer an explicit deep link, otherwise the smallest unwatched episode.
/// If all are watched, the last (highest) canonical row is the target.
/// [ordered] must be nonempty and in canonical playback order.
Episode detailsPlaybackTarget(
  List<Episode> ordered, {
  required String? linkedUrl,
  required bool Function(Episode) isWatched,
}) {
  if (linkedUrl != null) {
    for (final episode in ordered) {
      if (episode.url == linkedUrl) return episode;
    }
  }
  for (final episode in ordered) {
    if (!isWatched(episode)) return episode;
  }
  return ordered.last;
}
