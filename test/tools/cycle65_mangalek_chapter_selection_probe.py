#!/usr/bin/env python3
"""Pair actual MangaLek chapter selection list materializations."""
import argparse
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/core/extensions/providers/animewitcher_manga_mapping.dart"
RAW = ROOT / "test/core/extensions/providers/animewitcher_manga_chapter_selection_work_test.dart"
C55 = ROOT / "test/core/extensions/providers/animewitcher_manga_archive_next_work_test.dart"
C27 = ROOT / "test/core/extensions/providers/animewitcher_manga_archive_parse_work_test.dart"

COUNTERS = "int _debugArabicMatchLists = 0;\nint _debugArabicMatchEntries = 0;\nint _debugArabicMatchesVisited = 0;\nint _debugChapterSegmentLists = 0;\nint _debugChapterSegmentEntries = 0;\n\n({\n  int arabicLists,\n  int arabicEntries,\n  int arabicMatches,\n  int segmentLists,\n  int segmentEntries,\n}) debugMangaLekChapterSelectionWork() => (\n  arabicLists: _debugArabicMatchLists,\n  arabicEntries: _debugArabicMatchEntries,\n  arabicMatches: _debugArabicMatchesVisited,\n  segmentLists: _debugChapterSegmentLists,\n  segmentEntries: _debugChapterSegmentEntries,\n);\n"
COMMON = "typedef _SelectionCounts = ({\n  int arabicLists,\n  int arabicEntries,\n  int arabicMatches,\n  int segmentLists,\n  int segmentEntries,\n});\n\nvoid _assertChapterSelectionWork(\n  String phase,\n  _SelectionCounts before, {\n  required int arabicLists,\n  required int arabicMatches,\n  required int segmentLists,\n  required int segmentEntries,\n}) {\n  final after = debugMangaLekChapterSelectionWork();\n  final al = after.arabicLists - before.arabicLists;\n  final ae = after.arabicEntries - before.arabicEntries;\n  final am = after.arabicMatches - before.arabicMatches;\n  final sl = after.segmentLists - before.segmentLists;\n  final se = after.segmentEntries - before.segmentEntries;\n  const selectionStock = bool.fromEnvironment('AW_MANGA_CHAPTER_LIST_STOCK');\n  expect(al, selectionStock ? arabicLists : 0, reason: phase);\n  expect(ae, selectionStock ? arabicMatches : 0, reason: phase);\n  expect(am, arabicMatches, reason: phase);\n  expect(sl, selectionStock ? segmentLists : 0, reason: phase);\n  expect(se, selectionStock ? segmentEntries : 0, reason: phase);\n  debugPrintSynchronously(\n    'MANGA_CHAPTER_SELECTION_PROVIDER stock=$selectionStock phase=$phase '\n    'arabic_lists=$al arabic_entries=$ae arabic_matches=$am '\n    'segment_lists=$sl segment_entries=$se',\n  );\n}"
STOCK = ["    final segments = uri.pathSegments.where((part) => part.isNotEmpty).toList();\n    if (segments.isNotEmpty) return segments.last;","  final arabic = RegExp(\n    r'الفصل\\s*(\\d+(?:[.,]\\d+)?)',\n    caseSensitive: false,\n  ).allMatches(label).toList();\n  if (arabic.isNotEmpty) {\n    return double.tryParse(arabic.last.group(1)!.replaceAll(',', '.'));\n  }"]
CANDIDATE = ["    // Uri already supplies an eagerly decoded path-segment list. Find the\n    // last nonempty segment without staging a second filtered list.\n    final segments = uri.pathSegments;\n    for (var index = segments.length - 1; index >= 0; index--) {\n      final segment = segments[index];\n      if (segment.isNotEmpty) return segment;\n    }","  // The last Arabic chapter match wins. Consume the same ordered matcher\n  // fully, but retain only that final match.\n  RegExpMatch? lastArabic;\n  for (final match in RegExp(\n    r'الفصل\\s*(\\d+(?:[.,]\\d+)?)',\n    caseSensitive: false,\n  ).allMatches(label)) {\n    lastArabic = match;\n  }\n  if (lastArabic != null) {\n    return double.tryParse(lastArabic.group(1)!.replaceAll(',', '.'));\n  }"]

