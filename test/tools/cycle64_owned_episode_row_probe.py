#!/usr/bin/env python3
"""Count actual direct episode wrappers during the reopened Anime3rb fixture."""
import argparse
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/core/domain/entity/multimedia_item.dart'
TEST = ROOT / 'test/core/storage/anime3rb_library_sync_test.dart'
WITNESS = TEST.with_name('cycle64_owned_episode_row_witness_test.dart')
FIELDS = ['c64EpisodeRows', 'c64EpisodeCopies', 'c64EpisodeCopiedRefs']


def exact(source, old, new):
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new)


def source_probe(source, stock):
    anchor = 'class MultimediaItem {'
    decl = '\n'.join(f'int {field} = 0;' for field in FIELDS)
    source = exact(source, anchor, decl + '\n\n' + anchor)
    if stock:
        anchor = '                  (e) => Episode.fromJson(Map<String, dynamic>.from(e as Map)),'
        source = exact(source, anchor, '''                  (e) {
                    final row = Map<String, dynamic>.from(e as Map);
                    c64EpisodeRows++;
                    c64EpisodeCopies++;
                    c64EpisodeCopiedRefs += row.length;
                    return Episode.fromJson(row);
                  },''')
    else:
        anchor = '    return Episode.fromJson(row);'
        source = exact(source, anchor, '''    c64EpisodeRows++;
    if (!identical(raw, row)) {
      c64EpisodeCopies++;
      c64EpisodeCopiedRefs += row.length;
    }
''' + anchor)
    return source


def test_probe(source):
    begin = '    // C64_EPISODE_ROW_TRACE_BEGIN'
    end = '    // C64_EPISODE_ROW_TRACE_END'
    source = exact(source, begin, begin + '\n' + '\n'.join(f'    {field} = 0;' for field in FIELDS))
    return exact(source, end, end + "\n    debugPrintSynchronously('C64_EPISODE_ROW_WORK rows=$c64EpisodeRows copies=$c64EpisodeCopies refs=$c64EpisodeCopiedRefs');")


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
            '--plain-name', 'Anime3rb reopened shelves and mutations reuse only owned decoded maps',
            '--reporter', 'expanded',
        ], cwd=ROOT, capture_output=True, text=True, timeout=360)
    finally:
        SOURCE.write_text(original)
        WITNESS.unlink(missing_ok=True)
    print(result.stdout, end='')
    print(result.stderr, end='')
    result.check_returncode()
    work = re.findall(r'^C64_EPISODE_ROW_WORK rows=(\d+) copies=(\d+) refs=(\d+)$', result.stdout, re.M)
    assert len(work) == 1, work
    assert tuple(map(int, work[0])) == ((12600, 12600, 201600) if args.stock else (12600, 1800, 28800)), work
    wire = re.findall(r'^ANIME3RB_OWNED_ROWS stock=false reads=21 hydrated=10800 maps=22800 fields=\d+ copiedMaps=0 copiedFields=0 wire=[0-9a-f]{64}$', result.stdout, re.M)
    assert len(wire) == 1, wire


if __name__ == '__main__':
    main()
