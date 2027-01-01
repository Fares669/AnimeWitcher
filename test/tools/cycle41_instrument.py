"""Measure actual scoped C41 copy, composite and redundant grid probes in CI."""
import sys
from pathlib import Path

mode = sys.argv[1]
assert mode in ('stock', 'candidate')
stock = mode == 'stock'

def once(s, old, new):
    assert s.count(old) == 1, (old, s.count(old))
    return s.replace(old, new, 1)

p = Path('lib/core/account/animewitcher_watching_shelf_cache.dart')
s = p.read_text()
s = once(s, '/// The native Watching list', '''int debugWatchingColdCopies = 0;
int debugWatchingColdFields = 0;
int debugWatchingColdHydrates = 0;
int debugWatchingColdDecodes = 0;

Map<String, dynamic> debugWatchingColdCopy(Map<dynamic, dynamic> raw) {
  final copy = Map<String, dynamic>.from(raw);
  debugWatchingColdCopies++;
  debugWatchingColdFields += copy.length;
  return copy;
}

/// The native Watching list''')
s = once(s, '      final data = jsonDecode(raw) as Map<String, dynamic>;', '      debugWatchingColdDecodes++;\n      final data = jsonDecode(raw) as Map<String, dynamic>;')
if stock:
    s = once(s, '          final item = MultimediaItem.fromJson(Map<String, dynamic>.from(row as Map));', '''          final itemJson = debugWatchingColdCopy(row as Map);
          debugWatchingColdHydrates++;
          final item = MultimediaItem.fromJson(itemJson);''')
else:
    s = once(s, '              : Map<String, dynamic>.from(row as Map);', '              : debugWatchingColdCopy(row as Map);')
    s = once(s, '          final item = MultimediaItem.fromJson(itemJson);', '          debugWatchingColdHydrates++;\n          final item = MultimediaItem.fromJson(itemJson);')
p.write_text(s)
p = Path('test/core/account/animewitcher_watching_shelf_cache_test.dart')
s = p.read_text()
s = once(s, '    // WATCHING_COLD_ROWS_TRACE_BEGIN', '''    // WATCHING_COLD_ROWS_TRACE_BEGIN
    debugWatchingColdCopies = 0;
    debugWatchingColdFields = 0;
    debugWatchingColdHydrates = 0;
    debugWatchingColdDecodes = 0;''')
s = once(s, '    // WATCHING_COLD_ROWS_TRACE_END', '''    // WATCHING_COLD_ROWS_TRACE_END
    const stock = bool.fromEnvironment('WATCHING_COLD_ROWS_STOCK');
    expect(debugWatchingColdDecodes, 1);
    expect(debugWatchingColdHydrates, count);
    expect(debugWatchingColdCopies, stock ? count : 0);
    expect(debugWatchingColdFields, stock ? fields : 0);
    debugPrint('WATCHING_COLD_ROWS_WORK stock=$stock decodes=$debugWatchingColdDecodes hydrates=$debugWatchingColdHydrates copies=$debugWatchingColdCopies fields=$debugWatchingColdFields');''')
p.write_text(s)

p = Path('lib/core/extensions/providers/animewitcher_native_provider.dart')
s = p.read_text()
anchor = '  dynamic _firestoreValue(dynamic raw) {'
s = once(s, anchor, '''  int _debugCompositeEmptyReads = 0;

  int get debugCompositeEmptyReads => _debugCompositeEmptyReads;

  Map<String, dynamic> _debugReadComposite(dynamic raw) {
    if (raw is! Map && raw is! String) _debugCompositeEmptyReads++;
    return _readHitMap(raw);
  }

''' + anchor)
start = s.index(anchor)
end = s.index('  Map<String, dynamic> _firestoreFields', start)
piece = s[start:end]
for expr in ("value['arrayValue']", "value['mapValue']") if stock else ("rawArray", "rawMap"):
    piece = once(piece, f'_readHitMap({expr})', f'_debugReadComposite({expr})')
s = s[:start] + piece + s[end:]
p.write_text(s)
p = Path('test/core/extensions/providers/animewitcher_firestore_composite_work_test.dart')
s = p.read_text()
s = once(s, 'int? _emptyReads(AnimeWitcherNativeProvider provider) => null;', '''int? _emptyReads(AnimeWitcherNativeProvider provider) =>
    provider.debugCompositeEmptyReads;''')
p.write_text(s)
p = Path('lib/features/manga/presentation/manga_home_screen.dart')
s = p.read_text()
s = once(s, '                        final layout = delegate.getLayout(constraints);', "                        debugPrint('MANGA_HOME_GRID_LAYOUT_PROBE');\n                        final layout = delegate.getLayout(constraints);")
p.write_text(s)
