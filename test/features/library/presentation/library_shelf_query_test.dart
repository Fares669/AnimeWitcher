import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/features/library/presentation/library_lists.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:flutter_test/flutter_test.dart';

MultimediaItem _item(String title, MultimediaContentType type) =>
    MultimediaItem(title: title, url: title, posterUrl: '', contentType: type);

void main() {
  test('shelf search requires every word and preserves shelf order', () {
    final items = [
      _item('One Piece Film: Red', MultimediaContentType.movie),
      _item('Red Garden', MultimediaContentType.anime),
      _item('One Piece RED إصدار', MultimediaContentType.manga),
    ];

    expect(filterLibraryTitles(items, '  REd\tPiEcE  '), [items[0], items[2]]);
    expect(filterLibraryTitles(items, 'إصد piece'), [items[2]]);
    expect(filterLibraryTitles(items, '   '), items);
  });

  test('Library lookup equates composed and decomposed hamza carriers', () {
    const composed = 'رؤية البئر';
    // The short vowels can come before the separately encoded hamza in
    // copied or canonically decomposed Arabic.
    const decomposed = 'رُو\u0652\u0654يَةُ البِي\u0652\u0654ر';
    const plain = 'روية البير';
    final oldTitle = _item(decomposed, MultimediaContentType.anime);
    final plainTitle = _item(plain, MultimediaContentType.anime);
    final items = [plainTitle, oldTitle];
    final keys = Expando<String>();
    final typed = LibraryTitleQuery(composed);
    final pasted = LibraryTitleQuery(decomposed);

    expect(typed.filter(items, titleKeys: keys), [oldTitle]);
    expect(typed.matchesTitle(decomposed), isTrue);
    expect(pasted.matchesTitle(composed), isTrue);
    expect(typed.sameWordsAs(pasted), isTrue);
    expect(LibraryTitleQuery(plain).filter(items, titleKeys: keys), [
      plainTitle,
    ]);
    expect(oldTitle.title, decomposed);
  });

  test(
    'recent watch and read shelves count only their own media without changing history',
    () {
      final types = [
        MultimediaContentType.movie,
        MultimediaContentType.manga,
        MultimediaContentType.anime,
      ];
      final history = [
        for (var i = 0; i < types.length; i++)
          HistoryItem(
            item: _item(types[i].name, types[i]),
            timestamp: i,
            position: 0,
            duration: 0,
          ),
      ];

      expect(libraryRecentEntries(history, LibraryMediaKind.anime), [
        history[0],
        history[2],
      ]);
      expect(libraryRecentEntries(history, LibraryMediaKind.manga), [history[1]]);
      expect(libraryRecentCounts(history), (anime: 2, manga: 1));
      expect(history.map((entry) => entry.item.contentType), types);
    },
  );
}
