import 'package:animewitcher/features/search/presentation/search_page_index.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'old Search views still report their own bounds as later pages arrive',
    () {
      final index = SearchPageIndex<String>();
      final first = index.append([], ['A', 'B'], (row) => row, hasMore: true);
      final second = index.append(first, ['C'], (row) => row, hasMore: true);
      expect(second[2], 'C');
      expect(first[1], 'B');
      for (final bad in [-1, 2, 20]) {
        expect(
          () => first[bad],
          throwsA(
            isA<RangeError>()
                .having((error) => error.invalidValue, 'index requested', bad)
                .having((error) => error.start, 'first valid index', 0)
                .having(
                  (error) => error.end,
                  'last index from the old view',
                  1,
                ),
          ),
        );
      }
      expect(() => first[1] = 'new', throwsUnsupportedError);
    },
  );
}
