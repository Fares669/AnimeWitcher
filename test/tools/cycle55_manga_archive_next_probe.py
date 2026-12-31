#!/usr/bin/env python3
"""Measure actual parser operations within MangaLek pagination only."""
from pathlib import Path
import argparse, subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/core/extensions/providers/animewitcher_manga_mapping.dart'
TEST = ROOT / 'test/core/extensions/providers/animewitcher_manga_archive_next_work_test.dart'

def exact(s, old, new):
    assert s.count(old) == 1, (old,s.count(old))
    return s.replace(old,new)

def instrument(s, stock):
    a='String? parseMangaLekArchiveNextPage('
    s=exact(s,a,'''int debugArchiveNextClassProbes = 0;
int debugArchiveNextRelProbes = 0;
int debugArchiveNextRelSplits = 0;
int debugArchiveNextLiteralChecks = 0;

'''+a)
    start=s.index(a); end=s.index('\n}\n',start)+2
    part=s[start:end]
    for anchor, counter in [
        ("    final cssClass = _attribute(attrs, 'class').toLowerCase();",'debugArchiveNextClassProbes'),
        ("    final rel = _attribute(attrs, 'rel').toLowerCase();",'debugArchiveNextRelProbes'),
        ("    final isNext =", 'debugArchiveNextRelSplits'),
    ]:
        part=exact(part,anchor,'    '+counter+'++;\n'+anchor)
    if not stock:
        a="    if (!attrs.toLowerCase().contains('next')) continue;"
        part=exact(part,a,'    debugArchiveNextLiteralChecks++;\n'+a)
    return s[:start]+part+s[end:]

def instrument_test(s):
    return exact(s,'_Counts? _counts() => null;','''_Counts? _counts() => (
  classes: debugArchiveNextClassProbes,
  rels: debugArchiveNextRelProbes,
  splits: debugArchiveNextRelSplits,
  hints: debugArchiveNextLiteralChecks,
);''')

def main():
    p=argparse.ArgumentParser(); p.add_argument('--stock',action='store_true'); a=p.parse_args()
    orig,fixture=SOURCE.read_text(),TEST.read_text()
    try:
        SOURCE.write_text(instrument(orig,a.stock)); TEST.write_text(instrument_test(fixture))
        flags=['--dart-define=AW_MANGA_ARCHIVE_NEXT_STOCK=true'] if a.stock else []
        result=subprocess.run(['flutter','test','--no-pub',*flags,str(TEST.relative_to(ROOT)),'--reporter','expanded'],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        SOURCE.write_text(orig); TEST.write_text(fixture)
    print(result.stdout,end=''); print(result.stderr,end=''); result.check_returncode()
    assert result.stdout.count('MANGA_ARCHIVE_NEXT_WORK stock=')==2
    assert result.stdout.count('MANGA_ARCHIVE_NEXT_PARSER stock=')==5
if __name__=='__main__': main()
