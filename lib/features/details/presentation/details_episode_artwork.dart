import '../../../core/domain/entity/multimedia_item.dart';

/// Match provider artwork by canonical URL. Identity and every non-artwork
/// field still come from the episode catalog. Only allocate a replacement
/// list after the first real artwork update; unchanged rows keep identity.
List<Episode>? mergeDetailsEpisodeArtwork(
  List<Episode> current,
  List<Episode> metadata,
) {
  final byUrl = <String, Episode>{};
  for (final item in metadata) {
    if (item.url.isNotEmpty) byUrl[item.url] = item;
  }
  List<Episode>? changed;
  for (var index = 0; index < current.length; index++) {
    final episode = current[index];
    final replacement = byUrl[episode.url]?.posterUrl?.trim();
    if (replacement == null ||
        replacement.isEmpty ||
        replacement == episode.posterUrl) {
      continue;
    }
    (changed ??= List<Episode>.of(current, growable: false))[index] = episode
        .copyWith(posterUrl: replacement);
  }
  return changed;
}
