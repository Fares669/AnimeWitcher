#!/usr/bin/env python3
"""Count actual persisted Anime3rb shelf timestamp comparisons; no timing estimate."""
import argparse
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/core/storage/anime3rb_library_service.dart'
TEST = ROOT / 'test/core/storage/anime3rb_library_sync_test.dart'
WITNESS = TEST.with_name('cycle70_anime3rb_shelf_sort_witness_test.dart')
FIELDS = [
    'c70ShelfSorts', 'c70ShelfComparisons', 'c70ShelfChecks',
    'c70ShelfDirectRuns', 'c70ShelfReversedRuns', 'c70ShelfRows',
]


def exact(source, old, new):
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new)


def source_probe(source, stock):
    anchor = 'class Anime3rbLibraryService extends ChangeNotifier {'
    source = exact(source, anchor, '\n'.join(f'int {field} = 0;' for field in FIELDS) + '\n\n' + anchor)
    if stock:
        anchor = '''      final entries = _decodeEntries(raw, itemJson: itemJson).entries.toList()
        ..sort(
          (a, b) => b.value.updatedAtMillis.compareTo(a.value.updatedAtMillis),
        );'''
        source = exact(source, anchor, '''      final entries = _decodeEntries(raw, itemJson: itemJson).entries.toList();
      c70ShelfSorts++;
      entries.sort((a, b) {
        c70ShelfComparisons++;
        return b.value.updatedAtMillis.compareTo(a.value.updatedAtMillis);
      });''')
    else:
        anchor = '      final direction = previous.compareTo(second);'
        source = exact(source, anchor, '      c70ShelfChecks++;\n' + anchor)
        anchor = '          final order = previous.compareTo(next);'
        source = exact(source, anchor, '          c70ShelfChecks++;\n' + anchor)
        anchor = '        if (monotonic) return direction > 0 ? entries : entries.reversed;'
        source = exact(source, anchor, '''        if (monotonic) {
          if (direction > 0) {
            c70ShelfDirectRuns++;
            return entries;
          }
          c70ShelfReversedRuns++;
          return entries.reversed;
        }''')
        anchor = '''    return entries
      ..sort(
        (a, b) => b.value.updatedAtMillis.compareTo(a.value.updatedAtMillis),
      );'''
        source = exact(source, anchor, '''    c70ShelfSorts++;
    return entries..sort((a, b) {
      c70ShelfComparisons++;
      return b.value.updatedAtMillis.compareTo(a.value.updatedAtMillis);
    });''')
    anchor = '      for (final entry in entries) {\n        final row = itemJson[entry.key]!;'
    return exact(source, anchor, '      for (final entry in entries) {\n        c70ShelfRows++;\n        final row = itemJson[entry.key]!;')


def test_probe(source):
    for marker, phase, indent in [('COLD', 'C25_COLD', '    '),
                                  ('MUTATION', 'C25_MUTATION', '    '),
                                  ('CASE', '$phase', '      ')]:
        begin = f'{indent}// C70_SHELF_{marker}_TRACE_BEGIN'
        end = f'{indent}// C70_SHELF_{marker}_TRACE_END'
        source = exact(source, begin, begin + '\n' + '\n'.join(f'{indent}{field} = 0;' for field in FIELDS))
        values = ' '.join(f'${field}' for field in FIELDS)
        source = exact(source, end, end + f"\n{indent}debugPrintSynchronously('C70_SHELF_WORK {phase} {values}');")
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
            '--name', 'Anime3rb reopened shelves (and mutations reuse only owned decoded maps|preserve exact timestamp and tie order)',
            '--reporter', 'expanded',
        ], cwd=ROOT, capture_output=True, text=True, timeout=360)
    finally:
        SOURCE.write_text(original)
        WITNESS.unlink(missing_ok=True)
    print(result.stdout, end='')
    print(result.stderr, end='')
    result.check_returncode()
    work = re.findall(r'^C70_SHELF_WORK (\w+) (\d+) (\d+) (\d+) (\d+) (\d+) (\d+)$', result.stdout, re.M)
    expected = {
        # rows, candidate run checks, direct/reversed runs
        'C25_COLD': (600, 599, 0, 1),
        'C25_MUTATION': (600, 2, 0, 0),
        'DESCENDING': (600, 599, 1, 0),
        'WARM': (0, 0, 0, 0),
        'ASCENDING': (600, 599, 0, 1),
        'LATE_TIE': (600, 599, 0, 0),
        'MIXED': (600, 9, 0, 0),
        'LATE_MIXED': (600, 599, 0, 0),
        'SMALL': (63, 0, 0, 0),
        'BOUNDARY': (64, 63, 1, 0),
        'TIED': (600, 1, 0, 0),
        'RESTORED_TIED': (600, 1, 0, 0),
    }
    assert len(work) == len(expected), work
    actual = {phase: tuple(map(int, counts)) for phase, *counts in work}
    assert actual.keys() == expected.keys(), actual
    for phase, (rows, checks, direct, reversed_runs) in expected.items():
        sorts, comparisons, measured_checks, measured_direct, measured_reverse, measured_rows = actual[phase]
        assert measured_rows == rows, (phase, actual[phase])
        if args.stock:
            assert (sorts, measured_checks, measured_direct, measured_reverse) == (int(rows > 0), 0, 0, 0), actual
            if direct or reversed_runs:
                assert comparisons > checks, (phase, actual[phase])
        else:
            assert (sorts, measured_checks, measured_direct, measured_reverse) == (int(rows > 0 and not (direct or reversed_runs)), checks, direct, reversed_runs), actual
        assert (comparisons > 0) == (sorts > 0), (phase, actual[phase])
    # Parent's paired job additionally compares the complete C70 wire lines
    # and the unchanged C25 row/persistence line, and fallback comparator
    # counts phase-by-phase against the pinned original implementation.
    wires = re.findall(r'^C70_SHELF_WIRE (\w+) rows=(\d+) hydrated=(\d+) reads=12 wire=[0-9a-f]{64} cards=[0-9a-f]{64}$', result.stdout, re.M)
    expected_wires = {phase: (rows or 600, rows) for phase, (rows, *_rest) in expected.items() if not phase.startswith('C25_')}
    assert len(wires) == len(expected_wires), wires
    assert {phase: (int(rows), int(hydrated)) for phase, rows, hydrated in wires} == expected_wires, wires
    assert len(re.findall(r'^ANIME3RB_OWNED_ROWS stock=false reads=21 hydrated=10800 maps=22800 fields=\d+ copiedMaps=0 copiedFields=0 wire=[0-9a-f]{64}$', result.stdout, re.M)) == 1


if __name__ == '__main__':
    main()
