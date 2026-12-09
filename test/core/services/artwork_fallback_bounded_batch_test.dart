import 'dart:async';

import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

void main() {
  test(
    'overlapping artwork queues keep order and immutable per-batch demand',
    () async {
      const baseId = 196027100;
      const url = 'https://fixture.invalid/artwork';
      final batches = <List<int>>[];
      final fields = <(bool, bool)>[];
      final holds = <Completer<void>>[];
      final allArrived = Completer<void>();
      final dio = Dio();
      addTearDown(() {
        for (final hold in holds) {
          if (!hold.isCompleted) hold.complete();
        }
        dio.close(force: true);
      });
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) async {
            expect(options.uri.host, 'graphql.anilist.co');
            final body = options.data as Map;
            final ids = ((body['variables'] as Map)['ids'] as List)
                .cast<int>()
                .toList();
            final query = body['query'] as String;
            batches.add(ids);
            fields.add((
              query.contains('coverImage'),
              query.contains('bannerImage'),
            ));
            final hold = Completer<void>();
            holds.add(hold);
            if (holds.length == 3) allArrived.complete();
            await hold.future;
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'data': {
                    'Page': {
                      'media': [
                        for (final id in ids.reversed)
                          {
                            'idMal': id,
                            'bannerImage': '$url/banner/$id',
                            'coverImage': {'extraLarge': '$url/cover/$id'},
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
      final covers = [
        for (var i = 0; i < 70; i++) artwork.posterFor(baseId + i),
      ];
      final banners = [
        for (var i = 35; i < 120; i++) artwork.bannerFor(baseId + i),
      ];
      final answers = Future.wait([...covers, ...banners]);
      await allArrived.future.timeout(const Duration(seconds: 3));
      expect(batches, [
        [for (var i = 0; i < 50; i++) baseId + i],
        [for (var i = 50; i < 100; i++) baseId + i],
        [for (var i = 100; i < 120; i++) baseId + i],
      ]);
      expect(fields, [(true, true), (true, true), (false, true)]);
      expect(artwork.posterFor(baseId + 49), same(covers[49]));
      expect(artwork.bannerFor(baseId + 49), same(banners[14]));

      // Respond to the last enqueued query first. The earlier outstanding
      // demand snapshots must not be overwritten by the later flushes.
      holds[2].complete();
      expect(await Future.wait(banners.skip(65)), [
        for (var i = 100; i < 120; i++) '$url/banner/${baseId + i}',
      ]);
      expect(artwork.hasResolved(baseId), isFalse);
      expect(artwork.hasResolvedBanner(baseId + 35), isFalse);
      expect(artwork.hasResolved(baseId + 100), isFalse);

      holds[1].complete();
      expect(await Future.wait(covers.skip(50)), [
        for (var i = 50; i < 70; i++) '$url/cover/${baseId + i}',
      ]);
      expect(artwork.hasResolved(baseId), isFalse);
      expect(artwork.hasResolved(baseId + 70), isFalse);
      holds[0].complete();
      expect(await answers, [
        for (var i = 0; i < 70; i++) '$url/cover/${baseId + i}',
        for (var i = 35; i < 120; i++) '$url/banner/${baseId + i}',
      ]);
      expect(batches, hasLength(3));
      expect(artwork.hasResolvedBanner(baseId), isFalse);
      expect(artwork.hasResolved(baseId + 100), isFalse);
    },
  );
}
