#!/usr/bin/env python3
"""Count actual episode DOM projection callsites without altering selectors."""
from pathlib import Path
import argparse,subprocess

ROOT=Path(__file__).resolve().parents[2]
SOURCE=ROOT/'lib/core/extensions/providers/anime3rb_provider.dart'
TEST=ROOT/'test/core/extensions/providers/anime3rb_episode_dom_work_test.dart'

def exact(s,old,new):
    assert s.count(old)==1,old
    return s.replace(old,new)

def instrument(s,stock):
    a='class Anime3rbProvider extends AnimeWitcherProvider {'
    s=exact(s,a,a+'''
  static int debugEpisodeCssQueries = 0;
  static int debugEpisodeDomElements = 0;
  static int debugEpisodeDomAncestors = 0;''')
    if stock:
        start=s.index('  static List<Episode> _episodes(')
        end=s.index('\n  }',start)+4
        part=s[start:end]
        for anchor in ['      final epLabel =','      final epTitle = _text(anchor.querySelector(\'.video-data p\'));','      final poster = _image(anchor.querySelector(\'img\'), work);']:
            part=exact(part,anchor,'      debugEpisodeCssQueries++;\n'+anchor)
    else:
        start=s.index('  static ({Element? label, Element? title, Element? image}) _episodeCardNodes(')
        end=s.index('  static List<Episode> _episodes(',start)
        part=s[start:end]
        a='    for (Element? node = anchor; node != null; node = node.parent) {'
        part=exact(part,a,a+'\n      debugEpisodeDomAncestors++;')
        a='        if (node is! Element) continue;'
        part=exact(part,a,a+'\n        debugEpisodeDomElements++;')
    return s[:start]+part+s[end:]

def instrument_test(s):
    return exact(s,'_Work? _work() => null;','''_Work? _work() => (
  selectors: Anime3rbProvider.debugEpisodeCssQueries,
  elements: Anime3rbProvider.debugEpisodeDomElements,
  ancestors: Anime3rbProvider.debugEpisodeDomAncestors,
);''')

def main():
    p=argparse.ArgumentParser();p.add_argument('--stock',action='store_true');a=p.parse_args()
    original=SOURCE.read_text();fixture=TEST.read_text()
    try:
        SOURCE.write_text(instrument(original,a.stock))
        TEST.write_text(instrument_test(fixture))
        flags=['--dart-define=AW_ANIME3RB_EPISODE_DOM_STOCK=true'] if a.stock else []
        result=subprocess.run(['flutter','test','--no-pub',*flags,str(TEST.relative_to(ROOT)),
            '--reporter','expanded'],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        SOURCE.write_text(original);TEST.write_text(fixture)
    print(result.stdout,end='');print(result.stderr,end='')
    result.check_returncode()
if __name__=='__main__':
    main()
