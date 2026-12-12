import '../domain/entity/multimedia_item.dart';
import 'airing_time.dart';
import 'episode_label.dart';
import 'relative_time.dart';

/// Timing is opt-in so normal catalog cards keep their release year.
enum MultimediaCardTiming { catalog, latestEpisode, broadcast }

typedef CatalogCardAiring = ({DateTime? date, bool inCaption});

/// A timing surface replaces the ordinary year's slot, even without a date.
/// A card with an episode badge instead places the wait in the caption, so
/// the episode number isn't covered or rewritten.
CatalogCardAiring? multimediaCardAiring(
  MultimediaItem item,
  MultimediaCardTiming timing,
) {
  if (timing == MultimediaCardTiming.catalog) return null;
  final showsBadge = _hasLatestEpisodeBadge(item);
  final next = item.nextAiring;
  final episode =
      item.catalogEpisodeNumber ??
      episodeNumberFromGenericLabel(item.episodeBadge);
  final nextDate = next == null
      ? null
      : airingInstantFromUnixTime(next.unixTime);
  if (timing == MultimediaCardTiming.latestEpisode) {
    if (episode != 1 ||
        (item.contentType != MultimediaContentType.anime &&
            item.contentType != MultimediaContentType.series)) {
      return null;
    }
    // The publication date belongs to this card. A title's next episode can
    // only substitute if explicitly episode 1 and this row has no date.
    final date = item.status == ShowStatus.completed
        ? null
        : item.publishedAt ?? (next?.episode == 1 ? nextDate : null);
    return (
      date: date != null && date.year > 0 && date.year <= 9999 ? date : null,
      inCaption: showsBadge,
    );
  }

  // Broadcast's regular series posters refer to the next scheduled episode.
  // When a provider has put an episode badge on a row, require a match.
  final date =
      item.status != ShowStatus.completed &&
          (!showsBadge || (episode != null && episode == next?.episode))
      ? nextDate
      : null;
  return (date: date, inCaption: showsBadge);
}

/// Server catalog type as written (`مسلسل`, `فيلم`, `خاصة`, `اونا`, `اوفا`),
/// falling back to a label derived from [MultimediaItem.contentType].
String? catalogTypeLabel(MultimediaItem item) {
  final raw = item.catalogType?.trim() ?? '';
  if (raw.isNotEmpty) return raw;
  switch (item.contentType) {
    case MultimediaContentType.movie:
      return 'فيلم';
    case MultimediaContentType.series:
    case MultimediaContentType.anime:
      return 'مسلسل';
    case MultimediaContentType.manga:
      return 'مانجا';
    case MultimediaContentType.livestream:
      return 'بث مباشر';
    case MultimediaContentType.other:
      return null;
  }
}

bool _hasLatestEpisodeBadge(MultimediaItem item) {
  final badge = item.episodeBadge?.trim() ?? '';
  return badge.isNotEmpty;
}

/// Caption under a catalog poster: relative time for latest episodes,
/// otherwise the work type from the server.
String? multimediaCardSubtitle(MultimediaItem item) {
  if (_hasLatestEpisodeBadge(item)) {
    final time = formatArabicRelativeTime(item.publishedAt);
    return time.isEmpty ? null : time;
  }
  return catalogTypeLabel(item);
}

/// Year overlay is hidden on latest-episode posters.
int? multimediaCardYear(MultimediaItem item) {
  if (_hasLatestEpisodeBadge(item)) return null;
  final year = item.year;
  if (year == null || year <= 0) return null;
  return year;
}

String? dubbedPosterBadge(MultimediaItem item) {
  if (!item.isDubbed || _hasLatestEpisodeBadge(item)) return null;
  return 'مدبلج';
}

String? _relationPosterBadge(MultimediaItem item) {
  final explicit = item.relationLabel?.trim() ?? '';
  if (explicit.isNotEmpty) return explicit;

  final legacy = item.description?.trim() ?? '';
  const knownLegacyLabels = <String>{
    'previous',
    'next',
    'movie',
    'ova',
    'ona',
    'special',
    'side story',
    'spin-off',
    'alternative',
    'summary',
    'parent',
    'compilation',
    'adaptation',
    'related',
    'السابق',
    'التالي',
    'فيلم',
    'أوفا',
    'اوفا',
    'اونا',
    'خاصة',
    'قصة جانبية',
    'عمل مشتق',
    'نسخة بديلة',
    'ملخص',
    'العمل الأصلي',
    'تجميعة',
    'اقتباس مرتبط',
    'عمل مرتبط',
    'عمل مرتبط بالشخصيات',
    'موسم سابق',
    'موسم لاحق',
  };
  // Old catalog rows can put a full synopsis in description. Accepted
  // legacy labels have at most two spaces; case conversion preserves spaces.
  if (legacy.length > 24) {
    final leadingUnit = legacy.codeUnitAt(0);
    // Consider Arabic and Latin prose before normalizing a long synopsis.
    // Skip these extra scans for scripts that usually do not separate words
    // with an ASCII space; they retain the original lookup.
    if (leadingUnit <= 0x7f || (leadingUnit >= 0x600 && leadingUnit <= 0x6ff)) {
      final first = legacy.indexOf(' ');
      if (first >= 0) {
        final second = legacy.indexOf(' ', first + 1);
        if (second >= 0 && legacy.indexOf(' ', second + 1) >= 0) return null;
      }
    }
  }
  if (knownLegacyLabels.contains(legacy.toLowerCase())) return legacy;
  return null;
}

String? multimediaCardPosterBadge(
  MultimediaItem item, {
  bool showRelationBadge = false,
}) {
  if (showRelationBadge) {
    return _relationPosterBadge(item) ?? dubbedPosterBadge(item);
  }
  return dubbedPosterBadge(item);
}
