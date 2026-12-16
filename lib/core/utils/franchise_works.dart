import '../account/animewitcher_comment_models.dart'
    show animeWitcherNativeProviderId;
import '../account/animewitcher_sync_ids.dart';
import '../domain/entity/multimedia_item.dart';

const franchiseStartDateKey = 'franchiseStartDate';

typedef FranchiseWorkId = (String provider, String route);

String franchiseProviderId(String? raw) {
  final id = raw?.trim() ?? '';
  return switch (id.toLowerCase()) {
    'animewitcher' ||
    'anime witcher' ||
    animeWitcherNativeProviderId => animeWitcherNativeProviderId,
    _ => id,
  };
}

/// The same native Firestore document can arrive through www or an old
/// aw_data URL. A different catalogue must not borrow that identity.
FranchiseWorkId? franchiseWorkId(
  MultimediaItem item, {
  String? fallbackProvider,
}) {
  final explicit = franchiseProviderId(item.provider);
  final provider = explicit.isEmpty
      ? franchiseProviderId(fallbackProvider)
      : explicit;
  final url = item.url.trim();
  if (url.isEmpty) return null;
  if (provider == animeWitcherNativeProviderId) {
    final id = AnimeWitcherSyncIds.animeIdFromUrl(url);
    if (id != null) return (provider, id);
  }
  return (provider, url);
}

final _airDatePattern = RegExp(r'^(\d{4})-(\d{2})-(\d{2})(?:$|[T ])');

/// Use known calendar dates only. A partial or invalid date does not get a
/// synthetic January first and compares after the dated works.
DateTime? franchiseAirDate(String? value) {
  final match = _airDatePattern.firstMatch(value?.trim() ?? '');
  if (match == null) return null;
  final year = int.parse(match[1]!);
  final month = int.parse(match[2]!);
  final day = int.parse(match[3]!);
  final date = DateTime.utc(year, month, day);
  return year > 0 && date.year == year && date.month == month && date.day == day
      ? date
      : null;
}

DateTime? _dateOf(MultimediaItem item) =>
    franchiseAirDate(item.syncData?[franchiseStartDateKey]) ??
    franchiseAirDate(item.syncData?['awStartDate']);

/// One row per navigable catalogue work, not per title or external MAL ID.
/// A route is kept exactly as supplied for subsequent navigation.
List<MultimediaItem> orderFranchiseWorks(
  Iterable<MultimediaItem> items, {
  String? fallbackProvider,
}) {
  final rows = <FranchiseWorkId, (MultimediaItem, DateTime?)>{};
  for (final item in items) {
    final id = franchiseWorkId(item, fallbackProvider: fallbackProvider);
    if (id == null || item.title.trim().isEmpty) continue;
    final date = _dateOf(item);
    final previous = rows[id];
    if (previous != null && (previous.$2 != null || date == null)) continue;
    rows[id] = (item, date);
  }
  final ordered = rows.entries.toList()
    ..sort((a, b) {
      final aDate = a.value.$2;
      final bDate = b.value.$2;
      if (aDate != null && bDate != null) {
        final byDate = aDate.compareTo(bDate);
        if (byDate != 0) return byDate;
      } else if (aDate != null) {
        return -1;
      } else if (bDate != null) {
        return 1;
      }
      final byProvider = a.key.$1.compareTo(b.key.$1);
      return byProvider == 0 ? a.key.$2.compareTo(b.key.$2) : byProvider;
    });
  return List.unmodifiable([for (final row in ordered) row.value.$1]);
}
