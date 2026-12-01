import 'package:animewitcher/features/skip/data/chapter_skip_source.dart';
import 'package:animewitcher/features/skip/data/skip_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('fixed chapter aliases and multi-label priority stay exact', () {
    const expected = <String, SkipType?>{
      '  ': null,
      'starting the show': null,
      'Cold open': null,
      'OP 1': SkipType.intro,
      'cold-open opening': SkipType.intro,
      'Openingcredits': SkipType.intro,
      'Opening credits and credits': SkipType.intro,
      'THERMEsong': null,
      'Themesong': SkipType.intro,
      'Theme\nsong': SkipType.intro,
      '  INTRO  ': SkipType.intro,
      'preview afterward': null,
      'Opening: Previously': SkipType.recap,
      'ending and intro': SkipType.intro,
      'ED': SkipType.outro,
      'ouTtro': SkipType.outro,
      'EndCredits': SkipType.outro,
      'CLOSING\tCREDIT': SkipType.outro,
      'end_credit': null,
      'credits-focused': SkipType.outro,
      'crediting': null,
      'openingless': null,
      'clipoutro': null,
      'حلقة + Credits': SkipType.outro,
    };
    for (final entry in expected.entries) {
      expect(ChapterSkipSource.classify(entry.key), entry.value, reason: entry.key);
    }
  });
}
