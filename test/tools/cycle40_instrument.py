"""Temporary paired instrumentation of actual storage and seed projection paths."""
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
s = replace_once(s, 'final class MangaReadingProgress {', '''int debugMangaIntParses = 0;
int debugMangaIntDirect = 0;
int debugMangaIntHydrates = 0;
int debugMangaIntLocalDecodes = 0;

final class MangaReadingProgress {''')
anchor = 'factory MangaReadingProgress.fromJson(Map<String, Object?> json) {'
s = replace_once(s, anchor, anchor + '\n    debugMangaIntHydrates++;')
if stock:
    s = replace_once(s, """    int readInt(String key) =>
        int.tryParse(json[key]?.toString() ?? '') ?? 0;""", """    int readInt(String key) {
      final raw = json[key];
      debugMangaIntParses++;
      return int.tryParse(raw?.toString() ?? '') ?? 0;
    }""")
else:
    s = replace_once(s, """      if (!kIsWeb && raw is int) return raw;
      return int.tryParse(raw?.toString() ?? '') ?? 0;""", """      if (!kIsWeb && raw is int) {
        debugMangaIntDirect++;
        return raw;
      }
      debugMangaIntParses++;
      return int.tryParse(raw?.toString() ?? '') ?? 0;""")
start = s.index('  MangaReadingProgress? _local(')
end = s.index('  /// Use the merged read flag', start)
s = s[:start] + replace_once(s[start:end], '      final decoded = _localDecoder.convert(raw);', '      debugMangaIntLocalDecodes++;\n      final decoded = _localDecoder.convert(raw);') + s[end:]
p.write_text(s)

p = Path('test/core/storage/manga_progress_integer_hydration_test.dart')
s = p.read_text()
s = replace_once(s, '    // MANGA_PROGRESS_INT_TRACE_BEGIN', '''    // MANGA_PROGRESS_INT_TRACE_BEGIN
    debugMangaIntParses = 0;
    debugMangaIntDirect = 0;
    debugMangaIntHydrates = 0;
    debugMangaIntLocalDecodes = 0;''')
s = replace_once(s, '    // MANGA_PROGRESS_INT_TRACE_END', '''    // MANGA_PROGRESS_INT_TRACE_END
    const stock = bool.fromEnvironment('MANGA_PROGRESS_INT_STOCK');
    expect(debugMangaIntHydrates, 1800);
    expect(debugMangaIntLocalDecodes, 1800);
    expect(debugMangaIntParses, stock ? 5400 : 0);
    expect(debugMangaIntDirect, stock ? 0 : 5400);
    debugPrint('MANGA_PROGRESS_INT_WORK stock=$stock hydrates=$debugMangaIntHydrates localDecodes=$debugMangaIntLocalDecodes parses=$debugMangaIntParses direct=$debugMangaIntDirect');''')
p.write_text(s)

p = Path('lib/core/extensions/providers/animewitcher_native_detail_seed.dart')
s = p.read_text()
s = replace_once(s, '  int _debugLegacyParentDecodes = 0;', '''  int _debugLegacyParentDecodes = 0;
  int _debugNonObjectParentNormalizations = 0;

  Map<String, dynamic> _debugReadProjectedParent(
    AnimeWitcherNativeProvider provider,
    dynamic raw,
  ) {
    if (raw is! Map && raw is! String) {
      _debugNonObjectParentNormalizations++;
    }
    return provider._readHitMap(raw);
  }''')
start = s.index('  Map<String, dynamic> _projectFields(')
end = s.index('      final child = descriptor.child!;', start)
piece = s[start:end]
assert piece.count('parent = provider._readHitMap(raw);') == 2
s = s[:start] + piece.replace('parent = provider._readHitMap(raw);', 'parent = _debugReadProjectedParent(provider, raw);') + s[end:]
p.write_text(s)

p = Path('lib/core/extensions/providers/animewitcher_native_provider.dart')
s = p.read_text()
s = replace_once(s, '      _detailsSeedCache._debugLegacyParentDecodes;', '''      _detailsSeedCache._debugLegacyParentDecodes;

  int get debugDetailSeedNonObjectParentNormalizations =>
      _detailsSeedCache._debugNonObjectParentNormalizations;''')
p.write_text(s)
p = Path('test/core/extensions/providers/animewitcher_detail_seed_nonobject_work_test.dart')
s = p.read_text()
s = replace_once(s, 'int? _emptyParentReads(AnimeWitcherNativeProvider provider) => null;', '''int? _emptyParentReads(AnimeWitcherNativeProvider provider) =>
    provider.debugDetailSeedNonObjectParentNormalizations;''')
p.write_text(s)
