#!/usr/bin/env python3
"""Pair actual download projection misses and singleton/identity proof work."""

import argparse
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/features/library/presentation/downloads_provider.dart'
TEST = ROOT / 'test/features/library/presentation/download_projection_reuse_test.dart'
WITNESS = TEST.with_name('cycle64_download_projection_witness_test.dart')
PHASES = ('STEADY', 'UNIQUE', 'LOGICAL', 'TASK', 'LEGACY')
COUNTERS = (
    'Misses', 'MissRows', 'CollapseCalls', 'CollapseRows', 'GroupedRows',
    'LogicalBuckets', 'LegacyBuckets', 'CollapseSets', 'ProofSets',
    'ProofRows', 'LogicalAdds', 'TaskAdds',
)


def exact(source: str, old: str, new: str) -> str:
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new)


def instrument(source: str, stock: bool) -> str:
    assert ('var unique = false;' not in source) == stock
    # These are actual production construction/iteration callsites. Keep
    # the public algorithm and every addition/short-circuit unchanged.
    counters = '\n'.join(f'int _c64{k} = 0;' for k in COUNTERS)
    reset = '\n'.join(f'  _c64{k} = 0;' for k in COUNTERS)
    work = ' '.join(f'$_c64{k}' for k in COUNTERS)
    declaration = (f'\n// Temporary C64 projection CI witnesses only.\n{counters}\n'
                   f'void c64ResetProjectionWork() {{\n{reset}\n}}\n'
                   f"String c64ProjectionWork() => '{work}';\n\n")
    source = exact(source, 'List<List<DownloadItem>> groupDownloadsByEpisodeOrFile(\n',
                   declaration + 'List<List<DownloadItem>> groupDownloadsByEpisodeOrFile(\n')
    source = exact(
        source,
        '''    for (final item in items) {
      logicalGroups.putIfAbsent(item.logicalId!.trim(), () => []).add(item);
    }
''',
        '''    for (final item in items) {
      _c64GroupedRows++;
      logicalGroups.putIfAbsent(item.logicalId!.trim(), () {
        _c64LogicalBuckets++;
        return [];
      }).add(item);
    }
''',
    )
    source = exact(
        source,
        '    groups.putIfAbsent(find(i), () => []).add(items[i]);\n',
        '''    _c64GroupedRows++;
    groups.putIfAbsent(find(i), () {
      _c64LegacyBuckets++;
      return [];
    }).add(items[i]);
''',
    )
    source = exact(source,
                   'CollapsedDownloads collapseDuplicateDownloads(List<DownloadItem> items) {\n',
                   'CollapsedDownloads collapseDuplicateDownloads(List<DownloadItem> items) {\n'
                   '  _c64CollapseCalls++;\n  _c64CollapseRows += items.length;\n')
    source = exact(source, '  final keptIds = <String>{};\n',
                   '  _c64CollapseSets++;\n  final keptIds = <String>{};\n')
    source = exact(source,
                   '    final cacheable = items.every(\n',
                   '    _c64Misses++;\n    _c64MissRows += items.length;\n'
                   '    final cacheable = items.every(\n')
    if not stock:
        source = exact(
            source,
            '''      final logicalIds = <String>{};
      final taskIds = <String>{};
      unique = sorted.every(
        (row) => logicalIds.add(row.logicalId!.trim()) && taskIds.add(row.id),
      );
''',
            '''      _c64ProofSets++;
      final logicalIds = <String>{};
      _c64ProofSets++;
      final taskIds = <String>{};
      unique = sorted.every((row) {
        _c64ProofRows++;
        _c64LogicalAdds++;
        if (!logicalIds.add(row.logicalId!.trim())) return false;
        _c64TaskAdds++;
        return taskIds.add(row.id);
      });
''',
        )
    return source


def instrument_test(source: str) -> str:
    for phase in PHASES:
        for edge, statement in (
            ('BEGIN', 'c64ResetProjectionWork();'),
            ('END', f"debugPrintSynchronously('C64_PROJECTION_WORK {phase} ${{c64ProjectionWork()}}');"),
        ):
            anchor = f'    // C64_{phase}_{edge}\n'
            source = exact(source, anchor, anchor + f'    {statement}\n')
    return source


