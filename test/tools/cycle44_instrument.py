"""Inject temporary counters into the actual paired C44 storage/heading paths."""
import sys
from pathlib import Path

mode = sys.argv[1]
assert mode in ('stock', 'candidate')
stock = mode == 'stock'


def replace_once(s, old, new):
    assert s.count(old) == 1, (old, s.count(old))
    return s.replace(old, new, 1)


p = Path('lib/core/storage/manga_reading_repository.dart')
s = p.read_text()
s = replace_once(s, 'final class MangaReadingProgress {', '''int c44MangaDecodes = 0;
int c44MangaCopies = 0;
int c44MangaCopiedFields = 0;

Map<String, Object?> c44CopyMangaRow(Map<dynamic, dynamic> row) {
  final copy = Map<String, Object?>.from(row);
  c44MangaCopies++;
  c44MangaCopiedFields += copy.length;
  return copy;
}

final class MangaReadingProgress {''')
start = s.index('  MangaReadingProgress? _local(')
end = s.index('  /// Use the merged read flag', start)
piece = s[start:end]
piece = replace_once(piece, '      if (decoded is! Map) return null;', '      if (decoded is! Map) return null;\n      c44MangaDecodes++;')
piece = replace_once(piece, 'Map<String, Object?>.from(decoded)', 'c44CopyMangaRow(decoded)')
s = s[:start] + piece + s[end:]
p.write_text(s)

p = Path('test/core/storage/manga_progress_integer_hydration_test.dart')
s = p.read_text()
s = replace_once(s, '    // MANGA_PROGRESS_INT_TRACE_BEGIN', '''    // MANGA_PROGRESS_INT_TRACE_BEGIN
    c44MangaDecodes = 0;
    c44MangaCopies = 0;
    c44MangaCopiedFields = 0;''')
s = replace_once(s, '    // MANGA_PROGRESS_INT_TRACE_END', '''    // MANGA_PROGRESS_INT_TRACE_END
    const stock = bool.fromEnvironment('MANGA_PROGRESS_OWNED_MAP_STOCK');
    expect(c44MangaDecodes, 1800);
    expect(c44MangaCopies, stock ? 1800 : 0);
    expect(c44MangaCopiedFields, stock ? 12600 : 0);
    debugPrint('MANGA_PROGRESS_OWNED_MAP_TRACE decodes=$c44MangaDecodes copies=$c44MangaCopies fields=$c44MangaCopiedFields');''')
p.write_text(s)

p = Path('lib/core/extensions/providers/anime3rb_provider.dart')
s = p.read_text()
s = replace_once(s, '  int _debugSummaryCardQueries = 0;', '''  static int _debugPairHeadingQueries = 0;
  static int _debugPairHeadingReads = 0;
  static int _debugPairAncestorQueries = 0;

  int get debugPairHeadingQueries => _debugPairHeadingQueries;
  int get debugPairHeadingReads => _debugPairHeadingReads;
  int get debugPairAncestorQueries => _debugPairAncestorQueries;

  int _debugSummaryCardQueries = 0;''')
start = s.index('  static Element? _findSectionByHeading(' if stock else
                '  static (Element?, Element?) _findSectionsByHeadings(')
end = s.index('  static List<MultimediaItem> _parseVideoCards(', start)
piece = s[start:end]
piece = replace_once(piece, "    for (final heading in doc.querySelectorAll('h2, h3')) {",
    "    _debugPairHeadingQueries++;\n    for (final heading in doc.querySelectorAll('h2, h3')) {")
piece = replace_once(piece, "      final txt = _text(heading) ?? '';",
    "      _debugPairHeadingReads++;\n      final txt = _text(heading) ?? '';")
piece = replace_once(piece, "        if (cur.querySelector('.video-card, .title-card') != null) {",
    "        _debugPairAncestorQueries++;\n        if (cur.querySelector('.video-card, .title-card') != null) {")
p.write_text(s[:start] + piece + s[end:])

p = Path('test/core/extensions/providers/anime3rb_heading_pair_work_test.dart')
s = p.read_text()
s = replace_once(s, """({int queries, int reads, int probes})? _counts(Anime3rbProvider provider) =>
    null;""", """({int queries, int reads, int probes})? _counts(Anime3rbProvider provider) => (
  queries: provider.debugPairHeadingQueries,
  reads: provider.debugPairHeadingReads,
  probes: provider.debugPairAncestorQueries,
);""")
p.write_text(s)
