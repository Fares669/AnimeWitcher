import 'dart:async';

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

  test(
    'AniZip banner fallback keeps the first result of the highest priority',
    () async {
      const fanartId = 196027021;
      const backgroundId = 196027022;
      final requests = <String>[];
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final host = options.uri.host;
            requests.add(host);
            Map<String, dynamic> data;
            if (host == 'graphql.anilist.co') {
              data = {
                'data': {
                  'Page': {'media': []},
                },
              };
            } else if (host == 'api.ani.zip') {
              final id = options.queryParameters['mal_id'];
              data = {
                'images': [
                  100,
                  {
                    'coverType': 'banner',
                    'url': 'https://fixture.invalid/banner',
                  },
                  {'coverType': 'BACKGROUND', 'url': ' '},
                  {
                    'coverType': 'BackGround',
                    'url': ' https://fixture.invalid/first-background ',
                  },
                  {
                    'coverType': 'background',
                    'url': 'https://fixture.invalid/second-background',
                  },
                  {'coverType': 'FaNaRt', 'url': ' '},
                  if (id == fanartId) ...[
                    {
                      'coverType': 'FANART',
                      'url': ' https://fixture.invalid/first-fanart ',
                    },
                    {
                      'coverType': 'fanart',
                      'url': 'https://fixture.invalid/second-fanart',
                    },
                  ],
                ],
              };
            } else {
              throw StateError('Unexpected fixture request: $host');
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
      expect(
        await Future.wait([
          artwork.bannerFor(fanartId),
          artwork.bannerFor(backgroundId),
        ]),
        [
          'https://fixture.invalid/first-fanart',
          'https://fixture.invalid/first-background',
        ],
      );
      expect(requests, ['graphql.anilist.co', 'api.ani.zip', 'api.ani.zip']);
    },
  );

  test(
    'concurrent MAL aliases join only the active Kitsu artwork request',
    () async {
      const baseline = bool.fromEnvironment('ARTWORK_MEASURE_BASELINE');
      const first = 196027051;
      const second = 196027052;
      const later = 196027053;
      const poster = 'https://fixture.invalid/shared-kitsu-poster';
      const banner = 'https://fixture.invalid/shared-kitsu-banner';
      final hold = Completer<void>();
      final reachedKitsu = Completer<void>();
      final completedAliases = Completer<void>();
      var anizipRequests = 0;
      var kitsuRequests = 0;
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) async {
            Map<String, dynamic> data;
            switch (options.uri.host) {
              case 'graphql.anilist.co':
                data = {
                  'data': {
                    'Page': {'media': []},
                  },
                };
              case 'api.ani.zip':
                anizipRequests++;
                if (anizipRequests == 2) completedAliases.complete();
                data = {
                  'mappings': {'kitsu_id': 460},
                  'images': [],
                };
              case 'kitsu.app':
                expect(options.uri.path, '/api/edge/anime/460');
                expect(
                  options.headers.entries
                      .where((e) => e.key.toLowerCase() == 'accept')
                      .single
                      .value,
                  'application/vnd.api+json',
                );
                kitsuRequests++;
                if (!reachedKitsu.isCompleted) reachedKitsu.complete();
                await hold.future;
                data = {
                  'data': {
                    'attributes': {
                      'posterImage': {'large': poster},
                      'coverImage': {'original': banner},
                    },
                  },
                };
              default:
                throw StateError('Unexpected fixture request: ${options.uri}');
            }
            handler.resolve(
              Response<Map<String, dynamic>>(
                statusCode: 200,
                requestOptions: options,
                data: data,
              ),
            );
          },
        ),
      );
      final artwork = ArtworkFallbackService(dio, MemoryStorageService());
      final firstResults = Future.wait([
        artwork.posterFor(first),
        artwork.bannerFor(second),
      ]);
      await Future.wait([completedAliases.future, reachedKitsu.future])
          .timeout(const Duration(seconds: 2));
      // Both mocked AniZip aliases have answered; finish forwarding to Kitsu.
      await Future<void>.delayed(Duration.zero);
      expect(anizipRequests, 2);
      expect(kitsuRequests, baseline ? 2 : 1);

      hold.complete();
      expect(await firstResults, [poster, banner]);
      expect(await artwork.posterFor(later), poster);
      expect(kitsuRequests, baseline ? 3 : 2);
    },
  );
}