def exact(s, old, new):
    assert s.count(old) == 1, (old, s.count(old))
    return s.replace(old, new)

def instrument_source(s, stock):
    for anchor in STOCK if stock else CANDIDATE:
        assert s.count(anchor) == 1, anchor
    s = exact(s, "String _chapterId(String url, String name) {", COUNTERS + "\n\nString _chapterId(String url, String name) {")
    if stock:
        anchor = "    final segments = uri.pathSegments.where((part) => part.isNotEmpty).toList();"
        s = exact(s, anchor, anchor + "\n    _debugChapterSegmentLists++;\n    _debugChapterSegmentEntries += segments.length;")
        anchor = "  ).allMatches(label).toList();"
        s = exact(s, anchor, anchor + "\n  _debugArabicMatchLists++;\n  _debugArabicMatchEntries += arabic.length;\n  _debugArabicMatchesVisited += arabic.length;")
    else:
        s = exact(s, "    lastArabic = match;", "    _debugArabicMatchesVisited++;\n    lastArabic = match;")
    return s

def instrument_raw(s):
    return exact(s, "_Work? _counts() => null;", "_Work? _counts() => debugMangaLekChapterSelectionWork();")

def instrument_provider(s, c55):
    if not c55:
        s = "import 'package:animewitcher/core/extensions/providers/animewitcher_manga_mapping.dart' show debugMangaLekChapterSelectionWork;\n" + s
    s = exact(s, "void main() {", COMMON + "\n\nvoid main() {")
    cold = "    final chapters = await f.provider.getMangaChapters(_url);"
    a, b = (1020, 1000) if c55 else (104, 103)
    phase = "c55" if c55 else "c27"
    s = exact(s, cold, f"""    final chapterColdBefore = debugMangaLekChapterSelectionWork();
{cold}
    _assertChapterSelectionWork('{phase}_cold', chapterColdBefore,
        arabicLists: {a}, arabicMatches: {a},
        segmentLists: {b}, segmentEntries: {b});""")
    warm = "    final warm = await f.provider.getMangaChapters(_url);" if c55 else "    expect(_json(await f.provider.getMangaChapters(_url)), actual);"
    return exact(s, warm, f"""    final chapterWarmBefore = debugMangaLekChapterSelectionWork();
{warm}
    _assertChapterSelectionWork('{phase}_warm', chapterWarmBefore,
        arabicLists: 0, arabicMatches: 0,
        segmentLists: 0, segmentEntries: 0);""")

def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--stock", action="store_true")
    args=ap.parse_args()
    originals={p:p.read_bytes() for p in (SOURCE,RAW,C55,C27)}
    changes={
        SOURCE:instrument_source(originals[SOURCE].decode(),args.stock),
        RAW:instrument_raw(originals[RAW].decode()),
        C55:instrument_provider(originals[C55].decode(),True),
        C27:instrument_provider(originals[C27].decode(),False),
    }
    try:
        for p,s in changes.items(): p.write_text(s)
        flags=["--dart-define=AW_MANGA_CHAPTER_LIST_STOCK=true"] if args.stock else []
        run=subprocess.run(["flutter","test","--no-pub","--reporter","expanded",*flags,*[str(p.relative_to(ROOT)) for p in (RAW,C55,C27)]],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        for p,b in originals.items(): p.write_bytes(b)
    print(run.stdout,end="")
    print(run.stderr,end="")
    run.check_returncode()
    for phase in ("c55_cold","c55_warm","c27_cold","c27_warm"):
        assert sum("MANGA_CHAPTER_SELECTION_PROVIDER" in l and f"phase={phase} " in l for l in run.stdout.splitlines())==1,phase

if __name__ == "__main__":
    main()
