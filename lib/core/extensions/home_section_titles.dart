/// Folds Arabic letters so provider titles can be matched despite differences
/// in hamza, taa marbuta, and diacritics.
String normalizeHomeSectionTitle(String title) {
  final lower = title.toLowerCase();
  StringBuffer? folded;
  var keptFrom = 0;
  var previousSpace = false;
  for (var index = 0; index < lower.length; index++) {
    final unit = lower.codeUnitAt(index);
    final diacritic = (unit >= 0x064b && unit <= 0x065f) || unit == 0x0670;
    final space = unit == 0x20;
    final replacement = switch (unit) {
      0x0622 || 0x0623 || 0x0625 => 0x0627, // Alef with hamza or madda.
      0x0629 => 0x0647, // Teh marbuta.
      _ => unit,
    };
    final remove = diacritic || (space && previousSpace);
    if (!diacritic) previousSpace = space;
    if (!remove && replacement == unit) continue;

    // Append intact runs only once instead of allocating an intermediate
    // string for each rule. Diacritics do not interrupt a run of spaces.
    final out = folded ??= StringBuffer();
    if (keptFrom < index) out.write(lower.substring(keptFrom, index));
    if (!remove) out.writeCharCode(replacement);
    keptFrom = index + 1;
  }
  if (folded == null) return lower.trim();
  if (keptFrom < lower.length) folded.write(lower.substring(keptFrom));
  return folded.toString().trim();
}

bool isLatestEpisodesSectionTitle(String title) =>
    isLatestEpisodesNormalizedTitle(normalizeHomeSectionTitle(title));

/// Matches a title already folded by [normalizeHomeSectionTitle].
bool isLatestEpisodesNormalizedTitle(String normalized) {
  return const [
    'احدث الحلقات',
    'اخر الحلقات',
    'الحلقات الجديده',
    'حلقات جديده',
    'new episodes',
    'latest episodes',
    'recent episodes',
  ].any(normalized.contains);
}
