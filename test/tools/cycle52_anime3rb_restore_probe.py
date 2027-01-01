#!/usr/bin/env python3
"""Count actual owned-profile map copies in a returning secure session."""
import argparse
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/core/account/anime3rb_account_models.dart'
TEST = ROOT / 'test/core/account/anime3rb_session_restore_projection_test.dart'
WITNESS = TEST.with_name('cycle52_anime3rb_restore_witness_test.dart')

def exact(s, old, new):
    assert s.count(old) == 1, old
    return s.replace(old, new)

def instrument(s, stock):
    if stock:
        for first,last in [('class Anime3rbWatchingProgress {','class Anime3rbNotificationItem {'),('class Anime3rbProfile {','class Anime3rbAccountSession {')]:
            start=s.index(first); end=s.index(last,start)
            part=s[start:end]
            part=exact(part,'Map<String, dynamic>.from(raw)','c52ProfileCopy(raw)')
            if first=='class Anime3rbProfile {':
                part=exact(part,'Map<String, dynamic>.from(countsRaw)','c52ProfileCopy(countsRaw)')
            s=s[:start]+part+s[end:]
    else:
        start=s.index('Map<String, dynamic> _profileJsonMap(')
        end=s.index('enum Anime3rbAuthAction',start)
        part=exact(s[start:end],'Map<String, dynamic>.from(raw)','c52ProfileCopy(raw)')
        s=s[:start]+part+s[end:]
    s=exact(s,'    return Anime3rbWatchingProgress(','    c52Hydrates++;\n    return Anime3rbWatchingProgress(')
    return exact(s,'enum Anime3rbAuthAction', '''int c52Copies = 0, c52Fields = 0, c52Hydrates = 0;
Map<String, dynamic> c52ProfileCopy(Map<dynamic, dynamic> raw) {
  final copy = Map<String, dynamic>.from(raw);
  c52Copies++;
  c52Fields += copy.length;
  return copy;
}

enum Anime3rbAuthAction''')

def instrument_test(s):
    start="    debugPrintSynchronously('C52_ANIME3RB_RESTORE_TRACE_BEGIN');"
    end="    debugPrintSynchronously('C52_ANIME3RB_RESTORE_TRACE_END');"
    s=exact(s,start,start+'\n    c52Copies = 0; c52Fields = 0; c52Hydrates = 0;')
    return exact(s,end,end+"\n    debugPrintSynchronously('C52_ANIME3RB_RESTORE_WORK copies=$c52Copies fields=$c52Fields hydrates=$c52Hydrates');")

def main():
    p=argparse.ArgumentParser();p.add_argument('--stock',action='store_true');a=p.parse_args()
    original=SOURCE.read_text()
    assert not WITNESS.exists()
    try:
        SOURCE.write_text(instrument(original,a.stock))
        WITNESS.write_text(instrument_test(TEST.read_text()))
        result=subprocess.run(['flutter','test','--no-pub',str(WITNESS.relative_to(ROOT)),
            '--plain-name','Anime3rb returning secure session restores owned profile JSON without changing credentials or local storage',
            '--reporter','expanded'], cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        SOURCE.write_text(original);WITNESS.unlink(missing_ok=True)
    print(result.stdout,end='');print(result.stderr,end='')
    result.check_returncode()
    rows=re.findall(r'^C52_ANIME3RB_RESTORE_WORK copies=(\d+) fields=(\d+) hydrates=(\d+)$',result.stdout,re.M)
    assert len(rows)==1,rows
    assert tuple(map(int,rows[0]))==((1202,6016,1200) if a.stock else (0,0,1200)),rows
    assert len(re.findall(r'^C52_ANIME3RB_RESTORE_WIRE rows=1200 maps=1202 fields=6016 reads=1 notifications=1 remoteReads=0 progressSha=[0-9a-f]{64}$',result.stdout,re.M))==1
if __name__=='__main__':
    main()
