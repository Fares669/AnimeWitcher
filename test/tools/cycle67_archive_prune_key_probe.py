#!/usr/bin/env python3
"""Pair actual hidden archive prune key construction and Set.remove work."""

import argparse
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/features/library/presentation/widgets/downloads_tab.dart'
TEST = ROOT / 'test/features/library/presentation/downloads_archive_tab_expansion_test.dart'
WITNESS = TEST.with_name('cycle67_archive_prune_key_witness_test.dart')
PHASES = ('REPEATED', 'TRANSIENT', 'DISTINCT', 'CUSTOM_PRESENT', 'CUSTOM_REMOVED')
COUNTERS = ('Passes', 'CompleteRows', 'KeyStrings', 'SetRemoves',
            'MemoObjects', 'ScalarComparisons', 'Reused')


def exact(source: str, old: str, new: str) -> str:
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new)


def instrument(source: str, stock: bool) -> str:
    assert ('class _ArchivePruneKeyMemo' not in source) == stock
    declarations = '\n'.join(f'int _c67{k} = 0;' for k in COUNTERS)
    reset = '\n'.join(f'  _c67{k} = 0;' for k in COUNTERS)
    work = ' '.join(f'$_c67{k}' for k in COUNTERS)
    code = (f'''// Temporary C67 witnesses, scoped to actual prune invocations.
{declarations}
int _c67PruneDepth = 0;
void c67ResetArchivePruneWork() {{
  assert(_c67PruneDepth == 0);
{reset}
}}
String c67ArchivePruneWork() => '{work}';
String _c67FormattedKey(String value) {{
  if (_c67PruneDepth > 0) _c67KeyStrings++;
  return value;
}}
''')
    if not stock:
        code += '''bool _c67CompareScalar(Object? a, Object? b) {
  if (_c67PruneDepth > 0) _c67ScalarComparisons++;
  return a == b;
}
'''
    source = exact(source, 'class _CompletedDownloadsList extends ConsumerStatefulWidget {\n',
                   code + '\nclass _CompletedDownloadsList extends ConsumerStatefulWidget {\n')
    # Count actual work only after the original authority/loading guard, and
    # restore the scope even on the original early-return or an exception.
    start = '  void _pruneHiddenArchiveExpansion(AsyncValue<List<DownloadItem>> downloads) {'
    end = '  Widget _loadFailure('
    before, tail = source.split(start, 1)
    prune, after = tail.split(end, 1)
    prune = exact(prune,
                  '    final missing = _expandedArchiveGroups.toSet();\n',
                  '    _c67Passes++;\n    _c67PruneDepth++;\n    try {\n'
                  '    final missing = _expandedArchiveGroups.toSet();\n')
    prune = exact(prune,
                  '      if (item.status != TaskStatus.complete) continue;\n',
                  '      if (item.status != TaskStatus.complete) continue;\n'
                  '      _c67CompleteRows++;\n')
    if stock:
        prune = exact(prune,
                      '      missing.remove(_archiveGroupKey(item));\n',
                      '      _c67SetRemoves++;\n'
                      '      missing.remove(_archiveGroupKey(item));\n')
    else:
        prune = exact(prune,
                      '    final keys = _ArchivePruneKeyMemo();\n',
                      '    _c67MemoObjects++;\n    final keys = _ArchivePruneKeyMemo();\n')
        prune = exact(prune,
                      '      if (keys.reused) continue;\n',
                      '      if (keys.reused) {\n        _c67Reused++;\n        continue;\n      }\n')
        prune = exact(prune,
                      '      missing.remove(key);\n',
                      '      _c67SetRemoves++;\n      missing.remove(key);\n')
    prune = exact(prune,
                  '    _expandedArchiveGroups.removeAll(missing);\n  }\n',
                  '    _expandedArchiveGroups.removeAll(missing);\n'
                  '    } finally {\n      _c67PruneDepth--;\n    }\n  }\n')
    source = before + start + prune + end + after
    if stock:
        source = exact(
            source,
            "  return '${item.mediaKind.name}:$source:$mediaIdentity';\n",
            "  return _c67FormattedKey('${item.mediaKind.name}:$source:$mediaIdentity');\n",
        )
    else:
        source = exact(source,
                       '''        _kind == kind &&
        _source == source &&
        _mediaIdentity == mediaIdentity) {
''',
                       '''        _c67CompareScalar(_kind, kind) &&
        _c67CompareScalar(_source, source) &&
        _c67CompareScalar(_mediaIdentity, mediaIdentity)) {
''')
        source = exact(source,
                       "    return _key = '${kind.name}:$source:$mediaIdentity';\n",
                       "    return _key = _c67FormattedKey('${kind.name}:$source:$mediaIdentity');\n")
        source = exact(source,
                       "      ? '${kind.name}:$source:$mediaIdentity'\n",
                       "      ? _c67FormattedKey('${kind.name}:$source:$mediaIdentity')\n")
    return source


