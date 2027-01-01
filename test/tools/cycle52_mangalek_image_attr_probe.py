#!/usr/bin/env python3
"""Count actual reader image attribute probes, then restore uninstrumented files."""
import argparse
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/core/extensions/providers/animewitcher_manga_mapping.dart'
TEST = ROOT / 'test/core/extensions/providers/animewitcher_mangalek_image_attr_work_test.dart'


def exact(s, old, new):
    assert s.count(old) == 1, old
    return s.replace(old, new)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--stock', action='store_true')
    args = parser.parse_args()
    original = SOURCE.read_text()
    fixture = TEST.read_text()
    try:
        anchor = 'String _attribute(String tag, String name) {'
        SOURCE.write_text(exact(
            original, anchor,
            'int debugMangaLekAttributeCalls = 0;\n\n' + anchor
            + '\n  debugMangaLekAttributeCalls++;',
        ))
        TEST.write_text(exact(
            fixture, 'int? _attributeCalls() => null;',
            'int? _attributeCalls() => debugMangaLekAttributeCalls;',
        ))
        flags = ['--dart-define=AW_MANGALEK_ATTR_STOCK=true'] if args.stock else []
        result = subprocess.run(
            ['flutter', 'test', '--no-pub', *flags,
             str(TEST.relative_to(ROOT)), '--reporter', 'expanded'],
            cwd=ROOT, capture_output=True, text=True, timeout=240,
        )
    finally:
        SOURCE.write_text(original)
        TEST.write_text(fixture)
    print(result.stdout, end='')
    print(result.stderr, end='')
    result.check_returncode()
    rows = re.findall(
        r'^MANGALEK_IMAGE_ATTR_WORK stock=(true|false) phase=(\w+) '
        r'probes=(\d+) pages=(\d+) dto_sha=([0-9a-f]{64})$',
        result.stdout, re.M,
    )
    assert len(rows) == 4, rows
    assert all((stock == 'true') == args.stock for stock, *_ in rows)
    counts = {phase: (int(probes), int(pages)) for _, phase, probes, pages, _ in rows}
    assert counts == {
        'madara': (2400 if args.stock else 1400, 300),
        'article': (2400 if args.stock else 1400, 300),
        'edge': (30 if args.stock else 16, 4),
        'fallback': (12 if args.stock else 9, 2),
    }, counts


if __name__ == '__main__':
    main()
