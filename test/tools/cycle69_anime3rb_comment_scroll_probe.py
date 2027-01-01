#!/usr/bin/env python3
"""Paired real Anime3rb comment scroll demand, geometry, actions and frames."""

import argparse
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/features/comments/presentation/anime3rb_comments_screen.dart'
SKELETON = ROOT / 'lib/features/comments/presentation/widgets/comment_list_skeleton.dart'
TEST = ROOT / 'test/features/comments/presentation/anime3rb_comment_scroll_work_test.dart'
WITNESS = TEST.with_name('cycle69_anime3rb_comment_scroll_witness_test.dart')
MODES = ('phone', 'tv')
PHASES = ('held', 'terminal', 'virtual-held')
CONTROLS = ('first', 'retry', 'overlap', 'after-overlap-error', 'virtual')


def exact(source: str, old: str, new: str, count: int = 1) -> str:
    assert source.count(old) == count, (old, source.count(old), count)
    return source.replace(old, new)


COUNTERS = '''
// Temporary paired CI instrumentation; no production probe overhead.
int _c69Callbacks = 0;
int _c69Pixels = 0;
int _c69MaxExtents = 0;
int _c69Loads = 0;
int _c69Adds = 0;
int _c69Removes = 0;

void c69ResetCommentWork() {
  _c69Callbacks = 0;
  _c69Pixels = 0;
  _c69MaxExtents = 0;
  _c69Loads = 0;
}

String c69CommentWork() =>
    '$_c69Callbacks $_c69Pixels $_c69MaxExtents $_c69Loads';

void c69ResetCommentRegistration() {
  _c69Adds = 0;
  _c69Removes = 0;
}

String c69CommentRegistration() => '$_c69Adds $_c69Removes';

double _c69ReadPixels(ScrollPosition position) {
  _c69Pixels++;
  return position.pixels;
}

double _c69ReadMaxExtent(ScrollPosition position) {
  _c69MaxExtents++;
  return position.maxScrollExtent;
}

void _c69Add(ScrollController controller, VoidCallback listener) {
  controller.addListener(listener);
  _c69Adds++;
}

void _c69Remove(ScrollController controller, VoidCallback listener) {
  controller.removeListener(listener);
  _c69Removes++;
}

'''


def instrument(source: str, stock: bool) -> str:
    assert ('bool _observingScroll = false;' not in source) == stock
    source = exact(source, '  void _onScroll() {\n',
                   '  void _onScroll() {\n    _c69Callbacks++;\n')
    source = exact(source, 'pos.pixels >= pos.maxScrollExtent - 320',
                   '_c69ReadPixels(pos) >= _c69ReadMaxExtent(pos) - 320')
    source = exact(source, '  Future<void> _loadMore() async {\n',
                   '  Future<void> _loadMore() async {\n    _c69Loads++;\n')
    source = exact(source, '_scrollController.addListener(_onScroll);',
                   '_c69Add(_scrollController, _onScroll);')
    if stock:
        source = exact(source,
            '    _scrollController\n      ..removeListener(_onScroll)\n      ..dispose();',
            '    _c69Remove(_scrollController, _onScroll);\n'
            '    _scrollController.dispose();')
    else:
        source = exact(source, '_scrollController.removeListener(_onScroll);',
                       '_c69Remove(_scrollController, _onScroll);', 2)
    anchor = 'class _Anime3rbCommentsScreenState\n    extends ConsumerState<Anime3rbCommentsScreen> {\n'
    return exact(source, anchor, COUNTERS + anchor)


def seed_skeleton(source: str) -> str:
    # Identical bounded test-only seeds in both versions. The real comment
    # footer intentionally shuffles heights/widths on every construction;
    # unseeded widgets are still tested normally outside this paired probe.
    source = exact(source, 'final _lines = [1, 2, 3, 4, 5, 6]..shuffle();',
        'final _lines = [1, 2, 3, 4, 5, 6]..shuffle(math.Random(6901));')
    return exact(source, 'final _random = math.Random();',
                 'final _random = math.Random(6902);')


