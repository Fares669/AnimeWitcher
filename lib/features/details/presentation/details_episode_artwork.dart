import '../../../core/domain/entity/multimedia_item.dart';

/// Match provider artwork by canonical URL. Identity and every non-artwork
/// field still come from the episode catalog. Only allocate a replacement
/// list after the first real artwork update; unchanged rows keep identity.
List<Episode>? mergeDetailsEpisodeArtwork(
  List<Episode> current,
  List<Episode> metadata,
) {
  final byUrl = <String, Episode>{};
  if (metadata.length < 24 || _hasMostlyPresentStills(metadata)) {
    // Dense responses use the original single pass without inspecting every
    // image until the corresponding catalog row actually needs it.
    for (final item in metadata) {
      if (item.url.isNotEmpty) byUrl[item.url] = item;
    }
  } else {
    for (final item in metadata) {
      final url = item.url;
      if (url.isEmpty) continue;
      final poster = item.posterUrl?.trim();
      if (poster == null || poster.isEmpty) {
        // The last provider record for the URL wins even if its still is
        // blank. An older duplicate must not fill it back in.
        if (byUrl.isNotEmpty) byUrl.remove(url);
      } else {
        byUrl[url] = item;
      }
    }
  }
  if (byUrl.isEmpty) return null;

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

bool _hasMostlyPresentStills(List<Episode> metadata) {
  const sampleSize = 12;
  var present = 0;
  final length = metadata.length;
  for (var i = 0; i < sampleSize; i++) {
    final poster = metadata[i * length ~/ sampleSize].posterUrl;
    if (poster != null && poster.trim().isNotEmpty) {
      if (++present >= sampleSize ~/ 2) return true;
    }
  }
  return false;
}
