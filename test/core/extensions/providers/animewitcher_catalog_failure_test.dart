import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/network/stale_connection_retry.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _TestStorageService extends StorageService {
  @override
  bool isHighQualityPostersEnabled() => true;

  @override
  bool isEpisodeImagesFromAniZipEnabled() => false;
}

AnimeWitcherNativeProvider _provider(Dio dio) => AnimeWitcherNativeProvider(
  dio,
  SettingsRepository(_TestStorageService()),
  algoliaSearchApiKey: 'synthetic-catalog-failure-fixture',
);

Dio _catalogDio({
  required int Function() homeSectionStatus,
  Map<String, dynamic>? homeSections,
  Map<String, dynamic>? algoliaPayload,
  int Function()? algoliaStatus,
  Dio? client,
}) {
  final dio = client ?? Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        final path = options.uri.path;
        if (path == '/healthy-held' && options.uri.host == '127.0.0.1') {
          handler.next(options);
          return;
        }
        if (path.contains('Settings/home_sections')) {
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: homeSectionStatus(),
              data: homeSections ?? const <String, dynamic>{},
            ),
          );
          return;
        }
        if (options.uri.host.contains('algolia.net')) {
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode:
                  algoliaStatus?.call() ?? (algoliaPayload == null ? 503 : 200),
              data: algoliaPayload ?? const <String, dynamic>{},
            ),
          );
          return;
        }
        handler.resolve(
          Response<dynamic>(
            requestOptions: options,
            statusCode: options.method == 'POST' ? 503 : 200,
            data: const <String, dynamic>{},
          ),
        );
      },
    ),
  );
  return dio;
}

Map<String, dynamic> _homeSectionsDocument() {
  return <String, dynamic>{
    'name': 'projects/animewitcher-1c66d/databases/(default)/documents/Settings/home_sections',
    'fields': <String, dynamic>{
      'sections': <String, dynamic>{
        'arrayValue': <String, dynamic>{
          'values': <Map<String, dynamic>>[
            <String, dynamic>{
              'mapValue': <String, dynamic>{
                'fields': <String, dynamic>{
                  'title': const <String, dynamic>{'stringValue': 'Latest'},
                  'type': const <String, dynamic>{'stringValue': 'list'},
                  'index_name': const <String, dynamic>{
                    'stringValue': 'series',
                  },
                  'enabled': const <String, dynamic>{'booleanValue': true},
                  'order': const <String, dynamic>{'integerValue': '1'},
                  'hits_per_page': const <String, dynamic>{
                    'integerValue': '10',
                  },
                },
              },
            },
          ],
        },
      },
    },
  };
}

Map<String, dynamic> _algoliaHits() {
  return <String, dynamic>{
    'hits': <Map<String, dynamic>>[
      <String, dynamic>{
        'objectID': 'offline-retry',
        'anime_id': 'offline-retry',
        'name': 'Retry Anime',
      },
    ],
    'nbPages': 1,
  };
}