def instrument_test(source: str) -> str:
    source = exact(source, '        var offsets = 0;\n',
        '        c69ResetCommentWork();\n        var offsets = 0;\n')
    source = exact(source,
        "print('C69_COMMENT_OFFSETS $mode $phase $offsets');",
        "print('C69_COMMENT_OFFSETS $mode $phase $offsets ${c69CommentWork()}');")
    for control in CONTROLS:
        source = exact(source, f'      // C69_ACCEPT_BEGIN {control}\n',
            f'      // C69_ACCEPT_BEGIN {control}\n      c69ResetCommentWork();\n')
        source = exact(source, f'      // C69_ACCEPT_END {control}\n',
            f'      // C69_ACCEPT_END {control}\n'
            '      // ignore: avoid_print\n'
            f"      print('C69_COMMENT_ACCEPT $mode {control} ${{c69CommentWork()}}');\n")
    source = exact(source, '      // C69_REG_BEGIN\n',
        '      // C69_REG_BEGIN\n      c69ResetCommentRegistration();\n')
    return exact(source, '      // C69_REG_END\n',
        '      // C69_REG_END\n      // ignore: avoid_print\n'
        "      print('C69_COMMENT_REG $mode ${c69CommentRegistration()}');\n")


def verify(output: str, stock: bool) -> None:
    sweeps, controls, reg, wires = {}, {}, {}, {}
    for line in output.splitlines():
        if line.startswith('C69_COMMENT_OFFSETS '):
            _, mode, phase, *counts = line.split()
            assert (mode, phase) not in sweeps
            sweeps[mode, phase] = tuple(map(int, counts))
        elif line.startswith('C69_COMMENT_ACCEPT '):
            _, mode, control, *counts = line.split()
            assert (mode, control) not in controls
            controls[mode, control] = tuple(map(int, counts))
        elif line.startswith('C69_COMMENT_REG '):
            _, mode, *counts = line.split()
            assert mode not in reg
            reg[mode] = tuple(map(int, counts))
        elif line.startswith('C69_COMMENT_WIRE '):
            _, mode, requests, frames, digest = line.split()
            assert mode not in wires
            assert (requests, frames) == ('10', '19'), line
            assert re.fullmatch('[0-9a-f]{64}', digest), line
            wires[mode] = (requests, frames, digest)
    assert set(sweeps) == {(mode, phase) for mode in MODES for phase in PHASES}
    assert set(controls) == {(mode, control) for mode in MODES for control in CONTROLS}
    assert set(reg) == set(wires) == set(MODES)
    variant = 'stock' if stock else 'candidate'
    total = [0, 0, 0, 0]
    for mode in MODES:
        for phase in PHASES:
            actual = sweeps[mode, phase]
            assert actual == ((64, 64, 64, 64, 64) if stock
                              else (64, 0, 0, 0, 0)), (mode, phase, actual)
            total = [a + b for a, b in zip(total, actual[1:])]
            print(f'C69_COMMENT_COUNTS {variant} {mode} {phase} '
                  + ' '.join(map(str, actual)))
        for control in CONTROLS:
            actual = controls[mode, control]
            callbacks, pixels, max_extents, loads = actual
            # Every admitted phase has one actual request (strictly asserted
            # in the shared fixture). Stock may also dispatch rejected work
            # later in its held frame; candidate has no such entry.
            assert callbacks == pixels == max_extents >= loads >= 1, (mode, control, actual)
            if not stock:
                assert loads == 1, (mode, control, actual)
            print(f'C69_COMMENT_CONTROL {variant} {mode} {control} '
                  + ' '.join(map(str, actual)))
        assert reg[mode] == ((1, 1) if stock else (6, 6)), (mode, reg[mode])
        print(f'C69_COMMENT_REGISTRATION {variant} {mode} ' + ' '.join(map(str, reg[mode])))
        print(f'C69_COMMENT_PAIRED_WIRE {mode} ' + ' '.join(wires[mode]))
    assert total == ([384] * 4 if stock else [0] * 4), total
    print(f'C69_COMMENT_TOTAL {variant} ' + ' '.join(map(str, total)))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--stock', action='store_true')
    args = parser.parse_args()
    original = SOURCE.read_text()
    skeleton = SKELETON.read_text()
    witness = instrument_test(TEST.read_text())
    assert not WITNESS.exists(), WITNESS
    try:
        SOURCE.write_text(instrument(original, args.stock))
        SKELETON.write_text(seed_skeleton(skeleton))
        WITNESS.write_text(witness)
        result = subprocess.run([
            'flutter', 'test', '--no-pub',
            '--dart-define=ANIMEWITCHER_FIREBASE_API_KEY=test-api-key',
            '--reporter', 'expanded', str(WITNESS.relative_to(ROOT)),
        ], cwd=ROOT, capture_output=True, text=True, timeout=480)
    finally:
        SOURCE.write_text(original)
        SKELETON.write_text(skeleton)
        if WITNESS.exists():
            WITNESS.unlink()
    print(result.stdout, end='')
    print(result.stderr, end='')
    result.check_returncode()
    verify(result.stdout, args.stock)


if __name__ == '__main__':
    main()
