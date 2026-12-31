"""Temporary real counters for actual Anime3rb pending journal hydration."""
from pathlib import Path
import sys

mode = sys.argv[1]
assert mode in ('stock', 'candidate')


def exact(source, old, new):
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new, 1)


p = Path('lib/core/storage/anime3rb_library_service.dart')
s = p.read_text()
a = s.index('class Anime3rbPendingMutation {')
b = s.index('class Anime3rbRemoteShelfSnapshot {', a)
body = s[a:b]
body = exact(body, 'Map<String, dynamic>.from(raw)', 'c48PendingCopy(raw)')
body = exact(body, 'Map<String, dynamic>.from(rawItem)', 'c48PendingCopy(rawItem)')
body = exact(body, 'return Anime3rbPendingMutation(', 'final result = Anime3rbPendingMutation(')
body = exact(body, '    );\n  }\n}', '    );\n    c48PendingHydrates++;\n    return result;\n  }\n}')
s = s[:a] + '''int c48PendingMaps = 0;
int c48PendingFields = 0;
int c48PendingHydrates = 0;
Map<String, dynamic> c48PendingCopy(Map<dynamic, dynamic> raw) {
  final copy = Map<String, dynamic>.from(raw);
  c48PendingMaps++;
  c48PendingFields += copy.length;
  return copy;
}

''' + body + s[b:]
p.write_text(s)

p = Path('test/core/storage/anime3rb_library_sync_test.dart')
s = p.read_text()
a = "    debugPrintSynchronously('ANIME3RB_PENDING_OWNED_TRACE_BEGIN');"
s = exact(s, a, a + '''
    c48PendingHydrates = 0;
    c48PendingMaps = 0;
    c48PendingFields = 0;''')
a = "    debugPrintSynchronously('ANIME3RB_PENDING_OWNED_TRACE_END');"
s = exact(s, a, a + '''
    const stock = bool.fromEnvironment('AW_PENDING_OWNED_STOCK');
    expect(c48PendingHydrates, 29160);
    expect(c48PendingMaps, stock ? 58320 : 0);
    expect(c48PendingFields, stock ? 1151700 : 0);
    debugPrintSynchronously('ANIME3RB_PENDING_OWNED_WORK hydrates=$c48PendingHydrates maps=$c48PendingMaps fields=$c48PendingFields');''')
p.write_text(s)
