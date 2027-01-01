#!/usr/bin/env python3
"""Count remote-list input and output card constructors on the actual loader."""
import argparse
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[2]
ACCOUNT = ROOT / 'lib/core/account/animewitcher_account_service.dart'
DOMAIN = ROOT / 'lib/features/library/domain/custom_library_list.dart'
TEST = ROOT / 'test/core/account/animewitcher_custom_lists_sync_test.dart'
WITNESS = TEST.with_name('cycle61_remote_custom_list_witness_test.dart')


def exact(source, old, new):
    assert source.count(old) == 1, old
    return source.replace(old, new)


def account_probe(source, stock):
    anchor = 'class AnimeWitcherAccountService {'
    source = exact(source, anchor, 'int c61RemoteInputCards = 0;\n\n' + anchor)
    if stock:
        anchor = ('            final snapshot = customListTitleSnapshot(\n'
                  '              MultimediaItem(')
        source = exact(source, anchor, '            c61RemoteInputCards++;\n' + anchor)
    else:
        assert source.count('            final snapshot = customListNativeAnimeCardSnapshot(') == 1
        assert '            final snapshot = customListTitleSnapshot(' not in source
    return source


def domain_probe(source, stock):
    anchor = 'MultimediaItem? customListTitleSnapshot(MultimediaItem item) {'
    source = exact(source, anchor, 'int c61RemoteOutputCards = 0;\n\n' + anchor)
    if stock:
        anchor = ("  if (key == null || title.isEmpty) return null;\n"
                  "  return MultimediaItem(\n    title: title,")
        source = exact(source, anchor,
                       anchor.replace('  return MultimediaItem(',
                                      '  c61RemoteOutputCards++;\n  return MultimediaItem('))
    else:
        anchor = ("  if (key == null || trimmed.isEmpty) return null;\n"
                  "  return MultimediaItem(\n    title: trimmed,")
        source = exact(source, anchor,
                       anchor.replace('  return MultimediaItem(',
                                      '  c61RemoteOutputCards++;\n  return MultimediaItem('))
    return source


def test_probe(source):
    begin = '    // C61_REMOTE_CUSTOM_LIST_TRACE_BEGIN'
    end = '    // C61_REMOTE_CUSTOM_LIST_TRACE_END'
    source = exact(source, begin, begin + '\n    c61RemoteInputCards = 0;\n    c61RemoteOutputCards = 0;')
    return exact(source, end, end + "\n    debugPrint('C61_REMOTE_CUSTOM_LIST_WORK input=$c61RemoteInputCards output=$c61RemoteOutputCards total=${c61RemoteInputCards + c61RemoteOutputCards}');")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--stock', action='store_true')
    args = parser.parse_args()
    account = ACCOUNT.read_text()
    domain = DOMAIN.read_text()
    assert not WITNESS.exists()
    try:
        ACCOUNT.write_text(account_probe(account, args.stock))
        DOMAIN.write_text(domain_probe(domain, args.stock))
        WITNESS.write_text(test_probe(TEST.read_text()))
        result = subprocess.run([
            'flutter', 'test', '--no-pub', str(WITNESS.relative_to(ROOT)),
            '--plain-name', 'native custom lists refresh projects each remote title once and preserves owner mirror',
            '--reporter', 'expanded',
        ], cwd=ROOT, capture_output=True, text=True, timeout=360)
    finally:
        ACCOUNT.write_text(account)
        DOMAIN.write_text(domain)
        WITNESS.unlink(missing_ok=True)
    print(result.stdout, end='')
    print(result.stderr, end='')
    result.check_returncode()
    work = re.findall(r'^C61_REMOTE_CUSTOM_LIST_WORK input=(\d+) output=(\d+) total=(\d+)$', result.stdout, re.M)
    assert len(work) == 1, work
    assert tuple(map(int, work[0])) == ((2400, 2400, 4800) if args.stock else (0, 2400, 2400)), work
    wire = re.findall(r'^C61_REMOTE_CUSTOM_LIST_WIRE rounds=2 lists=10 titles=1200 gets=42 reads=2 writes=2 requestsSha=[0-9a-f]{64} cardsSha=[0-9a-f]{64} wireSha=[0-9a-f]{64} otherSha=[0-9a-f]{64}$', result.stdout, re.M)
    assert len(wire) == 1, wire


if __name__ == '__main__':
    main()
