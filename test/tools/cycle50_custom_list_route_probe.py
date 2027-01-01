#!/usr/bin/env python3
"""Count actual route-filter work during the paired reopened Hive workload."""
import argparse
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/features/library/domain/custom_library_list.dart'
TEST = ROOT / 'test/features/library/domain/custom_lists_storage_materialization_test.dart'
WITNESS = TEST.with_name('cycle50_custom_list_route_witness_test.dart')
FIELDS = ['c50RouteReads', 'c50RouteNonempty', 'c50FilteredLists',
          'c50FilteredRefs', 'c50StoredHydrates']

def exact(s, old, new):
    assert s.count(old) == 1, old
    return s.replace(old, new)

def instrument(s, stock):
    decl = '\n'.join(f'int {field} = 0;' for field in FIELDS)
    s = exact(s, 'String? _nativeCustomListAnimeId(String url) {',
              decl + '\n\nString? _nativeCustomListAnimeId(String url) {')
    if stock:
        anchor = '  final segments = uri.pathSegments.where((value) => value.isNotEmpty).toList();'
        s = exact(s, anchor, anchor + '\n  c50RouteReads++;\n  c50RouteNonempty += segments.length;\n  c50FilteredLists++;\n  c50FilteredRefs += segments.length;')
    else:
        anchor = "  if (count != 2 || first.toLowerCase() != 'watch') {"
        s = exact(s, anchor, '  c50RouteReads++;\n  c50RouteNonempty += count;\n' + anchor)
    return exact(s, '  return MultimediaItem(\n    title: trimmedTitle,',
                 '  c50StoredHydrates++;\n  return MultimediaItem(\n    title: trimmedTitle,')

def instrument_test(s):
    begin = '    // CUSTOM_LIST_HYDRATION_TRACE_BEGIN'
    end = '    // CUSTOM_LIST_HYDRATION_TRACE_END'
    s = exact(s, begin, begin + '\n' + '\n'.join(f'    {field} = 0;' for field in FIELDS))
    return exact(s, end, end + "\n    debugPrint('C50_CUSTOM_LIST_ROUTE_WORK reads=$c50RouteReads nonempty=$c50RouteNonempty copiedLists=$c50FilteredLists copiedRefs=$c50FilteredRefs hydrates=$c50StoredHydrates');")

def main():
    p = argparse.ArgumentParser()
    p.add_argument('--stock', action='store_true')
    a = p.parse_args()
    original = SOURCE.read_text()
    assert not WITNESS.exists()
    try:
        SOURCE.write_text(instrument(original, a.stock))
        WITNESS.write_text(instrument_test(TEST.read_text()))
        result = subprocess.run(['flutter', 'test', '--no-pub', str(WITNESS.relative_to(ROOT)),
                                 '--plain-name', 'reopened Hive custom-list restore and serialized edits hydrate each stored title once',
                                 '--reporter', 'expanded'], cwd=ROOT, capture_output=True, text=True, timeout=360)
    finally:
        SOURCE.write_text(original)
        WITNESS.unlink(missing_ok=True)
    print(result.stdout, end='')
    print(result.stderr, end='')
    result.check_returncode()
    rows = re.findall(r'^C50_CUSTOM_LIST_ROUTE_WORK reads=(\d+) nonempty=(\d+) copiedLists=(\d+) copiedRefs=(\d+) hydrates=(\d+)$', result.stdout, re.M)
    assert len(rows) == 1, rows
    assert tuple(map(int, rows[0])) == (14400, 28800, 14400 if a.stock else 0, 28800 if a.stock else 0, 14400), rows
    assert len(re.findall(r'^CUSTOM_LIST_HYDRATION_WIRE reads=6 acceptedRows=14400 inputRows=14520 sha=[0-9a-f]{64}$',result.stdout,re.M)) == 1
if __name__ == '__main__':
    main()
