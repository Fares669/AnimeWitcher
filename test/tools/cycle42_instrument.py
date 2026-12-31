"""Measure actual scoped C42 route, integer parser and async entry work."""
import sys
from pathlib import Path

mode = sys.argv[1]
assert mode in ('stock', 'candidate')
stock = mode == 'stock'

def once(s, old, new):
    assert s.count(old) == 1, (old, s.count(old))
    return s.replace(old, new, 1)

p = Path('lib/core/account/animewitcher_sync_ids.dart')
s = p.read_text()
s = once(s, 'class AnimeWitcherSyncIds {', '''int debugEpisodeRouteCalls = 0;
int debugEpisodeRouteSplits = 0;
int debugEpisodeRouteTails = 0;
int debugEpisodeRouteSplitEntries = 0;
int debugEpisodeRouteTailEntries = 0;
int debugEpisodeRouteDecodes = 0;

class AnimeWitcherSyncIds {''')
anchor = '  static String? episodeIdFromUrl(String rawUrl) {'
s = once(s, anchor, anchor + '\n    debugEpisodeRouteCalls++;')
start = s.index(anchor)
end = s.index('  static String mainUrl(', start)
piece = s[start:end]
piece = once(piece, '      final decoded = safeDecodeUriComponent(encoded).trim();', '      debugEpisodeRouteDecodes++;\n      final decoded = safeDecodeUriComponent(encoded).trim();')
if stock:
    piece = once(piece, "    final parts = rawUrl.trim().split('|');", "    final parts = rawUrl.trim().split('|');\n    debugEpisodeRouteSplits++;\n    debugEpisodeRouteSplitEntries += parts.length;")
    piece = once(piece, "    final encoded = parts.sublist(1).join('|').trim();", """    final tail = parts.sublist(1);
    debugEpisodeRouteTails++;
    debugEpisodeRouteTailEntries += tail.length;
    final encoded = tail.join('|').trim();""")
s = s[:start] + piece + s[end:]
p.write_text(s)
p = Path('test/core/account/animewitcher_watched_snapshot_reuse_test.dart')
s = p.read_text()
s = once(s, '    // EPISODE_ROUTE_SPLIT_TRACE_BEGIN', '''    // EPISODE_ROUTE_SPLIT_TRACE_BEGIN
    debugEpisodeRouteCalls = 0;
    debugEpisodeRouteSplits = 0;
    debugEpisodeRouteTails = 0;
    debugEpisodeRouteSplitEntries = 0;
    debugEpisodeRouteTailEntries = 0;
    debugEpisodeRouteDecodes = 0;''')
s = once(s, '    // EPISODE_ROUTE_SPLIT_TRACE_END', '''    // EPISODE_ROUTE_SPLIT_TRACE_END
    const stock = bool.fromEnvironment('EPISODE_ROUTE_SPLIT_STOCK');
    expect(debugEpisodeRouteCalls, 12000);
    expect(debugEpisodeRouteDecodes, 12000);
    expect(debugEpisodeRouteSplits, stock ? 12000 : 0);
    expect(debugEpisodeRouteTails, stock ? 12000 : 0);
    expect(debugEpisodeRouteSplitEntries, stock ? 30000 : 0);
    expect(debugEpisodeRouteTailEntries, stock ? 18000 : 0);
    debugPrint('EPISODE_ROUTE_SPLIT_WORK stock=$stock calls=$debugEpisodeRouteCalls decodes=$debugEpisodeRouteDecodes splits=$debugEpisodeRouteSplits tails=$debugEpisodeRouteTails splitEntries=$debugEpisodeRouteSplitEntries tailEntries=$debugEpisodeRouteTailEntries');''')
p.write_text(s)

p = Path('lib/core/extensions/providers/animewitcher_native_provider.dart')
s = p.read_text()
anchor = '  int _positiveInt(dynamic raw) {'
s = once(s, anchor, '''  int _debugPositiveIntFallbacks = 0;

  int get debugPositiveIntFallbacks => _debugPositiveIntFallbacks;

''' + anchor)
start = s.index(anchor); end = s.index('  // Cast metadata', start)
piece = once(s[start:end], "    final match = RegExp(r'\\d+')", "    _debugPositiveIntFallbacks++;\n    final match = RegExp(r'\\d+')")
p.write_text(s[:start]+piece+s[end:])
p = Path('test/core/extensions/providers/animewitcher_positive_int_work_test.dart')
s = p.read_text()
s = once(s, 'int? _fallbacks(AnimeWitcherNativeProvider provider) => null;', '''int? _fallbacks(AnimeWitcherNativeProvider provider) =>
    provider.debugPositiveIntFallbacks;''')
p.write_text(s)
p = Path('lib/features/news/presentation/news_list_screen.dart')
s = p.read_text()
s = once(s, '  void _onScroll() {\n', "  void _onScroll() {\n    debugPrint('NEWS_SCROLL_ASYNC_DISPATCH');\n")
s = once(s, '  Future<void> _loadMore({bool retry = false}) async {\n', "  Future<void> _loadMore({bool retry = false}) async {\n    debugPrint('NEWS_SCROLL_ASYNC_LOADER_ENTRY');\n")
p.write_text(s)