def verify(output: str, stock: bool) -> None:
    work = {}
    unique = []
    fallback = []
    for line in output.splitlines():
        if line.startswith('C64_PROJECTION_WORK '):
            _, phase, *raw = line.split()
            assert phase not in work and len(raw) == len(COUNTERS), (phase, raw)
            work[phase] = tuple(map(int, raw))
        elif line.startswith('C64_PROJECTION_UNIQUE_WIRE '):
            _, samples, tasks, digest = line.split()
            assert (int(samples), int(tasks)) == (30, 9600), line
            assert re.fullmatch(r'[0-9a-f]{64}', digest), digest
            unique.append((samples, tasks, digest))
        elif line.startswith('C64_PROJECTION_FALLBACK_WIRE '):
            _, logical, task, legacy, digest = line.split()
            assert tuple(map(int, (logical, task, legacy))) == (399, 400, 21), line
            assert re.fullmatch(r'[0-9a-f]{64}', digest), digest
            fallback.append((logical, task, legacy, digest))
    assert set(work) == set(PHASES), work
    assert len(unique) == len(fallback) == 1, (unique, fallback)
    assert work['STEADY'] == (0,) * len(COUNTERS), work['STEADY']
    expected = {
        # Actual 24 misses alternating 200 and 400 rows. Count original
        # collapse and grouping bucket constructions separately from the new
        # two transient proof sets and their exact addition attempts.
        'UNIQUE': (24, 7200, 24, 7200, 7200, 7200, 0, 24, 0, 0, 0, 0)
            if stock else (24, 7200, 0, 0, 0, 0, 0, 0, 48, 7200, 7200, 7200),
        # Worst-position collision still runs the complete old path. The
        # additional proof work is measured, not hidden as a saving.
        'LOGICAL': (1, 400, 1, 400, 400, 399, 0, 1, 0, 0, 0, 0)
            if stock else (1, 400, 1, 400, 400, 399, 0, 1, 2, 400, 400, 399),
        'TASK': (1, 400, 1, 400, 400, 400, 0, 1, 0, 0, 0, 0)
            if stock else (1, 400, 1, 400, 400, 400, 0, 1, 2, 400, 400, 400),
        # Uncacheable legacy identities never construct uniqueness sets.
        'LEGACY': (1, 22, 1, 22, 22, 0, 21, 1, 0, 0, 0, 0),
    }
    for phase, counts in expected.items():
        assert work[phase] == counts, (phase, work[phase], counts)
    variant = 'stock' if stock else 'candidate'
    print('C64_PROJECTION_COUNTER_ORDER ' + ' '.join(COUNTERS))
    for phase in PHASES:
        print(f'C64_PROJECTION_COUNTS {variant} {phase} '
              + ' '.join(map(str, work[phase])))
    print(f'C64_PROJECTION_PAIRED_UNIQUE_ADMISSION {work["UNIQUE"][0]} {work["UNIQUE"][1]}')
    print('C64_PROJECTION_PAIRED_UNIQUE_WIRE ' + ' '.join(unique[0]))
    print('C64_PROJECTION_PAIRED_FALLBACK_WIRE ' + ' '.join(fallback[0]))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--stock', action='store_true')
    args = parser.parse_args()
    original = SOURCE.read_text()
    witness = instrument_test(TEST.read_text())
    assert not WITNESS.exists(), WITNESS
    try:
        SOURCE.write_text(instrument(original, args.stock))
        WITNESS.write_text(witness)
        result = subprocess.run([
            'flutter', 'test', '--no-pub',
            '--dart-define=ANIMEWITCHER_FIREBASE_API_KEY=test-api-key',
            '--reporter', 'expanded', '--name', 'C64 actual',
            str(WITNESS.relative_to(ROOT)),
        ], cwd=ROOT, capture_output=True, text=True, timeout=360)
    finally:
        SOURCE.write_text(original)
        if WITNESS.exists():
            WITNESS.unlink()
    print(result.stdout, end='')
    print(result.stderr, end='')
    result.check_returncode()
    verify(result.stdout, args.stock)


if __name__ == '__main__':
    main()
