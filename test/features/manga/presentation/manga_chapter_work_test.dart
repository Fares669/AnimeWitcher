import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_browse.dart';
import 'package:flutter_test/flutter_test.dart';

MangaChapter _chapter(String id, double? number, [String label = '']) =>
    MangaChapter(
      id: id,
      mangaId: 'm',
      url: 'chapter://$id',
      name: label,
      number: number,
    );

void main() {
  test(
    'numeric chapter prefixes retain Unicode, decimals and leading zeros',
    () {
      final cases = [
        _chapter('zero', -0.0),
        _chapter('one', 1),
        _chapter('twelve', 12),
        _chapter('fraction', 12.5),
        _chapter('hundred', 100),
        _chapter('negative', -12),
        _chapter('localized', null, 'Special ۱۲.۵'),
        _chapter('zero-title', null, 'Story ٠١'),
        _chapter('large', 1200000000000),
        _chapter('special', null, 'Special Café'),
      ];
      List<String> find(String q) =>
          cases.where(mangaChapterMatcher(q)).map((c) => c.id).toList();
      expect(find('۱'), [
        'one',
        'twelve',
        'fraction',
        'hundred',
        'localized',
        'large',
      ]);
      expect(find('٠'), ['zero', 'zero-title']);
      expect(find('٠١'), ['zero-title']);
      expect(find('١٢,٥'), ['fraction', 'localized']);
      expect(find('12.'), ['fraction', 'localized']);
      expect(find('CAFÉ'), ['special']);
    },
  );

  test('range groups are detached and retain ordering for tied and special chapters', () {
    final a = _chapter('a', 1);
    final b = _chapter('b', 2);
    final sameNumber = _chapter('b2', 2);
    final c = _chapter('c', 3);
    final special = _chapter('special', null);
    final fixtures = [
      [a, b, c],
      [a, special, c],
      [c, b, a],
      [c, special, b, a],
      [b, a, sameNumber, c],
    ];
    for (final fixture in fixtures) {
      final original = [...fixture];
      final flat = mangaChaptersInReadingOrder(fixture);
      final ranges = mangaChapterRanges(fixture, size: 2);
      expect(ranges.expand((group) => group), orderedEquals(flat));
      ranges.first.removeLast();
      ranges.last.add(special);
      expect(fixture, orderedEquals(original));
    }
  });
}
