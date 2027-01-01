#!/usr/bin/env python3
"""Paired actual Witanime Details score-only queries, text and ancestor work."""
import argparse
import subprocess
from pathlib import Path

ROOT=Path(__file__).resolve().parents[2]
SOURCE=ROOT/"lib/core/extensions/providers/witanime_provider.dart"
TEST=ROOT/"test/core/extensions/providers"
RAW=TEST/"witanime_details_score_work_test.dart"
C39=TEST/"witanime_details_metadata_work_test.dart"
ADJ=(TEST/"witanime_provider_test.dart", TEST/"witanime_reference_path_work_test.dart")
OLD=["    var hasCompletedLabel = false;\n    final fields = <String, String>{};\n    for (final label in main.querySelectorAll('p, dt, span')) {\n      final key = _text(label);","      score: _extractScore(main, skipLinks: true) ?? _rating(json['aggregateRating']),","  static double? _extractScore(Element scope, {bool skipLinks = false}) {\n    for (final span in scope.querySelectorAll('span')) {\n      if (span.querySelector('svg') == null) continue;\n      if (skipLinks && _hasAncestorTag(span, scope, 'a')) continue;\n      final normalized = normalizeLocalizedDigits(_text(span) ?? '');\n      final match = RegExp(r'^([0-9]+(?:\\.[0-9]+)?)$').firstMatch(normalized);\n      final score = double.tryParse(match?.group(1) ?? '');\n      if (score != null && score > 0 && score <= 10) return score;\n    }\n    return null;\n  }"]
NEW=["    var hasCompletedLabel = false;\n    double? score;\n    final fields = <String, String>{};\n    for (final label in main.querySelectorAll('p, dt, span')) {\n      final key = _text(label);\n      // The metadata union already visits every span in document order.\n      // Reuse its text and skip linked badges before probing for an SVG.\n      // An eligible parent span may still contain an SVG inside a child link.\n      if (score == null &&\n          label.localName == 'span' &&\n          !_hasAncestorTag(label, main, 'a') &&\n          label.querySelector('svg') != null) {\n        score = _scoreFromText(key);\n      }","      score: score ?? _rating(json['aggregateRating']),","  static double? _scoreFromText(String? text) {\n    final normalized = normalizeLocalizedDigits(text ?? '');\n    final match = RegExp(r'^([0-9]+(?:\\.[0-9]+)?)$').firstMatch(normalized);\n    final score = double.tryParse(match?.group(1) ?? '');\n    return score != null && score > 0 && score <= 10 ? score : null;\n  }\n\n  static double? _extractScore(Element scope) {\n    for (final span in scope.querySelectorAll('span')) {\n      if (span.querySelector('svg') == null) continue;\n      final score = _scoreFromText(_text(span));\n      if (score != null) return score;\n    }\n    return null;\n  }"]
COUNTERS="  static int _debugDetailsScoreQueries = 0;\n  static int _debugDetailsScoreSvg = 0;\n  static int _debugDetailsScoreTextReads = 0;\n  static int _debugDetailsScoreAncestorChecks = 0;\n  static int _debugDetailsScoreAncestorSteps = 0;\n  static int _debugDetailsScoreParses = 0;\n\n  @visibleForTesting\n  static ({\n    int queries,\n    int svg,\n    int textReads,\n    int ancestorChecks,\n    int ancestorSteps,\n    int parses,\n  }) get debugDetailsScoreWork => (\n    queries: _debugDetailsScoreQueries,\n    svg: _debugDetailsScoreSvg,\n    textReads: _debugDetailsScoreTextReads,\n    ancestorChecks: _debugDetailsScoreAncestorChecks,\n    ancestorSteps: _debugDetailsScoreAncestorSteps,\n    parses: _debugDetailsScoreParses,\n  );\n"
ANCESTOR="  static bool _hasAncestorTag(Element node, Element boundary, String tag) {\n    _debugDetailsScoreAncestorChecks++;\n    for (\n      var parent = node.parent;\n      parent != null && parent != boundary;\n      parent = parent.parent\n    ) {\n      _debugDetailsScoreAncestorSteps++;\n      if (parent.localName == tag) return true;"
STOCK_SCORE="  static double? _extractScore(Element scope, {bool skipLinks = false}) {\n    if (skipLinks) _debugDetailsScoreQueries++;\n    for (final span in scope.querySelectorAll('span')) {\n      if (skipLinks) _debugDetailsScoreSvg++;\n      if (span.querySelector('svg') == null) continue;\n      if (skipLinks && _hasAncestorTag(span, scope, 'a')) continue;\n      if (skipLinks) {\n        _debugDetailsScoreTextReads++;\n        _debugDetailsScoreParses++;\n      }\n      final normalized = normalizeLocalizedDigits(_text(span) ?? '');\n      final match = RegExp(r'^([0-9]+(?:\\.[0-9]+)?)$').firstMatch(normalized);\n      final score = double.tryParse(match?.group(1) ?? '');\n      if (score != null && score > 0 && score <= 10) return score;\n    }\n    return null;\n  }"
CANDIDATE_OLD="      if (score == null &&\n          label.localName == 'span' &&\n          !_hasAncestorTag(label, main, 'a') &&\n          label.querySelector('svg') != null) {\n        score = _scoreFromText(key);\n      }"
CANDIDATE_PROBE="      if (score == null &&\n          label.localName == 'span' &&\n          !_hasAncestorTag(label, main, 'a')) {\n        _debugDetailsScoreSvg++;\n        if (label.querySelector('svg') != null) {\n          _debugDetailsScoreParses++;\n          score = _scoreFromText(key);\n        }\n      }"
HIST="typedef _DetailsScoreWork = ({\n  int queries,\n  int svg,\n  int textReads,\n  int ancestorChecks,\n  int ancestorSteps,\n  int parses,\n});\n\nvoid _checkDetailsScoreWork(\n  _DetailsScoreWork before,\n  String phase,\n  int spans,\n) {\n  const scoreStock = bool.fromEnvironment('AW_WITANIME_DETAILS_SCORE_STOCK');\n  final after = WitanimeProvider.debugDetailsScoreWork;\n  final actual = (\n    queries: after.queries - before.queries,\n    svg: after.svg - before.svg,\n    textReads: after.textReads - before.textReads,\n    ancestorChecks: after.ancestorChecks - before.ancestorChecks,\n    ancestorSteps: after.ancestorSteps - before.ancestorSteps,\n    parses: after.parses - before.parses,\n  );\n  expect(actual, (\n    queries: scoreStock ? 1 : 0,\n    svg: scoreStock ? spans : spans - 1200,\n    textReads: 0,\n    ancestorChecks: scoreStock ? 0 : spans,\n    ancestorSteps: scoreStock ? 0 : spans,\n    parses: 0,\n  ), reason: phase);\n  debugPrintSynchronously(\n    'WITANIME_DETAILS_SCORE_C39 stock=$scoreStock phase=$phase '\n    'span_queries=${actual.queries} svg_probes=${actual.svg} '\n    'extra_text_reads=${actual.textReads} '\n    'ancestor_checks=${actual.ancestorChecks} '\n    'ancestor_steps=${actual.ancestorSteps} parses=${actual.parses}',\n  );\n}\n"

