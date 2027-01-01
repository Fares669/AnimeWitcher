#!/usr/bin/env python3
"""Measure actual native episode ordering vs strict-order checks."""
import argparse
import subprocess
from pathlib import Path

ROOT=Path(__file__).resolve().parents[2]
SOURCE=ROOT/"lib/core/extensions/providers/animewitcher_native_provider.dart"
RAW=ROOT/"test/core/extensions/providers/animewitcher_episode_order_work_test.dart"
C41=ROOT/"test/core/extensions/providers/animewitcher_firestore_composite_work_test.dart"
C38=ROOT/"test/core/extensions/providers/animewitcher_episode_map_copy_work_test.dart"
C30=ROOT/"test/core/extensions/providers/animewitcher_episode_route_prefix_work_test.dart"
OLD="      final unique = <String, _EpisodeRecord>{};\n      for (final record in records) {\n        // Identity is the AnimeWitcher document, not the number. This preserves\n        // separate number=0 movie variants such as translated/dubbed entries.\n        unique.putIfAbsent(record.id, () => record);\n      }\n\n      final normalized = unique.values.toList(growable: false)\n        ..sort((a, b) {\n          final aOrder = a.sortOrder > 0\n              ? a.sortOrder\n              : (a.number > 0 ? a.number : 0);\n          final bOrder = b.sortOrder > 0\n              ? b.sortOrder\n              : (b.number > 0 ? b.number : 0);\n          return aOrder.compareTo(bOrder);\n        });"
NEW="      int orderOf(_EpisodeRecord record) => record.sortOrder > 0\n          ? record.sortOrder\n          : (record.number > 0 ? record.number : 0);\n      final unique = <String, _EpisodeRecord>{};\n      var strictlyOrdered = true;\n      int? previousOrder;\n      for (final record in records) {\n        // Identity is the AnimeWitcher document, not the number. This preserves\n        // separate number=0 movie variants such as translated/dubbed entries.\n        unique.putIfAbsent(record.id, () {\n          if (strictlyOrdered) {\n            final order = orderOf(record);\n            final previous = previousOrder;\n            if (previous != null && order <= previous) {\n              strictlyOrdered = false;\n            }\n            previousOrder = order;\n          }\n          return record;\n        });\n      }\n\n      final normalized = unique.values.toList(growable: false);\n      // A tie must still take the original sort path: List.sort is not stable.\n      // Strictly increasing keys already have the only possible sorted order.\n      if (!strictlyOrdered) {\n        normalized.sort((a, b) => orderOf(a).compareTo(orderOf(b)));\n      }"
PROBE="  int _debugEpisodeSorts = 0;\n  int _debugEpisodeSortRows = 0;\n  int _debugEpisodeSortComparisons = 0;\n  int _debugEpisodeStrictChecks = 0;\n\n  ({int sorts, int sortRows, int comparisons, int strictChecks})\n  get debugEpisodeOrderWork => (\n    sorts: _debugEpisodeSorts,\n    sortRows: _debugEpisodeSortRows,\n    comparisons: _debugEpisodeSortComparisons,\n    strictChecks: _debugEpisodeStrictChecks,\n  );\n"
STOCK_SORT="      final normalized = unique.values.toList(growable: false);\n      _debugEpisodeSorts++;\n      _debugEpisodeSortRows += normalized.length;\n      normalized.sort((a, b) {\n        _debugEpisodeSortComparisons++;\n        final aOrder = a.sortOrder > 0\n            ? a.sortOrder\n            : (a.number > 0 ? a.number : 0);\n        final bOrder = b.sortOrder > 0\n            ? b.sortOrder\n            : (b.number > 0 ? b.number : 0);\n        return aOrder.compareTo(bOrder);\n      });"
CANDIDATE_CHECK="            final previous = previousOrder;\n            if (previous != null) {\n              _debugEpisodeStrictChecks++;\n              if (order <= previous) strictlyOrdered = false;\n            }\n            previousOrder = order;"
CANDIDATE_SORT="      if (!strictlyOrdered) {\n        _debugEpisodeSorts++;\n        _debugEpisodeSortRows += normalized.length;\n        normalized.sort((a, b) {\n          _debugEpisodeSortComparisons++;\n          return orderOf(a).compareTo(orderOf(b));\n        });\n      }"
HIST="typedef _EpisodeOrderWork = ({\n  int sorts,\n  int sortRows,\n  int comparisons,\n  int strictChecks,\n});\n\nvoid _checkEpisodeOrderWork(\n  AnimeWitcherNativeProvider provider,\n  _EpisodeOrderWork before,\n  String phase,\n  int unique, {\n  bool normalized = true,\n}) {\n  const orderStock = bool.fromEnvironment('AW_EPISODE_ORDER_STOCK');\n  final after = provider.debugEpisodeOrderWork;\n  // Independent exact pinned fixed-list sort of the strictly increasing\n  // order sequence. Production actual old comparator count is instrumented\n  // separately; expect equal count, not a guessed n*log(n) estimate.\n  var oracleComparisons = 0;\n  if (normalized) {\n    final keys = List<int>.generate(unique, (i) => i + 1, growable: false);\n    keys.sort((a, b) {\n      oracleComparisons++;\n      return a.compareTo(b);\n    });\n  }\n  final sorts = after.sorts - before.sorts;\n  final sortRows = after.sortRows - before.sortRows;\n  final comparisons = after.comparisons - before.comparisons;\n  final checks = after.strictChecks - before.strictChecks;\n  expect(sorts, orderStock && normalized ? 1 : 0, reason: phase);\n  expect(sortRows, orderStock && normalized ? unique : 0, reason: phase);\n  expect(comparisons, orderStock && normalized ? oracleComparisons : 0,\n      reason: phase);\n  expect(checks, !orderStock && normalized && unique > 0 ? unique - 1 : 0,\n      reason: phase);\n  debugPrintSynchronously(\n    'EPISODE_ORDER_HISTORICAL stock=$orderStock phase=$phase '\n    'sorts=$sorts sort_rows=$sortRows comparisons=$comparisons '\n    'strict_checks=$checks',\n  );\n}\n"

