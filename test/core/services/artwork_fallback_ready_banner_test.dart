import 'dart:async';

import 'package:animewitcher/core/network/dio_client_provider.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

void main() {
  test(
    'a direct AniZip banner can resolve while a Kitsu poster is pending',
    () async {
      const baseline = bool.fromEnvironment('ARTWORK_MEASURE_0032_BASELINE');
      const id = 196027201;
      const banner = 'https://wide.fixture.invalid/direct';
      const poster = 'https://poster.fixture.invalid/kitsu';
      final holdPoster = Completer<void>();
      final reachedKitsu = Completer<void>();
      final requests = <String>[];
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      addTearDown(() {
        if (!holdPoster.isCompleted) holdPoster.complete();
      });
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) async {
            final host = options.uri.host;
            requests.add(host);
            Map<String, dynamic> data;
            switch (host) {
              case 'graphql.anilist.co':
                data = {
                  'data': {
                    'Page': {'media': []},
                  },
                };
              case 'api.ani.zip':
                data = {
                  'images': [
                    {'coverType': 'fanart', 'url': banner},
                  ],
                  'mappings': {'kitsu_id': 723},
                };
              case 'kitsu.app':
                reachedKitsu.complete();
                await holdPoster.future;
                data = {
                  'data': {
                    'attributes': {
                      'posterImage': {'large': poster},
                      'coverImage': {
                        'original':
                            'https://wide.fixture.invalid/not-preferred',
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
      final scope = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(MemoryStorageService()),
          dioClientProvider.overrideWithValue(dio),
        ],
      );
      addTearDown(scope.dispose);
      final service = scope.read(artworkFallbackServiceProvider);
      var completedPoster = false;
      var completedBanner = false;
      final posterFuture = service.posterFor(id).then((value) {
        completedPoster = true;
        return value;
      });
      final bannerFuture = service.bannerFor(id).then((value) {
        completedBanner = true;
        return value;
      });
      await reachedKitsu.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(Duration.zero);
      expect(completedPoster, isFalse);
      expect(completedBanner, !baseline);
      expect(service.cachedBanner(id), baseline ? null : banner);
      await scope.pump();
      expect(
        scope.read(artworkFallbackServiceProvider),
        same(service),
        reason: 'publishing one asset must keep the unresolved poster alive',
      );
      holdPoster.complete();
      expect(await Future.wait([posterFuture, bannerFuture]), [poster, banner]);
      expect(requests, ['graphql.anilist.co', 'api.ani.zip', 'kitsu.app']);
      await scope.pump();
      expect(
        await scope.read(artworkFallbackServiceProvider).bannerFor(id),
        banner,
      );
      expect(requests, hasLength(3));
    },
  );
}