def exact(s,old,new):
    assert s.count(old)==1,(old,s.count(old))
    return s.replace(old,new)

def source(s,stock):
    assert all(s.count(x)==1 for x in (OLD if stock else NEW))
    ancestor="  static bool _hasAncestorTag(Element node, Element boundary, String tag) {"
    old=ancestor+"\n    for (\n      var parent = node.parent;\n      parent != null && parent != boundary;\n      parent = parent.parent\n    ) {\n      if (parent.localName == tag) return true;"
    s=exact(s,old,COUNTERS+"\n"+ANCESTOR)
    if stock:
        return exact(s,OLD[2],STOCK_SCORE)
    return exact(s,CANDIDATE_OLD,CANDIDATE_PROBE)

def raw(s):
    return exact(s,"_Work? _counts(WitanimeProvider provider) => null;","_Work? _counts(WitanimeProvider provider) =>\n    WitanimeProvider.debugDetailsScoreWork;")

def c39(s):
    s=exact(s,"void main() {",HIST+"\nvoid main() {")
    anchor="      final item = await provider.getDetails('/watch/work/1');"
    s=exact(s,anchor,"      final scoreBefore = WitanimeProvider.debugDetailsScoreWork;\n"+anchor)
    anchor="      debugPrintSynchronously(\n        'WITANIME_DETAILS_METADATA_FIXTURE"
    block="""      final scoreSpans = switch (scenario.phase) {
        'absent' => 1210,
        'unknown_both' => 1214,
        'completed_fallback' => 1211,
        'explicit_ongoing' => 1213,
        'explicit_upcoming' => 1212,
        'explicit_completed' => 1213,
        _ => throw StateError('Unexpected historical phase'),
      };
      _checkDetailsScoreWork(scoreBefore, scenario.phase, scoreSpans);
"""
    s=exact(s,anchor,block+anchor)
    anchor="    final before = _counts(provider);\n    await expectLater("
    s=exact(s,anchor,"    final scoreBefore = WitanimeProvider.debugDetailsScoreWork;\n"+anchor)
    anchor="    expect(_counts(provider), before);\n\n    phase = 3;"
    s=exact(s,anchor,"    expect(_counts(provider), before);\n    expect(WitanimeProvider.debugDetailsScoreWork, scoreBefore);\n\n    phase = 3;")
    anchor="    debugPrintSynchronously(\n      'WITANIME_DETAILS_METADATA_RETRY"
    return exact(s,anchor,"    _checkDetailsScoreWork(scoreBefore, 'retry', 1210);\n"+anchor)

def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--stock",action="store_true");args=ap.parse_args()
    originals={p:p.read_bytes() for p in (SOURCE,RAW,C39)}
    changes={SOURCE:source(originals[SOURCE].decode(),args.stock),RAW:raw(originals[RAW].decode()),C39:c39(originals[C39].decode())}
    try:
        for p,s in changes.items():p.write_text(s)
        flags=["--dart-define=AW_WITANIME_DETAILS_SCORE_STOCK=true"] if args.stock else []
        run=subprocess.run(["flutter","test","--no-pub","--reporter","expanded",*flags,*[str(p.relative_to(ROOT)) for p in (RAW,C39,*ADJ)]],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        for p,b in originals.items():p.write_bytes(b)
    print(run.stdout,end="")
    print(run.stderr,end="")
    run.check_returncode()
    for phase in ("absent","unknown_both","completed_fallback","explicit_ongoing","explicit_upcoming","explicit_completed","retry"):
        assert sum("WITANIME_DETAILS_SCORE_C39 " in line and f"phase={phase} " in line for line in run.stdout.splitlines())==1,phase

if __name__=="__main__":
    main()
