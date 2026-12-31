#!/usr/bin/env python3
"""Count actual default sort List.of copies, never sorted or small branches."""
from pathlib import Path
import argparse, subprocess
ROOT=Path(__file__).resolve().parents[2]
SOURCE=ROOT/'lib/core/extensions/providers/animewitcher_native_provider.dart'
TEST=ROOT/'test/core/extensions/providers/animewitcher_manga_default_sort_copy_test.dart'
def exact(s,a,b):
    assert s.count(a)==1,(a,s.count(a))
    return s.replace(a,b)
def instrument(s,stock):
    a='  static List<Map<String, Object?>> sortMangaHits('
    s=exact(s,a,'''  static int debugMangaDefaultSortCopies = 0;
  static int debugMangaDefaultSortCopiedSlots = 0;

  static List<Map<String, Object?>> _copyDefaultSortForProbe(
    List<Map<String, Object?>> hits,
  ) {
    final copy = List<Map<String, Object?>>.of(hits);
    debugMangaDefaultSortCopies++;
    debugMangaDefaultSortCopiedSlots += copy.length;
    return copy;
  }

'''+a)
    if stock:
        a='      default:\n        return List<Map<String, Object?>>.of(hits);'
        return exact(s,a,'      default:\n        return _copyDefaultSortForProbe(hits);')
    return exact(s,'return reuseUnsortedInput ? hits : List<Map<String, Object?>>.of(hits);','return reuseUnsortedInput ? hits : _copyDefaultSortForProbe(hits);')
def instrument_test(s):
    return exact(s,'List<int>? _copies() => null;','''List<int>? _copies() => [
  AnimeWitcherNativeProvider.debugMangaDefaultSortCopies,
  AnimeWitcherNativeProvider.debugMangaDefaultSortCopiedSlots,
];''')
def main():
    p=argparse.ArgumentParser();p.add_argument('--stock',action='store_true');a=p.parse_args();orig,fixture=SOURCE.read_text(),TEST.read_text()
    try:
        SOURCE.write_text(instrument(orig,a.stock));TEST.write_text(instrument_test(fixture))
        flags=['--dart-define=AW_MANGA_DEFAULT_SORT_COPY_STOCK=true'] if a.stock else []
        result=subprocess.run(['flutter','test','--no-pub',*flags,str(TEST.relative_to(ROOT)),'--reporter','expanded'],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        SOURCE.write_text(orig);TEST.write_text(fixture)
    print(result.stdout,end='');print(result.stderr,end='');result.check_returncode()
    assert 'MANGA_DEFAULT_SORT_COUNT' in result.stdout and 'MANGA_DEFAULT_SORT_RESULT' in result.stdout
if __name__=='__main__':main()
