#!/usr/bin/env python3
"""Count actual Witanime pending item top-level map copies and hydrations."""
from pathlib import Path
import argparse,re,subprocess

ROOT=Path(__file__).resolve().parents[2]
SOURCE=ROOT/'lib/core/storage/witanime_library_service.dart'
TEST=ROOT/'test/core/account/witanime_account_and_library_test.dart'
WITNESS=TEST.with_name('cycle54_witanime_pending_witness_test.dart')

def exact(s,old,new):
    assert s.count(old)==1,old
    return s.replace(old,new)

def instrument(s):
    a=s.index('class WitanimePendingMutation {')
    b=s.index('class WitanimeSyncSnapshot {',a)
    part=s[a:b]
    part=exact(part,'Map<String, dynamic>.from(itemRaw)','c54PendingCopy(itemRaw)')
    part=exact(part,'    return WitanimePendingMutation(','    c54Hydrates++;\n    return WitanimePendingMutation(')
    return s[:a]+'''int c54Copies = 0, c54Fields = 0, c54Hydrates = 0;
Map<String, dynamic> c54PendingCopy(Map<dynamic, dynamic> raw) {
  final copy = Map<String, dynamic>.from(raw);
  c54Copies++;
  c54Fields += copy.length;
  return copy;
}

'''+part+s[b:]

def instrument_test(s):
    a='    // C54_WITANIME_PENDING_TRACE_BEGIN'
    b='    // C54_WITANIME_PENDING_TRACE_END'
    s=exact(s,a,a+'\n    c54Copies = 0; c54Fields = 0; c54Hydrates = 0;')
    return exact(s,b,b+"\n    debugPrint('C54_WITANIME_PENDING_WORK hydrates=$c54Hydrates copies=$c54Copies fields=$c54Fields');")

def main():
    p=argparse.ArgumentParser();p.add_argument('--stock',action='store_true');a=p.parse_args()
    original=SOURCE.read_text()
    assert not WITNESS.exists()
    try:
        SOURCE.write_text(instrument(original))
        WITNESS.write_text(instrument_test(TEST.read_text()))
        result=subprocess.run(['flutter','test','--no-pub',str(WITNESS.relative_to(ROOT)),
           '--plain-name','Witanime drains 240 reopened pending edits with exact per-ACK wire',
           '--reporter','expanded'],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        SOURCE.write_text(original);WITNESS.unlink(missing_ok=True)
    print(result.stdout,end='');print(result.stderr,end='')
    result.check_returncode()
    rows=re.findall(r'^C54_WITANIME_PENDING_WORK hydrates=(\d+) copies=(\d+) fields=(\d+)$',result.stdout,re.M)
    wire=re.findall(r'^C54_WITANIME_PENDING_WIRE edits=240 hydrates=29160 fieldsPerItem=(\d+) pendingReads=241 pendingWrites=240 entryReads=240 entryWrites=4 requests=240 writesSha=[0-9a-f]{64} requestsSha=[0-9a-f]{64} reopenedSha=[0-9a-f]{64} otherSha=[0-9a-f]{64}$',result.stdout,re.M)
    assert len(rows)==len(wire)==1,(rows,wire)
    assert tuple(map(int,rows[0]))==((29160,29160,29160*int(wire[0])) if a.stock else (29160,0,0)),rows
if __name__=='__main__':
    main()
