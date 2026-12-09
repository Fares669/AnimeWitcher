import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_instant_results.dart';
import 'package:flutter_test/flutter_test.dart';

MultimediaItem _item(String title, String key) =>
    MultimediaItem(title: title, url: '/$key', posterUrl: '');

void main() {
  test(
    'related rows keep first ten real matches without reading beyond them',
    () {
      final top = _item('Cowboy Bebop: TV', 'top');
      final matches = [
        for (var index = 0; index < 10; index++)
          _item('COWBOY BEBOP part $index', 'part-$index'),
      ];
      Iterable<MultimediaItem> items() sync* {
        yield _item('Not part of this series', 'other');
        yield _item('Cowboy Bebop', 'top');
        yield* matches;
        fail('the overlay did not stop reading after its tenth related result');
      }

      final related = SearchInstantResults.sameSeries(top, items());
      expect(related, orderedEquals(matches));
      expect(() => related.add(top), throwsUnsupportedError);
    },
  );
}
