#!/usr/bin/env python3
"""Count actual native episode label validator and regex work."""
from pathlib import Path
import argparse, subprocess
ROOT=Path(__file__).resolve().parents[2]
SOURCE=ROOT/'lib/core/utils/episode_label.dart'
DIR=ROOT/'test/core/extensions/providers'
TEST=DIR/'animewitcher_episode_display_number_work_test.dart'
WITNESSES=[["animewitcher_firestore_composite_work_test.dart","    final episodes = await provider.getEpisodes(url);","    debugPrintSynchronously(\n      'FIRESTORE_COMPOSITE_EPISODES","    const displayStock = bool.fromEnvironment('AW_EPISODE_DISPLAY_INTEGER_STOCK');\n    final displayCalls = debugRawEpisodeDisplayValidatorCalls - displayBeforeCalls;\n    final displayScans = debugRawEpisodeDisplayRegexScans - displayBeforeScans;\n    expect([displayCalls, displayScans], displayStock ? [3000, 3000] : [0, 0]);\n    debugPrintSynchronously(\n      'EPISODE_DISPLAY_CANONICAL stock=$displayStock '\n      'validator_calls=$displayCalls regex_scans=$displayScans '\n      'json_sha=${_digest([actual, intros])} request_sha=${_requestDigest(adapter)}',\n    );"],["animewitcher_episode_map_copy_work_test.dart","    final rows = await p.getEpisodes(_url('summary'));","    _report(f, 'summary', calls, actual, [[verifiedIntro.start, verifiedIntro.end]]);","    const displayStock = bool.fromEnvironment('AW_EPISODE_DISPLAY_INTEGER_STOCK');\n    final displayCalls = debugRawEpisodeDisplayValidatorCalls - displayBeforeCalls;\n    final displayScans = debugRawEpisodeDisplayRegexScans - displayBeforeScans;\n    expect([displayCalls, displayScans], displayStock ? [1000, 1000] : [0, 0]);\n    debugPrintSynchronously(\n      'EPISODE_DISPLAY_SUMMARY stock=$displayStock '\n      'validator_calls=$displayCalls regex_scans=$displayScans '\n      'json_sha=${_digest([actual, [[verifiedIntro.start, verifiedIntro.end]]])} '\n      'request_sha=${f.requestDigest}',\n    );"]]
IMPORT="import 'package:animewitcher/core/utils/episode_label.dart'\n    show debugRawEpisodeDisplayValidatorCalls, debugRawEpisodeDisplayRegexScans;\n"
def exact(s,a,b):
    assert s.count(a)==1,(a,s.count(a))
    return s.replace(a,b)
def instrument(s):
    a='/// Preserve a supplied numeric display value'
    s=exact(s,a,'int debugRawEpisodeDisplayValidatorCalls = 0;\nint debugRawEpisodeDisplayRegexScans = 0;\n\n'+a)
    a='String? rawEpisodeNumberForDisplay(Object? value) {'
    i=s.index(a);j=s.index('\n}',i)+2
    part=exact(s[i:j],a,a+'\n  debugRawEpisodeDisplayValidatorCalls++;')
    a='  return _rawEpisodeNumber.hasMatch(normalizeLocalizedDigits(raw.trim()))'
    part=exact(part,a,'  debugRawEpisodeDisplayRegexScans++;\n'+a)
    return s[:i]+part+s[j:]
def instrument_fixture(s):
    s=exact(s,"    show rawEpisodeNumberForDisplay;", "    show rawEpisodeNumberForDisplay, debugRawEpisodeDisplayValidatorCalls, debugRawEpisodeDisplayRegexScans;")
    return exact(s,'List<int>? _work() => null;','List<int>? _work() => [debugRawEpisodeDisplayValidatorCalls, debugRawEpisodeDisplayRegexScans];')
def instrument_witness(s,name,begin,end,code):
    s=exact(s,"import 'dart:convert';\n","import 'dart:convert';\n"+IMPORT)
    s=exact(s,begin,'    final displayBeforeCalls = debugRawEpisodeDisplayValidatorCalls;\n    final displayBeforeScans = debugRawEpisodeDisplayRegexScans;\n'+begin)
    return exact(s,end,code+'\n'+end)
def main():
    p=argparse.ArgumentParser();p.add_argument('--stock',action='store_true');a=p.parse_args()
    originals={SOURCE:SOURCE.read_text(),TEST:TEST.read_text(),**{DIR/w[0]:(DIR/w[0]).read_text() for w in WITNESSES}}
    try:
        SOURCE.write_text(instrument(originals[SOURCE]));TEST.write_text(instrument_fixture(originals[TEST]))
        for w in WITNESSES:
            path=DIR/w[0];path.write_text(instrument_witness(originals[path],*w))
        flags=['--dart-define=AW_EPISODE_DISPLAY_INTEGER_STOCK=true'] if a.stock else []
        result=subprocess.run(['flutter','test','--no-pub',*flags,str(TEST.relative_to(ROOT)),*[str((DIR/w[0]).relative_to(ROOT)) for w in WITNESSES],'--reporter','expanded'],cwd=ROOT,capture_output=True,text=True,timeout=420)
    finally:
        for path,original in originals.items(): path.write_text(original)
    print(result.stdout,end='');print(result.stderr,end='');result.check_returncode()
    for marker in ['EPISODE_DISPLAY_CANONICAL','EPISODE_DISPLAY_SUMMARY','EPISODE_DISPLAY_RESULT']:assert marker in result.stdout,marker
if __name__=='__main__':main()
