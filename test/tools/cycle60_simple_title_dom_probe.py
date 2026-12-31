#!/usr/bin/env python3
"""Measure actual Livewire simple-card queries/descendant visits with pinned CSS identity oracle."""
from pathlib import Path
import argparse, subprocess
ROOT=Path(__file__).resolve().parents[2]
SOURCE=ROOT/'lib/core/extensions/providers/anime3rb_provider.dart'
DIR=ROOT/'test/core/extensions/providers'
TEST=DIR/'anime3rb_simple_title_dom_work_test.dart'
WITNESS=DIR/'anime3rb_livewire_fragment_clone_test.dart'
FIELDS="""  static int debugSimpleTitleCssQueries = 0;
  static int debugSimpleTitleWalks = 0;
  static int debugSimpleTitleElementVisits = 0;

"""
STOCK_HELPERS="  static Element? _simpleTitleQueryForProbe(Element anchor, String selector) {\n    debugSimpleTitleCssQueries++;\n    return anchor.querySelector(selector);\n  }\n\n  static List<Element> _simpleTitleBadgesForProbe(Element anchor) {\n    debugSimpleTitleCssQueries++;\n    return anchor.querySelectorAll('.badge, span.badge');\n  }"
ORACLE="    // This is a validation-only identity comparison against the actual\n    // pinned html selectors, not counted as production queries.\n    final oracleHeading = anchor.querySelector('h4, h3, h2');\n    final oracleAlt = anchor.querySelector('h5');\n    final oracleImage = anchor.querySelector('img');\n    final oracleBadges = anchor.querySelectorAll('.badge, span.badge');\n    final actualBadges = badges ?? const <Element>[];\n    if (!identical(heading, oracleHeading) ||\n        !identical(altHeading, oracleAlt) ||\n        !identical(image, oracleImage) ||\n        actualBadges.length != oracleBadges.length) {\n      throw StateError('Simple title card selector identity mismatch');\n    }\n    for (var i = 0; i < actualBadges.length; i++) {\n      if (!identical(actualBadges[i], oracleBadges[i])) {\n        throw StateError('Simple title card ordered badge identity mismatch');\n      }\n    }"
COUNTS="List<int> _simpleProbe() => [\n  Anime3rbProvider.debugSimpleTitleCssQueries,\n  Anime3rbProvider.debugSimpleTitleWalks,\n  Anime3rbProvider.debugSimpleTitleElementVisits,\n];\n\nvoid _checkSimpleWork(List<int> before, String label, {required int cards}) {\n  const simpleStock = bool.fromEnvironment('AW_ANIME3RB_SIMPLE_TITLE_DOM_STOCK');\n  final after = _simpleProbe();\n  final delta = [for (var i = 0; i < after.length; i++) after[i] - before[i]];\n  // 64 standard valid cards of 17 elements each, plus the posterless first\n  // duplicate (16 elements); foreign/missing accepted link discarded.\n  final expected = cards == 0 ? [0, 0, 0] :\n      simpleStock ? [260, 0, 0] : [0, 65, 1104];\n  expect(delta, expected, reason: label);\n  debugPrintSynchronously(\n    'SIMPLE_TITLE_CANONICAL_COUNT stock=$simpleStock phase=$label '\n    'inner_css_queries=${delta[0]} walks=${delta[1]} '\n    'element_visits=${delta[2]}',\n  );\n}"
def exact(s,a,b):
    assert s.count(a)==1,(a,s.count(a))
    return s.replace(a,b)