void main() {
  test('294 native Home error retry recovers the catalogue without cutting an unrelated healthy HTTP body', () async {
    var sectionRequests = 0;
    var healthyRequests = 0;
    final sawBodyPrefix = Completer<void>();
    final releaseHealthy = Completer<void>();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final subscription = server.listen((request) async {
      expect(request.uri.path, '/healthy-held');
      healthyRequests++;
      try {
        request.response.contentLength = 14;
        request.response.bufferOutput = false;
        request.response.write('prefix-');
        await request.response.flush();
        await releaseHealthy.future;
        request.response.write('finish!');
        await request.response.close();
      } on HttpException {
        // The stock transport closes the client before releasing the body.
      } on SocketException {
        // The consumer verifies whether the existing response reached EOF.
      }
    });
    final dio = _catalogDio(
      client: createAnimeWitcherDio(receiveTimeout: const Duration(seconds: 8)),
      // Fail both the current layout and its older-document fallback.
      homeSectionStatus: () => ++sectionRequests <= 2 ? 503 : 200,
      homeSections: _homeSectionsDocument(),
      algoliaPayload: _algoliaHits(),
    );
    final provider = _provider(dio);
    final firstError = Completer<void>();
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(provider),
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        mangaHasOwnTabProvider.overrideWithValue(true),
      ],
    );
    final home = container.listen(homeDataProvider, (_, next) {
      if (next is HomeError && !firstError.isCompleted) firstError.complete();
    }, fireImmediately: true);
    Future<({String bytes, Object? error})> readInFlight() async {
      final output = <int>[];
      try {
        final reply = await dio.get<ResponseBody>(
          'http://127.0.0.1:${server.port}/healthy-held',
          options: Options(responseType: ResponseType.stream),
        );
        await for (final chunk in reply.data!.stream) {
          output.addAll(chunk);
          if (output.length >= 7 && !sawBodyPrefix.isCompleted)
            sawBodyPrefix.complete();
        }
        return (bytes: String.fromCharCodes(output), error: null);
      } catch (error) {
        return (bytes: String.fromCharCodes(output), error: error);
      }
    }

    try {
      await firstError.future.timeout(const Duration(seconds: 5));
      debugPrint(
        'DISC294 initialError=${home.read().runtimeType} sections=$sectionRequests',
      );
      expect(home.read(), isA<HomeError>());
      final healthy = readInFlight();
      try {
        await sawBodyPrefix.future.timeout(const Duration(seconds: 5));
      } on TimeoutException {
        debugPrint('DISC294 prefix timeout: serverRequests=$healthyRequests');
        rethrow;
      }
      // This is the same controller method called by HomeScreen's visible
      // recoverable-error Retry, rather than a direct adapter test.
      await container.read(homeDataProvider.notifier).retry();
      expect(sectionRequests, 3);
      final recovered = home.read() as HomeSuccess;
      expect(recovered.data['Latest']!.single.title, 'Retry Anime');
      releaseHealthy.complete();
      final result = await healthy.timeout(const Duration(seconds: 5));
      debugPrint(
        'DISC294 HomeRecovered=true healthyRequests=$healthyRequests body=${result.bytes} error=${result.error.runtimeType}',
      );
      expect(result.error, isNull);
      expect(result.bytes, 'prefix-finish!');
      expect(healthyRequests, 1);
    } finally {
      if (!releaseHealthy.isCompleted) releaseHealthy.complete();
      home.close();
      container.dispose();
      dio.close(force: true);
      await subscription.cancel();
      await server.close(force: true);
    }
  }, timeout: const Timeout(Duration(seconds: 20)));

  test(
    'search page reports catalog transport failure instead of empty results',
    () async {
      await expectLater(
        _provider(_catalogDio(homeSectionStatus: () => 200))
            .searchPage('test', const ProviderSearchFilters()),
        throwsA(isA<StateError>()),
      );
    },
  );

  test(
    'home reports unavailable section configuration instead of blank success',
    () async {
      await expectLater(
        _provider(_catalogDio(homeSectionStatus: () => 200)).getHome(),
        throwsA(isA<StateError>()),
      );
    },
  );

  test(
    'failed home configuration is not cached so retry can succeed',
    () async {
      var homeSectionRequests = 0;
      final provider = _provider(
        _catalogDio(
          homeSectionStatus: () {
            homeSectionRequests += 1;
            return homeSectionRequests <= 2 ? 503 : 200;
          },
          homeSections: _homeSectionsDocument(),
          algoliaPayload: _algoliaHits(),
        ),
      );

      await expectLater(provider.getHome(), throwsA(isA<StateError>()));

      final home = await provider.getHome();
      expect(homeSectionRequests, 3);
      expect(home['Latest'], isNotNull);
      expect(home['Latest']!.first.title, 'Retry Anime');
    },
  );

  test('failed search is not sticky so retry can succeed', () async {
    var algoliaCalls = 0;
    final provider = _provider(
      _catalogDio(
        homeSectionStatus: () => 200,
        algoliaPayload: _algoliaHits(),
        algoliaStatus: () {
          algoliaCalls += 1;
          return algoliaCalls == 1 ? 503 : 200;
        },
      ),
    );

    await expectLater(
      provider.searchPage('test', const ProviderSearchFilters()),
      throwsA(isA<StateError>()),
    );

    provider.prepareForNetworkRetry();
    final page = await provider.searchPage(
      'test',
      const ProviderSearchFilters(),
    );
    expect(algoliaCalls, 2);
    expect(page.items, isNotEmpty);
    expect(page.items.first.title, 'Retry Anime');
  });
}
