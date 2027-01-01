#!/usr/bin/env python3
"""Temporary paired actual manga HTML replacement/guard counts."""
import argparse
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/core/extensions/providers/animewitcher_manga_mapping.dart"
TEST = ROOT / "test/core/extensions/providers"
RAW = TEST / "animewitcher_manga_html_strip_work_test.dart"
C57 = TEST / "animewitcher_manga_facet_projection_test.dart"
C55 = TEST / "animewitcher_manga_archive_next_work_test.dart"
C27 = TEST / "animewitcher_manga_archive_parse_work_test.dart"
ADJ = (
    TEST / "animewitcher_manga_mapping_test.dart",
    TEST / "animewitcher_manga_card_wire_projection_test.dart",
    TEST / "animewitcher_manga_chapter_selection_work_test.dart",
)
COUNTERS = """int _debugMangaHtmlCalls = 0;
int _debugMangaHtmlGuards = 0;
int _debugMangaHtmlReplacements = 0;

({int calls, int guards, int replacements}) get debugMangaHtmlStripWork => (
  calls: _debugMangaHtmlCalls,
  guards: _debugMangaHtmlGuards,
  replacements: _debugMangaHtmlReplacements,
);

"""
STOCK = """String _stripHtml(Object? value) {
  final text = _htmlUnescape.convert(_text(value));
  return text.replaceAll(RegExp(r'<[^>]+>'), '').trim();
}"""
STOCK_COUNTED = """String _stripHtml(Object? value) {
  _debugMangaHtmlCalls++;
  final text = _htmlUnescape.convert(_text(value));
  _debugMangaHtmlReplacements++;
  return text.replaceAll(RegExp(r'<[^>]+>'), '').trim();
}"""
CANDIDATE = """String _stripHtml(Object? value) {
  final text = _htmlUnescape.convert(_text(value));
  // Check only after decoding entities: they can introduce markup.
  if (!text.contains('<')) return text.trim();
  return text.replaceAll(RegExp(r'<[^>]+>'), '').trim();
}"""
CANDIDATE_COUNTED = """String _stripHtml(Object? value) {
  _debugMangaHtmlCalls++;
  final text = _htmlUnescape.convert(_text(value));
  // Check only after decoding entities: they can introduce markup.
  _debugMangaHtmlGuards++;
  if (!text.contains('<')) return text.trim();
  _debugMangaHtmlReplacements++;
  return text.replaceAll(RegExp(r'<[^>]+>'), '').trim();
}"""
HIST = """typedef _StripWork = ({int calls, int guards, int replacements});

_StripWork _stripSnapshot() => debugMangaHtmlStripWork;

void _stripHistorical(String phase, _StripWork before, int calls) {
  const stripStock = bool.fromEnvironment('AW_MANGA_HTML_STRIP_STOCK');
  final after = _stripSnapshot();
  final actual = (
    calls: after.calls - before.calls,
    guards: after.guards - before.guards,
    replacements: after.replacements - before.replacements,
  );
  expect(actual, (
    calls: calls,
    guards: stripStock ? 0 : calls,
    replacements: stripStock ? calls : 0,
  ), reason: phase);
  debugPrintSynchronously(
    'MANGA_HTML_STRIP_HIST stock=$stripStock phase=$phase '
    'calls=${actual.calls} guards=${actual.guards} replacements=${actual.replacements}',
  );
}

"""

def exact(s, old, new):
    assert s.count(old) == 1, (old, s.count(old))
    return s.replace(old, new)

def source(s, stock):
    return exact(s, STOCK if stock else CANDIDATE,
                 COUNTERS + (STOCK_COUNTED if stock else CANDIDATE_COUNTED))

def raw(s):
    return exact(s, "_Work? _work() => null;",
                 "_Work? _work() => debugMangaHtmlStripWork;")

def helper(s):
    return exact(s, "void main() {", HIST + "void main() {")

