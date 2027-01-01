#!/usr/bin/env python3
"""Measure actual intermediate and final archive sort work."""
import argparse
import subprocess
from pathlib import Path

ROOT=Path(__file__).resolve().parents[2]
DIR=ROOT/"lib/core/extensions/providers"
TEST=ROOT/"test/core/extensions/providers"
MAP=DIR/"animewitcher_manga_mapping.dart"
PROVIDER=DIR/"animewitcher_native_provider.dart"
RAW=TEST/"animewitcher_manga_archive_sort_work_test.dart"
C55=TEST/"animewitcher_manga_archive_next_work_test.dart"
C27=TEST/"animewitcher_manga_archive_parse_work_test.dart"
ADJ=tuple(TEST/p for p in ("animewitcher_manga_chapter_selection_work_test.dart","animewitcher_manga_mapping_test.dart"))
PAGE="int _debugArchivePageSorts = 0;\nint _debugArchivePageRows = 0;\nint _debugArchivePageComparisons = 0;\n\n({int sorts, int rows, int comparisons}) get debugMangaArchivePageSortWork => (\n  sorts: _debugArchivePageSorts,\n  rows: _debugArchivePageRows,\n  comparisons: _debugArchivePageComparisons,\n);\n"
STOCK="  _debugArchivePageSorts++;\n  _debugArchivePageRows += chapters.length;\n  chapters.sort((a, b) {\n    _debugArchivePageComparisons++;\n    return (b.number ?? -1).compareTo(a.number ?? -1);\n  });"
CANDIDATE="  if (sortDescending) {\n    _debugArchivePageSorts++;\n    _debugArchivePageRows += chapters.length;\n    chapters.sort((a, b) {\n      _debugArchivePageComparisons++;\n      return (b.number ?? -1).compareTo(a.number ?? -1);\n    });\n  }"
FINAL="  int _debugArchiveFinalSorts = 0;\n  int _debugArchiveFinalRows = 0;\n  int _debugArchiveFinalComparisons = 0;\n\n  @visibleForTesting\n  ({int sorts, int rows, int comparisons}) get debugMangaArchiveFinalSortWork => (\n    sorts: _debugArchiveFinalSorts,\n    rows: _debugArchiveFinalRows,\n    comparisons: _debugArchiveFinalComparisons,\n  );\n"
OLD_FINAL="        final chapters = chaptersByKey.values.toList()\n          ..sort((a, b) => (b.number ?? -1).compareTo(a.number ?? -1));"
NEW_FINAL="        final chapters = chaptersByKey.values.toList();\n        _debugArchiveFinalSorts++;\n        _debugArchiveFinalRows += chapters.length;\n        chapters.sort((a, b) {\n          _debugArchiveFinalComparisons++;\n          return (b.number ?? -1).compareTo(a.number ?? -1);\n        });"
GETTER="_Work? _counts(AnimeWitcherNativeProvider? provider) {\n  final page = debugMangaArchivePageSortWork;\n  final global = provider?.debugMangaArchiveFinalSortWork ??\n      (sorts: 0, rows: 0, comparisons: 0);\n  return (\n    pageSorts: page.sorts, pageRows: page.rows,\n    pageComparisons: page.comparisons, finalSorts: global.sorts,\n    finalRows: global.rows, finalComparisons: global.comparisons,\n  );\n}"
HIST="typedef _ArchiveSortWork = ({\n  int pageSorts,\n  int pageRows,\n  int pageComparisons,\n  int finalSorts,\n  int finalRows,\n  int finalComparisons,\n});\n\n_ArchiveSortWork _archiveSortWork(AnimeWitcherNativeProvider provider) {\n  final page = debugMangaArchivePageSortWork;\n  final global = provider.debugMangaArchiveFinalSortWork;\n  return (\n    pageSorts: page.sorts, pageRows: page.rows,\n    pageComparisons: page.comparisons, finalSorts: global.sorts,\n    finalRows: global.rows, finalComparisons: global.comparisons,\n  );\n}\n\nint _descendingComparisons(int count) {\n  // Actual pinned fixed rank-comparison sort on same ordered ranks, not\n  // n*log(n) estimate. For these historical pages inputs already descend.\n  var comparisons = 0;\n  final values = List<double>.generate(count, (i) => (count - i).toDouble());\n  values.sort((a, b) {\n    comparisons++;\n    return b.compareTo(a);\n  });\n  return comparisons;\n}\n\nvoid _checkArchiveSortWork(\n  AnimeWitcherNativeProvider provider,\n  _ArchiveSortWork before,\n  String phase,\n  List<int> pageLengths,\n  int finalRows, {\n  bool warm = false,\n}) {\n  const sortStock = bool.fromEnvironment('AW_MANGA_ARCHIVE_SORT_STOCK');\n  final after = _archiveSortWork(provider);\n  final actual = (\n    pageSorts: after.pageSorts - before.pageSorts,\n    pageRows: after.pageRows - before.pageRows,\n    pageComparisons: after.pageComparisons - before.pageComparisons,\n    finalSorts: after.finalSorts - before.finalSorts,\n    finalRows: after.finalRows - before.finalRows,\n    finalComparisons: after.finalComparisons - before.finalComparisons,\n  );\n  expect(actual, (\n    pageSorts: sortStock && !warm ? pageLengths.length : 0,\n    pageRows: sortStock && !warm ? pageLengths.fold<int>(0, (sum, n) => sum + n) : 0,\n    pageComparisons: sortStock && !warm ? pageLengths.fold<int>(\n        0, (sum, n) => sum + _descendingComparisons(n)) : 0,\n    finalSorts: warm ? 0 : 1,\n    finalRows: warm ? 0 : finalRows,\n    finalComparisons: warm ? 0 : _descendingComparisons(finalRows),\n  ), reason: phase);\n  debugPrintSynchronously(\n    'MANGA_ARCHIVE_SORT_HISTORICAL stock=$sortStock phase=$phase '\n    'page_sorts=${actual.pageSorts} page_rows=${actual.pageRows} '\n    'page_comparisons=${actual.pageComparisons} final_sorts=${actual.finalSorts} '\n    'final_rows=${actual.finalRows} final_comparisons=${actual.finalComparisons} '\n    'total_comparisons=${actual.pageComparisons + actual.finalComparisons}',\n  );\n}\n"

