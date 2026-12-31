"""Temporary real UTF-8 encoding work witness for native manga IDs."""
from pathlib import Path
import sys

mode = sys.argv[1]
assert mode in ('stock','candidate')


def exact(source, old, new):
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old,new,1)


p=Path('lib/core/account/animewitcher_sync_ids.dart')
s=p.read_text()
assert ('id.length > 500 && utf8.encode(id).length' in s) == (mode == 'candidate')
s=exact(s,'utf8.encode(id).length','c49MangaIdUtf8Length(id)')
s=exact(s,'class AnimeWitcherSyncIds {','''int c49MangaIdUtf8Calls = 0;
int c49MangaIdUtf8Bytes = 0;
int c49MangaIdUtf8Length(String id) {
  final bytes = utf8.encode(id);
  c49MangaIdUtf8Calls++;
  c49MangaIdUtf8Bytes += bytes.length;
  return bytes.length;
}

class AnimeWitcherSyncIds {''')
p.write_text(s)
p=Path('test/core/extensions/providers/animewitcher_manga_preview_readiness_test.dart')
s=p.read_text()
a="import 'package:animewitcher/core/account/account_providers.dart';"
s=exact(s,a,a+"\nimport 'package:animewitcher/core/account/animewitcher_sync_ids.dart';")
for phase,count in [('COLD',12),('WARM',1920),('OPEN',24)]:
    a=f"    debugPrintSynchronously('C49_MANGA_ID_UTF8_{phase}_BEGIN');"
    s=exact(s,a,a+'''
    c49MangaIdUtf8Calls = 0;
    c49MangaIdUtf8Bytes = 0;''')
    a=f"    debugPrintSynchronously('C49_MANGA_ID_UTF8_{phase}_END');"
    s=exact(s,a,a+f'''
    debugPrintSynchronously('C49_MANGA_ID_UTF8_WORK phase={phase.lower()} calls=$c49MangaIdUtf8Calls bytes=$c49MangaIdUtf8Bytes');
    expect(c49MangaIdUtf8Calls, const bool.fromEnvironment('C49_MANGA_ID_UTF8_STOCK') ? {count} : 0);
    expect(c49MangaIdUtf8Bytes, const bool.fromEnvironment('C49_MANGA_ID_UTF8_STOCK') ? {count*20} : 0);''')
p.write_text(s)
