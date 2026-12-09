import 'package:animewitcher/core/utils/manga_image_request_headers.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('supplied user agents keep exact case, order and caller copy', () {
    final original = Map<String, String>.unmodifiable({
      'Referer': 'local-fixture',
      'uSeR-aGeNt': 'provider-override',
      'User-Agent': 'also-preserved',
      'Cookie': 'mocked=cookie',
    });
    final result = mangaImageRequestHeaders(original);
    expect(result, original);
    expect(result.keys, orderedEquals(original.keys));
    result['Cookie'] = 'edited downstream';
    expect(original['Cookie'], 'mocked=cookie');
  });

  test('omitted user agent is appended after original fields', () {
    final original = {'Referer': 'local-fixture', 'Origin': 'mocked-origin'};
    final result = mangaImageRequestHeaders(original);
    expect(result.keys, ['Referer', 'Origin', 'User-Agent']);
    expect(result['User-Agent'], mangaImageUserAgent);
    expect(mangaImageRequestHeaders(const {}), {
      'User-Agent': mangaImageUserAgent,
    });
  });
}
