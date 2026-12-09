import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

class _CountingStorage extends MemoryStorageService {
  int writes = 0;
  Map<String, String> saved = {};
  @override
  Future<void> setFallbackPosters(Map<String, String> value) async {
    writes++;
    saved = value;
  }
}

void main() {
  test('banner lookup does not write the disk cache for posters', () {
    fakeAsync((clock) {
      const id = 196027220;
      const cover = 'https://fixture.invalid/cover';
      const banner = 'https://fixture.invalid/banner';
      final storage = _CountingStorage();
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            expect(options.uri.host, 'graphql.anilist.co');
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'data': {
                    'Page': {
                      'media': [
                        {
                          'idMal': id,
                          'bannerImage': banner,
                          'coverImage': {'large': cover},
                        },
                      ],
                    },
                  },
                },
              ),
            );
          },
        ),
      );
      final artwork = ArtworkFallbackService(dio, storage);
      String? result;
      artwork.bannerFor(id).then((value) => result = value);
      clock.elapse(const Duration(milliseconds: 32));
      expect(result, banner, reason: 'the in-memory banner is still available');
      clock.elapse(const Duration(seconds: 6));
      expect(storage.writes, 0, reason: 'banners are not persisted');
      artwork.posterFor(id).then((value) => result = value);
      clock.elapse(const Duration(milliseconds: 32));
      expect(result, cover);
      clock.elapse(const Duration(seconds: 6));
      expect(storage.writes, 1);
      expect(storage.saved['$id'], cover);
    });
  });
}
