#!/usr/bin/env python3
"""Observe actual Witanime shelf decode, map insertion and selection work."""
import argparse
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/core/storage/witanime_library_service.dart'
TEST = ROOT / 'test/core/account/witanime_account_and_library_test.dart'
WITNESS = TEST.with_name('cycle71_witanime_shelf_projection_witness_test.dart')
FIELDS = [
    'c71ShelfDecodes', 'c71ShelfKeyVisits', 'c71ShelfValueVisits',
    'c71ShelfHydrated', 'c71ShelfMapInserts', 'c71ShelfSelected',
    'c71ShelfSorts', 'c71ShelfComparisons',
]


def exact(source, old, new):
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new)


def source_probe(source, stock):
    anchor = 'class WitanimeLibraryService extends ChangeNotifier {'
    source = exact(source, anchor, '\n'.join(f'int {field} = 0;' for field in FIELDS) + '\n\n' + anchor)
    anchor = '      final decoded = _entriesDecoder.convert(raw);'
    assert source.count(anchor) == (1 if stock else 2)
    source = source.replace(anchor, '      c71ShelfDecodes++;\n' + anchor)
    anchor = '''      for (final entry in decoded.entries) {
        final parsed = WitanimeStoredLibraryEntry._fromJson('''
    source = exact(source, anchor, '''      for (final entry in decoded.entries) {
        c71ShelfKeyVisits++;
        final parsed = WitanimeStoredLibraryEntry._fromJson(''')
    anchor = '        if (parsed != null) result[entry.key.toString()] = parsed;'
    source = exact(source, anchor, '''        if (parsed != null) {
          c71ShelfHydrated++;
          result[entry.key.toString()] = parsed;
          c71ShelfMapInserts++;
        }''')
    if not stock:
        anchor = '''      for (final row in decoded.values) {
        final parsed = WitanimeStoredLibraryEntry._fromJson('''
        source = exact(source, anchor, '''      for (final row in decoded.values) {
        c71ShelfValueVisits++;
        final parsed = WitanimeStoredLibraryEntry._fromJson(''')
        anchor = '        if (parsed != null && _matchesShelf(parsed, category)) {'
        source = exact(source, anchor, '        if (parsed != null) c71ShelfHydrated++;\n' + anchor)
    anchor = '''      ..sort((a, b) => b.updatedAtMillis.compareTo(a.updatedAtMillis));
    return [for (final entry in entries) entry.item];'''
    return exact(source, anchor, '''      ..sort((a, b) {
        c71ShelfComparisons++;
        return b.updatedAtMillis.compareTo(a.updatedAtMillis);
      });
    c71ShelfSorts++;
    c71ShelfSelected += entries.length;
    return [for (final entry in entries) entry.item];''')


def test_probe(source):
    for prefix, phase in [('WITANIME_OWNED_ROWS_READ', 'C39_READ'),
                          ('WITANIME_OWNED_ROWS_MUTATION', 'C39_MUTATION'),
                          ('C71_WITANIME_DUPLICATE', 'DUPLICATE'),
                          ('C71_WITANIME_CUSTOM', 'CUSTOM'),
                          ('C71_WITANIME_CUSTOM_ERROR', 'CUSTOM_ERROR')]:
        begin = f'    // {prefix}_TRACE_BEGIN'
        end = f'    // {prefix}_TRACE_END'
        source = exact(source, begin, begin + '\n' + '\n'.join(f'    {field} = 0;' for field in FIELDS))
        values = ' '.join(f'${field}' for field in FIELDS)
        source = exact(source, end, end + f"\n    debugPrintSynchronously('C71_WITANIME_SHELF_WORK {phase} {values}');")
    return source


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--stock', action='store_true')
    args = parser.parse_args()
    original = SOURCE.read_text()
    assert not WITNESS.exists()
    try:
        SOURCE.write_text(source_probe(original, args.stock))
        WITNESS.write_text(test_probe(TEST.read_text()))
        result = subprocess.run([
            'flutter', 'test', '--no-pub', str(WITNESS.relative_to(ROOT)),
            '--name', 'reopened Witanime shelves and local writes retain exact owned row wire|Witanime shelf projection preserves ties, duplicate and reviver keys|Witanime public and injected maps retain defensive copies and malformed-row behavior',
            '--reporter', 'expanded',
        ], cwd=ROOT, capture_output=True, text=True, timeout=360)
    finally:
        SOURCE.write_text(original)
        WITNESS.unlink(missing_ok=True)
    print(result.stdout, end='')
    print(result.stderr, end='')
    result.check_returncode()
    work = re.findall(r'^C71_WITANIME_SHELF_WORK (\w+) ' + ' '.join([r'(\d+)'] * len(FIELDS)) + '$', result.stdout, re.M)
    assert len(work) == 5, work
    actual = {phase: tuple(map(int, counts)) for phase, *counts in work}
    expected = {
        # decodes, keyed/value visits, successful hydrated models, map
        # insertions, final selected entries, sort calls. Comparator counts
        # (last observed column) are compared across exact paired runs.
        'C39_READ': (12, 7224, 0, 7200, 7200, 2250, 12) if args.stock else (12, 0, 7224, 7200, 0, 2250, 12),
        'C39_MUTATION': (4, 2402, 0, 2400, 2400, 0, 0),
        'DUPLICATE': (4, 332, 0, 328, 328, 103, 4) if args.stock else (4, 0, 332, 328, 0, 103, 4),
        'CUSTOM': (4, 20, 0, 16, 16, 4, 4),
        'CUSTOM_ERROR': (1, 5, 0, 4, 3, 0, 1),
    }
    assert actual.keys() == expected.keys(), actual
    for phase, counts in expected.items():
        assert actual[phase][:-1] == counts, (phase, actual[phase], counts)
        assert (actual[phase][-1] > 0) == (phase in ('C39_READ', 'DUPLICATE', 'CUSTOM')), (phase, actual[phase])
    assert len(re.findall(r'^WITANIME_OWNED_ROWS_WIRE rows=600 reads=12 mutationReads=4 writes=6 fieldsPerPass=\d+ shelvesSha=[0-9a-f]{64} writesSha=[0-9a-f]{64} reopenedSha=[0-9a-f]{64} otherSha=[0-9a-f]{64}$', result.stdout, re.M)) == 1
    assert len(re.findall(r'^C71_WITANIME_SHELF_WIRE rows=82 raw=[0-9a-f]{64} cards=[0-9a-f]{64} custom=[0-9a-f]{64} other=[0-9a-f]{64}$', result.stdout, re.M)) == 1


if __name__ == '__main__':
    main()
