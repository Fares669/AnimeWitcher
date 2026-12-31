#!/usr/bin/env python3
"""Measure actual redundant sets over privately unique cast references."""
import argparse
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/core/extensions/providers/animewitcher_native_cast.dart'
PROVIDER = ROOT / 'lib/core/extensions/providers/animewitcher_native_provider.dart'
TEST = ROOT / 'test/core/extensions/providers/animewitcher_cast_unique_role_work_test.dart'
CANONICAL = ROOT / 'test/core/extensions/providers/animewitcher_cast_hydrate_work_test.dart'

CACHE_PROBE = "  static int _debugHydrateRoleSets = 0;\n  static int _debugHydrateRoleEntries = 0;\n  static int _debugProjectRoleSets = 0;\n  static int _debugProjectRoleEntries = 0;\n\n  ({\n    int hydrateSets,\n    int hydrateEntries,\n    int projectSets,\n    int projectEntries,\n  }) get debugCastRoleDedupWork => (\n    hydrateSets: _debugHydrateRoleSets,\n    hydrateEntries: _debugHydrateRoleEntries,\n    projectSets: _debugProjectRoleSets,\n    projectEntries: _debugProjectRoleEntries,\n  );\n\n  static Set<String> _probeHydrateRoleSet(Iterable<String> input) {\n    final actual = input.toSet();\n    _debugHydrateRoleSets++;\n    _debugHydrateRoleEntries += actual.length;\n    return actual;\n  }\n\n  static Set<String> _probeProjectRoleSet(List<String> input) {\n    final actual = input.toSet();\n    _debugProjectRoleSets++;\n    _debugProjectRoleEntries += actual.length;\n    return actual;\n  }\n\n\n"
PROVIDER_PROBE = "  ({\n    int hydrateSets,\n    int hydrateEntries,\n    int projectSets,\n    int projectEntries,\n  }) get debugCastRoleDedupWork => _castCache.debugCastRoleDedupWork;\n\n\n"
OLD_COUNTS = "({int completed, int waits})? _counts(AnimeWitcherNativeProvider provider) =>\n    null;"
NEW_COUNTS = "typedef _C64Work = ({\n  int hydrateSets,\n  int hydrateEntries,\n  int projectSets,\n  int projectEntries,\n});\n\n_C64Work _counts(AnimeWitcherNativeProvider provider) =>\n    provider.debugCastRoleDedupWork;"
C37_ASSERT = "void _assertWork(\n  _Fixture fixture,\n  String label,\n  _C64Work before, {\n  required int stockCompleted,\n  required int stockWaits,\n  required int candidateWaits,\n}) {\n  // Historical C37 fields/call sites retained; C64 measures a different\n  // actual Set operation on the exact same raw workload.\n  assert(stockCompleted >= 0 && stockWaits >= 0 && candidateWaits >= 0);\n  final after = _counts(fixture.provider);\n  final hs = after.hydrateSets - before.hydrateSets;\n  final he = after.hydrateEntries - before.hydrateEntries;\n  final ps = after.projectSets - before.projectSets;\n  final pe = after.projectEntries - before.projectEntries;\n  const stock = bool.fromEnvironment('AW_CAST_ROLE_DEDUP_STOCK');\n  final (oldHs, oldHe, oldPs, oldPe) = switch (label) {\n    'cold' || 'warm' => (26, 600, 26, 600),\n    'mixed' || 'forced' || 'refresh_warm' || 'retry' || 'retry_warm' =>\n      (1, 24, 1, 24),\n    'held_denial_pair' => (2, 48, 0, 0),\n    _ => throw StateError('Unexpected C37 phase $label'),\n  };\n  expect(hs, stock ? oldHs : 0, reason: label);\n  expect(he, stock ? oldHe : 0, reason: label);\n  expect(ps, stock ? oldPs : 0, reason: label);\n  expect(pe, stock ? oldPe : 0, reason: label);\n  debugPrintSynchronously(\n    'CAST_ROLE_DEDUP_C37 stock=$stock phase=$label '\n    'hydrate_sets=$hs hydrate_entries=$he project_sets=$ps project_entries=$pe',\n  );\n}\n\n"

def exact(s, old, new):
    assert s.count(old)==1, (old,s.count(old))
    return s.replace(old,new)

def source_probe(s, stock):
    anchor='  Future<Map<String, _CastSummary?>> _hydrate('
    s=exact(s,anchor,CACHE_PROBE+anchor)
    if stock:
        s=exact(s,'    final ids = rawIds.toSet();','    final ids = _probeHydrateRoleSet(rawIds);')
        s=exact(s,'        for (final id in entry.value.toSet())','        for (final id in _probeProjectRoleSet(entry.value))')
    else:
        s=exact(s,'        : grouped.values.expand((ids) => ids).toSet();','        : _probeHydrateRoleSet(grouped.values.expand((ids) => ids));')
    return s

def provider_probe(s):
    anchor='  final _castCache = _AnimeWitcherCastCache();'
    return exact(s,anchor,PROVIDER_PROBE+anchor)

def raw_probe(s):
    return exact(s,'_Work? _counts(AnimeWitcherNativeProvider provider) => null;',
                 '_Work? _counts(AnimeWitcherNativeProvider provider) =>\n    provider.debugCastRoleDedupWork;')

def canonical_probe(s):
    s=exact(s,OLD_COUNTS,NEW_COUNTS)
    anchor='void _assertWork('
    stop='Future<List<List<Map<String, dynamic>>>> _walk('
    assert s.count(anchor)==s.count(stop)==1
    start=s.index(anchor);end=s.index(stop,start)
    return s[:start]+C37_ASSERT+s[end:]

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--stock',action='store_true')
    args=parser.parse_args()
    originals={p:p.read_bytes() for p in (SOURCE, PROVIDER, TEST, CANONICAL)}
    updates={
        SOURCE: source_probe(originals[SOURCE].decode(),args.stock),
        PROVIDER: provider_probe(originals[PROVIDER].decode()),
        TEST: raw_probe(originals[TEST].decode()),
        CANONICAL: canonical_probe(originals[CANONICAL].decode()),
    }
    try:
        for p,content in updates.items():
            p.write_text(content)
        flags=['--dart-define=AW_CAST_ROLE_DEDUP_STOCK=true'] if args.stock else []
        subprocess.check_call(['flutter','test','--no-pub','--reporter','expanded',*flags,
                               str(CANONICAL.relative_to(ROOT)),str(TEST.relative_to(ROOT))],cwd=ROOT)
    finally:
        for p,content in originals.items():
            p.write_bytes(content)

if __name__=='__main__':
    main()
