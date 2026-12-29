import 'dart:async';

import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

class _CountingStorage extends MemoryStorageService {
  int writes = 0;
  @override
  Future<void> setFallbackPosters(Map<String, String> value) async {
    writes++;
  }
}

void main() {
  test('warm positive artwork survives bounded cache churn without writes', () {
    fakeAsync((clock) {
      int id(int index) => 98400000 + index;
      String title(int index) => 'title-$index';
      String cover(Object key) => 'https://cover.test/$key';
      String banner(Object key) => 'https://banner.test/$key';
      var requests = 0;
      final storage = _CountingStorage();
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests++;
            Map<String, dynamic> data;
            if (options.uri.host == 'api.ani.zip') {
              data = {'images': [], 'mappings': {}};
            } else {
              expect(options.uri.host, 'graphql.anilist.co');
              final vars =
                  (options.data as Map<String, dynamic>)['variables']
                      as Map<String, dynamic>;
              final ids = vars['ids'] as List<int>?;
              data = {
                'data': ids != null
                    ? {
                        'Page': {
                          'media': [
                            for (final key in ids)
                              if (key != id(2))
                                {
                                  'idMal': key,
                                  'coverImage': {'large': cover(key)},
                                  'bannerImage': banner(key),
                                },
                          ],
                        },
                      }
                    : {
                        for (final entry in vars.cast<String, String>().entries)
                          entry.key: {
                            'media': [
                              if (entry.value != title(2))
                                {
                                  'coverImage': {'large': cover(entry.value)},
                                },
                            ],
                          },
                      },
              };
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
      final artwork = ArtworkFallbackService(dio, storage);
      void load(int index) {
        unawaited(artwork.posterFor(id(index)));
        unawaited(artwork.bannerFor(id(index)));
        unawaited(artwork.posterForTitle(title(index)));
      }

      for (var index = 0; index < 3; index++) {
        load(index);
      }
      clock.elapse(const Duration(milliseconds: 32));
      for (var index = 3; index < 600; index++) {
        load(index);
      }
      clock.elapse(const Duration(seconds: 8));
      expect(storage.writes, 1);
      expect(artwork.hasResolved(id(599)), isTrue);
      expect(artwork.hasResolvedBanner(id(599)), isTrue);
      expect(artwork.hasResolvedTitle(title(599)), isTrue);
      final initialRequests = requests;
      expect(
        artwork.cachedAnimeResolution(id(0), preferBanner: false),
        cover(id(0)),
      );
      expect(
        artwork.cachedAnimeResolution(id(0), preferBanner: true),
        banner(id(0)),
      );
      expect(artwork.cachedTitleResolution(' TITLE-0 '), cover(title(0)));
      expect(artwork.cachedAnimeResolution(id(2), preferBanner: false), '');
      expect(artwork.cachedAnimeResolution(id(2), preferBanner: true), '');
      expect(artwork.cachedTitleResolution(title(2)), '');
      clock.elapse(const Duration(seconds: 6));
      expect(requests, initialRequests);
      expect(storage.writes, 1);
      load(600);
      load(601);
      clock.elapse(const Duration(milliseconds: 64));
      expect(requests, initialRequests + 2);
      for (final index in [1, 2]) {
        expect(artwork.hasResolved(id(index)), isFalse);
        expect(artwork.hasResolvedBanner(id(index)), isFalse);
        expect(artwork.hasResolvedTitle(title(index)), isFalse);
      }
      expect(
        artwork.cachedAnimeResolution(id(0), preferBanner: false),
        cover(id(0)),
      );
      expect(
        artwork.cachedAnimeResolution(id(0), preferBanner: true),
        banner(id(0)),
      );
      expect(artwork.cachedTitleResolution(title(0)), cover(title(0)));
      load(0);
      clock.elapse(const Duration(seconds: 6));
      expect(requests, initialRequests + 2);
      expect(storage.writes, 2);
    });
  });
}