def exact(s,old,new):
    assert s.count(old)==1,(old,s.count(old))
    return s.replace(old,new)

def mapping(s,stock):
    anchor="/// Parses the current MangaLek WordPress archive shape."
    s=exact(s,anchor,PAGE+"\n"+anchor)
    stock_sort="  chapters.sort((a, b) => (b.number ?? -1).compareTo(a.number ?? -1));"
    cand_sort="  if (sortDescending) {\n"+ "  "+stock_sort+"\n  }"
    suffix="\n  return chapters;\n}\n\nString? parseMangaLekArchiveNextPage({"
    return exact(s,(stock_sort if stock else cand_sort)+suffix,(STOCK if stock else CANDIDATE)+suffix)

def provider(s):
    anchor="  Future<List<MangaChapter>> _loadMangaArchiveChapters({"
    s=exact(s,anchor,FINAL+"\n"+anchor)
    return exact(s,OLD_FINAL,NEW_FINAL)

def raw(s):
    return exact(s,"_Work? _counts(AnimeWitcherNativeProvider? provider) => null;",GETTER)

def helper(s):
    return exact(s,"void main() {",HIST+"\nvoid main() {")

def c55(s):
    s=helper(s)
    anchor="    final chapters = await f.provider.getMangaChapters(_url);"
    s=exact(s,anchor,"    final sortBefore = _archiveSortWork(f.provider);\n"+anchor)
    anchor="    _report(f, 'archive_cold', chapters, start: 0, before: before,"
    s=exact(s,anchor,"    _checkArchiveSortWork(f.provider, sortBefore, 'C55_cold',\n        [0, ...List<int>.filled(20, 50)], 1000);\n"+anchor)
    anchor="    final warm = await f.provider.getMangaChapters(_url);"
    s=exact(s,anchor,"    final sortWarmBefore = _archiveSortWork(f.provider);\n"+anchor)
    anchor="    _report(f, 'archive_warm', warm, start: 32, before: warmBefore,"
    return exact(s,anchor,"    _checkArchiveSortWork(f.provider, sortWarmBefore, 'C55_warm',\n        const [], 0, warm: true);\n"+anchor)

def c27(s):
    s=helper(s)
    anchor="import 'firestore_wire_fixture.dart';"
    s=exact(s,anchor,"import 'package:animewitcher/core/extensions/providers/animewitcher_manga_mapping.dart'\n    show debugMangaArchivePageSortWork;\n\n"+anchor)
    anchor="    final chapters = await f.provider.getMangaChapters(_url);"
    s=exact(s,anchor,"    final sortBefore = _archiveSortWork(f.provider);\n"+anchor)
    anchor="    expect(_json(await f.provider.getMangaChapters(_url)), actual);"
    s=exact(s,anchor,"    _checkArchiveSortWork(f.provider, sortBefore, 'C27_cold', [0, 40, 42, 21], 101);\n    final sortWarmBefore = _archiveSortWork(f.provider);\n"+anchor)
    anchor="    debugPrintSynchronously('MANGA_ARCHIVE_PARSE"
    return exact(s,anchor,"    _checkArchiveSortWork(f.provider, sortWarmBefore, 'C27_warm',\n        const [], 0, warm: true);\n"+anchor)

def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--stock",action="store_true");args=ap.parse_args()
    originals={p:p.read_bytes() for p in (MAP,PROVIDER,RAW,C55,C27)}
    changes={MAP:mapping(originals[MAP].decode(),args.stock),PROVIDER:provider(originals[PROVIDER].decode()),RAW:raw(originals[RAW].decode()),C55:c55(originals[C55].decode()),C27:c27(originals[C27].decode())}
    try:
        for p,s in changes.items():p.write_text(s)
        flags=["--dart-define=AW_MANGA_ARCHIVE_SORT_STOCK=true"] if args.stock else []
        run=subprocess.run(["flutter","test","--no-pub","--reporter","expanded",*flags,*[str(p.relative_to(ROOT)) for p in (RAW,C55,C27,*ADJ)]],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        for p,b in originals.items():p.write_bytes(b)
    print(run.stdout,end="")
    print(run.stderr,end="")
    run.check_returncode()
    for phase in ("C55_cold","C55_warm","C27_cold","C27_warm"):
        assert sum("MANGA_ARCHIVE_SORT_HISTORICAL " in line and f"phase={phase} " in line for line in run.stdout.splitlines())==1,phase

if __name__=="__main__":
    main()
