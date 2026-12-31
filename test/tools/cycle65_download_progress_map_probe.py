#!/usr/bin/env python3
"""Pair actual private native progress-map final factory entry-copy work."""

import argparse
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/features/library/presentation/download_progress_v2_provider.dart'
TEST = ROOT / 'test/features/library/presentation/download_projection_reuse_test.dart'
WITNESS = TEST.with_name('cycle65_download_progress_map_witness_test.dart')
PHASES = ('LIVE', 'AUTHORITY', 'CUSTOM', 'ERROR', 'EMPTY')
COUNTERS = ('FactoryResults', 'ResultEntries', 'CopyForEachCalls', 'CopiedEntries')


def exact(source: str, old: str, new: str) -> str:
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new)


WITNESS_CODE = '''
// Temporary C65 CI witnesses at the actual final map publication only.
int _c65FactoryResults = 0;
int _c65ResultEntries = 0;
int _c65CopyForEachCalls = 0;
int _c65CopiedEntries = 0;

void c65ResetProgressWork() {
  _c65FactoryResults = 0;
  _c65ResultEntries = 0;
  _c65CopyForEachCalls = 0;
  _c65CopiedEntries = 0;
}

String c65ProgressWork() => '$_c65FactoryResults $_c65ResultEntries '
    '$_c65CopyForEachCalls $_c65CopiedEntries';

// Pinned native Dart Map.unmodifiable uses Map.from, whose LinkedHashMap.from
// constructor delegates to other.forEach. Count its ACTUAL callback visits;
// this view is only an input to that copying factory, never retained in the
// published map. The private result, aliases, and returned factory class are
// unchanged. Native zero-copy output does not use this counting input view.
class _C65CountingInput extends MapView<String, DownloadProgressData> {
  _C65CountingInput(super.map);
  @override
  void forEach(void Function(String, DownloadProgressData) action) {
    _c65CopyForEachCalls++;
    super.forEach((key, value) {
      _c65CopiedEntries++;
      action(key, value);
    });
  }
}

'''


def instrument(source: str, stock: bool) -> str:
    assert ('UnmodifiableMapView<String, DownloadProgressData>(result)' not in source) == stock
    if stock:
        source = exact(source, "import 'package:flutter_riverpod/flutter_riverpod.dart';\n",
                       "import 'dart:collection';\n\n"
                       "import 'package:flutter_riverpod/flutter_riverpod.dart';\n")
    source = exact(source, 'final downloadProgressProvider = Provider<Map<String, DownloadProgressData>>((\n',
                   WITNESS_CODE + 'final downloadProgressProvider = Provider<Map<String, DownloadProgressData>>((\n')
    if stock:
        source = exact(source,
                       '  return Map<String, DownloadProgressData>.unmodifiable(result);\n',
                       '  _c65FactoryResults++;\n'
                       '  _c65ResultEntries += result.length;\n'
                       '  return Map<String, DownloadProgressData>.unmodifiable(_C65CountingInput(result));\n')
    else:
        source = exact(source,
                       '''  return kIsWeb
      ? Map<String, DownloadProgressData>.unmodifiable(result)
      : UnmodifiableMapView<String, DownloadProgressData>(result);
''',
                       '''  _c65FactoryResults++;
  _c65ResultEntries += result.length;
  return kIsWeb
      ? Map<String, DownloadProgressData>.unmodifiable(_C65CountingInput(result))
      : UnmodifiableMapView<String, DownloadProgressData>(result);
''')
    return source


def instrument_test(source: str) -> str:
    for phase in PHASES:
        for edge, statement in (
            ('BEGIN', 'c65ResetProgressWork();'),
            ('END', f"debugPrintSynchronously('C65_PROGRESS_WORK {phase} ${{c65ProgressWork()}}');"),
        ):
            anchor = f'    // C65_{phase}_{edge}\n'
            source = exact(source, anchor, anchor + f'    {statement}\n')
    return source


def verify(output: str, stock: bool) -> None:
    work = {}
    live = []
    controls = []
    for line in output.splitlines():
        if line.startswith('C65_PROGRESS_WORK '):
            _, phase, *raw = line.split()
            assert phase not in work and len(raw) == len(COUNTERS), (phase, raw)
            work[phase] = tuple(map(int, raw))
        elif line.startswith('C65_PROGRESS_LIVE_WIRE '):
            _, updates, archive, aliases, digest = line.split()
            assert tuple(map(int, (updates, archive, aliases))) == (80, 31920, 32000), line
            assert re.fullmatch(r'[0-9a-f]{64}', digest), digest
            live.append((updates, archive, aliases, digest))
        elif line.startswith('C65_PROGRESS_CONTROLS_WIRE '):
            _, cases, digest = line.split()
            assert int(cases) == 4, line
            assert re.fullmatch(r'[0-9a-f]{64}', digest), digest
            controls.append((cases, digest))
    assert set(work) == set(PHASES), work
    assert len(live) == len(controls) == 1, (live, controls)
    expected = {
        'LIVE': (80, 64000, 80, 64000) if stock else (80, 64000, 0, 0),
        'AUTHORITY': (2, 802, 2, 802) if stock else (2, 802, 0, 0),
        'CUSTOM': (2, 8, 2, 8) if stock else (2, 8, 0, 0),
        'ERROR': (0, 0, 0, 0),
        'EMPTY': (1, 0, 1, 0) if stock else (1, 0, 0, 0),
    }
    for phase, counts in expected.items():
        assert work[phase] == counts, (phase, work[phase], counts)
    variant = 'stock' if stock else 'candidate'
    print('C65_PROGRESS_COUNTER_ORDER ' + ' '.join(COUNTERS))
    for phase in PHASES:
        print(f'C65_PROGRESS_COUNTS {variant} {phase} '
              + ' '.join(map(str, work[phase])))
    for phase in PHASES:
        print(f'C65_PROGRESS_PAIRED_ADMISSION {phase} {work[phase][0]} {work[phase][1]}')
    print('C65_PROGRESS_PAIRED_LIVE_WIRE ' + ' '.join(live[0]))
    print('C65_PROGRESS_PAIRED_CONTROLS_WIRE ' + ' '.join(controls[0]))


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
            '--reporter', 'expanded', '--name', 'C65 actual',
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