def c57(s):
    s = helper(s)
    anchor = """Future<List<Map<String, dynamic>>> _all(
  _Fixture f,
  ProviderSearchFilters filters,
  List<int> indices,
) async {
  var offset = 0;"""
    s = exact(s, anchor, """Future<List<Map<String, dynamic>>> _all(
  _Fixture f,
  ProviderSearchFilters filters,
  List<int> indices, {
  String? stripPhase,
}) async {
  final stripBefore = _stripSnapshot();
  var offset = 0;""")
    anchor = "  final actual = _json(result);\n  expect(actual, _expected(f, indices));"
    s = exact(s, anchor, "  final actual = _json(result);\n  if (stripPhase != null) _stripHistorical(stripPhase, stripBefore, indices.length);\n  expect(actual, _expected(f, indices));")
    for old,new in (
        ("final first = await _all(f, _first, _firstIndices);",
         "final first = await _all(f, _first, _firstIndices, stripPhase: 'C57_cold');"),
        ("expect(await _all(f, _first, _firstIndices), first);",
         "expect(await _all(f, _first, _firstIndices, stripPhase: 'C57_warm'), first);"),
        ("final changed = await _all(f, _changed, _changedIndices);",
         "final changed = await _all(f, _changed, _changedIndices, stripPhase: 'C57_changed');"),
        ("final fresh = await _all(f, _first, _firstIndices);",
         "final fresh = await _all(f, _first, _firstIndices, stripPhase: 'C57_retry');"),
    ):
        s = exact(s,old,new)
    anchor = "    final sortBefore = _normalizations();\n    final sorted = await f.provider.searchMangaPage("
    s = exact(s,anchor,"    final stripSortBefore = _stripSnapshot();\n"+anchor)
    anchor = "    _work(sortBefore, 0, 0, 'no_facets');"
    s = exact(s,anchor,anchor+"\n    _stripHistorical('C57_sort', stripSortBefore, 50);")
    anchor = "    final restoreBefore = _normalizations();\n    final restored = await f.provider.searchMangaPage("
    s = exact(s,anchor,"    final stripRestoreBefore = _stripSnapshot();\n"+anchor)
    anchor = "    _work(restoreBefore, 8750, 9, 'restored_filter');"
    s = exact(s,anchor,anchor+"\n    _stripHistorical('C57_restored', stripRestoreBefore, 50);")
    anchor = "    final denialBefore = _normalizations();\n    await expectLater(f.provider.searchMangaPage('sample', _first), throwsStateError);"
    s = exact(s,anchor,"    final stripDenialBefore = _stripSnapshot();\n"+anchor)
    anchor = "    _work(denialBefore, 0, 0, 'denied');"
    return exact(s,anchor,anchor+"\n    _stripHistorical('C57_denied', stripDenialBefore, 0);")

def c55(s):
    s = helper(s)
    anchor = "    final chapters = await f.provider.getMangaChapters(_url);"
    s = exact(s,anchor,"    final stripBefore = _stripSnapshot();\n"+anchor+"\n    _stripHistorical('C55_cold', stripBefore, 1021);")
    anchor = "    final warm = await f.provider.getMangaChapters(_url);"
    return exact(s,anchor,"    final stripWarmBefore = _stripSnapshot();\n"+anchor+"\n    _stripHistorical('C55_warm', stripWarmBefore, 0);")

def c27(s):
    s = helper(s)
    anchor = "import 'firestore_wire_fixture.dart';"
    s = exact(s,anchor, "import 'package:animewitcher/core/extensions/providers/animewitcher_manga_mapping.dart'\n    show debugMangaHtmlStripWork;\n\n" + anchor)
    anchor = "    final chapters = await f.provider.getMangaChapters(_url);"
    s = exact(s,anchor,"    final stripBefore = _stripSnapshot();\n"+anchor+"\n    _stripHistorical('C27_cold', stripBefore, 105);")
    anchor = "    expect(_json(await f.provider.getMangaChapters(_url)), actual);"
    return exact(s,anchor,"    final stripWarmBefore = _stripSnapshot();\n"+anchor+"\n    _stripHistorical('C27_warm', stripWarmBefore, 0);")

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    targets = (SOURCE,RAW,C57,C55,C27)
    originals = {p:p.read_bytes() for p in targets}
    changes = {
        SOURCE: source(originals[SOURCE].decode(),args.stock),
        RAW: raw(originals[RAW].decode()),
        C57: c57(originals[C57].decode()),
        C55: c55(originals[C55].decode()),
        C27: c27(originals[C27].decode()),
    }
    try:
        for p,s in changes.items():
            p.write_text(s)
        flags = ["--dart-define=AW_MANGA_HTML_STRIP_STOCK=true"] if args.stock else []
        result = subprocess.run(
            ["flutter","test","--no-pub","--reporter","expanded",*flags,
             *[str(p.relative_to(ROOT)) for p in (RAW,C57,C55,C27,*ADJ)]],
            cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        for p,b in originals.items(): p.write_bytes(b)
    print(result.stdout,end="")
    print(result.stderr,end="")
    result.check_returncode()
    for marker,phases in (
        ("MANGA_HTML_STRIP_HIST ", (
            "C57_cold","C57_warm","C57_changed","C57_sort","C57_restored",
            "C57_denied","C57_retry","C55_cold","C55_warm","C27_cold","C27_warm")),
        ("MANGA_HTML_STRIP_COUNT ", (
            "wire_cold","wire_warm","wire_denied","wire_retry","wire_retry_warm",
            "decoder_edges","custom","madara","archive")),
        ("MANGA_HTML_STRIP_RESULT ", (
            "wire_cold","wire_warm","wire_denied","wire_retry","wire_retry_warm")),
        ("MANGA_HTML_STRIP_DIRECT ", ("decoder_edges","custom","chapter_labels")),
    ):
        for phase in phases:
            assert sum(marker in line and f"phase={phase} " in line
                       for line in result.stdout.splitlines()) == 1,(marker,phase)

if __name__ == "__main__":
    main()