def exact(s,old,new):
    assert s.count(old)==1,(old,s.count(old))
    return s.replace(old,new)

def instrument_source(s,stock):
    assert s.count(OLD if stock else NEW)==1
    anchor="  Future<List<_EpisodeRecord>> _episodeRecords(String animeId) async {"
    s=exact(s,anchor,PROBE+"\n"+anchor)
    if stock:
        old="      final normalized = unique.values.toList(growable: false)"+OLD.split("      final normalized = unique.values.toList(growable: false)",1)[1]
        s=exact(s,old,STOCK_SORT)
    else:
        old="""            final previous = previousOrder;
            if (previous != null && order <= previous) {
              strictlyOrdered = false;
            }
            previousOrder = order;"""
        s=exact(s,old,CANDIDATE_CHECK)
        old="""      if (!strictlyOrdered) {
        normalized.sort((a, b) => orderOf(a).compareTo(orderOf(b)));
      }"""
        s=exact(s,old,CANDIDATE_SORT)
    return s

def instrument_raw(s):
    return exact(s,"_Work? _counts(AnimeWitcherNativeProvider provider) => null;","_Work? _counts(AnimeWitcherNativeProvider provider) =>\n    provider.debugEpisodeOrderWork;")

def add_helper(s):
    return exact(s,"void main() {",HIST+"\nvoid main() {")

def around(s,anchor,provider,phase,rows):
    return exact(s,anchor,f"    final orderBefore = {provider}.debugEpisodeOrderWork;\n"+anchor+f"\n    _checkEpisodeOrderWork({provider}, orderBefore, '{phase}', {rows});")

