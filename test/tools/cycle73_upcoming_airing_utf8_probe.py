#!/usr/bin/env python3
"""Pair real Upcoming Airing validation/encoding work and unchanged wire."""

import argparse
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/core/extensions/providers/animewitcher_upcoming_airing.dart'
SHELF = ROOT / 'test/core/account/animewitcher_watching_shelf_cache_test.dart'
PROVIDER = ROOT / 'test/core/extensions/providers/animewitcher_upcoming_airing_test.dart'
TESTS = (
    (SHELF, SHELF.with_name('cycle73_upcoming_airing_shelf_witness_test.dart'),
     ('COLD', 'WARM')),
    (PROVIDER, PROVIDER.with_name('cycle73_upcoming_airing_provider_witness_test.dart'),
     ('SHORT', 'LONG', 'BATCH')),
)


def exact(source, old, new):
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new)


COUNTERS = """
// Temporary paired-CI probes, never part of the production build.
int _c73AiringIdCalls = 0;
int _c73AiringUtf8Calls = 0;
int _c73AiringUtf8Bytes = 0;

void c73ResetAiringWork() {
  _c73AiringIdCalls = 0;
  _c73AiringUtf8Calls = 0;
  _c73AiringUtf8Bytes = 0;
}

String c73AiringWork() =>
    '$_c73AiringIdCalls $_c73AiringUtf8Calls $_c73AiringUtf8Bytes';

int _c73AiringUtf8Length(String id) {
  final bytes = utf8.encode(id);
  _c73AiringUtf8Calls++;
  _c73AiringUtf8Bytes += bytes.length;
  return bytes.length;
}

"""


def source_probe(source, stock):
    old = 'return id != null && utf8.encode(id).length <= 1500 ? id : null;'
    new = 'return id != null && (id.length <= 500 || utf8.encode(id).length <= 1500)'
    assert (source.count(old), source.count(new)) == ((1, 0) if stock else (0, 1))
    source = exact(source, 'utf8.encode(id).length <= 1500',
                   '_c73AiringUtf8Length(id) <= 1500')
    source = exact(source, "part of 'animewitcher_native_provider.dart';\n",
                   "part of 'animewitcher_native_provider.dart';\n" + COUNTERS)
    anchor = '  String? _id(MultimediaItem item) {\n'
    return exact(source, anchor, anchor + '    _c73AiringIdCalls++;\n')


def test_probe(source, phases):
    for phase in phases:
        begin = f'    // C73_{phase}_WORK_BEGIN\n'
        end = f'    // C73_{phase}_WORK_END\n'
        source = exact(source, begin, begin + '    c73ResetAiringWork();\n')
        source = exact(source, end, end +
            f"    debugPrintSynchronously('C73_AIRING_WORK {phase} ${{c73AiringWork()}}');\n")
    return source


def verify(output, stock):
    rows = re.findall(r'^C73_AIRING_WORK (\w+) (\d+) (\d+) (\d+)$', output, re.M)
    actual = {phase: tuple(map(int, counts)) for phase, *counts in rows}
    expected = {
        # 300 restored cards: three complete walks plus the first incomplete
        # check; title-0..299 are 2590 bytes per full walk (title-0: 7).
        'COLD': (901, 901, 7777) if stock else (901, 0, 0),
        # Twenty projection/completeness pairs plus snapshot + fresh refresh.
        'WARM': (12600, 12600, 108780) if stock else (12600, 0, 0),
        'SHORT': (5, 5, 4011) if stock else (5, 0, 0),
        # Every >500-unit case retains the actual original encoder.
        'LONG': (10, 10, 14012),
        # 33 distinct accepted IDs, one duplicate and one other provider:
        # four walks, 34 accepted helper IDs and 134 encoded bytes per walk.
        'BATCH': (140, 136, 536) if stock else (140, 0, 0),
    }
    assert len(rows) == len(expected) and actual == expected, (actual, expected)
    for tag, suffix in (
        ('C73_AIRING_SHELF_WIRE', r'300 1 1(?: [0-9a-f]{64}){6}'),
        ('C73_AIRING_BOUNDARY_WIRE', r'43 [0-9a-f]{64}'),
        ('C73_AIRING_BATCH_WIRE', r'2 [0-9a-f]{64}'),
    ):
        matches = re.findall(r'^' + tag + r' ' + suffix + r'$', output, re.M)
        assert len(matches) == 1, (tag, matches)
    assert len(re.findall(r'^WATCHING_COLD_ROWS_WIRE rows=300 fields=\d+ reads=1 writes=0 '
                          r'cardsSha=[0-9a-f]{64} timingSha=[0-9a-f]{64} '
                          r'rawASha=[0-9a-f]{64} rawBSha=[0-9a-f]{64}$', output, re.M)) == 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--stock', action='store_true')
    args = parser.parse_args()
    original = SOURCE.read_text()
    for _, witness, _ in TESTS:
        assert not witness.exists(), witness
    try:
        SOURCE.write_text(source_probe(original, args.stock))
        for test, witness, phases in TESTS:
            witness.write_text(test_probe(test.read_text(), phases))
        result = subprocess.run([
            'flutter', 'test', '--no-pub',
            '--dart-define=ANIMEWITCHER_FIREBASE_API_KEY=test-api-key',
            '--reporter', 'expanded', '--name',
            'cold reopened Hive Watching shelf preserves 300 ordered cards and owner-only timing'
            '|C73 upcoming timing byte boundary and exact native validation'
            '|reads only known native IDs in 30-card timing batches, caches and expires',
            *(str(witness.relative_to(ROOT)) for _, witness, _ in TESTS),
        ], cwd=ROOT, capture_output=True, text=True, timeout=360)
    finally:
        SOURCE.write_text(original)
        for _, witness, _ in TESTS:
            witness.unlink(missing_ok=True)
    print(result.stdout, end='')
    print(result.stderr, end='')
    result.check_returncode()
    verify(result.stdout, args.stock)


if __name__ == '__main__':
    main()
