#!/usr/bin/env python3
"""Measure actual normalization copy calls across real Hive bulk and autosaves."""
from pathlib import Path
import argparse, subprocess, re
ROOT=Path(__file__).resolve().parents[2]
SOURCE=ROOT/'lib/core/storage/manga_reading_repository.dart'
TEST=ROOT/'test/core/storage/manga_progress_integer_hydration_test.dart'
def exact(s,a,b):
    assert s.count(a)==1,(a,s.count(a))
    return s.replace(a,b)
def instrument(s):
    a='  MangaReadingProgress _normalize(MangaReadingProgress progress) {'
    i=s.index(a);j=s.index('\n  }\n',i)+4
    part=exact(s[i:j],a,a+'\n    c59NormalizeCalls++;')
    a='    return progress.copyWith(pageIndex: pageIndex, pageCount: pageCount);'
    part=exact(part,a,'    c59NormalizeCopies++;\n'+a)
    return s[:i]+part+s[j:]+'\nint c59NormalizeCalls=0,c59NormalizeCopies=0;\n'
def instrument_test(s):
    for phase,marker in [('BULK','MANGA_PROGRESS_INT'),('CHECKPOINT','C59_MANGA_CHECKPOINT'),('CLAMP','C59_MANGA_CLAMP')]:
        a=f'    // {marker}_TRACE_BEGIN'
        s=exact(s,a,a+'\n    c59NormalizeCalls=0; c59NormalizeCopies=0;')
        a=f'    // {marker}_TRACE_END'
        s=exact(s,a,a+f"\n    debugPrint('C59_MANGA_{phase}_WORK calls=$c59NormalizeCalls copies=$c59NormalizeCopies');")
    return s
def main():
    p=argparse.ArgumentParser();p.add_argument('--stock',action='store_true');a=p.parse_args()
    original,fixture=SOURCE.read_text(),TEST.read_text()
    output=''
    try:
        SOURCE.write_text(instrument(original));TEST.write_text(instrument_test(fixture))
        for name in ['reopened manga progress preserves visible and bulk-write wire across typed integer hydration','240 native manga checkpoints keep exact writes syncs and clamp behavior']:
            r=subprocess.run(['flutter','test','--no-pub',str(TEST.relative_to(ROOT)),'--plain-name',name,'--reporter','expanded'],cwd=ROOT,capture_output=True,text=True,timeout=360)
            print(r.stdout,end='');print(r.stderr,end='');r.check_returncode();output+=r.stdout
    finally:
        SOURCE.write_text(original);TEST.write_text(fixture)
    for phase, n, cand in [('BULK',600,0),('CHECKPOINT',240,0),('CLAMP',12,9)]:
        assert re.findall(f'C59_MANGA_{phase}_WORK calls=(\\d+) copies=(\\d+)',output)==[(str(n),str(n if a.stock else cand))],phase
    for marker in ['MANGA_PROGRESS_INT_WIRE','C59_MANGA_CHECKPOINT_WIRE','C59_MANGA_CLAMP_WIRE']:assert marker in output,marker
if __name__=='__main__':main()
