#!/usr/bin/env python3
"""Measure actual parent-route URI parsing in reopened real Hive membership."""
from pathlib import Path
import argparse, subprocess, re
ROOT=Path(__file__).resolve().parents[2]
SOURCE=ROOT/'lib/core/account/animewitcher_sync_ids.dart'
TEST=ROOT/'test/core/account/animewitcher_watched_snapshot_reuse_test.dart'
def exact(s,a,b):
    assert s.count(a)==1,(a,s.count(a))
    return s.replace(a,b)
def instrument(s):
    a='  static String? animeIdFromUrl(String rawUrl) {'
    i=s.index(a);j=s.index('\n  }\n',i)+4
    part=exact(s[i:j],a,a+'\n    c57ParentCalls++;')
    a='    final uri = safeTryParseUri(rawUrl);'
    part=exact(part,a,'    c57ParentParses++;\n'+a)
    return s[:i]+part+s[j:]+'\nint c57ParentCalls=0,c57ParentParses=0;\n'
def instrument_test(s):
    a='    // EPISODE_ROUTE_SPLIT_TRACE_BEGIN'
    s=exact(s,a,a+'\n    c57ParentCalls=0; c57ParentParses=0;')
    a='    // EPISODE_ROUTE_SPLIT_TRACE_END'
    return exact(s,a,a+"\n    debugPrint('C57_PARENT_ROUTE_WORK calls=$c57ParentCalls parses=$c57ParentParses');")
def main():
    p=argparse.ArgumentParser();p.add_argument('--stock',action='store_true');a=p.parse_args()
    orig,fixture=SOURCE.read_text(),TEST.read_text()
    try:
        SOURCE.write_text(instrument(orig));TEST.write_text(instrument_test(fixture))
        result=subprocess.run(['flutter','test','--no-pub',str(TEST.relative_to(ROOT)),'--plain-name','reopened episode routes preserve cached and pending membership and exact durable IDs','--reporter','expanded'],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        SOURCE.write_text(orig);TEST.write_text(fixture)
    print(result.stdout,end='');print(result.stderr,end='');result.check_returncode()
    assert re.findall(r'C57_PARENT_ROUTE_WORK calls=(\d+) parses=(\d+)',result.stdout)==[('12000','12000' if a.stock else '0')]
    assert 'EPISODE_ROUTE_SPLIT_WIRE' in result.stdout and 'EPISODE_ROUTE_MUTATION_WIRE' in result.stdout
if __name__=='__main__':main()
