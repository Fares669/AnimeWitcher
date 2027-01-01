#!/usr/bin/env python3
"""Paired actual cast route scroll callbacks, accepted pages and rendered state."""

import argparse
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/features/characters/presentation/anime_characters_screen.dart'
TEST = ROOT / 'test/features/characters/presentation/anime_characters_scroll_work_test.dart'
WITNESS = TEST.with_name('cycle68_cast_scroll_witness_test.dart')
MODES = ('phone', 'tv')
PHASES = ('held', 'failed', 'exhausted')


def exact(source: str, old: str, new: str, count: int = 1) -> str:
    assert source.count(old) == count, (old, source.count(old), count)
    return source.replace(old, new)


COUNTERS = '''
// Temporary paired CI-only actual listener, callback and getter work.
int _c68CastCallbacks = 0;
int _c68CastExtents = 0;
int _c68CastActivity = 0;
int _c68CastLoads = 0;
int _c68CastAdds = 0;
int _c68CastRemoves = 0;

void c68ResetCastWork() {
  _c68CastCallbacks = 0;
  _c68CastExtents = 0;
  _c68CastActivity = 0;
  _c68CastLoads = 0;
}

String c68CastWork() =>
    '$_c68CastCallbacks $_c68CastExtents $_c68CastActivity $_c68CastLoads';

void c68ResetCastRegistration() {
  _c68CastAdds = 0;
  _c68CastRemoves = 0;
}

String c68CastRegistration() => '$_c68CastAdds $_c68CastRemoves';

void _c68CastAdd(ScrollController controller, VoidCallback listener) {
  controller.addListener(listener);
  _c68CastAdds++;
}

void _c68CastRemove(ScrollController controller, VoidCallback listener) {
  controller.removeListener(listener);
  _c68CastRemoves++;
}

double _c68CastExtent(ScrollPosition position) {
  _c68CastExtents++;
  return position.extentAfter;
}

bool _c68CastScrolling(ScrollPosition position) {
  _c68CastActivity++;
  return position.isScrollingNotifier.value;
}

'''


def instrument(source: str, stock: bool) -> str:
    assert ('bool _observingScroll = false;' not in source) == stock
    source = exact(source, '  void _onScroll() {\n',
                   '  void _onScroll() {\n    _c68CastCallbacks++;\n')
    source = exact(source,
        '_scrollController.position.extentAfter < 450 &&\n'
        '        _scrollController.position.isScrollingNotifier.value',
        '_c68CastExtent(_scrollController.position) < 450 &&\n'
        '        _c68CastScrolling(_scrollController.position)')
    source = exact(source,
        '  Future<void> _load({bool append = false, bool forceRefresh = false}) async {\n',
        '  Future<void> _load({bool append = false, bool forceRefresh = false}) async {\n'
        '    _c68CastLoads++;\n')
    source = exact(source, '_scrollController.addListener(_onScroll);',
        '_c68CastAdd(_scrollController, _onScroll);')
    if stock:
        source = exact(source,
            '    _scrollController\n      ..removeListener(_onScroll)\n      ..dispose();',
            '    _c68CastRemove(_scrollController, _onScroll);\n'
            '    _scrollController.dispose();')
    else:
        source = exact(source, '_scrollController.removeListener(_onScroll);',
            '_c68CastRemove(_scrollController, _onScroll);', 2)
    return exact(source,
        'class _AnimeCharactersScreenState extends ConsumerState<AnimeCharactersScreen> {\n',
        COUNTERS + 'class _AnimeCharactersScreenState extends ConsumerState<AnimeCharactersScreen> {\n')


def instrument_test(source: str) -> str:
    source = exact(source, '        var dispatches = 0;\n',
        '        c68ResetCastWork();\n        var dispatches = 0;\n')
    source = exact(source, "print('C68_CAST_OFFSETS $mode $phase $dispatches');",
        "print('C68_CAST_OFFSETS $mode $phase $dispatches ${c68CastWork()}');")
    for label in ('IDLE', 'ACTIVE'):
        source = exact(source, f'      // C68_{label}_BEGIN\n',
            f'      // C68_{label}_BEGIN\n      c68ResetCastWork();\n')
        source = exact(source, f"print('C68_CAST_{label} $mode');",
            f"print('C68_CAST_{label} $mode ${{c68CastWork()}}');")
    source = exact(source, '      // C68_REG_BEGIN\n',
        '      // C68_REG_BEGIN\n      c68ResetCastRegistration();\n')
    return exact(source, '      // C68_REG_END\n',
        '      // C68_REG_END\n      // ignore: avoid_print\n'
        "      print('C68_CAST_REG $mode ${c68CastRegistration()}');\n")


def verify(output: str, stock: bool) -> None:
    sweeps, idle, active, reg, wires = {}, {}, {}, {}, {}
    for line in output.splitlines():
        if line.startswith('C68_CAST_OFFSETS '):
            _, mode, phase, *counts = line.split()
            assert (mode, phase) not in sweeps
            sweeps[mode, phase] = tuple(map(int, counts))
        elif line.startswith('C68_CAST_IDLE '):
            _, mode, *counts = line.split()
            assert mode not in idle
            idle[mode] = tuple(map(int, counts))
        elif line.startswith('C68_CAST_ACTIVE '):
            _, mode, *counts = line.split()
            assert mode not in active
            active[mode] = tuple(map(int, counts))
        elif line.startswith('C68_CAST_REG '):
            _, mode, *counts = line.split()
            assert mode not in reg
            reg[mode] = tuple(map(int, counts))
        elif line.startswith('C68_CAST_WIRE '):
            _, mode, requests, frames, digest = line.split()
            assert mode not in wires
            assert (requests, frames) == ('9', '11'), line
            assert re.fullmatch('[0-9a-f]{64}', digest), line
            wires[mode] = (requests, frames, digest)
    assert set(sweeps) == {(mode, phase) for mode in MODES for phase in PHASES}
    assert all(set(table) == set(MODES) for table in (idle, active, reg, wires))
    variant = 'stock' if stock else 'candidate'
    total = 0
    for mode in MODES:
        for phase in PHASES:
            counts = sweeps[mode, phase]
            assert counts == (64, 64 if stock else 0, 0, 0, 0), (mode, phase, counts)
            total += counts[1]
            print(f'C68_CAST_COUNTS {variant} {mode} {phase} ' + ' '.join(map(str, counts)))
        callbacks, extents, scrolling, loads = idle[mode]
        assert callbacks >= extents >= scrolling >= 1 and loads == 0, idle[mode]
        callbacks, extents, scrolling, loads = active[mode]
        assert callbacks >= extents >= scrolling >= 1 and loads == 1, active[mode]
        assert reg[mode] == ((1, 1) if stock else (4, 4)), reg[mode]
        print(f'C68_CAST_CONTROLS {variant} {mode} idle ' + ' '.join(map(str, idle[mode]))
              + ' active ' + ' '.join(map(str, active[mode]))
              + ' registration ' + ' '.join(map(str, reg[mode])))
        print(f'C68_CAST_PAIRED_WIRE {mode} ' + ' '.join(wires[mode]))
    assert total == (384 if stock else 0), total
    print(f'C68_CAST_TOTAL {variant} {total}')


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
            '--reporter', 'expanded', str(WITNESS.relative_to(ROOT)),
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
