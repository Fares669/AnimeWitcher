#!/usr/bin/env python3
"""Measure actual fixed public provider SHA calls in real reopened Hive history."""
from pathlib import Path
import argparse, subprocess, re
ROOT=Path(__file__).resolve().parents[2]
SOURCE=ROOT/'lib/core/services/download_v2/download_v2_identity.dart'
TEST=ROOT/'test/core/storage/history_item_lookup_test.dart'

def exact(s,old,new):
    assert s.count(old)==1,(old,s.count(old))
    return s.replace(old,new)
def instrument(s,stock):
    if stock:
        a='return sha256.convert(utf8.encode(id)).toString();'
        s=exact(s,a,'c56ProviderHashes++; '+a)
    else:
        a='String _hashProviderScopeV2(String id) =>\n    sha256.convert(utf8.encode(id)).toString();'
        s=exact(s,a,'String _hashProviderScopeV2(String id) { c56ProviderHashes++; return sha256.convert(utf8.encode(id)).toString(); }')
    return s+'\nint c56ProviderHashes = 0;\n'
def instrument_test(s):
    for phase in ['COLD','WARM']:
        a=f"debugPrintSynchronously('C56_PROVIDER_SCOPE_{phase}_BEGIN');"
        s=exact(s,a,a+'\n    c56ProviderHashes = 0;')
        a=f"debugPrintSynchronously('C56_PROVIDER_SCOPE_{phase}_END');"
        s=exact(s,a,a+f"\n    debugPrintSynchronously('C56_PROVIDER_SCOPE_{phase}_WORK hashes=$c56ProviderHashes');")
    return s
def main():
    p=argparse.ArgumentParser();p.add_argument('--stock',action='store_true');a=p.parse_args()
    original,fixture=SOURCE.read_text(),TEST.read_text()
    try:
        SOURCE.write_text(instrument(original,a.stock));TEST.write_text(instrument_test(fixture))
        result=subprocess.run(['flutter','test','--no-pub',str(TEST.relative_to(ROOT)),'--plain-name','reopened built-in provider history preserves 2400 warm episode lookups','--reporter','expanded'],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        SOURCE.write_text(original);TEST.write_text(fixture)
    print(result.stdout,end='');print(result.stderr,end='');result.check_returncode()
    for phase,expected in [('COLD',4 if a.stock else 2),('WARM',2400 if a.stock else 0)]:
        assert re.findall(f'C56_PROVIDER_SCOPE_{phase}_WORK hashes=(\\d+)',result.stdout)==[str(expected)],phase
    assert 'C56_PROVIDER_SCOPE_WIRE coldQueries=2 warmQueries=2400 persistedRows=4' in result.stdout
if __name__=='__main__':main()
