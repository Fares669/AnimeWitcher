#!/usr/bin/env python3
"""Measure actual nonempty Firestore reference path split/filter lists."""
from pathlib import Path
import argparse, subprocess, re
ROOT=Path(__file__).resolve().parents[2]
SOURCE=ROOT/'lib/core/account/animewitcher_account_service.dart'
TEST=ROOT/'test/core/account/animewitcher_manga_library_sync_test.dart'
def exact(s,a,b):
    assert s.count(a)==1,(a,s.count(a))
    return s.replace(a,b)
def instrument(s,stock):
    a='String _lastPathSegment(String value) {'
    i=s.index(a);j=s.index('\n}\n',i)+2
    part=exact(s[i:j],a,a+'\n  c58Calls++;')
    if stock:
        a="final parts = value.split('/').where((part) => part.isNotEmpty).toList();"
        part=exact(part,a,"final split=value.split('/'); c58SplitLists++; c58SplitSlots+=split.length; final parts=split.where((part)=>part.isNotEmpty).toList(); c58FilteredLists++; c58FilteredSlots+=parts.length;")
    return s[:i]+part+s[j:]+'\nint c58Calls=0,c58SplitLists=0,c58SplitSlots=0,c58FilteredLists=0,c58FilteredSlots=0;\n'
def instrument_test(s):
    a='    // MANGA_FALLBACK_SEGMENTS_TRACE_BEGIN'
    s=exact(s,a,a+'\n    c58Calls=0; c58SplitLists=0; c58SplitSlots=0; c58FilteredLists=0; c58FilteredSlots=0;')
    a='    // MANGA_FALLBACK_SEGMENTS_TRACE_END'
    return exact(s,a,a+"\n    debugPrint('C58_REFERENCE_PATH_WORK calls=$c58Calls splitLists=$c58SplitLists splitSlots=$c58SplitSlots filteredLists=$c58FilteredLists filteredSlots=$c58FilteredSlots');")
def main():
    p=argparse.ArgumentParser();p.add_argument('--stock',action='store_true');a=p.parse_args();orig,fixture=SOURCE.read_text(),TEST.read_text()
    try:
        SOURCE.write_text(instrument(orig,a.stock));TEST.write_text(instrument_test(fixture))
        result=subprocess.run(['flutter','test','--no-pub',str(TEST.relative_to(ROOT)),'--plain-name','reopened native manga library projects ten locally resolved pages','--reporter','expanded'],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        SOURCE.write_text(orig);TEST.write_text(fixture)
    print(result.stdout,end='');print(result.stderr,end='');result.check_returncode()
    expected=('1197','1197','2394','1197','2394') if a.stock else ('1197','0','0','0','0')
    assert re.findall(r'C58_REFERENCE_PATH_WORK calls=(\d+) splitLists=(\d+) splitSlots=(\d+) filteredLists=(\d+) filteredSlots=(\d+)',result.stdout)==[expected]
    assert 'MANGA_FALLBACK_SEGMENTS_WIRE' in result.stdout
if __name__=='__main__':main()
