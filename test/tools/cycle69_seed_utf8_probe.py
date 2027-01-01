#!/usr/bin/env python3
"""Count actual native seed ID encoder calls and returned bytes."""
import argparse
import subprocess
from pathlib import Path

ROOT=Path(__file__).resolve().parents[2]
DIR=ROOT/"lib/core/extensions/providers"
TEST=ROOT/"test/core/extensions/providers"
SOURCE=DIR/"animewitcher_native_detail_seed.dart"
PROVIDER=DIR/"animewitcher_native_provider.dart"
RAW=TEST/"animewitcher_detail_seed_utf8_work_test.dart"
C40=TEST/"animewitcher_detail_seed_nonobject_work_test.dart"
C46=TEST/"animewitcher_anime_preview_readiness_test.dart"
ADJ=TEST/"animewitcher_details_seed_test.dart"
OLD="        RegExp(r'[/\\\\\\x00-\\x1f\\x7f]').hasMatch(id) ||\n        utf8.encode(id).length > 1500) {"
NEW="        RegExp(r'[/\\\\\\x00-\\x1f\\x7f]').hasMatch(id) ||\n        // At most three UTF-8 bytes per UTF-16 unit, including replacement\n        // characters for unpaired surrogates. Longer IDs keep the exact bound.\n        (id.length > 500 && utf8.encode(id).length > 1500)) {"
CACHE_PROBE="  int _debugSeedIdEncoderCalls = 0;\n  int _debugSeedIdEncodedBytes = 0;\n\n  bool _debugSeedIdTooLong(String id) {\n    final bytes = utf8.encode(id);\n    _debugSeedIdEncoderCalls++;\n    _debugSeedIdEncodedBytes += bytes.length;\n    return bytes.length > 1500;\n  }\n"
PROVIDER_PROBE="  @visibleForTesting\n  ({int calls, int bytes}) get debugDetailSeedUtf8Work => (\n    calls: _detailsSeedCache._debugSeedIdEncoderCalls,\n    bytes: _detailsSeedCache._debugSeedIdEncodedBytes,\n  );"
HIST="typedef _SeedUtf8Work = ({int calls, int bytes});\n\nvoid _checkSeedUtf8Work(\n  AnimeWitcherNativeProvider provider,\n  _SeedUtf8Work before,\n  String phase,\n  int stockCalls,\n  int stockBytes,\n) {\n  const utf8Stock = bool.fromEnvironment('AW_DETAIL_SEED_UTF8_STOCK');\n  final after = provider.debugDetailSeedUtf8Work;\n  final calls = after.calls - before.calls;\n  final bytes = after.bytes - before.bytes;\n  expect(calls, utf8Stock ? stockCalls : 0, reason: phase);\n  expect(bytes, utf8Stock ? stockBytes : 0, reason: phase);\n  debugPrintSynchronously(\n    'DETAIL_SEED_UTF8_HISTORICAL stock=$utf8Stock phase=$phase '\n    'encoder_calls=$calls encoded_bytes=$bytes',\n  );\n}"
C40_ANCHOR="    final beforeEquivalent = _emptyParentReads(equivalent.provider);\n\n    await mixed.provider.prefetchDetailsSeeds(cards);"
C40_TEMP="    final beforeEquivalent = _emptyParentReads(equivalent.provider);\n    final mixedUtf8Before = mixed.provider.debugDetailSeedUtf8Work;\n    final equivalentUtf8Before = equivalent.provider.debugDetailSeedUtf8Work;\n\n    await mixed.provider.prefetchDetailsSeeds(cards);"

def exact(s,old,new):
    assert s.count(old)==1,(old,s.count(old))
    return s.replace(old,new)

def source(s,stock):
    assert s.count(OLD if stock else NEW)==1
    s=exact(s,"  String? _id(",CACHE_PROBE+"\n  String? _id(")
    if stock:
        return exact(s,"utf8.encode(id).length > 1500","_debugSeedIdTooLong(id)")
    return exact(s,"(id.length > 500 && utf8.encode(id).length > 1500)","(id.length > 500 && _debugSeedIdTooLong(id))")

def provider(s):
    anchor="  final _detailsSeedCache = _NativeDetailsSeedCache();"
    return exact(s,anchor,anchor+"\n\n"+PROVIDER_PROBE)

def raw(s):
    return exact(s,"_Work? _counts(AnimeWitcherNativeProvider provider) => null;","_Work? _counts(AnimeWitcherNativeProvider provider) =>\n    provider.debugDetailSeedUtf8Work;")

def helper(s):
    return exact(s,"void main() {",HIST+"\n\nvoid main() {")

def c40(s):
    s=exact(helper(s),C40_ANCHOR,C40_TEMP)
    anchor="    debugPrintSynchronously(\n      'DETAIL_SEED_NONOBJECT_FIXTURE"
    return exact(s,anchor,"    _checkSeedUtf8Work(mixed.provider, mixedUtf8Before, 'C40_mixed', 1203, 9068);\n    _checkSeedUtf8Work(equivalent.provider, equivalentUtf8Before, 'C40_equivalent', 480, 3620);\n"+anchor)

def c46(s):
    s=helper(s)
    anchor="    final beforeModels = _counts(p);"
    s=exact(s,anchor,"    final seedUtf8Before = p.debugDetailSeedUtf8Work;\n"+anchor)
    anchor="    final html = p.debugHtmlDecodeCalls - beforeHtml;"
    return exact(s,anchor,"    _checkSeedUtf8Work(p, seedUtf8Before, 'C46_settled_home', 140, 800);\n"+anchor)

def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--stock",action="store_true"); args=ap.parse_args()
    originals={p:p.read_bytes() for p in (SOURCE,PROVIDER,RAW,C40,C46)}
    changes={SOURCE:source(originals[SOURCE].decode(),args.stock),PROVIDER:provider(originals[PROVIDER].decode()),RAW:raw(originals[RAW].decode()),C40:c40(originals[C40].decode()),C46:c46(originals[C46].decode())}
    try:
        for p,s in changes.items():p.write_text(s)
        flags=["--dart-define=AW_DETAIL_SEED_UTF8_STOCK=true"] if args.stock else []
        run=subprocess.run(["flutter","test","--no-pub","--reporter","expanded",*flags,*[str(p.relative_to(ROOT)) for p in (RAW,C40,C46,ADJ)]],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        for p,b in originals.items():p.write_bytes(b)
    print(run.stdout,end="")
    print(run.stderr,end="")
    run.check_returncode()
    for phase in ("C40_mixed","C40_equivalent","C46_settled_home"):
        assert sum("DETAIL_SEED_UTF8_HISTORICAL " in line and f"phase={phase} " in line for line in run.stdout.splitlines())==1,phase

if __name__=="__main__":
    main()
