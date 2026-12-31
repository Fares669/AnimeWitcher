"""Temporary actual paired storage parent and native seed mapping counters."""
import sys
from pathlib import Path

mode = sys.argv[1]
assert mode in ('stock', 'candidate')


def replace_once(s, old, new):
    assert s.count(old) == 1, (old, s.count(old))
    return s.replace(old, new, 1)


p = Path('lib/core/storage/episode_watch_repository.dart')
s = p.read_text()
a = 'class EpisodeWatchRepository {'
s = replace_once(s, a, 'int c46CanonicalParents = 0;\n\n' + a)
a = '  String _canonicalMainUrl(String mainUrl) {'
s = replace_once(s, a, a + '\n    c46CanonicalParents++;')
p.write_text(s)

p = Path('test/core/storage/episode_watch_persistence_projection_test.dart')
s = p.read_text()
s = replace_once(s, '    // WATCH_RECONCILE_PARENT_TRACE_BEGIN', '''    // WATCH_RECONCILE_PARENT_TRACE_BEGIN
    c46CanonicalParents = 0;''')
s = replace_once(s, '    // WATCH_RECONCILE_PARENT_TRACE_END', '''    // WATCH_RECONCILE_PARENT_TRACE_END
    const stock = bool.fromEnvironment('WATCH_RECONCILE_PARENT_STOCK');
    expect(c46CanonicalParents, stock ? 1101 : 1);
    debugPrint('WATCH_RECONCILE_PARENT_TRACE canonicalizations=$c46CanonicalParents');''')
s = replace_once(s, '    // WATCH_RECONCILE_GETTER_ORDER_TRACE_BEGIN', '''    // WATCH_RECONCILE_GETTER_ORDER_TRACE_BEGIN
    c46CanonicalParents = 0;''')
s = replace_once(s, '    // WATCH_RECONCILE_GETTER_ORDER_TRACE_END', '''    // WATCH_RECONCILE_GETTER_ORDER_TRACE_END
    expect(c46CanonicalParents, 0);
    debugPrint('WATCH_RECONCILE_GETTER_ORDER_TRACE canonicalizations=$c46CanonicalParents');''')
p.write_text(s)

p = Path('lib/core/extensions/providers/animewitcher_native_provider.dart')
s = p.read_text()
a = '  final _detailsSeedCache = _NativeDetailsSeedCache();'
s = replace_once(s, a, a + '\n\n  int debugC46ReadinessMappedModels = 0;\n  int debugC46ReadinessCopiedModels = 0;')
a = "    putSync('awType', source['type']);\n    return MultimediaItem("
s = replace_once(s, a, "    putSync('awType', source['type']);\n    debugC46ReadinessMappedModels++;\n    return MultimediaItem(")
p.write_text(s)

p = Path('lib/core/extensions/providers/animewitcher_native_detail_seed.dart')
s = p.read_text()
a = "    return item.copyWith(\n      title: title.isEmpty ? null : title,"
s = replace_once(s, a, "    provider.debugC46ReadinessCopiedModels++;\n"+a)
p.write_text(s)
