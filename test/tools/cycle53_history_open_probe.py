#!/usr/bin/env python3
"""Measure only actual history-open shallow snapshots, not saveProgress."""
import argparse
from pathlib import Path
import re
import subprocess

ROOT=Path(__file__).resolve().parents[2]
SOURCE=ROOT/'lib/core/storage/storage_service.dart'
TEST=ROOT/'test/core/storage/history_open_snapshot_test.dart'
WITNESS=TEST.with_name('cycle53_history_open_witness_test.dart')

def exact(s,old,new):
    assert s.count(old)==1,old
    return s.replace(old,new)

def instrument(s,stock):
    if stock:
        a=s.index('  Future<void> recordHistoryOpen(')
        b=s.index('  Future<void> saveContinueWatchingProgress(',a)
        chunk=s[a:b]
        for name in ('mainRaw','episodeRaw'):
            chunk=exact(chunk,f'Map<String, dynamic>.from({name})',f'c53OpenCopy({name})')
    else:
        a=s.index('  }) _historyOpenSnapshot(Object? raw) {')
        b=s.index('  Future<void> recordHistoryOpen(',a)
        chunk=s[a:b]
        chunk=exact(chunk,'  }) _historyOpenSnapshot(Object? raw) {',
                    '  }) _historyOpenSnapshot(Object? raw) {\n    if (raw is Map) c53Captures++;')
        chunk=exact(chunk,'Map<String, dynamic>.from(raw)','c53OpenCopy(raw)')
    s=s[:a]+chunk+s[b:]
    return exact(s,'class StorageService {','''int c53Maps = 0, c53Fields = 0, c53Captures = 0;
Map<String, dynamic> c53OpenCopy(Map<dynamic, dynamic> raw) {
  final copy = Map<String, dynamic>.from(raw);
  c53Maps++;
  c53Fields += copy.length;
'''+('  c53Captures++;\n' if stock else '')+'''  return copy;
}

class StorageService {''')

def instrument_test(s):
    a="    debugPrintSynchronously('C53_HISTORY_OPEN_TRACE_BEGIN');"
    b="    debugPrintSynchronously('C53_HISTORY_OPEN_TRACE_END');"
    s=exact(s,a,a+'\n    c53Captures = 0; c53Maps = 0; c53Fields = 0;')
    return exact(s,b,b+"\n    debugPrintSynchronously('C53_HISTORY_OPEN_WORK captures=$c53Captures maps=$c53Maps fields=$c53Fields');")

def main():
    p=argparse.ArgumentParser();p.add_argument('--stock',action='store_true');a=p.parse_args()
    original=SOURCE.read_text()
    assert not WITNESS.exists()
    try:
        SOURCE.write_text(instrument(original,a.stock))
        WITNESS.write_text(instrument_test(TEST.read_text()))
        result=subprocess.run(['flutter','test','--no-pub',str(WITNESS.relative_to(ROOT)),
            '--plain-name','real typed history rows retain exact episode-open progress and account marks over 480 opens',
            '--reporter','expanded'],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        SOURCE.write_text(original);WITNESS.unlink(missing_ok=True)
    print(result.stdout,end='');print(result.stderr,end='')
    result.check_returncode()
    rows=re.findall(r'^C53_HISTORY_OPEN_WORK captures=(\d+) maps=(\d+) fields=(\d+)$', result.stdout, re.M)
    assert len(rows)==1,rows
    assert tuple(map(int,rows[0]))==((960,960,24000) if a.stock else (960,0,0)),rows
    assert len(re.findall(r'^C53_HISTORY_OPEN_WIRE opens=480 maps=960 fields=24000 reads=1440 puts=960 accountOpens=480 normalizedSha=[0-9a-f]{64}$',result.stdout,re.M))==1
if __name__=='__main__':
    main()
