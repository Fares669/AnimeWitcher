import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

void main() {
  test(
    'large overlapping artwork queues preserve query ordering and limits',
    () async {
      const baseId = 196027100;
      const url = 'https://fixture.invalid/artwork';
      final batches = <List<int>>[];
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            expect(options.uri.host, 'graphql.anilist.co');
            final variables = (options.data as Map)['variables'] as Map;
            final ids = (variables['ids'] as List).cast<int>();
            batches.add(ids.toList());
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'data': {
                    'Page': {
                      'media': [
                        for (final id in ids)
                          {
                            'idMal': id,
                            'bannerImage': url,
                            'coverImage': {'extraLarge': url},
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
      final artwork = ArtworkFallbackService(dio, MemoryStorageService());

      final answers = await Future.wait([
        for (var i = 0; i < 70; i++) artwork.posterFor(baseId + i),
        for (var i = 35; i < 120; i++) artwork.bannerFor(baseId + i),
      ]);

      expect(answers, everyElement(url));
      expect(batches, [
        [for (var i = 0; i < 50; i++) baseId + i],
        [for (var i = 50; i < 100; i++) baseId + i],
        [for (var i = 100; i < 120; i++) baseId + i],
      ]);
    },
  );
}
