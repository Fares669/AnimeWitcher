/// The two Firestore numbers that 1.5.0 forwards unchanged to AW Player.
/// They carry neither a time unit nor a release identifier.
typedef AnimeWitcherEpisodeIntro = ({int start, int end});

AnimeWitcherEpisodeIntro? readAnimeWitcherIntro(Object? wireValue) {
  if (wireValue case {
    'mapValue': {'fields': final Map<Object?, Object?> fields},
  }) {
    // Read typed Firestore values directly. A stringValue is not a Number,
    // and a malformed numeric value must not silently become zero.
    int? endpoint(Object? field) {
      final num? n = switch (field) {
        {'integerValue': final String s} => int.tryParse(s),
        {'integerValue': final int i} => i,
        {'doubleValue': final num d} => d,
        _ => null,
      };
      return n != null && n.isFinite && n >= 0 ? n.toInt() : null;
    }

    final start = endpoint(fields['1_start']);
    final end = endpoint(fields['2_end']);
    if (start != null && end != null && end > start) {
      return (start: start, end: end);
    }
  }
  return null;
}
