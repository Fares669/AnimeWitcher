#!/usr/bin/env python3
"""Count the actual reconciliation-only map clones in real reopened Hive fixtures."""
import argparse
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/core/storage/episode_watch_repository.dart'
TEST = ROOT / 'test/core/storage/episode_watch_persistence_projection_test.dart'
WITNESS = TEST.with_name('cycle66_episode_watch_reconcile_copy_witness_test.dart')
TEST_PATTERN = ('reopened detailed episode reconciliation preserves all legacy and owner outcomes|'
                'reopened unchanged detail pages retain the complete captured state document')


def exact(source, old, new):
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new)


def source_probe(source, stock):
    anchor = 'class _EpisodeWatchState {'
    source = exact(source, anchor, '''int c66ReconcileCopies = 0;
int c66ReconcileCopiedRows = 0;

Map<String, _EpisodeWatchState> _c66CountCopy(
  Map<String, _EpisodeWatchState> result,
) {
  c66ReconcileCopies++;
  c66ReconcileCopiedRows += result.length;
  return result;
}

''' + anchor)
    # Only this method's real Map.from result is observed. The separate manual
    # and bulk writers stay completely untouched on both revisions.
    before, method = source.split('  Future<void> reconcileWithCloud(', 1)
    if stock:
        anchor = '    final states = Map<String, _EpisodeWatchState>.from(_readStates());'
        method = exact(method, anchor, '''    final states = _c66CountCopy(
      Map<String, _EpisodeWatchState>.from(_readStates()),
    );''')
    else:
        anchor = '        states = Map<String, _EpisodeWatchState>.from(states);'
        method = exact(method, anchor, '''        states = _c66CountCopy(
          Map<String, _EpisodeWatchState>.from(states),
        );''')
    return before + '  Future<void> reconcileWithCloud(' + method


def test_probe(source):
    source = exact(source, "import 'package:flutter/foundation.dart' show debugPrint;",
                   "import 'package:flutter/foundation.dart' show debugPrint, debugPrintSynchronously;")
    for phase, prefix in [('COLD', 'WATCH_RECONCILE_PARENT'),
                          ('NOOP', 'C66_WATCH_NOOP'),
                          ('MUTATION', 'C66_WATCH_MUTATION')]:
        begin = f'    // {prefix}_TRACE_BEGIN'
        end = f'    // {prefix}_TRACE_END'
        source = exact(source, begin, begin + '\n    c66ReconcileCopies = 0;\n    c66ReconcileCopiedRows = 0;')
        source = exact(source, end, end + '\n'
                       f"    debugPrintSynchronously('C66_WATCH_COPY_WORK {phase} copies=$c66ReconcileCopies rows=$c66ReconcileCopiedRows');")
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
            '--name', TEST_PATTERN, '--reporter', 'expanded',
        ], cwd=ROOT, capture_output=True, text=True, timeout=360)
    finally:
        SOURCE.write_text(original)
        WITNESS.unlink(missing_ok=True)
    print(result.stdout, end='')
    print(result.stderr, end='')
    result.check_returncode()
    work = re.findall(r'^C66_WATCH_COPY_WORK (\w+) copies=(\d+) rows=(\d+)$', result.stdout, re.M)
    assert len(work) == 3, work
    assert {p: (int(c), int(r)) for p, c, r in work} == {
        'COLD': (1, 1100),
        'NOOP': (20, 40000) if args.stock else (0, 0),
        'MUTATION': (1, 2000),
    }, work
    for pattern in [r'^WATCH_RECONCILE_PARENT_WIRE rows=1100 .*$',
                    r'^C66_WATCH_NOOP_WIRE titles=20 rows=2000 reads=21 pending=600 cached=340 remoteReads=20 notifications=20 writes=0 .*$',
                    r'^C66_WATCH_MUTATION_WIRE rows=2000 reads=1 pending=1 cached=1 remoteReads=1 notifications=1 writes=1 .*$']:
        assert len(re.findall(pattern, result.stdout, re.M)) == 1, pattern


if __name__ == '__main__':
    main()
