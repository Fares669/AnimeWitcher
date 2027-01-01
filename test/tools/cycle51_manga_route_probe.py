#!/usr/bin/env python3
"""Measure actual canonical media URL parse calls in reopened Hive scans."""
import argparse
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/core/storage/storage_service.dart'
TEST = ROOT / 'test/core/storage/canonical_native_watch_url_test.dart'
WITNESS = TEST.with_name('cycle51_manga_route_witness_test.dart')

def exact(s, old, new):
    assert s.count(old) == 1, old
    return s.replace(old, new)

def instrument(s):
    start = s.index('  String _canonicalMediaUrl(String rawUrl) {')
    end = s.index('  int _historyTimestamp(', start)
    part = s[start:end]
    part = exact(part, '    final value = rawUrl.trim();',
                 '    final value = rawUrl.trim();\n    c51RouteCalls++;')
    part = exact(part, '    final uri = safeTryParseUri(value);',
                 '    final uri = c51CountedCanonicalParse(value);')
    s = s[:start] + part + s[end:]
    return exact(s, 'class StorageService {', '''int c51RouteCalls = 0;
int c51FallbackParses = 0;
int c51TargetMangaParses = 0;

Uri? c51CountedCanonicalParse(String value) {
  c51FallbackParses++;
  const prefix = 'https://animewitcher.com/manga/';
  var target = value.length > prefix.length &&
      value.length <= 250 && value.startsWith(prefix);
  if (target) {
    for (var i = prefix.length; i < value.length; i++) {
      final c = value.codeUnitAt(i);
      if (!((c >= 48 && c <= 57) || (c >= 65 && c <= 90) ||
          (c >= 97 && c <= 122) || c == 45 || c == 95)) {
        target = false;
        break;
      }
    }
  }
  if (target) c51TargetMangaParses++;
  return safeTryParseUri(value);
}

class StorageService {''')

def instrument_test(s):
    begin = '    // C51_CANONICAL_MANGA_URL_TRACE_BEGIN'
    end = '    // C51_CANONICAL_MANGA_URL_TRACE_END'
    s = exact(s, begin, begin + '\n    c51RouteCalls = 0;\n    c51FallbackParses = 0;\n    c51TargetMangaParses = 0;')
    return exact(s, end, end + """
    final c51OtherParses = c51FallbackParses - c51TargetMangaParses;
    debugPrint('C51_CANONICAL_MANGA_URL_WORK normalizations=$c51RouteCalls fallbackParses=$c51FallbackParses targetMangaParses=$c51TargetMangaParses otherParses=$c51OtherParses');""")

def main():
    p = argparse.ArgumentParser()
    p.add_argument('--stock', action='store_true')
    a = p.parse_args()
    original = SOURCE.read_text()
    assert not WITNESS.exists()
    try:
        SOURCE.write_text(instrument(original))
        WITNESS.write_text(instrument_test(TEST.read_text()))
        result = subprocess.run(['flutter', 'test', '--no-pub', str(WITNESS.relative_to(ROOT)),
            '--plain-name', 'returning-user manga library scans retain exact cards counts and owner metadata',
            '--reporter', 'expanded'], cwd=ROOT, capture_output=True, text=True, timeout=360)
    finally:
        SOURCE.write_text(original)
        WITNESS.unlink(missing_ok=True)
    print(result.stdout, end='')
    print(result.stderr, end='')
    result.check_returncode()
    rows = re.findall(r'^C51_CANONICAL_MANGA_URL_WORK normalizations=(\d+) fallbackParses=(\d+) targetMangaParses=(\d+) otherParses=(\d+)$', result.stdout, re.M)
    assert len(rows) == 1, rows
    assert tuple(map(int, rows[0])) == ((13000,12800,12000,800) if a.stock else (13000,800,0,800)), rows
    assert len(re.findall(r'^C51_CANONICAL_MANGA_URL_WIRE rows=1300 passes=10 canonicalManga=1200 mixed=100 cards=1280 hydrations=6400 visibleSha=[0-9a-f]{64} rawSha=[0-9a-f]{64}$', result.stdout, re.M)) == 1

if __name__ == '__main__':
    main()
