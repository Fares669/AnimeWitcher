import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/utils/offset_pager.dart';
import 'package:flutter_test/flutter_test.dart';

MultimediaItem _item(String url, String title) =>
    MultimediaItem(url: url, title: title, posterUrl: '');

void main() {
  test(
    'catalog keys preserve raw URLs but use ID and title for white-space URLs',
    () async {
      final absolute = _item('https://catalog.test/work', 'a');
      final spaced = _item('  https://catalog.test/work ', 'a');
      final missing = _item('', 'fallback');
      final whiteSpace = _item('\u2000\uFEFF \n ', 'fallback');
      final relative = _item('/عنوان/سجل', 'a');
      final cjk = _item('アニメ', 'a');
      expect(multimediaItemPageKey(spaced), '  https://catalog.test/work ');
      expect(multimediaItemPageKey(whiteSpace), '0|fallback');
      expect(multimediaItemPageKey(relative), '/عنوان/سجل');
      expect(multimediaItemPageKey(cjk), 'アニメ');

      final pager = OffsetPager<MultimediaItem>(keyOf: multimediaItemPageKey);
      await pager.loadNext(
        (_) async => (
          items: [absolute, spaced, missing, whiteSpace, relative, cjk],
          nextOffset: 6,
          hasMore: false,
        ),
      );
      expect(
        pager.items,
        orderedEquals([absolute, spaced, missing, relative, cjk]),
      );
    },
  );
}
