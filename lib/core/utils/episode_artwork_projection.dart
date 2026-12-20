import '../domain/entity/multimedia_item.dart';

/// Copies only the available display metadata. The title must belong to the
/// same episode and edition as the still; a legacy or mismatched response is
/// still usable as artwork but never supplies a title.
Episode projectEpisodeArtwork(
  Episode original,
  Episode artwork,
  String poster,
) {
  final candidate = artwork.aniZipEnglishTitle;
  final englishTitle =
      candidate != null &&
          original.url == artwork.url &&
          original.season == artwork.season &&
          original.episode == artwork.episode &&
          original.dubStatus == artwork.dubStatus
      ? candidate
      : null;
  if (poster == original.posterUrl &&
      englishTitle == original.aniZipEnglishTitle) {
    return original;
  }
  return original.copyWith(
    posterUrl: poster,
    aniZipEnglishTitle: englishTitle,
    clearAniZipEnglishTitle: englishTitle == null,
  );
}
