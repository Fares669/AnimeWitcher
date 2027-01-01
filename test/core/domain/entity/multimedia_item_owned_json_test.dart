import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _owned(Map<String, dynamic> source) =>
    jsonDecode(jsonEncode(source)) as Map<String, dynamic>;

void main() {
  test('owned default JSON episode wrappers still detach all mutable fields', () {
    final source = _owned({
      'title': 'Fixture &amp; title',
      'url': 'https://example.invalid/title',
      'type': 'anime',
      'episodes': <Map<String, dynamic>>[
        {
          'name': 'Episode &amp; one',
          'url': 'https://example.invalid/episode',
          'season': 1,
          'episode': 1,
          'headers': {'x-fixture': 'episode'},
          'streams': [
            {
              'url': 'https://example.invalid/stream',
              'source': 'fixture',
              'headers': {'x-fixture': 'stream'},
              'subtitles': [
                {'url': 'https://example.invalid/subtitle', 'label': 'fixture'},
              ],
            },
          ],
          'ignored': {'legacy': ['value']},
        },
      ],
    });
    final owned = MultimediaItem.fromOwnedJson(source);
    final public = MultimediaItem.fromJson(source);
    final wire = jsonEncode(public.toJson());
    expect(jsonEncode(owned.toJson()), wire);

    final rawEpisode = (source['episodes'] as List).single as Map<String, dynamic>;
    final rawHeaders = rawEpisode['headers'] as Map<String, dynamic>;
    final rawStream = (rawEpisode['streams'] as List).single as Map<String, dynamic>;
    final rawStreamHeaders = rawStream['headers'] as Map<String, dynamic>;
    final rawSubtitles = rawStream['subtitles'] as List;
    rawEpisode['name'] = 'External edit';
    rawHeaders['x-fixture'] = 'external episode';
    rawStreamHeaders['x-fixture'] = 'external stream';
    rawSubtitles.clear();
    expect(jsonEncode(owned.toJson()), wire);
    expect(jsonEncode(public.toJson()), wire);

    final episode = owned.episodes!.single;
    episode.headers!['x-fixture'] = 'local episode';
    episode.streams!.single.headers!['x-fixture'] = 'local stream';
    episode.streams!.single.subtitles!.clear();
    owned.episodes!.clear();
    expect(rawHeaders['x-fixture'], 'external episode');
    expect(rawStreamHeaders['x-fixture'], 'external stream');
    expect(rawEpisode['name'], 'External edit');
    expect(jsonEncode(public.toJson()), wire);
    expect((source['episodes'] as List), hasLength(1));
  });

  test('owned default JSON and public parser reject the same invalid nested episode shapes', () {
    for (final episodes in <Object?>[
      1,
      [null],
      [42],
      [{'name': 1}],
      [{'name': 'valid', 'headers': {'wrong': 1}}],
      [{'name': 'valid', 'streams': [1]}],
    ]) {
      final source = _owned({'title': 'valid', 'episodes': episodes});
      expect(() => MultimediaItem.fromJson(source), throwsA(isA<TypeError>()));
      expect(() => MultimediaItem.fromOwnedJson(source), throwsA(isA<TypeError>()));
    }
  });
}
