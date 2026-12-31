"""Temporary paired instrumentation of the actual discarded unwatch copy."""
import sys
from pathlib import Path

mode = sys.argv[1]
assert mode in ('stock', 'candidate')


def replace_once(s, old, new):
    assert s.count(old) == 1, (old, s.count(old))
    return s.replace(old, new, 1)


p = Path('lib/core/account/animewitcher_account_service.dart')
s = p.read_text()
s = replace_once(s, 'class AnimeWitcherAccountService {', '''int c45InitialCopies = 0;
int c45CopiedIds = 0;

Set<String> c45InitialCopy(Set<String> ids) {
  final copy = Set<String>.from(ids);
  c45InitialCopies++;
  c45CopiedIds += copy.length;
  return copy;
}

class AnimeWitcherAccountService {''')
s = replace_once(s, 'Set<String>.from(await watchedEpisodeIds(mainUrl))', 'c45InitialCopy(await watchedEpisodeIds(mainUrl))')
p.write_text(s)

p = Path('test/core/account/animewitcher_watched_snapshot_reuse_test.dart')
s = p.read_text()
s = replace_once(s, '    // UNWATCH_DISCARDED_COPY_TRACE_BEGIN', '''    // UNWATCH_DISCARDED_COPY_TRACE_BEGIN
    c45InitialCopies = 0;
    c45CopiedIds = 0;''')
s = replace_once(s, '    // UNWATCH_DISCARDED_COPY_TRACE_END', '''    // UNWATCH_DISCARDED_COPY_TRACE_END
    const stock = bool.fromEnvironment('UNWATCH_DISCARDED_COPY_STOCK');
    expect(c45InitialCopies, stock ? 100 : 0);
    expect(c45CopiedIds, stock ? 105050 : 0);
    debugPrint('UNWATCH_DISCARDED_COPY_TRACE copies=$c45InitialCopies ids=$c45CopiedIds');''')
p.write_text(s)
