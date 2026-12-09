import 'package:animewitcher/features/manga/reader/widgets/manga_reader_visible_pages.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('an expired sample no longer wins or contributes a fraction', () {
    final pages = MangaReaderVisiblePages()..record(10, .9);
    pages.advanceRound();
    pages.record(11, .8);
    pages.advanceRound();
    expect(pages.mostVisiblePage, 10);

    pages.advanceRound();
    expect(pages.mostVisiblePage, 11);
    expect(pages.fractionOf(10), 0);
    expect(pages.fractionOf(11), .8);

    pages.advanceRound();
    expect(pages.isEmpty, isTrue);
    expect(pages.mostVisiblePage, isNull);
  });

  test('refreshed and re-entering pages retain insertion-order tie breaks', () {
    final pages = MangaReaderVisiblePages()
      ..record(10, .8)
      ..record(11, .8);
    pages.advanceRound();
    pages.record(10, .8);
    pages.advanceRound();
    expect(pages.mostVisiblePage, 10);

    pages.advanceRound();
    expect(pages.fractionOf(11), 0);
    pages.record(11, .8);
    expect(pages.mostVisiblePage, 10);
    pages.advanceRound();
    expect(pages.mostVisiblePage, 11);
  });

  test('nonpositive samples do not become most visible', () {
    final pages = MangaReaderVisiblePages()
      ..record(1, 0)
      ..record(2, -.1);
    expect(pages.isEmpty, isFalse);
    expect(pages.mostVisiblePage, isNull);
  });
}
