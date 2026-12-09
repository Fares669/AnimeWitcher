import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';

class _CountedNumber extends Episode {
  _CountedNumber(int number, this.onRead)
    : super(
        name: 'Episode $number',
        url: '/episode/$number',
        season: number ~/ 1200 + 1,
        episode: number,
      );
  final VoidCallback onRead;

  @override
  int get episode {
    onRead();
    return super.episode;
  }
}

void main() {
  test('canonical model episode copy avoids sorting not detachment', () {
    const count = 1600;
    var reads = 0;
    final catalog = [
      for (var i = 1; i <= count; i++) _CountedNumber(i, () => reads++),
    ];
    final model = MultimediaItem(
      title: 'Anime',
      url: '/anime',
      posterUrl: '',
      episodes: catalog,
    );
    reads = 0;
    final copy = model.copyWith(title: 'Changed heading');
    final readCount = reads;
    expect(identical(copy.episodes, model.episodes), isFalse);
    for (var i = 0; i < count; i++) {
      expect(copy.episodes![i], same(catalog[i]));
    }
    copy.episodes!.removeLast();
    expect(model.episodes!.length, count);
    expect(catalog.length, count);
    const stock = bool.fromEnvironment('AW_CYCLE0213_STOCK');
    if (stock) {
      expect(readCount, greaterThan(count));
    } else {
      expect(readCount, count);
    }
    if (const bool.fromEnvironment('AW_CYCLE0213_INSTRUMENTED')) {
      debugPrint('DETAILS0213 canonical episode-number reads=$readCount');
    }

    final duplicate = [
      for (var i = 0; i < 80; i++)
        Episode(
          name: 'Variant $i',
          url: '/variant/$i',
          episode: i % 8,
          season: 1,
        ),
    ];
    for (final fixture in [
      duplicate,
      duplicate.reversed.toList(),
      [catalog[1], catalog[1201], catalog[0]],
    ]) {
      final expected = List<Episode>.of(fixture)
        ..sort((a, b) {
          if (a.season != b.season) return a.season.compareTo(b.season);
          return a.episode.compareTo(b.episode);
        });
      final received = MultimediaItem(
        title: 'mixed',
        url: '/mixed',
        posterUrl: '',
        episodes: fixture,
      ).episodes!;
      for (var i = 0; i < expected.length; i++)
        expect(received[i], same(expected[i]));
    }
  });

  test('parses related items separately from recommendations', () {
    final item = MultimediaItem.fromJson({
      'title': 'Current Anime',
      'url': 'https://example.test/current',
      'posterUrl': 'https://example.test/current.jpg',
      'type': 'anime',
      'related': [
        {
          'title': 'Previous Season',
          'url': 'https://example.test/previous',
          'posterUrl': 'https://example.test/previous.jpg',
          'type': 'anime',
          'relationLabel': 'السابق',
          'relationType': 'PREQUEL',
        },
        {
          'title': 'The Movie',
          'url': 'https://example.test/movie',
          'posterUrl': 'https://example.test/movie.jpg',
          'type': 'movie',
          'relation_label': 'فيلم',
          'relation_type': 'SIDE_STORY',
        },
      ],
      'recommendations': [
        {
          'title': 'Similar Anime',
          'url': 'https://example.test/similar',
          'posterUrl': 'https://example.test/similar.jpg',
          'type': 'anime',
        },
      ],
    });

    expect(item.related, hasLength(2));
    expect(item.related!.first.relationLabel, 'السابق');
    expect(item.related!.first.relationType, 'PREQUEL');
    expect(item.related![1].contentType, MultimediaContentType.movie);
    expect(item.related![1].relationLabel, 'فيلم');
    expect(item.recommendations, hasLength(1));

    final roundTrip = MultimediaItem.fromJson(item.toJson());
    expect(roundTrip.related, hasLength(2));
    expect(roundTrip.related!.first.relationLabel, 'السابق');
    expect(roundTrip.related![1].relationType, 'SIDE_STORY');
    expect(roundTrip.recommendations, hasLength(1));
  });

  test('supports compatibility aliases from extensions', () {
    final item = MultimediaItem.fromJson({
      'title': 'Current Anime',
      'url': 'current',
      'posterUrl': 'current.jpg',
      'relations': [
        {
          'title': 'Next Season',
          'url': 'next',
          'posterUrl': 'next.jpg',
          'relationBadge': 'Next',
          'relation_type': 'SEQUEL',
        },
      ],
    });

    expect(item.related, hasLength(1));
    expect(item.related!.single.relationLabel, 'Next');
    expect(item.related!.single.relationType, 'SEQUEL');
  });

  test('ignores malformed nested related entries safely', () {
    final item = MultimediaItem.fromJson({
      'title': 'Current Anime',
      'url': 'current',
      'posterUrl': 'current.jpg',
      'related': [
        'invalid',
        {'title': 'Valid', 'url': 'valid', 'posterUrl': 'valid.jpg'},
      ],
    });

    expect(item.related, hasLength(1));
    expect(item.related!.single.title, 'Valid');
  });

  test('posterViewerUrl prefers the stored full-size poster', () {
    final item = MultimediaItem(
      title: 'ون بيس',
      url: 'anime://one-piece',
      posterUrl: 'https://cdn.example/medium.jpg',
      fullPosterUrl: 'https://cdn.example/large.jpg',
    );

    expect(item.posterViewerUrl, 'https://cdn.example/large.jpg');
  });

  test('posterViewerUrl falls back to the catalog poster', () {
    final item = MultimediaItem(
      title: 'ون بيس',
      url: 'anime://one-piece',
      posterUrl: 'https://cdn.example/medium.jpg',
    );

    expect(item.posterViewerUrl, 'https://cdn.example/medium.jpg');
  });

  test('posterViewerUrl ignores a blank full-size poster', () {
    final item = MultimediaItem(
      title: 'ون بيس',
      url: 'anime://one-piece',
      posterUrl: 'https://cdn.example/medium.jpg',
      fullPosterUrl: '   ',
    );

    expect(item.posterViewerUrl, 'https://cdn.example/medium.jpg');
  });

  test('round-trips fullPosterUrl through json', () {
    final item = MultimediaItem.fromJson({
      'title': 'ون بيس',
      'url': 'anime://one-piece',
      'posterUrl': 'https://cdn.example/medium.jpg',
      'fullPosterUrl': 'https://cdn.example/large.jpg',
    });

    expect(item.fullPosterUrl, 'https://cdn.example/large.jpg');
    expect(
      MultimediaItem.fromJson(item.toJson()).fullPosterUrl,
      'https://cdn.example/large.jpg',
    );
  });
}
