import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/home_section_titles.dart';

bool isLatestAddedSectionTitle(String title) =>
    _isLatestAddedNormalized(normalizeHomeSectionTitle(title));

bool _isLatestAddedNormalized(String normalized) {
  return normalized.contains('اخر الاعمال المضافه') ||
      normalized.contains('الاعمال المضافه حديثا') ||
      normalized.contains('latest additions') ||
      normalized.contains('recently added');
}

bool isMostWatchedAnimationSectionTitle(String title) =>
    _isMostWatchedAnimationNormalized(normalizeHomeSectionTitle(title));

bool _isMostWatchedAnimationNormalized(String normalized) {
  final isAnimation =
      normalized.contains('انميشن') ||
      normalized.contains('انيميشن') ||
      normalized.contains('animation');
  final isMostWatched =
      normalized.contains('الاكثر مشاهده') ||
      normalized.contains('most watched') ||
      normalized.contains('most viewed');
  return isAnimation && isMostWatched;
}

/// Catalog row titled **فصول جديدة** / New Chapters.
///
/// Distinct from **الحلقات الجديدة** (new anime episodes), which must stay
/// on home. Matching requires a chapters word plus a "new/latest" word.
bool isNewChaptersHomeSectionTitle(String title) =>
    _isNewChaptersHomeNormalized(normalizeHomeSectionTitle(title));

bool _isNewChaptersHomeNormalized(String normalized) {
  final hasChapters =
      normalized.contains('فصول') ||
      normalized.contains('فصل') ||
      normalized.contains('chapter');
  if (!hasChapters) return false;
  return normalized.contains('جديد') ||
      normalized.contains('احدث') ||
      normalized.contains('new') ||
      normalized.contains('latest') ||
      normalized.contains('recent');
}

/// Rails that home should not show as a horizontal row.
///
/// `Trending` is the hero carousel. New Chapters is a broken catalog rail.
bool isHiddenHomeRailTitle(String title) {
  return title == 'Trending' || isNewChaptersHomeSectionTitle(title);
}

/// The flags used to lay out visible Home sections. One display label can
/// match multiple rules, all of which use the same normalized text.
({bool hidden, bool latestAdded, bool latestEpisodes, bool mostWatched})
classifyHomeRailTitle(
  String title, {
  required bool checkLatestEpisodes,
  required bool checkMostWatched,
}) {
  if (title == 'Trending') {
    return (
      hidden: true,
      latestAdded: false,
      latestEpisodes: false,
      mostWatched: false,
    );
  }
  final normalized = normalizeHomeSectionTitle(title);
  if (_isNewChaptersHomeNormalized(normalized)) {
    return (
      hidden: true,
      latestAdded: false,
      latestEpisodes: false,
      mostWatched: false,
    );
  }
  return (
    hidden: false,
    latestAdded: _isLatestAddedNormalized(normalized),
    latestEpisodes:
        checkLatestEpisodes && isLatestEpisodesNormalizedTitle(normalized),
    mostWatched:
        checkMostWatched && _isMostWatchedAnimationNormalized(normalized),
  );
}

Iterable<MapEntry<String, List<MultimediaItem>>> visibleHomeRailEntries(
  Map<String, List<MultimediaItem>> data,
) {
  return data.entries.where((entry) => !isHiddenHomeRailTitle(entry.key));
}

/// Movies for the home hero. Hidden rails are never promoted into this slot
/// when the catalog omits a `Trending` key.
List<MultimediaItem>? homeHeroMovies(Map<String, List<MultimediaItem>> data) {
  if (data.containsKey('Trending')) return data['Trending'];
  for (final entry in data.entries) {
    if (isHiddenHomeRailTitle(entry.key)) continue;
    return entry.value;
  }
  return null;
}
