#!/usr/bin/env python3
"""Measure actual AniZip English title normalization calls."""
import argparse
import subprocess
from pathlib import Path

ROOT=Path(__file__).resolve().parents[2]
LABEL=ROOT/"lib/core/utils/episode_label.dart"
ANIZIP=ROOT/"lib/core/utils/anizip_episode_titles.dart"
RAW=ROOT/"test/core/utils/anizip_episode_title_normalization_work_test.dart"
C45=ROOT/"test/core/extensions/providers/animewitcher_anizip_direct_row_work_test.dart"
OLD_NORMALIZE="String _normalizeEpisodeLabel(String value) =>\n    normalizeLocalizedDigits(value.trim().toLowerCase())\n        .replaceAll(_episodeWhitespace, ' ');"
TEMP_NORMALIZE="int debugEpisodeLabelNormalizationWork = 0;\n\nString _normalizeEpisodeLabel(String value) {\n  debugEpisodeLabelNormalizationWork++;\n  return normalizeLocalizedDigits(value.trim().toLowerCase())\n      .replaceAll(_episodeWhitespace, ' ');\n}"
TEMP_BASE="  static int _debugTitleLabelChecks = 0;\n  static int _debugTitleLabelNormalizations = 0;\n\n  static ({int checks, int normalizations}) get debugTitleLabelWork => (\n    checks: _debugTitleLabelChecks,\n    normalizations: _debugTitleLabelNormalizations,\n  );\n\n  static bool _probeTitleLabel(String value) {\n    final before = debugEpisodeLabelNormalizationWork;\n    final result = isGenericEpisodeTitle(value) || isStandaloneEpisodeLabel(value);\n    _debugTitleLabelChecks++;\n    _debugTitleLabelNormalizations += debugEpisodeLabelNormalizationWork - before;\n    return result;\n  }\n"
C45_HELPER="typedef _TitleWork = ({\n  int checks,\n  int normalizations,\n});\n\nvoid _assertTitleWork(\n  String phase,\n  _TitleWork before, {\n  required int checks,\n  required int stockNormalizations,\n}) {\n  final after = AniZipEnglishEpisodeTitles.debugTitleLabelWork;\n  final actualChecks = after.checks - before.checks;\n  final actualNormalizations = after.normalizations - before.normalizations;\n  const titleStock = bool.fromEnvironment('AW_ANIZIP_TITLE_LABEL_STOCK');\n  expect(actualChecks, checks, reason: phase);\n  expect(actualNormalizations, titleStock ? stockNormalizations : checks,\n      reason: phase);\n  debugPrintSynchronously(\n    'ANIZIP_TITLE_LABEL_C45 stock=$titleStock phase=$phase '\n    'guard_checks=$actualChecks normalization_calls=$actualNormalizations',\n  );\n}"

def exact(s, old, new):
    assert s.count(old)==1,(old,s.count(old))
    return s.replace(old,new)

def instrument_label(s,stock):
    assert ("bool isGenericOrStandaloneEpisodeLabel(" not in s)==stock
    return exact(s,OLD_NORMALIZE,TEMP_NORMALIZE)

def instrument_ani(s,stock):
    old="        isGenericEpisodeTitle(value) ||\n        isStandaloneEpisodeLabel(value)) {" if stock else "        isGenericOrStandaloneEpisodeLabel(value)) {"
    s=exact(s,old,"        _probeTitleLabel(value)) {")
    temp=TEMP_BASE if stock else exact(TEMP_BASE,"final result = isGenericEpisodeTitle(value) || isStandaloneEpisodeLabel(value);","final result = isGenericOrStandaloneEpisodeLabel(value);")
    anchor="  static String? _read(Map<Object?, Object?> row) {"
    return exact(s,anchor,temp+"\n"+anchor)

def instrument_raw(s,stock):
    s=exact(s,"_Work? _counts() => null;","_Work? _counts() => AniZipEnglishEpisodeTitles.debugTitleLabelWork;")
    if stock:
        s=exact(s,"bool _combinedForTest(String? value) =>\n    isGenericOrStandaloneEpisodeLabel(value);","bool _combinedForTest(String? value) =>\n    isGenericEpisodeTitle(value) || isStandaloneEpisodeLabel(value);")
    return s

