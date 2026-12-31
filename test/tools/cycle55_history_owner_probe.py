#!/usr/bin/env python3
"""Measure actual saveProgress owner-copy work at the original copy site."""
from pathlib import Path
import argparse, subprocess, re

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/core/storage/storage_service.dart'
TEST = ROOT / 'test/core/storage/history_open_snapshot_test.dart'

def exact(s, old, new):
    assert s.count(old) == 1, (old, s.count(old))
    return s.replace(old, new)

def instrument(s):
    start = s.index('  Future<void> saveProgress(')
    end = s.index('  static ({', start)
    part = exact(s[start:end], 'Map<dynamic, dynamic>.from(existing)', 'c55OwnerCopy(existing)')
    s = s[:start] + part + s[end:]
    # Insert top-level declarations after all imports / classes.
    return s + '''
int c55Copies = 0, c55Fields = 0;
Map<dynamic, dynamic> c55OwnerCopy(Map<dynamic, dynamic> raw) {
  final copy = Map<dynamic, dynamic>.from(raw);
  c55Copies++;
  c55Fields += copy.length;
  return copy;
}
'''

def instrument_test(s):
    a = "    debugPrintSynchronously('C53_HISTORY_OPEN_TRACE_BEGIN');"
    s = exact(s, a, a + '\n    c55Copies = 0; c55Fields = 0;')
    a = "    debugPrintSynchronously('C53_HISTORY_OPEN_TRACE_END');"
    return exact(s, a, a + "\n    debugPrintSynchronously('C55_HISTORY_OWNER_WORK copies=$c55Copies fields=$c55Fields');")

def main():
    p = argparse.ArgumentParser(); p.add_argument('--stock', action='store_true'); a = p.parse_args()
    orig, fixture = SOURCE.read_text(), TEST.read_text()
    try:
        SOURCE.write_text(instrument(orig)); TEST.write_text(instrument_test(fixture))
        result = subprocess.run(['flutter','test','--no-pub',str(TEST.relative_to(ROOT)),
            '--plain-name','real typed history rows retain exact episode-open progress and account marks over 480 opens',
            '--reporter','expanded'],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        SOURCE.write_text(orig); TEST.write_text(fixture)
    print(result.stdout,end=''); print(result.stderr,end=''); result.check_returncode()
    matches=re.findall(r'C55_HISTORY_OWNER_WORK copies=(\d+) fields=(\d+)',result.stdout)
    assert matches == ([('480','12000')] if a.stock else [('0','0')]), matches
    assert re.search(r'C53_HISTORY_OPEN_WIRE opens=480 maps=960 fields=24000 reads=1440 puts=960 accountOpens=480 normalizedSha=[a-f0-9]{64}',result.stdout), 'missing wire'
if __name__ == '__main__': main()
