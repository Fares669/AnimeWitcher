import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/utils/episode_artwork_projection.dart';

/// Match provider artwork by canonical URL. Copy display-only alias data
/// only for the same episode and edition; unchanged rows keep identity.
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
    final metadata = byUrl[episode.url];
    final replacement = metadata?.posterUrl?.trim();
    if (metadata == null || replacement == null || replacement.isEmpty) {
      continue;
    }
    final projected = projectEpisodeArtwork(episode, metadata, replacement);
    if (!identical(projected, episode)) {
      (changed ??= List<Episode>.of(current, growable: false))[index] =
          projected;
    }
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

/// A generic artwork request can finish after verified native metadata. Carry
/// the latest alias forward only when the canonical episode and edition
/// still agree; an older still must not erase a later native title.
List<Episode> retainLatestAniZipEpisodeTitles(
  List<Episode> artworkRows,
  List<Episode> latestRows,
) {
  if (identical(artworkRows, latestRows) ||
      (!artworkRows.any((row) => row.aniZipEnglishTitle != null) &&
          !latestRows.any((row) => row.aniZipEnglishTitle != null))) {
    return artworkRows;
  }

  (String, int, int, DubStatus) identity(Episode row) =>
      (row.url, row.season, row.episode, row.dubStatus);

  final latest = <(String, int, int, DubStatus), Episode?>{};
  for (final row in latestRows) {
    final key = identity(row);
    latest[key] = latest.containsKey(key) ? null : row;
  }

  List<Episode>? output;
  for (var index = 0; index < artworkRows.length; index++) {
    final row = artworkRows[index];
    final current = latest[identity(row)];
    final title = current?.aniZipEnglishTitle;
    if (row.aniZipEnglishTitle != title) {
      (output ??= List<Episode>.of(artworkRows, growable: false))[index] = row
          .copyWith(
            aniZipEnglishTitle: title,
            clearAniZipEnglishTitle: title == null,
          );
    }
  }
  return output ?? artworkRows;
}
