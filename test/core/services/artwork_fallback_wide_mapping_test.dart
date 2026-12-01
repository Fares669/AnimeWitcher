import 'dart:collection';

import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

class _CountingMap extends MapBase<String, dynamic> {
  _CountingMap(this._data, this.watched);

  final Map<String, dynamic> _data;
  final String watched;
  var reads = 0;

  @override
  dynamic operator [](Object? key) {
    if (key == watched) reads++;
    return _data[key];
  }

  @override
  void operator []=(String key, dynamic value) => _data[key] = value;

  @override
  Iterable<String> get keys => _data.keys;

  @override
  void clear() => _data.clear();

  @override
  dynamic remove(Object? key) => _data.remove(key);
}

void main() {
  test('wide AniZip hits do not read unneeded Kitsu mapping fields', () async {
    const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0030_BASELINE');
    const first = 196027101;
    const mixed = first + 24;
    const kitsuOnly = first + 25;
    final responses = <int, (_CountingMap, _CountingMap)>{};
    final kitsuUrls = <String>[];
    final calls = <String>[];
    final dio = Dio();
    addTearDown(() => dio.close(force: true));
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final host = options.uri.host;
          calls.add(host);
          Map<String, dynamic> data;
          switch (host) {
            case 'graphql.anilist.co':
              data = {
                'data': {
                  'Page': {'media': []},
                },
              };
            case 'api.ani.zip':
              final id = options.queryParameters['mal_id'] as int;
              final mapping = _CountingMap({'kitsu_id': id}, 'kitsu_id');
              final body = _CountingMap({
                'mappings': mapping,
                'images': [
                  if (id != kitsuOnly)
                    {
                      'coverType': 'fanart',
                      'url': 'https://wide.fixture.invalid/$id',
                    },
                ],
              }, 'mappings');
              responses[id] = (body, mapping);
              data = body;
            case 'kitsu.app':
              kitsuUrls.add(options.uri.path);
              data = {
                'data': {
                  'attributes': {
                    'posterImage': {
                      'large': 'https://poster.fixture.invalid/one',
                    },
                    'coverImage': {
                      'original': 'https://wide.fixture.invalid/kitsu',
                    },
                  },
                },
              };
            default:
              throw StateError('Unexpected fixture request: ${options.uri}');
          }
          handler.resolve(
            Response<Map<String, dynamic>>(
              requestOptions: options,
              statusCode: 200,
              data: data,
            ),
          );
        },
      ),
    );
    final artwork = ArtworkFallbackService(dio, MemoryStorageService());
    final results = await Future.wait([
      for (var id = first; id <= kitsuOnly; id++) artwork.bannerFor(id),
      artwork.posterFor(mixed),
    ]);
    expect(results, [
      for (var id = first; id < kitsuOnly; id++)
        'https://wide.fixture.invalid/$id',
      'https://wide.fixture.invalid/kitsu',
      'https://poster.fixture.invalid/one',
    ]);
    expect(calls.where((host) => host == 'graphql.anilist.co'), hasLength(1));
    expect(responses, hasLength(26));
    expect(
      kitsuUrls,
      unorderedEquals(['/api/edge/anime/$mixed', '/api/edge/anime/$kitsuOnly']),
    );
    var unnecessaryFields = 0;
    for (var id = first; id < mixed; id++) {
      final (body, mapping) = responses[id]!;
      unnecessaryFields += body.reads + mapping.reads;
    }
    expect(unnecessaryFields, baseline ? 48 : 0);
    for (final id in [mixed, kitsuOnly]) {
      final (body, mapping) = responses[id]!;
      expect((body.reads, mapping.reads), (1, 1));
    }
  });
}
