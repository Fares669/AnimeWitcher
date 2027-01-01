#!/usr/bin/env python3
"""Pair actual Firestore decoded-path split work and exact wire outcomes."""

import argparse
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'lib/core/account/firestore_rest_client.dart'
HISTORICAL = ROOT / 'test/core/account/firestore_value_wrapper_copy_test.dart'
EDGE = ROOT / 'test/core/account/firestore_document_path_projection_test.dart'
HIST_WITNESS = HISTORICAL.with_name('cycle74_firestore_path_history_witness_test.dart')
EDGE_WITNESS = EDGE.with_name('cycle74_firestore_path_edge_witness_test.dart')
FIELDS = (
    'c74DecodeAttempts', 'c74NamedDocs', 'c74HydrateCalls', 'c74ResumeRows',
    'c74DecodeSplits', 'c74HydrateSplits', 'c74SplitSlots',
    'c74LastSlashes', 'c74UsersPrefixes', 'c74UserEnds', 'c74ResumePrefixes',
)


def exact(source, old, new):
    assert source.count(old) == 1, (old, source.count(old))
    return source.replace(old, new)


def source_probe(source, stock):
    counters = '\n'.join(f'int {field} = 0;' for field in FIELDS)
    counters += '''

// Temporary actual-path CI measurement, not a production observer.
List<String> _c74Split(String path, {required bool hydrate}) {
  final segments = path.split('/');
  if (hydrate) {
    c74HydrateSplits++;
  } else {
    c74DecodeSplits++;
  }
  c74SplitSlots += segments.length;
  return segments;
}

int _c74LastSlash(String path) {
  c74LastSlashes++;
  return path.lastIndexOf('/');
}

bool _c74UsersPrefix(String path, String prefix) {
  c74UsersPrefixes++;
  return path.startsWith(prefix);
}

int _c74UserEnd(String path, int start) {
  c74UserEnds++;
  return path.indexOf('/', start);
}

bool _c74ResumePrefix(String path, int start) {
  c74ResumePrefixes++;
  return path.startsWith('continue_watching/', start);
}

'''
    # Only declare the observed helpers in each variant, avoiding unused
    # private functions during the instrumented run.
    if stock:
        counters = counters.split('int _c74LastSlash(', 1)[0]
    else:
        before, after = counters.split('List<String> _c74Split(', 1)
        counters = before + 'int _c74LastSlash(' + after.split('int _c74LastSlash(', 1)[1]
    source = exact(source, 'class FirestoreDocument {\n',
                   counters + 'class FirestoreDocument {\n')
    hydrate = '''  Future<FirestoreDocument> _hydrateContinueWatchingDocument(
    FirestoreDocument document,
    String idToken,
  ) async {
'''
    source = exact(source, hydrate, hydrate + '    c74HydrateCalls++;\n')
    source = exact(source, '    final fields = Map<String, dynamic>.from(document.fields);',
                   '    c74ResumeRows++;\n    final fields = Map<String, dynamic>.from(document.fields);')
    decode = '  FirestoreDocument? _decodeDocument(dynamic raw) {\n'
    source = exact(source, decode, decode + '    c74DecodeAttempts++;\n')
    start = '''    if (name == null) return null;
    const marker = '/documents/';'''
    source = exact(source, start, "    if (name == null) return null;\n"
                   "    c74NamedDocs++;\n    const marker = '/documents/';")
    if stock:
        source = exact(source, "    final segments = document.path.split('/');",
                       '    final segments = _c74Split(document.path, hydrate: true);')
        return exact(source, "    final segments = path.split('/');",
                     '    final segments = _c74Split(path, hydrate: false);')
    source = exact(source, "    final lastSlash = path.lastIndexOf('/');",
                   '    final lastSlash = _c74LastSlash(path);')
    source = exact(source, 'if (!path.startsWith(usersPrefix)) return document;',
                   'if (!_c74UsersPrefix(path, usersPrefix)) return document;')
    source = exact(source, "final userEnd = path.indexOf('/', usersPrefix.length);",
                   'final userEnd = _c74UserEnd(path, usersPrefix.length);')
    return exact(source, "!path.startsWith('continue_watching/', userEnd + 1)",
                 '!_c74ResumePrefix(path, userEnd + 1)')


def reset():
    return '\n'.join(f'    {field} = 0;' for field in FIELDS)


