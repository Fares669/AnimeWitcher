#!/usr/bin/env python3
"""Measure actual airing timestamp normalization coercions."""
import argparse
import subprocess
from pathlib import Path

ROOT=Path(__file__).resolve().parents[2]
SOURCE=ROOT/"lib/core/extensions/providers/animewitcher_native_provider.dart"
TEST=ROOT/"test/core/extensions/providers"
RAW=TEST/"animewitcher_airing_timestamp_work_test.dart"
ADJ=tuple(TEST/p for p in ("animewitcher_broadcast_schedule_page_test.dart","animewitcher_upcoming_airing_test.dart","animewitcher_upcoming_unaired_test.dart","native_upcoming_shared_constants_test.dart"))
OLD="    if (raw == null || _text(raw).isEmpty) return 0;\n    double? value = raw is num ? raw.toDouble() : double.tryParse(_text(raw));\n    if (value == null) {\n      final date = DateTime.tryParse(_text(raw));"
NEW="    if (raw == null) return 0;\n    // Numeric values already have a nonempty decimal representation.\n    // Reuse one immutable string trim, but preserve the exact old sequence\n    // of text observations for every non-string, non-numeric legacy value.\n    final text = raw is String ? raw.trim() : null;\n    if (raw is! num && (text ?? _text(raw)).isEmpty) return 0;\n    double? value = raw is num\n        ? raw.toDouble()\n        : double.tryParse(text ?? _text(raw));\n    if (value == null) {\n      final date = DateTime.tryParse(text ?? _text(raw));"
PROBE="  int _debugAiringNormalizations = 0;\n  int _debugAiringNumericTexts = 0;\n  int _debugAiringStringTexts = 0;\n  int _debugAiringOtherTexts = 0;\n  int _debugAiringDirectStringTrims = 0;\n  int _debugAiringTrims = 0;\n\n  @visibleForTesting\n  ({\n    int normalizations,\n    int numericTexts,\n    int stringTexts,\n    int otherTexts,\n    int directStringTrims,\n    int trims,\n  }) get debugAiringTimestampWork => (\n    normalizations: _debugAiringNormalizations,\n    numericTexts: _debugAiringNumericTexts,\n    stringTexts: _debugAiringStringTexts,\n    otherTexts: _debugAiringOtherTexts,\n    directStringTrims: _debugAiringDirectStringTrims,\n    trims: _debugAiringTrims,\n  );\n\n  String _probeAiringText(dynamic raw) {\n    if (raw is num) {\n      _debugAiringNumericTexts++;\n    } else if (raw is String) {\n      _debugAiringStringTexts++;\n    } else {\n      _debugAiringOtherTexts++;\n    }\n    // The actual _text executes its original toString().trim(). A throwing\n    // custom conversion increments the attempt, but never its completed trim.\n    final result = _text(raw);\n    if (raw != null) _debugAiringTrims++;\n    return result;\n  }\n\n  String _probeAiringStringTrim(String raw) {\n    _debugAiringDirectStringTrims++;\n    final result = raw.trim();\n    _debugAiringTrims++;\n    return result;\n  }\n"
STOCK="  int _normalizeUnixSeconds(dynamic raw) {\n    _debugAiringNormalizations++;\n    if (raw == null || _probeAiringText(raw).isEmpty) return 0;\n    double? value = raw is num\n        ? raw.toDouble()\n        : double.tryParse(_probeAiringText(raw));\n    if (value == null) {\n      final date = DateTime.tryParse(_probeAiringText(raw));"
CANDIDATE="  int _normalizeUnixSeconds(dynamic raw) {\n    _debugAiringNormalizations++;\n    if (raw == null) return 0;\n    // Numeric values already have a nonempty decimal representation.\n    // Reuse one immutable string trim, but preserve the exact old sequence\n    // of text observations for every non-string, non-numeric legacy value.\n    final text = raw is String ? _probeAiringStringTrim(raw) : null;\n    if (raw is! num && (text ?? _probeAiringText(raw)).isEmpty) return 0;\n    double? value = raw is num\n        ? raw.toDouble()\n        : double.tryParse(text ?? _probeAiringText(raw));\n    if (value == null) {\n      final date = DateTime.tryParse(text ?? _probeAiringText(raw));"

def exact(s,old,new):
    assert s.count(old)==1,(old,s.count(old))
    return s.replace(old,new)

def source(s,stock):
    block="  int _normalizeUnixSeconds(dynamic raw) {\n"+(OLD if stock else NEW)
    return exact(s,block,PROBE+"\n"+(STOCK if stock else CANDIDATE))

def raw(s):
    return exact(s,"_Work? _counts(AnimeWitcherNativeProvider provider) => null;","_Work? _counts(AnimeWitcherNativeProvider provider) =>\n    provider.debugAiringTimestampWork;")

def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--stock",action="store_true");args=ap.parse_args()
    originals={p:p.read_bytes() for p in (SOURCE,RAW)}
    changes={SOURCE:source(originals[SOURCE].decode(),args.stock),RAW:raw(originals[RAW].decode())}
    try:
        for p,s in changes.items():p.write_text(s)
        flags=["--dart-define=AW_AIRING_TIMESTAMP_STOCK=true"] if args.stock else []
        run=subprocess.run(["flutter","test","--no-pub","--reporter","expanded",*flags,*[str(p.relative_to(ROOT)) for p in (RAW,*ADJ)]],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        for p,b in originals.items():p.write_bytes(b)
    print(run.stdout,end="")
    print(run.stderr,end="")
    run.check_returncode()
    for phase in ("watching","broadcast","details_aliases"):
        assert sum("AIRING_TIMESTAMP_RESULT " in line and f"phase={phase} " in line for line in run.stdout.splitlines())==1,phase

if __name__=="__main__":
    main()
