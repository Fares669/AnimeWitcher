import 'dart:async';

import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';

const _cover = 'https://fixture.invalid/cover.png';
const _banner = 'https://fixture.invalid/banner.png';

void main() {
  test(
    'simultaneous sequential-batch art paths share only active mappings',
    () async {
      const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0072_BASELINE');
      const id = 99220202;
      final allowSource = Completer<void>();
      final firstSource = Completer<void>();
      final secondGraphQuery = Completer<void>();
      var anilist = 0;
      var mapping = 0;
      final manager = Dio();
      addTearDown(manager.close);
      manager.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            switch (options.uri.host) {
              case 'graphql.anilist.co':
                anilist++;
                handler.resolve(
                  Response(
                    requestOptions: options,
                    data: {
                      'data': {
                        'Page': {'media': []},
                      },
                    },
                  ),
                );
                if (anilist == 2) secondGraphQuery.complete();
              case 'api.ani.zip':
                expect(options.queryParameters['mal_id'], id);
                mapping++;
                if (mapping == 1) firstSource.complete();
                unawaited(
                  allowSource.future.then((_) {
                    handler.resolve(
                      Response(
                        requestOptions: options,
                        data: {
                          'images': [
                            {'coverType': 'poster', 'url': _cover},
                            {'coverType': 'fanart', 'url': _banner},
                          ],
                        },
                      ),
                    );
                  }),
                );
              default:
                handler.reject(DioException(requestOptions: options));
            }
          },
        ),
      );
      final service = ArtworkFallbackService(manager, StorageService());
      final poster = service.posterFor(id);
      await firstSource.future.timeout(const Duration(seconds: 4));
      final banner = service.bannerFor(id);
      await secondGraphQuery.future.timeout(const Duration(seconds: 4));
      for (var i = 0; i < 10; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      final overlap = mapping;
      allowSource.complete();
      expect(await Future.wait([poster, banner]), [_cover, _banner]);
      expect(anilist, 2, reason: 'separate batches reached the source');
      expect(overlap, baseline ? 2 : 1);
      expect(mapping, overlap);
      expect(await service.bannerFor(id), _banner);
      expect(await service.posterFor(id), _cover);
      expect(mapping, overlap);
      debugPrint('ARTWORK_0072_MAPPING_GETS $overlap');
    },
  );

  test(
    'failed AniZip metadata can be requested again after completion',
    () async {
      const id = 99220203;
      var mapping = 0;
      final manager = Dio();
      addTearDown(manager.close);
      manager.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            switch (options.uri.host) {
              case 'api.ani.zip':
                mapping++;
                if (mapping > 1) {
                  handler.resolve(
                    Response(
                      requestOptions: options,
                      data: {
                        'images': [
                          {'coverType': 'poster', 'url': _cover},
                        ],
                      },
                    ),
                  );
                } else {
                  handler.reject(DioException(requestOptions: options));
                }
              default:
                // An offline AniList request must not cache an absent fallback.
                handler.reject(DioException(requestOptions: options));
            }
          },
        ),
      );
      final service = ArtworkFallbackService(manager, StorageService());
      expect(await service.posterFor(id), isNull);
      expect(await service.posterFor(id), _cover);
      expect(mapping, 2);
    },
  );
}
