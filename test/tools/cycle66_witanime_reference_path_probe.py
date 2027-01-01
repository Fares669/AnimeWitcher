#!/usr/bin/env python3
"""Measure actual Witanime decoded reference path list copies."""
import argparse
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "lib/core/extensions/providers/witanime_provider.dart"
RAW = ROOT / "test/core/extensions/providers/witanime_reference_path_work_test.dart"
C39 = ROOT / "test/core/extensions/providers/witanime_details_metadata_work_test.dart"
BIG = ROOT / "test/core/extensions/providers/witanime_provider_test.dart"

STOCK = ["    final parts = uri.pathSegments.toList();\n    if (parts.isNotEmpty && parts.last.isEmpty) parts.removeLast();\n    if (parts.any(\n      (segment) =>\n          segment.isEmpty ||\n          segment.contains('/') ||\n          segment.contains(r'\\') ||\n          segment == '.' ||\n          segment == '..',\n    )) {\n      return null;\n    }\n    final (movie, slug, watch) = switch (parts) {\n      ['anime', final slug] => (false, slug, false),\n      ['movie', final slug] => (true, slug, false),\n      ['watch', 'movie', final slug] => (true, slug, true),\n      ['watch', final slug, _] => (false, slug, true),\n      _ => (false, '', false),\n    };","      watch: watch\n          ? Uri(scheme: 'https', host: _origin.host, pathSegments: parts)\n          : null,"]
CANDIDATE = ["    // Uri already owns the decoded list. Ignore exactly one final empty\n    // segment without copying or changing validation of the remaining path.\n    final parts = uri.pathSegments;\n    final length = parts.isNotEmpty && parts.last.isEmpty\n        ? parts.length - 1\n        : parts.length;\n    for (var index = 0; index < length; index++) {\n      final segment = parts[index];\n      if (segment.isEmpty ||\n          segment.contains('/') ||\n          segment.contains(r'\\') ||\n          segment == '.' ||\n          segment == '..') {\n        return null;\n      }\n    }\n    final (movie, slug, watch) = switch (length) {\n      2 when parts[0] == 'anime' => (false, parts[1], false),\n      2 when parts[0] == 'movie' => (true, parts[1], false),\n      3 when parts[0] == 'watch' && parts[1] == 'movie' =>\n        (true, parts[2], true),\n      3 when parts[0] == 'watch' => (false, parts[1], true),\n      _ => (false, '', false),\n    };","      watch: watch\n          ? Uri(\n              scheme: 'https',\n              host: _origin.host,\n              pathSegments: length == parts.length ? parts : parts.take(length),\n            )\n          : null,"]
COUNTERS = "  static int _debugReferenceCopies = 0;\n  static int _debugReferenceEntries = 0;\n  static int _debugReferenceChecked = 0;\n\n  static ({int copies, int entries, int checked}) get debugReferencePathWork => (\n    copies: _debugReferenceCopies,\n    entries: _debugReferenceEntries,\n    checked: _debugReferenceChecked,\n  );\n"
STOCK_VALIDATOR = "    if (parts.any((segment) {\n      _debugReferenceChecked++;\n      return segment.isEmpty ||\n          segment.contains('/') ||\n          segment.contains(r'\\') ||\n          segment == '.' ||\n          segment == '..';\n    })) {\n      return null;\n    }"
C39_HELPER = "typedef _RefPathWork = ({\n  int copies,\n  int entries,\n  int checked,\n});\n\nvoid _assertRefPathWork(\n  String phase,\n  _RefPathWork before, {\n  required int copies,\n  required int entries,\n  required int checked,\n}) {\n  final after = WitanimeProvider.debugReferencePathWork;\n  final actualCopies = after.copies - before.copies;\n  final actualEntries = after.entries - before.entries;\n  final actualChecked = after.checked - before.checked;\n  const refStock = bool.fromEnvironment('AW_WITANIME_REFERENCE_PATH_STOCK');\n  expect(actualCopies, refStock ? copies : 0, reason: phase);\n  expect(actualEntries, refStock ? entries : 0, reason: phase);\n  expect(actualChecked, checked, reason: phase);\n  debugPrintSynchronously(\n    'WITANIME_REFERENCE_PATH_C39 stock=$refStock phase=$phase '\n    'copied_lists=$actualCopies copied_entries=$actualEntries '\n    'checked_segments=$actualChecked',\n  );\n}"
BIG_FIXTURE = "      final refBefore = WitanimeProvider.debugReferencePathWork;\n      final details = await provider.getDetails('/anime/long-series');\n      final refAfter = WitanimeProvider.debugReferencePathWork;\n      final copies = refAfter.copies - refBefore.copies;\n      final entries = refAfter.entries - refBefore.entries;\n      final checked = refAfter.checked - refBefore.checked;\n      const refStock = bool.fromEnvironment('AW_WITANIME_REFERENCE_PATH_STOCK');\n      expect(copies, refStock ? 1051 : 0);\n      expect(entries, refStock ? 3152 : 0);\n      expect(checked, 3152);\n      String digest(Object value) =>\n          sha256.convert(utf8.encode(jsonEncode(value))).toString();\n      debugPrintSynchronously(\n        'WITANIME_REFERENCE_PATH_1050 stock=$refStock '\n        'copied_lists=$copies copied_entries=$entries checked_segments=$checked '\n        'dto_sha=${digest([\n          moviesPage.items.map((item) => item.toJson()).toList(),\n          mostViewed.items.map((item) => item.toJson()).toList(),\n          seasonal.items.map((item) => item.toJson()).toList(),\n          details.toJson(),\n        ])} request_sha=${digest(requestedPaths)}',\n      );"