def before_warm(s,anchor,provider):
    return exact(s,anchor,f"    final orderWarmBefore = {provider}.debugEpisodeOrderWork;\n"+anchor)

def after_warm(s,anchor,provider,phase,prepend=True):
    check=f"    _checkEpisodeOrderWork({provider}, orderWarmBefore, '{phase}', 0, normalized: false);"
    return exact(s,anchor,check+"\n"+anchor if prepend else anchor+"\n"+check)

def instrument_41(s):
    s=add_helper(s)
    s=around(s,"    final episodes = await provider.getEpisodes(url);","provider","C41_collection",3000)
    s=before_warm(s,"    final reread = await provider.getEpisodes(url);","provider")
    return after_warm(s,"    debugPrintSynchronously(\n      'FIRESTORE_COMPOSITE_EPISODES","provider","C41_warm")

def instrument_38(s):
    s=add_helper(s)
    s=around(s,"    final rows = await p.getEpisodes(_url('collection'));","p","C38_collection",3000)
    s=before_warm(s,"    final again = await p.getEpisodes(_url('collection'));","p")
    s=after_warm(s,"    _report(f, 'collection', calls, actual, intros);","p","C38_collection_warm")
    s=around(s,"    final rows = await p.getEpisodes(_url('summary'));","p","C38_summary",1000)
    s=before_warm(s,"    expect(_json(await p.getEpisodes(_url('summary'))), actual);","p")
    return after_warm(s,"    _report(f, 'summary', calls, actual, [[verifiedIntro.start, verifiedIntro.end]]);","p","C38_summary_warm")

def instrument_30(s):
    s=add_helper(s)
    s=around(s,"    final base = await _pass(f, () => p.getEpisodes(_url(_animeId)), _animeId);","p","C30_collection","_count + 2")
    s=before_warm(s,"    final alias = await _pass(f, () => p.getEpisodes(_url(_aliasId)), _aliasId);","p")
    s=after_warm(s,"    debugPrintSynchronously('EPISODE_ROUTE_PREFIX","p","C30_warm")
    s=around(s,"    final empty = await p.getEpisodes(_url(_animeId));","p","C30_empty",0)
    anchor="    expect(() => empty.add(Episode(name: 'unused', url: 'unused')), throwsUnsupportedError);\n    f.storage.enabled = true;"
    s=exact(s,anchor,anchor.replace("    f.storage.enabled","    final orderWarmBefore = p.debugEpisodeOrderWork;\n    f.storage.enabled"))
    return after_warm(s,"    expect(f.trace, ['episodes-first', 'summary', 'constants', 'details']);","p","C30_empty_warm",False)

def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--stock",action="store_true");args=ap.parse_args()
    originals={p:p.read_bytes() for p in (SOURCE,RAW,C41,C38,C30)}
    changes={SOURCE:instrument_source(originals[SOURCE].decode(),args.stock),RAW:instrument_raw(originals[RAW].decode()),C41:instrument_41(originals[C41].decode()),C38:instrument_38(originals[C38].decode()),C30:instrument_30(originals[C30].decode())}
    try:
        for p,s in changes.items():p.write_text(s)
        flags=["--dart-define=AW_EPISODE_ORDER_STOCK=true"] if args.stock else []
        run=subprocess.run(["flutter","test","--no-pub","--reporter","expanded",*flags,*[str(p.relative_to(ROOT)) for p in (RAW,C41,C38,C30)]],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        for p,b in originals.items():p.write_bytes(b)
    print(run.stdout,end="")
    print(run.stderr,end="")
    run.check_returncode()
    lines=run.stdout.splitlines()
    expected=("C41_collection","C41_warm","C38_collection","C38_collection_warm","C38_summary","C38_summary_warm","C30_collection","C30_warm","C30_empty","C30_empty_warm")
    for phase in expected:
        assert sum("EPISODE_ORDER_HISTORICAL " in l and f"phase={phase} " in l for l in lines)==1,phase

if __name__=="__main__":
    main()
