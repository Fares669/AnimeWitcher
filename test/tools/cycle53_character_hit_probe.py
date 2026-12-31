#!/usr/bin/env python3
"""Count actual factory map normalization attempts and restore source."""
import argparse
from pathlib import Path
import subprocess

ROOT=Path(__file__).resolve().parents[2]
SOURCE=ROOT/'lib/core/account/animewitcher_character_models.dart'
TEST=ROOT/'test/core/extensions/providers/animewitcher_character_hit_work_test.dart'

def exact(s,old,new):
    assert s.count(old)==1,old
    return s.replace(old,new)

def instrument(s,stock):
    anchor='class AnimeWitcherCharacterHit {'
    s=exact(s,anchor,anchor+'\n  static int debugAlgoliaHitMapCopies = 0;')
    start=s.index('  factory AnimeWitcherCharacterHit.fromAlgolia(')
    end=s.index('\n  }',start)+4
    part=s[start:end]
    if stock:
        old='    final hit = decode.stringMap(raw);'
        part=exact(part,old,'    if (raw is Map) debugAlgoliaHitMapCopies++;\n'+old)
    else:
        old='      hit = decode.stringMap(raw);'
        part=exact(part,old,'      if (raw is Map) debugAlgoliaHitMapCopies++;\n'+old)
    return s[:start]+part+s[end:]

def instrument_test(s):
    return exact(s,'int? _copies() => null;',
                 'int? _copies() => AnimeWitcherCharacterHit.debugAlgoliaHitMapCopies;')

def main():
    p=argparse.ArgumentParser();p.add_argument('--stock',action='store_true');a=p.parse_args()
    original=SOURCE.read_text();fixture=TEST.read_text()
    try:
        SOURCE.write_text(instrument(original,a.stock))
        TEST.write_text(instrument_test(fixture))
        flags=['--dart-define=AW_CHARACTER_HIT_MAP_STOCK=true'] if a.stock else []
        result=subprocess.run(['flutter','test','--no-pub','--dart-define=ANIMEWITCHER_FIREBASE_API_KEY=test-api-key',
            *flags,str(TEST.relative_to(ROOT)),'--reporter','expanded'],cwd=ROOT,capture_output=True,text=True,timeout=360)
    finally:
        SOURCE.write_text(original);TEST.write_text(fixture)
    print(result.stdout,end='');print(result.stderr,end='')
    result.check_returncode()
if __name__=='__main__':
    main()
