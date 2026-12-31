#!/usr/bin/env python3
"""Measure actual raw facet normalization calls; preserve all row coercion."""
from pathlib import Path
import argparse, subprocess
ROOT=Path(__file__).resolve().parents[2]
SOURCE=ROOT/'lib/core/extensions/providers/animewitcher_native_provider.dart'
TEST=ROOT/'test/core/extensions/providers/animewitcher_manga_facet_projection_test.dart'
def exact(s,a,b):
    assert s.count(a)==1,(a,s.count(a))
    return s.replace(a,b)
def instrument(s,stock):
    a='  static int get debugMangaGenreNormalizations =>\n      _MangaCatalogFilter._debugGenreNormalizations;'
    s=exact(s,a,a+'\n\n  static int get debugMangaFacetNormalizations =>\n      _MangaCatalogFilter._debugFacetNormalizations;')
    i=s.index('class _MangaCatalogFilter {')
    part=s[i:]
    a='  static bool _accepts(Set<String> wanted, Object? value)' if stock else '  static const _maxFacetMemoEntries = 128;'
    part=exact(part,a,'''  static int _debugFacetNormalizations = 0;

  static String _normalizeFacetForProbe(String label) {
    _debugFacetNormalizations++;
    return _looseArabic(label);
  }

'''+a)
    if stock:
        a="_looseArabic('${value ?? ''}')"
        part=exact(part,a,"_normalizeFacetForProbe('${value ?? ''}')")
    else:
        a='    final normalized = _looseArabic(label);'
        part=exact(part,a,'    final normalized = _normalizeFacetForProbe(label);')
    return s[:i]+part
def instrument_test(s):
    return exact(s,'int? _normalizations() => null;','int? _normalizations() => AnimeWitcherNativeProvider.debugMangaFacetNormalizations;')
def main():
    p=argparse.ArgumentParser();p.add_argument('--stock',action='store_true');a=p.parse_args()
    orig,fixture=SOURCE.read_text(),TEST.read_text()
    try:
        SOURCE.write_text(instrument(orig,a.stock));TEST.write_text(instrument_test(fixture))
        flags=['--dart-define=AW_MANGA_FACET_PROJECTION_STOCK=true'] if a.stock else []
        result=subprocess.run(['flutter','test','--no-pub',*flags,str(TEST.relative_to(ROOT)),'--reporter','expanded'],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        SOURCE.write_text(orig);TEST.write_text(fixture)
    print(result.stdout,end='');print(result.stderr,end='');result.check_returncode()
    assert 'MANGA_FACET_COUNT' in result.stdout and 'MANGA_FACET_RESULT' in result.stdout
if __name__=='__main__':main()
