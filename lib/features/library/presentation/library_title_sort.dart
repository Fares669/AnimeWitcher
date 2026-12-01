/// Orders library rows by their case-insensitive title. Compute one key per
/// row, rather than normalizing two titles for each sort comparison.
List<T> sortLibraryRowsByTitle<T>(List<T> rows, String Function(T) titleOf) {
  final keyed = [
    for (final row in rows) (row: row, key: titleOf(row).toLowerCase()),
  ]..sort((a, b) => a.key.compareTo(b.key));
  return [for (final entry in keyed) entry.row];
}
