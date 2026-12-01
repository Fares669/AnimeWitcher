import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('episode selection keys preserve raw variants and delimiters', () {
    for (final (season, number, url) in [
      (1, 0, ''),
      (-1, 400, 'https://example.test/حلقة/1?a=%23|b'),
      (17, -2, '  legacy://show|separator  '),
    ]) {
      for (final status in DubStatus.values) {
        final episode = Episode(
          name: 'Selection fixture',
          url: url,
          season: season,
          episode: number,
          dubStatus: status,
        );
        expect(
          episodeSelectionKey(episode),
          [season, number, status.name, url].join('|'),
        );
      }
    }
  });
}
