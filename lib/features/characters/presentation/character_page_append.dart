/// Add the first unseen payloads in the page's original order. For a long
/// catalogue, index the incoming page rather than every previously seen row.
void appendCharacterPage<T>(
  List<T> retained,
  List<T> incoming,
  String Function(T) keyOf,
) {
  if (incoming.isEmpty) return;
  if (retained.length <= incoming.length * 2) {
    final seen = retained.map(keyOf).toSet();
    for (final row in incoming) {
      if (seen.add(keyOf(row))) retained.add(row);
    }
    return;
  }
  final remaining = <String, T>{};
  for (final row in incoming) {
    remaining.putIfAbsent(keyOf(row), () => row);
  }
  for (final row in retained) {
    remaining.remove(keyOf(row));
    if (remaining.isEmpty) return;
  }
  retained.addAll(remaining.values);
}
