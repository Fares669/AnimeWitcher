import 'dart:collection';

import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

class _MeasuredImage extends MapBase<String, String> {
  _MeasuredImage(String type, String url)
    : _values = {'coverType': type, 'url': url};

  final Map<String, String> _values;
  int typeReads = 0;

  @override
  String? operator [](Object? key) {
    if (key == 'coverType') typeReads++;
    return _values[key];
  }

  @override
  void operator []=(String key, String value) => _values[key] = value;

  @override
  Iterable<String> get keys => _values.keys;

  @override
  void clear() => _values.clear();

  @override
  String? remove(Object? key) => _values.remove(key);
}

void main() {
  test(
    'both AniZip assets are selected in priority order without a Kitsu mapping',
    () async {
      const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0040_BASELINE');
      const id = 217938002;
      const cover = 'https://fixture.invalid/poster';
      const wide = 'https://fixture.invalid/fanart';
      final rows = [
        for (var i = 0; i < 20; i++)
          _MeasuredImage(switch (i) {
            0 => 'banner',
            3 => 'Background',
            7 => 'Fanart',
            18 => 'Poster',
            _ => 'logo',
          }, i == 7 || i == 18 ? ' ' : 'https://fixture.invalid/other-$i'),
        _MeasuredImage('POSTER', ' $cover '),
        _MeasuredImage('FANART', ' $wide '),
        _MeasuredImage('poster', 'https://fixture.invalid/later-poster'),
        _MeasuredImage('fanart', 'https://fixture.invalid/later-fanart'),
      ];
      final calls = <String>[];
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final host = options.uri.host;
            calls.add(host);
            final Map<String, dynamic> body = switch (host) {
              'graphql.anilist.co' => {
                'data': {
                  'Page': {'media': []},
                },
              },
              'api.ani.zip' => {
                'images': rows,
                'mappings': {'kitsu_id': 0},
              },
              _ => throw StateError(
                'Unexpected fixture request: ${options.uri}',
              ),
            };
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: body,
              ),
            );
          },
        ),
      );
      final service = ArtworkFallbackService(dio, MemoryStorageService());
      expect(
        await Future.wait([service.posterFor(id), service.bannerFor(id)]),
        [cover, wide],
      );
      expect(rows.fold(0, (a, row) => a + row.typeReads), baseline ? 43 : 22);
      expect(calls, ['graphql.anilist.co', 'api.ani.zip']);
    },
  );
}
