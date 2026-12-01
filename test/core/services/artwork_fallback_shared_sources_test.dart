import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

void main() {
  test('poster and banner share the same missing-artwork responses', () async {
    const id = 196027001;
    const kitsuPoster = 'https://fixture.invalid/poster';
    const kitsuCover = 'https://fixture.invalid/banner';
    final requests = <String>[];
    final dio = Dio();
    addTearDown(() => dio.close(force: true));
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final host = options.uri.host;
          requests.add(host);
          final Map<String, dynamic> data = switch (host) {
            'graphql.anilist.co' => {
              'data': {
                'Page': {'media': []},
              },
            },
            'api.ani.zip' => {
              'mappings': {'kitsu_id': 9},
              'images': [
                {'coverType': 'poster', 'url': 'https://fixture.invalid/tvdb'},
              ],
            },
            'kitsu.app' => {
              'data': {
                'attributes': {
                  'posterImage': {'large': kitsuPoster},
                  'coverImage': {'original': kitsuCover},
                },
              },
            },
            _ => throw StateError('Unexpected fixture request: $host'),
          };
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

    final result = await Future.wait([
      artwork.posterFor(id),
      artwork.bannerFor(id),
    ]);

    expect(result, [kitsuPoster, kitsuCover]);
    expect(requests, ['graphql.anilist.co', 'api.ani.zip', 'kitsu.app']);
  });
}
