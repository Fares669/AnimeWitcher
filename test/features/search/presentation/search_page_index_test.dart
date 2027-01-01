import 'package:animewitcher/features/search/presentation/search_page_index.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('appending exposes only new results in the new snapshot', () {
    final index = SearchPageIndex<String>();
    final initial = ['A', 'a', 'B'];
    String key(String value) => value.toLowerCase();
    final first = index.append(initial, ['B', 'C'], key, hasMore: true);
    expect(initial, ['A', 'a', 'B']);
    expect(first, ['A', 'B', 'C']);
    expect(searchPageGenerationOf(first), isNotNull);
    expect(searchPageGenerationOf(initial), isNull);

    final duplicate = index.append(first, ['b'], key, hasMore: true);
    expect(duplicate, same(first));

    final last = index.append(first, ['c', 'D'], key, hasMore: false);
    expect(last, ['A', 'B', 'C', 'D']);
    expect(searchPageGenerationOf(last), same(searchPageGenerationOf(first)));
    expect(first, ['A', 'B', 'C']);
    expect(() => first[3], throwsRangeError);
    expect(() => first[0] = 'updated', throwsUnsupportedError);
  });

  test('reset creates an independent result generation', () {
    final index = SearchPageIndex<String>();
    String key(String value) => value;
    final first = index.append(['old'], ['old2'], key, hasMore: true);
    index.reset();
    final latest = index.append(['fresh'], ['fresh2'], key, hasMore: true);
    expect(first, ['old', 'old2']);
    expect(latest, ['fresh', 'fresh2']);
    expect(searchPageGenerationOf(latest), isNot(same(searchPageGenerationOf(first))));
  });
}
