#!/usr/bin/env python3
"""Measure real native strict NDJSON line work, restoring temporary seams."""
import argparse
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/core/extensions/providers/animewitcher_native_provider.dart'
RAW = ROOT / 'test/core/extensions/providers/animewitcher_strict_ndjson_line_work_test.dart'
CANONICAL = ROOT / 'test/core/extensions/providers/animewitcher_cast_hydrate_work_test.dart'


def exact(s, old, new, count=1):
    assert s.count(old) == count, (old, s.count(old), count)
    return s.replace(old, new)


def source_probe(s, stock):
    anchor = '  Iterable<Map<String, dynamic>> _firestoreStreamRows(dynamic raw) sync* {'
    s = exact(s, anchor, '''  int debugStrictNdjsonEagerLists = 0;
  int debugStrictNdjsonEagerSlots = 0;
  int debugStrictNdjsonVisitedLines = 0;

''' + anchor)
    if stock:
        return exact(s, '        for (final line in const LineSplitter().convert(body)) {',
                     '''        final splitLines = const LineSplitter().convert(body);
        debugStrictNdjsonEagerLists++;
        debugStrictNdjsonEagerSlots += splitLines.length;
        for (final line in splitLines) {
          debugStrictNdjsonVisitedLines++;''')
    return exact(s, '        for (final line in LineSplitter.split(body)) {',
                 '''        for (final line in LineSplitter.split(body)) {
          debugStrictNdjsonVisitedLines++;''')


def raw_probe(s):
    return exact(s, 'List<int>? _probe(AnimeWitcherNativeProvider provider) => null;',
                 '''List<int>? _probe(AnimeWitcherNativeProvider provider) => [
  provider.debugStrictNdjsonEagerLists,
  provider.debugStrictNdjsonEagerSlots,
  provider.debugStrictNdjsonVisitedLines,
];''')


def canonical_probe(s):
    anchor = 'void main() {'
    s = exact(s, anchor, '''List<int> _strictLines(AnimeWitcherNativeProvider provider) => [
  provider.debugStrictNdjsonEagerLists,
  provider.debugStrictNdjsonEagerSlots,
  provider.debugStrictNdjsonVisitedLines,
];

void _strictLineWork(_Fixture fixture, List<int> before, int lists, int slots, String phase) {
  const strictStock = bool.fromEnvironment('AW_STRICT_NDJSON_LINE_STOCK');
  final after = _strictLines(fixture.provider);
  final delta = [for (var i = 0; i < after.length; i++) after[i] - before[i]];
  expect(delta, strictStock ? [lists, slots, slots] : [0, 0, slots], reason: phase);
  debugPrintSynchronously(
    'STRICT_NDJSON_CANONICAL_COUNT stock=$strictStock phase=$phase '
    'eager_lists=${delta[0]} eager_slots=${delta[1]} visited_lines=${delta[2]}',
  );
}

''' + anchor)
    for before, declaration, label, work, lists, slots in [
        ('    final cold = await _walk(fixture);', 'var ', 'cold',
         'stockCompleted: 0, stockWaits: 600, candidateWaits: 600,', 50, 1225),
        ('    final warm = await _walk(fixture);', '', 'warm',
         'stockCompleted: 600, stockWaits: 600, candidateWaits: 0,', 0, 0),
        ('    final mixed = await fixture.provider.getAnimeCharacterPage(', '', 'mixed',
         'stockCompleted: 12, stockWaits: 24, candidateWaits: 12,', 2, 37),
        ('    final refreshed = await fixture.provider.getAnimeCharacterPage(', '', 'forced',
         'stockCompleted: 0, stockWaits: 24, candidateWaits: 24,', 2, 49),
        ('    var done = false;', '', 'refresh_warm',
         'stockCompleted: 24, stockWaits: 24, candidateWaits: 0,', 0, 0),
    ]:
        s = exact(s, before, f'    {declaration}lineBefore = _strictLines(fixture.provider);\n' + before)
        block = f"    _assertWork(\n      fixture, '{label}', before,\n      {work}\n    );"
        s = exact(s, block, block + f"\n    _strictLineWork(fixture, lineBefore, {lists}, {slots}, '{label}');")
    return s


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--stock', action='store_true')
    args = parser.parse_args()
    originals = {p: p.read_bytes() for p in (SOURCE, RAW, CANONICAL)}
    updates = {
        SOURCE: source_probe(originals[SOURCE].decode(), args.stock),
        RAW: raw_probe(originals[RAW].decode()),
        CANONICAL: canonical_probe(originals[CANONICAL].decode()),
    }
    try:
        for p, content in updates.items():
            p.write_text(content)
        flags = ['--dart-define=AW_STRICT_NDJSON_LINE_STOCK=true'] if args.stock else []
        subprocess.check_call(['flutter', 'test', '--no-pub', '--reporter', 'expanded',
                               *flags, str(RAW.relative_to(ROOT)),
                               str(CANONICAL.relative_to(ROOT))], cwd=ROOT)
    finally:
        for p, content in originals.items():
            p.write_bytes(content)


if __name__ == '__main__':
    main()
