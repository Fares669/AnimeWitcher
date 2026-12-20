import '../domain/entity/multimedia_item.dart';

final _decimalId = RegExp(r'^\d{1,10}$');

/// Read IDs only from the actual current-work native catalogue response,
/// never from playback metadata, route hints, or arbitrary page links.
NativeAnimeCatalogueIds? verifyNativeAnimeCatalogueIds(
  Map<String, dynamic> document,
  Map<String, dynamic> details,
) {
  ({int? id, bool ambiguous}) namespace(List<String> aliases) {
    final ids = <int>{};
    var malformed = false;
    for (final fields in [document, details]) {
      for (final alias in aliases) {
        final raw = fields[alias];
        if (raw == null || raw == 0) continue;
        final text = raw is String ? raw.trim() : null;
        if (text == '' || text == '0') continue;
        final id = switch (raw) {
          final int value => value,
          String() when _decimalId.hasMatch(text!) => int.tryParse(text),
          _ => null,
        };
        if (id == null || id <= 0 || id > 2147483647) {
          malformed = true;
        } else {
          ids.add(id);
        }
      }
    }
    final ambiguous = malformed || ids.length > 1;
    return (
      id: !ambiguous && ids.length == 1 ? ids.single : null,
      ambiguous: ambiguous,
    );
  }

  final aniList = namespace(const [
    'aniList_id',
    'anilist_id',
    'aniListId',
    'anilistId',
  ]);
  final mal = namespace(const ['mal_id', 'malId', 'malID']);
  if (aniList.id == null && mal.id == null) return null;
  return (
    aniListId: aniList.id,
    malId: mal.id,
    hasAmbiguousIds: aniList.ambiguous || mal.ambiguous,
  );
}
