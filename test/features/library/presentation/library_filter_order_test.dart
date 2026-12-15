import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/library/presentation/library_lists.dart';
import 'package:flutter_test/flutter_test.dart';

MultimediaItem _item(String text, int index) => MultimediaItem(
  title: text,
  url: 'https://fixture.invalid/$index',
  posterUrl: '',
);

void main() {
  test('library title filter preserves ordered aliases in list and streamed shelves', () {
    final one = _item('One Piece', 1);
    final two = _item('ONE PIECE film Red', 2);
    final three = _item('إصدار ون بيس 新', 3);
    final four = _item('No result', 4);
    Iterable<MultimediaItem> stream() sync* {
      yield one;
      yield two;
      yield three;
      yield four;
      yield one;
    }

    expect(filterLibraryTitles(stream(), '  piEcE '), [one, two, one]);
    expect(filterLibraryTitles(stream(), 'PIECE\tred'), [two]);
    // Vowel marks are ignored in both the title and the query (UI551),
    // but an actual different letter must still exclude the title.
    expect(filterLibraryTitles(stream(), 'وَن'), [three]);
    expect(filterLibraryTitles(stream(), 'وَم'), isEmpty);
    final vocalized = _item('وَن بِيس', 5);
    final aliases = [vocalized, four, three, vocalized];
    expect(filterLibraryTitles(aliases, 'ون'), [vocalized, three, vocalized]);
    expect(vocalized.title, 'وَن بِيس');
    expect(filterLibraryTitles(stream(), 'ون 新'), [three]);
    final blank = filterLibraryTitles(stream(), '\u00a0 \t');
    expect(blank, [one, two, three, four, one]);
    blank.add(four);
    expect(blank.last, same(four));
  });
}
