#!/usr/bin/env python3
"""Measure actual null route parent map normalization on real Similar wire."""
import argparse
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/core/extensions/providers/animewitcher_native_provider.dart'
TEST = ROOT / 'test/core/extensions/providers/animewitcher_similar_highlight_wire_test.dart'

PROVIDER = "  int _debugNestedNullParentReads = 0;\n  int _debugNestedNullParentMaps = 0;\n  int _debugNestedNonNullParentReads = 0;\n  int _debugNestedNonNullParentMaps = 0;\n\n  ({\n    int nullReads,\n    int nullMaps,\n    int nonNullReads,\n    int nonNullMaps,\n  }) get debugNestedRouteParentWork => (\n    nullReads: _debugNestedNullParentReads,\n    nullMaps: _debugNestedNullParentMaps,\n    nonNullReads: _debugNestedNonNullParentReads,\n    nonNullMaps: _debugNestedNonNullParentMaps,\n  );\n\n  Map<String, dynamic> _probeRouteParent(dynamic raw) {\n    // Count actual nested parent normalization calls via the existing\n    // production _map debug counter, not a theoretical savings estimate.\n    final before = _debugMapNormalizations;\n    final fields = _readHitMap(raw);\n    final normalized = _debugMapNormalizations - before;\n    if (raw == null) {\n      _debugNestedNullParentReads++;\n      _debugNestedNullParentMaps += normalized;\n    } else {\n      _debugNestedNonNullParentReads++;\n      _debugNestedNonNullParentMaps += normalized;\n    }\n    return fields;\n  }\n\n\n"
CHECK = "  final afterRouteWork = f.provider.debugNestedRouteParentWork;\n  final nullReads = afterRouteWork.nullReads - beforeRouteWork.nullReads;\n  final nullMaps = afterRouteWork.nullMaps - beforeRouteWork.nullMaps;\n  final nonNullReads =\n      afterRouteWork.nonNullReads - beforeRouteWork.nonNullReads;\n  final nonNullMaps =\n      afterRouteWork.nonNullMaps - beforeRouteWork.nonNullMaps;\n  const routeStock = bool.fromEnvironment('AW_ROUTE_NULL_PARENT_STOCK');\n  final (oldNullMaps, wantedNonNullReads, wantedNonNullMaps) = switch (phase) {\n    'preview' || 'preview_legacy' => (44, 0, 0),\n    'all' || 'all_legacy' => (4000, 0, 0),\n    'partial_denial' => (760, 0, 0),\n    'retry' || 'disabled_during_load' => (3800, 0, 0),\n    'enabled_during_load' => (4000, 0, 0),\n    'mixed' || 'mixed_legacy' || 'mixed_new_card' || 'mixed_reseed' =>\n      (18, 0, 0),\n    'nested_aliases' || 'nested_aliases_legacy' => (18, 26, 14),\n    'nested_custom' || 'nested_custom_retry' => (2, 4, 2),\n    _ => throw StateError('Unaccounted route-work phase: $phase'),\n  };\n  expect(nullReads, routeStock ? oldNullMaps : 0, reason: phase);\n  expect(nullMaps, routeStock ? oldNullMaps : 0, reason: phase);\n  expect(nonNullReads, wantedNonNullReads, reason: phase);\n  expect(nonNullMaps, wantedNonNullMaps, reason: phase);\n  debugPrintSynchronously(\n    'ROUTE_NULL_PARENT_WORK stock=$routeStock phase=$phase '\n    'null_reads=$nullReads null_maps=$nullMaps '\n    'nonnull_reads=$nonNullReads nonnull_maps=$nonNullMaps',\n  );\n"

def exact(s, old, new):
    assert s.count(old) == 1, (old, s.count(old))
    return s.replace(old, new)

def source_probe(s, stock):
    anchor = '  String _animeIdFromHit(Map<String, dynamic> source) {'
    s = exact(s, anchor, PROVIDER + anchor)
    start = s.index(anchor)
    stop = s.index('\n  }', start)
    segment = s[start:stop]
    for arg in ("source['anime']", "source['series']") if stock else ('rawAnime','rawSeries'):
        segment = exact(segment, f'_readHitMap({arg})', f'_probeRouteParent({arg})')
    return s[:start] + segment + s[stop:]

def test_probe(s):
    anchor = '  final start = f.wirePages.length;'
    s = exact(s, anchor, '  final beforeRouteWork = f.provider.debugNestedRouteParentWork;\n' + anchor)
    anchor = '  final wire = f.wirePages.skip(start).toList();'
    return exact(s, anchor, CHECK + anchor)

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--stock', action='store_true')
    args = parser.parse_args()
    originals = {p:p.read_bytes() for p in (SOURCE, TEST)}
    updates = {
        SOURCE: source_probe(originals[SOURCE].decode(), args.stock),
        TEST: test_probe(originals[TEST].decode()),
    }
    try:
        for p, content in updates.items():
            p.write_text(content)
        flags = ['--dart-define=AW_ROUTE_NULL_PARENT_STOCK=true'] if args.stock else []
        subprocess.check_call(['flutter','test','--no-pub','--reporter','expanded',*flags,
                               str(TEST.relative_to(ROOT))],cwd=ROOT)
    finally:
        for p, content in originals.items():
            p.write_bytes(content)

if __name__ == '__main__':
    main()