def report(phase):
    values = ' '.join('$' + field for field in FIELDS)
    return f"    debugPrintSynchronously('C74_FIRESTORE_PATH_WORK {phase} {values}');"


def historical_probe(source):
    # Reuse the historical C34 actual HTTP-bytes fixture without modifying
    # its original wrapper counters, data/alias tests, or marker strings.
    initial = '''    final before = _copyCount();
    final rows = await f.read();'''
    source = exact(source, initial, reset() + '\n' + initial + '\n' + report('INITIAL'))
    deny = '''    final before = _copyCount();
    await expectLater(f.read(), throwsA(isA<AnimeWitcherAccountException>().having((e) => e.code, 'code', 'permission-denied')));'''
    source = exact(source, deny, reset() + '\n' + deny + '\n' + report('DENIED'))
    retry = '''    final retryBefore = _copyCount();
    final rows = await f.read();'''
    return exact(source, retry, reset() + '\n' + retry + '\n' + report('RETRY'))


def edge_probe(source):
    begin = '    // C74_EDGE_WORK_BEGIN'
    end = '    // C74_EDGE_WORK_END'
    source = exact(source, begin, begin + '\n' + reset())
    return exact(source, end, end + '\n' + report('EDGE'))


def verify(output, stock):
    rows = re.findall(r'^C74_FIRESTORE_PATH_WORK (\w+) ' + ' '.join([r'(\d+)'] * len(FIELDS)) + '$', output, re.M)
    actual = {phase: tuple(map(int, counts)) for phase, *counts in rows}
    def normal(count):
        # Four segments on every original C34 library document. Candidate
        # work units are separate actual path searches, not equivalent bytes.
        return (
            (count, count, count, 0, count, count, count * 8, 0, 0, 0, 0)
            if stock else
            (count, count, count, 0, 0, 0, 0, count, count, count, count)
        )
    expected = {
        'INITIAL': normal(200),
        'DENIED': normal(100),
        'RETRY': normal(200),
        # Three nameless list rows, one malformed field before hydration,
        # six actual child stop-time GETs, cached/fallback duration and deny.
        'EDGE': (35, 32, 31, 9, 32, 31, 236, 0, 0, 0, 0) if stock
                else (35, 32, 31, 9, 0, 0, 0, 32, 31, 18, 18),
    }
    assert len(rows) == len(expected) and actual == expected, (actual, expected)
    for pattern in (
        r'^C74_FIRESTORE_PATH_WIRE rows=20 requests=16 [0-9a-f]{64}$',
        r'^FIRESTORE_VALUE_WRAPPER_FIXTURE stock=false wrapper_copies=null documents=200 requests=2 json_sha=[0-9a-f]{64}$',
        r'^FIRESTORE_VALUE_WRAPPER_RETRY stock=false denied_copies=null retry_copies=null requests=4 json_sha=[0-9a-f]{64}$',
    ):
        assert len(re.findall(pattern, output, re.M)) == 1, pattern


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--stock', action='store_true')
    args = parser.parse_args()
    original = SOURCE.read_text()
    assert not HIST_WITNESS.exists() and not EDGE_WITNESS.exists()
    try:
        SOURCE.write_text(source_probe(original, args.stock))
        HIST_WITNESS.write_text(historical_probe(HISTORICAL.read_text()))
        EDGE_WITNESS.write_text(edge_probe(EDGE.read_text()))
        result = subprocess.run([
            'flutter', 'test', '--no-pub',
            '--dart-define=ANIMEWITCHER_FIREBASE_API_KEY=test-api-key',
            '--reporter', 'expanded', '--name',
            'authenticated two-page library decodes exact nested value payloads without copying ordinary read-only wrappers'
            '|permission denied second page remains terminal, new authenticated retry reads exact fresh pages'
            '|C74 real Firestore document projections preserve IDs, legacy paths and hydration requests',
            str(HIST_WITNESS.relative_to(ROOT)), str(EDGE_WITNESS.relative_to(ROOT)),
        ], cwd=ROOT, capture_output=True, text=True, timeout=360)
    finally:
        SOURCE.write_text(original)
        HIST_WITNESS.unlink(missing_ok=True)
        EDGE_WITNESS.unlink(missing_ok=True)
    print(result.stdout, end='')
    print(result.stderr, end='')
    result.check_returncode()
    verify(result.stdout, args.stock)


if __name__ == '__main__':
    main()