def instrument(s,stock):
    a='  static List<MultimediaItem> _parseSimpleTitleCards(Element container, Uri base) {'
    s=exact(s,a,FIELDS+(STOCK_HELPERS+'\n\n' if stock else '')+a)
    if stock:
        i=s.index(a);j=s.index('\n  }\n',i)+4
        part=s[i:j]
        for old,new,num in [
            ("anchor.querySelector('h4, h3, h2')","_simpleTitleQueryForProbe(anchor, 'h4, h3, h2')",1),
            ("anchor.querySelector('img')","_simpleTitleQueryForProbe(anchor, 'img')",2),
            ("anchor.querySelector('h5')","_simpleTitleQueryForProbe(anchor, 'h5')",1),
            ("anchor.querySelectorAll('.badge, span.badge')","_simpleTitleBadgesForProbe(anchor)",1)]:
            assert part.count(old)==num,(old,part.count(old));part=part.replace(old,new)
    else:
        i=s.index('  }) _simpleTitleCardNodes(Element anchor) {');j=s.index('\n  }\n',i)+4
        part=s[i:j]
        a='        if (node is! Element) continue;'
        part=exact(part,a,a+'\n        debugSimpleTitleElementVisits++;')
        a='    visit(anchor);'
        part=exact(part,a,'    debugSimpleTitleWalks++;\n'+a+'\n'+ORACLE)
    return s[:i]+part+s[j:]
def instrument_test(s):
    return exact(s,'List<int>? _probe() => null;','''List<int>? _probe() => [
  Anime3rbProvider.debugSimpleTitleCssQueries,
  Anime3rbProvider.debugSimpleTitleWalks,
  Anime3rbProvider.debugSimpleTitleElementVisits,
];''')
def instrument_witness(s):
    s=exact(s,'void main() {',COUNTS+'\n\nvoid main() {')
    a='      final first = await fixture.provider.searchPage('
    s=exact(s,a,'      final simpleFirstBefore = _simpleProbe();\n'+a)
    a="      _check(fixture, first, fixture.provider.debugLivewireClonedElements - before, '$mode-first');"
    s=exact(s,a,a+"\n      _checkSimpleWork(simpleFirstBefore, '$mode-first', cards: mode == 'regular' ? 0 : 65);")
    a='      final second = await fixture.provider.searchPage('
    s=exact(s,a,'      final simpleSecondBefore = _simpleProbe();\n'+a)
    a="      _check(fixture, second, fixture.provider.debugLivewireClonedElements - prior, '$mode-next');"
    s=exact(s,a,a+"\n      _checkSimpleWork(simpleSecondBefore, '$mode-next', cards: mode == 'regular' ? 0 : 65);")
    a='    final recovered = await fixture.provider.searchPage('
    s=exact(s,a,'    final simpleRecoveredBefore = _simpleProbe();\n'+a)
    a="    _check(fixture, recovered, fixture.provider.debugLivewireClonedElements - before, '419-retry');"
    s=exact(s,a,a+"\n    _checkSimpleWork(simpleRecoveredBefore, '419-retry', cards: 65);\n    final simpleAfterRecovery = _simpleProbe();")
    a='    expect(fixture.provider.debugLivewireClonedElements, afterRecovered);'
    return exact(s,a,a+"\n    _checkSimpleWork(simpleAfterRecovery, 'empty_malformed_429', cards: 0);")
def main():
    p=argparse.ArgumentParser();p.add_argument('--stock',action='store_true');a=p.parse_args()
    orig={path:path.read_text() for path in [SOURCE,TEST,WITNESS]}
    try:
        SOURCE.write_text(instrument(orig[SOURCE],a.stock));TEST.write_text(instrument_test(orig[TEST]));WITNESS.write_text(instrument_witness(orig[WITNESS]))
        flags=['--dart-define=AW_ANIME3RB_SIMPLE_TITLE_DOM_STOCK=true'] if a.stock else []
        result=subprocess.run(['flutter','test','--no-pub',*flags,str(TEST.relative_to(ROOT)),str(WITNESS.relative_to(ROOT)),'--reporter','expanded'],cwd=ROOT,capture_output=True,text=True,timeout=420)
    finally:
        for path,original in orig.items():path.write_text(original)
    print(result.stdout,end='');print(result.stderr,end='');result.check_returncode()
    assert 'SIMPLE_TITLE_DOM_RESULT' in result.stdout and 'SIMPLE_TITLE_CANONICAL_COUNT' in result.stdout
if __name__=='__main__':main()