def exact(s, old, new):
    assert s.count(old) == 1, (old, s.count(old))
    return s.replace(old,new)

def instrument_source(s, stock):
    for anchor in STOCK if stock else CANDIDATE:
        assert s.count(anchor) == 1, anchor
    anchor = "  static ({Uri work, Uri? watch, bool movie})? parseCatalogLink(String url) =>"
    s = exact(s, anchor, COUNTERS + "\n" + anchor)
    if stock:
        anchor = "    final parts = uri.pathSegments.toList();"
        s = exact(s, anchor, anchor+"\n    _debugReferenceCopies++;\n    _debugReferenceEntries += parts.length;")
        old=STOCK[0].split("    if (parts.any(",1)[1].split("    final (movie,",1)[0].rstrip()
        s=exact(s,"    if (parts.any("+old,STOCK_VALIDATOR)
    else:
        anchor="      final segment = parts[index];"
        s=exact(s,anchor,anchor+"\n      _debugReferenceChecked++;")
    return s

def instrument_raw(s):
    return exact(s,"_Work? _counts() => null;","_Work? _counts() => WitanimeProvider.debugReferencePathWork;")

def instrument_c39(s):
    s=exact(s,"void main() {",C39_HELPER+"\n\nvoid main() {")
    anchor="      final before = _counts(provider);\n      final item = await provider.getDetails('/watch/work/1');"
    s=exact(s,anchor,"      final before = _counts(provider);\n      final refBefore = WitanimeProvider.debugReferencePathWork;\n      final item = await provider.getDetails('/watch/work/1');\n      _assertRefPathWork(scenario.phase, refBefore,\n          copies: 605, entries: 1813, checked: 1813);")
    # Full-line exact anchors distinguish first scenario from failure phase.
    anchor="\n    final before = _counts(provider);\n"
    s=exact(s,anchor,anchor+"    final refFailureBefore = WitanimeProvider.debugReferencePathWork;\n")
    anchor="    expect(_counts(provider), before);"
    s=exact(s,anchor,anchor+"\n    _assertRefPathWork('failed_prefix', refFailureBefore,\n        copies: 3, entries: 6, checked: 6);")
    anchor="    final item = await provider.getDetails('/anime/work');"
    s=exact(s,anchor,"    final refRetryBefore = WitanimeProvider.debugReferencePathWork;\n"+anchor+"\n    _assertRefPathWork('fresh_retry', refRetryBefore,\n        copies: 605, entries: 1812, checked: 1812);")
    return s

def instrument_big(s):
    s="import 'dart:convert';\n\nimport 'package:crypto/crypto.dart';\nimport 'package:flutter/foundation.dart' show debugPrintSynchronously;\n"+s
    return exact(s,"      final details = await provider.getDetails('/anime/long-series');",BIG_FIXTURE)

def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--stock",action="store_true")
    args=ap.parse_args()
    originals={p:p.read_bytes() for p in (SOURCE,RAW,C39,BIG)}
    changes={SOURCE:instrument_source(originals[SOURCE].decode(),args.stock),RAW:instrument_raw(originals[RAW].decode()),C39:instrument_c39(originals[C39].decode()),BIG:instrument_big(originals[BIG].decode())}
    try:
        for p,s in changes.items(): p.write_text(s)
        flags=["--dart-define=AW_WITANIME_REFERENCE_PATH_STOCK=true"] if args.stock else []
        run=subprocess.run(["flutter","test","--no-pub","--reporter","expanded",*flags,*[str(p.relative_to(ROOT)) for p in (RAW,C39,BIG)]],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        for p,b in originals.items(): p.write_bytes(b)
    print(run.stdout,end="")
    print(run.stderr,end="")
    run.check_returncode()
    lines=run.stdout.splitlines()
    for prefix,n in (("WITANIME_REFERENCE_PATH_MATRIX ",1),("WITANIME_REFERENCE_PATH_RAW ",1),("WITANIME_REFERENCE_PATH_C39 ",8),("WITANIME_REFERENCE_PATH_1050 ",1)):
        assert sum(prefix in l for l in lines)==n,prefix

if __name__ == "__main__":
    main()
