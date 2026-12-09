import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _settings = {
  'fields': {
    'search_settings': {
      'mapValue': {
        'fields': {
          'app_id_v3': {'stringValue': 'AWFIXTURE'},
          'api_key': {'stringValue': 'fixture-search-only'},
          'browse_api_key': {'stringValue': 'fixture-browse-only'},
          'is_search_active': {'booleanValue': true},
        },
      },
    },
    'seasons': {
      'mapValue': {
        'fields': {
          'current': {'stringValue': 'موسم إعدادات التجربة'},
        },
      },
    },
  },
};

void main() {
  test('retired Upcoming keeps shared cold settings and suppresses only its browse', () async {
    final dio = Dio();
    addTearDown(() => dio.close(force: true));
    final sharedEntered = Completer<void>();
    final sharedRelease = Completer<void>();
    final settings = <RequestOptions>[];
    final browse = <RequestOptions>[];
    final unexpected = <Uri>[];
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) async {
          void respond(Object data) {
            handler.resolve(
              Response(requestOptions: request, data: data, statusCode: 200),
            );
          }

          if (request.uri.path.endsWith('/Settings/constants')) {
            settings.add(request);
            if (!sharedEntered.isCompleted) sharedEntered.complete();
            await sharedRelease.future;
            respond(_settings);
          } else if (request.uri.path == '/1/indexes/series/browse') {
            browse.add(request);
            respond(const {
              'hits': [
                {
                  'objectID': 'fixture-live',
                  'name': 'ملصق من النتيجة السارية',
                  'details': {'state': 'لم يتم بثه بعد'},
                },
              ],
              'nbPages': 1,
            });
          } else {
            unexpected.add(request.uri);
            handler.reject(DioException(requestOptions: request));
          }
        },
      ),
    );
    final provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(MemoryStorageService()),
    );
    final retired = CancelToken();
    final live = CancelToken();
    const testDeadline = Duration(seconds: 5);
    final retiredRequest = provider.getUpcomingPage(cancelToken: retired);
    final retiredCheck = expectLater(
      retiredRequest,
      throwsA(
        isA<DioException>().having(
          (error) => error.type,
          'type',
          DioExceptionType.cancel,
        ),
      ),
    );
    final liveRequest = provider.getUpcomingPage(cancelToken: live);
    final otherConsumer = provider.getSeasonConfig();
    await sharedEntered.future.timeout(testDeadline);
    try {
      expect(settings, hasLength(1));
      expect(settings.single.cancelToken, isNull);
      expect(browse, isEmpty);
      retired.cancel('closed test route');
      expect(live.isCancelled, isFalse);
    } finally {
      sharedRelease.complete();
    }
    await retiredCheck.timeout(testDeadline);
    final season = await otherConsumer.timeout(testDeadline);
    final page = await liveRequest.timeout(testDeadline);
    expect(settings, hasLength(1));
    expect(browse, hasLength(1));
    expect(browse.single.cancelToken, same(live));
    expect(browse.single.uri.queryParameters['page'], '0');
    expect(page.items.single.status, ShowStatus.upcoming);
    expect(page.items.single.title, 'ملصق من النتيجة السارية');
    expect(page.hasMore, isFalse);
    expect(season.current, 'موسم إعدادات التجربة');
    expect(unexpected, isEmpty);
    // Raw terminal marker for the exact gate; this is a correctness control.
    print(
      'UPCOMING_SHARED_CONSTANTS settings=1 retired_browse=0 live_browse=1 season_live=true',
    );
  });
}
