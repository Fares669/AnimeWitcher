import '../../../core/account/animewitcher_comment_models.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/providers/anime3rb_provider.dart';
import '../../../core/extensions/providers/witanime_provider.dart';
import '../../../core/utils/digit_normalization.dart';
import '../../../core/utils/rating_score.dart';

export '../../../core/utils/rating_score.dart' show formatRatingScore;

enum ExternalRatingSource { mal, imdb }

/// Parsed APK details ratings fields for the details page row.
///
/// Witcher score is `rating.rate`. MAL is the primary external score; when
/// AnimeWitcher's APK has no usable MAL score it falls back to
/// `details.imdb_rate`. Vote counts are never invented.
class AnimeDetailsRatings {
  const AnimeDetailsRatings({
    required this.animeId,
    this.isAnime3rb = false,
    this.isWitanime = false,
    this.isManga = false,
    this.aniListScore,
    this.aniListId,
    this.witcherScore,
    this.witcherVoteCount,
    this.malMean,
    this.malScoringUsers,
    this.malId,
    this.imdbId,
    this.imdbScore,
    this.isUnaired = false,
    this.reviewsClosed = false,
  });

  final String animeId;
  final bool isAnime3rb;
  final bool isWitanime;
  final bool isManga;
  final double? aniListScore;
  final String? aniListId;
  final double? witcherScore;
  final int? witcherVoteCount;
  final double? malMean;
  final int? malScoringUsers;
  final String? malId;
  final String? imdbId;
  final double? imdbScore;
  final bool isUnaired;
  final bool reviewsClosed;

  /// External score source, matching the APK's MAL -> IMDb fallback.
  ///
  /// Prefer a real MAL id + mean. If MAL is unavailable, an IMDb id +
  /// `imdb_rate` is used. The final MAL branch preserves older AnimeWitcher
  /// payloads that exposed `mal_mean` alongside only an IMDb id.
  ExternalRatingSource? get externalSource {
    // Manga has separate MAL and AniList scores. An ID makes a badge
    // linkable, not valid; never substitute an anime IMDb rating here.
    if (isManga) return malMean == null ? null : ExternalRatingSource.mal;
    if (malMean != null && _hasId(malId)) {
      return ExternalRatingSource.mal;
    }
    if (imdbScore != null && _hasId(imdbId)) {
      return ExternalRatingSource.imdb;
    }
    if (malMean != null && _hasId(imdbId)) {
      return ExternalRatingSource.mal;
    }
    return null;
  }

  /// Whether the compact metadata summary has a visible score.
  bool get hasSummary =>
      witcherScore != null || externalScore != null || aniListScore != null;

  bool get showExternalColumn => externalSource != null;
  bool get showMalColumn => externalSource == ExternalRatingSource.mal;
  bool get showImdbColumn => externalSource == ExternalRatingSource.imdb;

  double? get externalScore => switch (externalSource) {
    ExternalRatingSource.mal => malMean,
    ExternalRatingSource.imdb => imdbScore,
    null => null,
  };

  /// Displayed MAL scoring-user count. IMDb has no scoring-user field in the
  /// AnimeWitcher APK model, so no count is invented for the fallback.
  int? get displayedMalScoringUsers {
    if (!showMalColumn) return null;
    if (isUnaired) return 0;
    return malScoringUsers;
  }

  int? get displayedExternalScoringUsers =>
      showMalColumn ? displayedMalScoringUsers : null;

  bool get canRate => !isUnaired && (isAnime3rb || animeId.isNotEmpty);

  factory AnimeDetailsRatings.fromItem(MultimediaItem item) {
    final data = item.syncData ?? const <String, String>{};
    final isWitcherItem = isAnimeWitcherAccountItem(item);
    final isManga = item.contentType == MultimediaContentType.manga;
    final isAnime3rb = item.provider == Anime3rbProvider.id;
    final isWitanime = item.provider == WitanimeProvider.id;
    final malId = _firstNonEmpty(<String?>[
      data['malId'],
      data['mal_id'],
      data['awMalId'],
    ]);
    final imdbId = _firstNonEmpty(<String?>[
      data['awImdbId'],
      data['imdbId'],
      data['imdb_id'],
      item.imdbId,
    ]);
    return AnimeDetailsRatings(
      animeId: animeWitcherAnimeIdFromItem(item),
      isAnime3rb: isAnime3rb,
      isWitanime: isWitanime,
      isManga: isManga,
      aniListId: isManga ? data['anilistId'] : null,
      aniListScore: isManga ? _mangaScore(data['awAniListScore'], 100) : null,
      witcherScore: isWitcherItem
          ? parsePositiveRatingScore(data['awScore'])
          : ((isAnime3rb || isWitanime) && item.score != null && item.score! > 0
                ? item.score
                : null),
      witcherVoteCount: isWitcherItem
          ? _positiveInt(data['awScoreCount'])
          : null,
      malMean: isManga
          ? _mangaScore(data['awMalScore'], 10)
          : parsePositiveRatingScore(data['awMalScore']),
      malScoringUsers: _nonNegativeInt(data['awMalScoringUsers']),
      malId: malId,
      imdbId: imdbId,
      imdbScore: parsePositiveRatingScore(
        data['awImdbScore'] ?? data['imdbRate'] ?? data['imdb_rate'],
      ),
      isUnaired: _isUnaired(item, data),
      reviewsClosed: isWitcherItem && _isTruthy(data['awReviewsClosed']),
    );
  }
}

double? _mangaScore(String? raw, double maximum) {
  final text = normalizeLocalizedDigits(raw?.trim() ?? '').replaceAll('٫', '.');
  final value = double.tryParse(text);
  return value != null && value > 0 && value <= maximum ? value : null;
}

bool _hasId(String? value) {
  final text = value?.trim() ?? '';
  if (text.isEmpty || text == '0') return false;
  return true;
}

bool _isUnaired(MultimediaItem item, Map<String, String> data) {
  if (item.status == ShowStatus.upcoming) return true;
  final state = (data['awState'] ?? '').trim();
  return state == 'لم يتم بثه بعد';
}

bool _isTruthy(String? raw) {
  final value = (raw ?? '').trim().toLowerCase();
  return value == 'true' || value == '1' || value == 'yes';
}

int? _positiveInt(String? raw) {
  final value = _nonNegativeInt(raw);
  if (value == null || value <= 0) return null;
  return value;
}

int? _nonNegativeInt(String? raw) {
  final normalized = normalizeLocalizedDigits((raw ?? '').trim());
  if (normalized.isEmpty) return null;
  final match = RegExp(r'[0-9]+').firstMatch(normalized);
  if (match == null) return null;
  return int.tryParse(match.group(0)!);
}

String? _firstNonEmpty(Iterable<String?> values) {
  for (final raw in values) {
    final value = raw?.trim() ?? '';
    if (value.isNotEmpty) return value;
  }
  return null;
}
