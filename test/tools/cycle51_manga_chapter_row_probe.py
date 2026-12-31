#!/usr/bin/env python3
"""Observe attempted actual chapter summary snapshots; restore production source."""
import argparse
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/core/extensions/providers/animewitcher_native_provider.dart'
TESTS = [
    ROOT / 'test/core/extensions/providers/animewitcher_manga_chapter_prefix_work_test.dart',
    ROOT / 'test/core/extensions/providers/animewitcher_manga_chapter_row_projection_test.dart',
]

def exact(s, old, new):
    assert s.count(old) == 1, old
    return s.replace(old, new)

def instrument(s, stock):
    s = exact(s, '  int _debugMapNormalizations = 0;',
              '  int debugMangaChapterSummaryCopies = 0;\n  int _debugMapNormalizations = 0;')
    if stock:
        start = s.index('  Future<List<MangaChapter>> _loadFirestoreMangaSummaryChapters(')
        end = s.index('  Future<List<MangaChapter>> _loadFirestoreMangaChapters(', start)
        anchor = '      final chapter = _mangaChapterFromFields('
    else:
        start = s.index('  Map<String, dynamic> _readMangaChapterSummaryFields(')
        end = s.index('  MangaChapter? _mangaChapterFromFields(', start)
        anchor = '    return Map<String, dynamic>.from(raw);'
    part = s[start:end]
    part = exact(part, anchor, ('      ' if stock else '    ') + 'debugMangaChapterSummaryCopies++;\n' + anchor)
    return s[:start] + part + s[end:]

def instrument_test(s):
    return exact(s, 'int? _summaryCopies(AnimeWitcherNativeProvider provider) => null;',
                 'int? _summaryCopies(AnimeWitcherNativeProvider provider) => provider.debugMangaChapterSummaryCopies;')

def main():
    p = argparse.ArgumentParser()
    p.add_argument('--stock', action='store_true')
    a = p.parse_args()
    original = SOURCE.read_text()
    fixtures = {t: t.read_text() for t in TESTS}
    try:
        SOURCE.write_text(instrument(original, a.stock))
        for t, s in fixtures.items():
            t.write_text(instrument_test(s))
        flags = ['--dart-define=AW_MANGA_CHAPTER_ROW_COPY_STOCK=true'] if a.stock else []
        result = subprocess.run(['flutter','test','--no-pub','--dart-define=ANIMEWITCHER_FIREBASE_API_KEY=test-api-key',
            *flags, *[str(t.relative_to(ROOT)) for t in TESTS], '--reporter','expanded'],
            cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        SOURCE.write_text(original)
        for t,s in fixtures.items():
            t.write_text(s)
    print(result.stdout,end='')
    print(result.stderr,end='')
    result.check_returncode()
    rows = re.findall(r'^MANGA_CHAPTER_ROW_WORK stock=(true|false) phase=(\w+) maps=(\d+) summary_copies=(\d+)$',result.stdout,re.M)
    assert len(rows)==4, rows
    counts = {phase:(int(maps),int(copies)) for _,phase,maps,copies in rows}
    assert all((stock=='true') == a.stock for stock, *_ in rows)
    assert counts == {
        'summary': (1,1008 if a.stock else 0),
        'summary_warm':(1,1008 if a.stock else 0),
        'collection':(2017 if a.stock else 1,3 if a.stock else 0),
        'collection_warm':(2017 if a.stock else 1,3 if a.stock else 0),
    }, counts
if __name__ == '__main__':
    main()
