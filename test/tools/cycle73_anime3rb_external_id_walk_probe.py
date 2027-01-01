#!/usr/bin/env python3
"""Paired actual Anime3rb external-ID selector and walk work; restore sources."""
import argparse
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/core/extensions/providers/anime3rb_provider.dart"
TEST = ROOT / "test/core/extensions/providers"
RAW = TEST / "anime3rb_external_id_walk_work_test.dart"
C54 = TEST / "anime3rb_episode_dom_work_test.dart"
ADJ = (
    TEST / "anime3rb_provider_test.dart",
    TEST / "anime3rb_summary_scan_test.dart",
    TEST / "anime3rb_heading_pair_work_test.dart",
)
COUNTERS = """  static int _debugExternalIdQueries = 0;
  static int _debugExternalIdSlots = 0;
  static int _debugExternalIdElements = 0;
  static int _debugExternalIdAnchors = 0;
  static int _debugExternalIdInspections = 0;

  static ({int queries, int slots, int elements, int anchors, int inspections})
      get debugExternalIdWork => (
        queries: _debugExternalIdQueries,
        slots: _debugExternalIdSlots,
        elements: _debugExternalIdElements,
        anchors: _debugExternalIdAnchors,
        inspections: _debugExternalIdInspections,
      );

"""
TARGET = "  static ({String? malId, String? anidbId}) _extractExternalIds("
INSPECT = "    void inspectUrl(String? raw) {\n      if (raw == null || raw.isEmpty) return;"
STOCK = """    for (final anchor in doc.querySelectorAll('a[href]')) {
      inspectUrl(anchor.attributes['href']?.trim());
      if (malId != null && anidbId != null) break;
    }"""
STOCK_COUNTED = """    _debugExternalIdQueries++;
    final anchors = doc.querySelectorAll('a[href]');
    _debugExternalIdSlots += anchors.length;
    for (final anchor in anchors) {
      _debugExternalIdAnchors++;
      inspectUrl(anchor.attributes['href']?.trim());
      if (malId != null && anidbId != null) break;
    }"""
CANDIDATE = """    bool visit(Node parent) {
      for (final element in parent.nodes.whereType<Element>()) {
        if (element.localName == 'a') {
          final href = element.attributes['href'];
          if (href != null) {
            inspectUrl(href.trim());"""
CANDIDATE_COUNTED = """    bool visit(Node parent) {
      for (final element in parent.nodes.whereType<Element>()) {
        _debugExternalIdElements++;
        if (element.localName == 'a') {
          final href = element.attributes['href'];
          if (href != null) {
            _debugExternalIdAnchors++;
            inspectUrl(href.trim());"""
HIST = """typedef _ExternalIdWork = ({
  int queries, int slots, int elements, int anchors, int inspections,
});

_ExternalIdWork _externalPrevious = (
  queries: 0, slots: 0, elements: 0, anchors: 0, inspections: 0,
);

void _externalReport(String phase) {
  const stockWalk = bool.fromEnvironment('AW_ANIME3RB_EXTERNAL_ID_WALK_STOCK');
  final current = Anime3rbProvider.debugExternalIdWork;
  final delta = (
    queries: current.queries - _externalPrevious.queries,
    slots: current.slots - _externalPrevious.slots,
    elements: current.elements - _externalPrevious.elements,
    anchors: current.anchors - _externalPrevious.anchors,
    inspections: current.inspections - _externalPrevious.inspections,
  );
  _externalPrevious = current;
  final slots = switch (phase) {
    'regular_cold' || 'regular_retry' => 1012,
    'mixed_legacy' => 19,
    'empty_scope' => 7,
    _ => 0,
  };
  final visits = slots == 0 ? 0 : 16;
  final inspected = slots == 0 ? 0 : 3;
  expect(delta, (
    queries: stockWalk && slots != 0 ? 1 : 0,
    slots: stockWalk ? slots : 0,
    elements: stockWalk ? 0 : visits,
    anchors: inspected,
    inspections: inspected,
  ), reason: phase);
  debugPrintSynchronously(
    'ANIME3RB_EXTERNAL_ID_HIST stock=$stockWalk phase=$phase '
    'queries=${delta.queries} slots=${delta.slots} elements=${delta.elements} '
    'anchors=${delta.anchors} inspections=${delta.inspections}',
  );
}

"""

def exact(s, old, new):
    assert s.count(old) == 1, (old, s.count(old))
    return s.replace(old, new)

def source(s, stock):
    s = exact(s, TARGET, COUNTERS + TARGET)
    s = exact(s, INSPECT, "    void inspectUrl(String? raw) {\n      _debugExternalIdInspections++;\n      if (raw == null || raw.isEmpty) return;")
    return exact(s, STOCK if stock else CANDIDATE, STOCK_COUNTED if stock else CANDIDATE_COUNTED)

def raw(s):
    return exact(s, "_Work? _work() => null;",
                 "_Work? _work() => Anime3rbProvider.debugExternalIdWork;")

def c54(s):
    anchor = "void _report(\n"
    s = exact(s, anchor, HIST + anchor)
    anchor = "  final counts = _delta(before);\n  debugPrintSynchronously("
    s = exact(s, anchor, "  final counts = _delta(before);\n  _externalReport(phase);\n  debugPrintSynchronously(")
    anchor = "    _checkWork(deniedBefore, episodes: 0, elements: 0, ancestors: 0);"
    return exact(s, anchor, anchor + "\n    _externalReport('regular_denial');")

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    originals = {p: p.read_bytes() for p in (SOURCE, RAW, C54)}
    changes = {
        SOURCE: source(originals[SOURCE].decode(), args.stock),
        RAW: raw(originals[RAW].decode()),
        C54: c54(originals[C54].decode()),
    }
    try:
        for p, s in changes.items():
            p.write_text(s)
        flags = ["--dart-define=AW_ANIME3RB_EXTERNAL_ID_WALK_STOCK=true"] if args.stock else []
        cmd = ["flutter", "test", "--no-pub", "--reporter", "expanded", *flags,
               *[str(p.relative_to(ROOT)) for p in (RAW, C54, *ADJ)]]
        result = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=360)
    finally:
        for p, b in originals.items():
            p.write_bytes(b)
    print(result.stdout, end="")
    print(result.stderr, end="")
    result.check_returncode()
    hist_phases = ("regular_cold", "regular_warm", "regular_denial", "regular_retry",
                   "mixed_legacy", "mixed_warm", "empty_scope")
    raw_phases = tuple(
        f"{name}_{stage}" for name in (
            "early_dom", "both_one_link", "late_dom", "partial_dom",
            "json_string", "no_ids", "empty_links",
        ) for stage in ("cold", "warm")
    ) + ("early_dom_denial", "early_dom_retry")
    for marker, phases in (
        ("ANIME3RB_EXTERNAL_ID_HIST ", hist_phases),
        ("ANIME3RB_EXTERNAL_ID_WORK ", raw_phases),
        ("ANIME3RB_EXTERNAL_ID_RESULT ", raw_phases),
    ):
        for phase in phases:
            assert sum(marker in line and f"phase={phase} " in line
                       for line in result.stdout.splitlines()) == 1, (marker, phase)

if __name__ == "__main__":
    main()
