import '../domain/entity/multimedia_item.dart';
import 'relative_time.dart';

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
  if (_hasLatestEpisodeBadge(item) || !item.isDubbed) return null;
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