def instrument_test(source: str) -> str:
    # Expose only the temporary source counters to the generated fixture.
    anchor = "import 'package:animewitcher/features/library/presentation/downloads_screen.dart';\n"
    source = exact(source, anchor, anchor +
                   "import 'package:animewitcher/features/library/presentation/widgets/downloads_tab.dart'\n"
                   "    show c67ResetArchivePruneWork, c67ArchivePruneWork;\n")
    for phase in PHASES:
        for edge, statement in (
            ('BEGIN', 'c67ResetArchivePruneWork();'),
            ('END', f"debugPrintSynchronously('C67_ARCHIVE_WORK {phase} ${{c67ArchivePruneWork()}}');"),
        ):
            marker = f'    // C67_{phase}_{edge}\n'
            source = exact(source, marker, marker + f'    {statement}\n')
    return source


def verify(output: str, stock: bool) -> None:
    work = {}
    wires = {}
    specs = {'REPEATED': (60, 8), 'DISTINCT': (8, 3), 'CUSTOM': (40, 2)}
    for line in output.splitlines():
        if line.startswith('C67_ARCHIVE_WORK '):
            _, phase, *raw = line.split()
            assert phase not in work and len(raw) == len(COUNTERS), (phase, raw)
            work[phase] = tuple(map(int, raw))
        elif re.match(r'^C67_ARCHIVE_(REPEATED|DISTINCT|CUSTOM)_WIRE ', line):
            label, n, frames, digest = line.split()
            phase = label.split('_')[2]
            assert phase not in wires and (int(n), int(frames)) == specs[phase], line
            assert re.fullmatch(r'[0-9a-f]{64}', digest), digest
            wires[phase] = (n, frames, digest)
    assert set(work) == set(PHASES), work
    assert set(wires) == set(specs), wires
    expected = {
        # 1000 consecutive episodes of one newer group, then one row of the
        # expanded old group. Short-circuit comparisons are counted actually.
        'REPEATED': (60, 60060, 60060, 60060, 0, 0, 0)
            if stock else (60, 60060, 120, 120, 60, 180000, 59940),
        # Refresh/error publications must never enter the original guard.
        'TRANSIENT': (0,) * len(COUNTERS),
        # Disclose overhead if every row belongs to a different group.
        'DISTINCT': (8, 168, 168, 168, 0, 0, 0)
            if stock else (8, 168, 168, 168, 8, 480, 0),
        # Same custom model object supplies two different final scalar keys.
        'CUSTOM_PRESENT': (1, 2, 2, 2, 0, 0, 0)
            if stock else (1, 2, 2, 2, 1, 3, 0),
        # Both current scalar keys are now equal but neither is expanded.
        'CUSTOM_REMOVED': (1, 2, 2, 2, 0, 0, 0)
            if stock else (1, 2, 1, 1, 1, 3, 1),
    }
    for phase, counts in expected.items():
        assert work[phase] == counts, (phase, work[phase], counts)
    variant = 'stock' if stock else 'candidate'
    print('C67_ARCHIVE_COUNTER_ORDER ' + ' '.join(COUNTERS))
    for phase in PHASES:
        print(f'C67_ARCHIVE_COUNTS {variant} {phase} '
              + ' '.join(map(str, work[phase])))
        print(f'C67_ARCHIVE_PAIRED_ADMISSION {phase} {work[phase][0]} {work[phase][1]}')
    for phase in specs:
        print(f'C67_ARCHIVE_PAIRED_{phase}_WIRE ' + ' '.join(wires[phase]))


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
            '--reporter', 'expanded', '--name', 'C67 actual',
            str(WITNESS.relative_to(ROOT)),
        ], cwd=ROOT, capture_output=True, text=True, timeout=360)
    finally:
        SOURCE.write_text(original)
        WITNESS.unlink(missing_ok=True)
    print(result.stdout, end='')
    print(result.stderr, end='')
    result.check_returncode()
    verify(result.stdout, args.stock)


if __name__ == '__main__':
    main()