def wrap(s,anchor,indent,phase,checks,normalizations,var="titleBefore"):
    before=f"{indent}final {var} = AniZipEnglishEpisodeTitles.debugTitleLabelWork;"
    after=f"{indent}_assertTitleWork({phase}, {var}, checks: {checks}, stockNormalizations: {normalizations});"
    return exact(s,anchor,before+"\n"+anchor+"\n"+after)

def instrument_c45(s):
    anchor="import 'package:animewitcher/core/storage/settings_repository.dart';"
    s=exact(s,anchor,anchor+"\nimport 'package:animewitcher/core/utils/anizip_episode_titles.dart' show AniZipEnglishEpisodeTitles;")
    anchor="Future<List<Map<String, Object?>>> _normalRead(_Fixture fixture) async {"
    s=exact(s,anchor,C45_HELPER+"\n\n"+anchor)
    anchor="    final details = await provider.getDetails(_url);"
    s=exact(s,anchor,"    final titleBefore = AniZipEnglishEpisodeTitles.debugTitleLabelWork;\n"+anchor)
    anchor="    expect(adapter.requests, hasLength(2 + (count + 999) ~/ 1000));"
    s=exact(s,anchor,anchor+"\n    _assertTitleWork('native_warm', titleBefore, checks: 0, stockNormalizations: 0);")
    s=wrap(s,"  final rows = await p.getEpisodeMetadata(_url);","  ","'normal-${fixture.revision}-${fixture.count}'","fixture.count","fixture.count * 2")
    s=wrap(s,"    final disabled = await f.provider.getEpisodeMetadata(_url);","    ","'disabled'",0,0,var="disabledTitleBefore")
    s=wrap(s,"    expect(_episodeJson(await f.provider.getEpisodeMetadata(_url)), native);","    ","'rejected'",0,0,var="rejectedTitleBefore")
    s=wrap(s,"    final first = await f.provider.getEpisodeMetadata(_url);","    ","'alias_first'",0,0)
    first,tail=s.split("  test('custom typed direct maps keep normalizing with the exact original snapshot'",1)
    custom,legacy=tail.split("  test('legacy serialized direct row still gives artwork but not a borrowed English title'",1)
    anchor="    final rows = await f.provider.getEpisodeMetadata(_url);"
    custom=wrap(custom,anchor,"    ","'custom_typed'",1,2)
    legacy=wrap(legacy,anchor,"    ","'legacy_serialized'",0,0)
    return first+"  test('custom typed direct maps keep normalizing with the exact original snapshot'"+custom+"  test('legacy serialized direct row still gives artwork but not a borrowed English title'"+legacy

def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--stock",action="store_true")
    args=ap.parse_args()
    originals={p:p.read_bytes() for p in (LABEL,ANIZIP,RAW,C45)}
    changes={LABEL:instrument_label(originals[LABEL].decode(),args.stock),ANIZIP:instrument_ani(originals[ANIZIP].decode(),args.stock),RAW:instrument_raw(originals[RAW].decode(),args.stock),C45:instrument_c45(originals[C45].decode())}
    try:
        for p,s in changes.items(): p.write_text(s)
        flags=["--dart-define=AW_ANIZIP_TITLE_LABEL_STOCK=true"] if args.stock else []
        run=subprocess.run(["flutter","test","--no-pub","--reporter","expanded",*flags,*[str(p.relative_to(ROOT)) for p in (RAW,C45)]],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        for p,b in originals.items():p.write_bytes(b)
    print(run.stdout,end="")
    print(run.stderr,end="")
    run.check_returncode()
    lines=run.stdout.splitlines()
    assert sum("ANIZIP_TITLE_LABEL_C45 " in l and "phase=normal-" in l and "-3000 " in l for l in lines)==3
    assert sum("ANIZIP_TITLE_LABEL_PREDICATE " in l for l in lines)==1

if __name__=="__main__":
    main()
