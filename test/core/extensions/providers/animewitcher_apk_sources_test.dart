import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import 'firestore_wire_fixture.dart';

class _TestStorageService extends StorageService {
  @override
  bool isHighQualityPostersEnabled() => false;

  @override
  bool isEpisodeImagesFromAniZipEnabled() => false;
}

Map<String, dynamic> _stringField(String value) =>
    <String, dynamic>{'stringValue': value};

Map<String, dynamic> _mapField(Map<String, dynamic> fields) =>
    <String, dynamic>{
      'mapValue': <String, dynamic>{'fields': fields},
    };

Map<String, dynamic> _settingsDocument({bool searchActive = true}) {
  return <String, dynamic>{
    'name':
        'projects/animewitcher-1c66d/databases/(default)/documents/Settings/constants',
    'fields': <String, dynamic>{
      'search_settings': _mapField(<String, dynamic>{
        'app_id_v3': _stringField('SRCAPP'),
        'api_key': _stringField('search-key'),
        'browse_api_key': _stringField('browse-key'),
        'is_search_active': <String, dynamic>{'booleanValue': searchActive},
      }),
      'seasons': _mapField(<String, dynamic>{
        'past': _stringField('شتاء عام 2025'),
        'current': _stringField('ربيع عام 2026'),
        'next': _stringField('صيف عام 2026'),
      }),
    },
  };
}

Map<String, dynamic> _homeSectionsDocument() {
  return <String, dynamic>{
    'name':
        'projects/animewitcher-1c66d/databases/(default)/documents/Settings/home_sections',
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

Map<String, dynamic> _algoliaHits({
  String title = 'Hit',
  String animeId = 'hit-1',
  int page = 0,
  int nbPages = 1,
}) {
  return <String, dynamic>{
    'hits': <Map<String, dynamic>>[
      <String, dynamic>{
        'objectID': animeId,
        'anime_id': animeId,
        'name': title,
        'tags': <String>['اكشن'],
        'poster_uri': 'https://cdn.example.test/hit.jpg',
      },
    ],
    'page': page,
    'nbPages': nbPages,
  };
}

Map<String, dynamic> _algoliaObject() {
  return <String, dynamic>{
    'objectID': 'naruto',
    'name': 'ناروتو',
    'poster_uri': 'https://cdn.example.test/naruto.jpg',
    'tags': <String>['اكشن'],
  };
}

bool _isAlgolia(Uri uri) =>
    uri.host.contains('algolia.net') || uri.host.contains('algolianet.com');

({Dio dio, List<RequestOptions> requests}) _stubDio({
  bool searchActive = true,
  bool paginateHome = false,
  Map<String, dynamic> Function(RequestOptions)? newsResponse,
  int Function(RequestOptions options)? statusFor,
}) {
  final requests = <RequestOptions>[];
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        requests.add(options);
        final path = options.uri.path;
        final status = statusFor?.call(options) ?? 200;
        dynamic data = const <String, dynamic>{};
        if (path.contains('Settings/constants') &&
            options.uri.host.contains('firestore')) {
          data = _settingsDocument(searchActive: searchActive);
        } else if (path.contains('Settings/home_sections')) {
          data = _homeSectionsDocument();
        } else if (path.contains('anime_list/naruto') &&
            !path.contains(':runQuery')) {
          data = <String, dynamic>{
            'fields': <String, dynamic>{
              'name': _stringField('ناروتو FS'),
            },
          };
        } else if (path.contains(':runQuery')) {
          data = <Map<String, dynamic>>[
            <String, dynamic>{
              'document': <String, dynamic>{
                'name':
                    'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/rank-1',
                'fields': <String, dynamic>{
                  'name': _stringField('Ranked'),
                  'details': _mapField(<String, dynamic>{
                    'mal_rank': <String, dynamic>{'integerValue': '1'},
                  }),
                },
              },
            },
          ];
        } else if (_isAlgolia(options.uri) &&
            path.contains('/indexes/series/naruto')) {
          data = _algoliaObject();
        } else if (newsResponse != null &&
            _isAlgolia(options.uri) &&
            path.endsWith('/indexes/news/query')) {
          data = newsResponse(options);
        } else if (_isAlgolia(options.uri)) {
          if (paginateHome) {
            final page = int.tryParse(_queryParams(options)['page'] ?? '') ?? 0;
            data = _algoliaHits(
              title: 'Hit on page $page',
              animeId: 'hit-${page + 1}',
              page: page,
              nbPages: 3,
            );
          } else {
            data = _algoliaHits();
          }
        }
        handler.resolve(
          Response<dynamic>(
            requestOptions: options,
            statusCode: status,
            data: data,
          ),
        );
      },
    ),
  );
  return (dio: dio, requests: requests);
}

AnimeWitcherNativeProvider _provider(Dio dio) =>
    AnimeWitcherNativeProvider(dio, SettingsRepository(_TestStorageService()));

Map<String, String> _queryParams(RequestOptions options) {
  if (options.uri.query.isNotEmpty) return options.uri.queryParameters;
  final data = options.data;
  if (data is Map && data['params'] is String) {
    return Uri.splitQueryString(data['params'] as String, encoding: utf8);
  }
  return const <String, String>{};
}

void main() {
  test('anime Search and Home request no unused match envelopes', () async {
    final requests = <RequestOptions>[];
    final responseBytes = <int>[];
    var returnLegacyHighlights = false;
    int settingsReads = 0;
    int homeLayoutReads = 0;
    final adapter = FirestoreWireAdapter((request) {
      final path = request.uri.path;
      final Object payload;
      if (path.contains('Settings/constants')) {
        settingsReads++;
        payload = _settingsDocument();
      } else if (path.contains('Settings/home_sections')) {
        homeLayoutReads++;
        payload = _homeSectionsDocument();
      } else {
        expect(_isAlgolia(request.uri), isTrue);
        expect(request.method, 'POST');
        requests.add(request);
        final params = _queryParams(request);
        final count = int.parse(params['hitsPerPage']!);
        final page = int.parse(params['page']!);
        // Model Algolia's documented opt-out. Some older adapters may still
        // return match metadata; those must not alter catalog projections.
        final highlight = returnLegacyHighlights ||
            params['attributesToHighlight'] != '[]';
        payload = {
          'page': page,
          'nbPages': 3,
          'queryID': 'fixture-query-$page',
          'hits': [
            for (var index = 0; index < count; index++) {
              'objectID': 'work-$page-$index',
              'name': '<i>Anime & title</i> $index',
              'type': 'مسلسل',
              'poster_uri': 'https://fixture.invalid/poster/$index.webp',
              'details': {
                'year': 2026,
                'state': 'مستمر',
                'english_title': 'Anime and title number $index',
                'mal_mean': 8.5,
              },
              'tags': ['اكشن', if (index == 1) 'إيتشي'],
              if (highlight) '_highlightResult': {
                'name': {
                  'value': 'Different display: <em>Anime</em> number $index',
                  'matchLevel': 'full', 'fullyHighlighted': false,
                  'matchedWords': ['anime'],
                },
                'details': {'english_title': {
                  'value': '<em>Anime</em> and title number $index',
                  'matchLevel': 'partial', 'fullyHighlighted': false,
                  'matchedWords': ['anime'],
                }},
              },
            },
          ],
        };
      }
      final body = jsonEncode(payload);
      if (_isAlgolia(request.uri)) responseBytes.add(utf8.encode(body).length);
      return ResponseBody.fromString(body, 200,
        headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});
    });
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final provider = AnimeWitcherNativeProvider(
      dio, SettingsRepository(_TestStorageService()), isEcchiHidden: () => true,
    );
    const filters = ProviderSearchFilters(statuses: {'مستمر'}, genres: {'اكشن'}, sort: 'name_asc');
    final search = await provider.searchPage('  Anime & title  ', filters, offset: 30, limit: 30);
    returnLegacyHighlights = true;
    final legacySearch = await provider.searchPage('  Anime & title  ', filters, offset: 30, limit: 30);
    returnLegacyHighlights = false;
    final home = await provider.getHomeSectionPage('Latest', offset: 10, limit: 10);
    returnLegacyHighlights = true;
    final legacyHome = await provider.getHomeSectionPage('Latest', offset: 10, limit: 10);
    expect(settingsReads, 1);
    expect(homeLayoutReads, 1);
    expect(requests, hasLength(4));
    for (final request in requests) {
      expect(request.headers['X-Algolia-Application-Id'], 'SRCAPP');
      expect(request.headers['X-Algolia-API-Key'], 'search-key');
      expect(request.headers['X-Algolia-Agent'], 'Algolia for Android (3.27.0); Android (13)');
      final params = _queryParams(request);
      expect(params['attributesToHighlight'], '[]');
      expect(params.containsKey('clickAnalytics'), isFalse);
      expect(params['page'], '1');
      final attrs = jsonDecode(params['attributesToRetrieve']!);
      expect(attrs, containsAll(['objectID', 'name', 'details', 'tags', 'poster_uri']));
    }
    for (final request in requests.take(2)) {
      expect(request.uri.path, endsWith('/indexes/series_name_asc/query'));
      final params = _queryParams(request);
      expect(params['query'], 'Anime & title');
      expect(params['hitsPerPage'], '30');
      expect(params['filters'], 'details.state:"مستمر" AND tags:"اكشن"');
    }
    for (final request in requests.skip(2)) {
      expect(request.uri.path, endsWith('/indexes/series/query'));
      final params = _queryParams(request);
      expect(params['query'], '');
      expect(params['hitsPerPage'], '10');
      expect(params.containsKey('filters'), isFalse);
    }
    expect(search.items, hasLength(29));
    expect(home.items, hasLength(9));
    expect(search.items.first.title, '<i>Anime & title</i> 0');
    expect(home.items.first.title, '<i>Anime & title</i> 0');
    expect(search.nextOffset, 60);
    expect(home.nextOffset, 20);
    expect(search.hasMore && home.hasMore, isTrue);
    expect(legacySearch.nextOffset, search.nextOffset);
    expect(legacySearch.hasMore, search.hasMore);
    expect(legacyHome.nextOffset, home.nextOffset);
    expect(legacyHome.hasMore, home.hasMore);
    expect(search.items.map((item) => item.toJson()), legacySearch.items.map((item) => item.toJson()));
    expect(home.items.map((item) => item.toJson()), legacyHome.items.map((item) => item.toJson()));
    expect(responseBytes[0], lessThan(responseBytes[1]));
    expect(responseBytes[2], lessThan(responseBytes[3]));
    debugPrintSynchronously('Synthetic search bytes ${responseBytes[1]} -> ${responseBytes[0]}; Home ${responseBytes[3]} -> ${responseBytes[2]}');
  });

  test('warm native season archive reuses its immutable ordered snapshot',
      () async {
    const baseline = bool.fromEnvironment('NAV_MEASURE_0784_BASELINE');
    final labels = [for (var index = 0; index < 300; index++) 'موسم ${index + 1}'];
    var response = [...labels, '', labels.first];
    var requests = 0;
    final dio = Dio();
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      expect(options.uri.path, endsWith('/Settings/all_seasons'));
      requests++;
      handler.resolve(Response(
        requestOptions: options,
        statusCode: 200,
        data: {
          'fields': {
            'all_seasons': {
              'arrayValue': {'values': response.map(_stringField).toList()},
            },
          },
        },
      ));
    }));
    final provider = _provider(dio);
    final original = await provider.getAllSeasons();
    expect(original, labels);
    expect(() => original[0] = 'changed', throwsUnsupportedError);
    final warm = [for (var i = 0; i < 6; i++) await provider.getAllSeasons()];
    expect(warm, everyElement(labels));
    final separate = warm.where((value) => !identical(value, original)).length;
    debugPrintSynchronously('NAV0784 WARM_ARCHIVE_COPIES $separate');
    expect(separate, baseline ? 6 : 0);
    expect(requests, 1);

    // Empty data does not become a fresh cache entry. A real refresh swaps
    // the snapshot without altering the previously returned immutable list.
    response = [];
    expect(await provider.getAllSeasons(refresh: true), isEmpty);
    expect(await provider.getAllSeasons(), labels);
    response = ['خريف', 'شتاء', 'خريف'];
    final next = await provider.getAllSeasons(refresh: true);
    expect(next, ['خريف', 'شتاء']);
    expect(() => next.add('changed'), throwsUnsupportedError);
    expect(original, labels);
    expect(requests, 3);

    response = [];
    final fresh = _provider(dio);
    expect(await fresh.getAllSeasons(), isEmpty);
    response = ['ربيع'];
    expect(await fresh.getAllSeasons(), ['ربيع']);
    expect(requests, 5);
  });

  test('season config uses Settings JSON seasons.past/current/next as-is',
      () async {
    final stub = _stubDio();
    final config = await _provider(stub.dio).getSeasonConfig();

    expect(config.past, 'شتاء عام 2025');
    expect(config.current, 'ربيع عام 2026');
    expect(config.next, 'صيف عام 2026');
  });

  test('season tabs browse series with details.season and the browse key',
      () async {
    final stub = _stubDio();
    final page = await _provider(stub.dio).getSeasonPage('ربيع عام 2026');

    expect(page.items, isNotEmpty);
    final browse = stub.requests.singleWhere(
      (request) =>
          _isAlgolia(request.uri) &&
          request.uri.path.endsWith('/indexes/series/browse'),
    );
    expect(browse.method, 'GET');
    expect(browse.headers['X-Algolia-API-Key'], 'browse-key');
    final params = browse.uri.queryParameters;
    expect(params['filters'], contains('details.season:'));
    expect(params['filters'], contains('ربيع عام 2026'));
    expect(params['hitsPerPage'], '100');
    expect(
      stub.requests.any(
        (request) => request.uri.path.contains('/indexes/series/query'),
      ),
      isFalse,
    );
  });

  test('rankings query Firestore mal_rank at APK page size 24', () async {
    final stub = _stubDio();
    final page = await _provider(stub.dio).getGlobalRankingPage(
      AnimeWitcherGlobalRanking.all,
      limit: 30,
    );

    expect(page.items, isNotEmpty);
    expect(
      stub.requests.any((request) => _isAlgolia(request.uri)),
      isFalse,
    );
    final query = stub.requests.singleWhere(
      (request) => request.uri.path.contains(':runQuery'),
    );
    final payload = Map<String, dynamic>.from(query.data as Map);
    final structured = Map<String, dynamic>.from(
      payload['structuredQuery'] as Map,
    );
    expect(structured['from'], <Map<String, dynamic>>[
      <String, dynamic>{'collectionId': 'anime_list'},
    ]);
    expect(structured['limit'], animeWitcherRankingPageSize);
    expect(structured.containsKey('where'), isFalse);
    final order = (structured['orderBy'] as List).first as Map;
    expect(order['field'], <String, dynamic>{'fieldPath': 'details.mal_rank'});
    expect(order['direction'], 'ASCENDING');
  });

  test('continuing ranking filters details.state and still uses mal_rank',
      () async {
    final stub = _stubDio();
    await _provider(stub.dio).getGlobalRankingPage(
      AnimeWitcherGlobalRanking.continuing,
    );

    final query = stub.requests.singleWhere(
      (request) => request.uri.path.contains(':runQuery'),
    );
    final structured = Map<String, dynamic>.from(
      Map<String, dynamic>.from(query.data as Map)['structuredQuery'] as Map,
    );
    expect(structured['limit'], 24);
    final where = Map<String, dynamic>.from(structured['where'] as Map);
    final filter = Map<String, dynamic>.from(where['fieldFilter'] as Map);
    expect(filter['field'], <String, dynamic>{'fieldPath': 'details.state'});
    expect(filter['op'], 'EQUAL');
    expect(filter['value'], <String, dynamic>{'stringValue': 'مستمر'});
  });

  test('ranking Firestore 403 is a failure, not an empty category', () async {
    final stub = _stubDio(
      statusFor: (options) {
        if (options.uri.path.contains(':runQuery')) return 403;
        return 200;
      },
    );

    await expectLater(
      _provider(stub.dio).getGlobalRankingPage(AnimeWitcherGlobalRanking.all),
      throwsA(isA<StateError>()),
    );
    expect(
      stub.requests.any((request) => _isAlgolia(request.uri)),
      isFalse,
    );
  });

  test('anime details load Algolia series object then skip Firestore', () async {
    final stub = _stubDio();
    final item = await _provider(stub.dio).getDetails(
      'https://animewitcher.com/watch/naruto',
    );

    expect(item.title, 'ناروتو');
    final object = stub.requests.singleWhere(
      (request) =>
          _isAlgolia(request.uri) &&
          request.uri.path.contains('/indexes/series/naruto'),
    );
    expect(object.method, 'GET');
    expect(object.headers['X-Algolia-API-Key'], 'search-key');
    expect(
      stub.requests.any(
        (request) => request.uri.path.contains('anime_list/naruto'),
      ),
      isFalse,
    );
  });

  test('anime details fall back to Firestore when Algolia object fails',
      () async {
    final stub = _stubDio(
      statusFor: (options) {
        if (_isAlgolia(options.uri) &&
            options.uri.path.contains('/indexes/series/naruto')) {
          return 503;
        }
        return 200;
      },
    );
    final item = await _provider(stub.dio).getDetails(
      'https://animewitcher.com/watch/naruto',
    );

    expect(item.title, 'ناروتو FS');
    expect(
      stub.requests.any(
        (request) => request.uri.path.contains('anime_list/naruto'),
      ),
      isTrue,
    );
  });

  test('news list uses browse key + searchAsync page 0 at 1000 hits', () async {
    final stub = _stubDio();
    final page = await _provider(stub.dio).getNewsPage();

    expect(page.items, isNotEmpty);
    expect(page.hasMore, isFalse);
    final query = stub.requests.singleWhere(
      (request) =>
          _isAlgolia(request.uri) &&
          request.uri.path.endsWith('/indexes/news/query'),
    );
    expect(query.method, 'POST');
    expect(query.headers['X-Algolia-API-Key'], 'browse-key');
    final params = _queryParams(query);
    expect(params['hitsPerPage'], '1000');
    expect(params['page'], '0');
    expect(params['query'] ?? '', '');
  });

  test('anime news uses the exact quoted ID on every page', () async {
    const id = r'A "B" \ الموسم';
    final stub = _stubDio(
      newsResponse: (request) {
        final page = int.parse(_queryParams(request)['page']!);
        final article = {
          'objectID': 'article-$page',
          'anime_id': id,
          'title': 'عنوان الخبر $page',
          'news_link': 'https://example.test/news/$page',
        };
        return {
          'hits': [
            article,
            article,
            {...article, 'objectID': 'other', 'anime_id': 'different'},
          ],
          'nbPages': 2,
        };
      },
    );
    final provider = _provider(stub.dio);
    final preview = await provider.getAnimeNewsPage(' $id ');
    expect(preview.items.single.id, 'article-0');
    expect(preview.items.single.docRef, 'news/article-0');
    expect(preview.nextOffset, 10);
    expect(preview.hasMore, isTrue);

    final second = await provider.getAnimeNewsPage(
      id,
      offset: preview.nextOffset,
    );
    expect(second.items.single.newsUrl, 'https://example.test/news/1');
    expect(second.hasMore, isFalse);
    final queries = stub.requests.where((r) => _isAlgolia(r.uri)).toList();
    expect(queries, hasLength(2));
    for (var i = 0; i < queries.length; i++) {
      final request = queries[i];
      final params = _queryParams(request);
      expect(request.uri.path, endsWith('/indexes/news/query'));
      expect(request.headers['X-Algolia-API-Key'], 'search-key');
      expect(params['filters'], 'anime_id:${jsonEncode(id)}');
      expect(params['hitsPerPage'], '10');
      expect(params['page'], '$i');
      expect(params['attributesToHighlight'], '[]');
      expect(
        jsonDecode(params['attributesToRetrieve']!),
        containsAll([
          'objectID',
          'title',
          'anime_id',
          'news_link',
          'thumb_link',
          'date_created',
        ]),
      );
    }
  });

  test(
    'blank or search-disabled anime news never falls back to global news',
    () async {
      final stub = _stubDio(searchActive: false);
      final provider = _provider(stub.dio);
      expect((await provider.getAnimeNewsPage('  ')).items, isEmpty);
      expect(stub.requests, isEmpty);
      final page = await provider.getAnimeNewsPage('series');
      expect(page.items, isEmpty);
      expect(page.hasMore, isFalse);
      expect(
        stub.requests.any(
          (r) => _isAlgolia(r.uri) || r.uri.path.contains(':runQuery'),
        ),
        isFalse,
      );
    },
  );

  test('home news rail uses the search key, not the browse key', () async {
    final stub = _stubDio();
    await _provider(stub.dio).getHomeNewsPage();

    final query = stub.requests.singleWhere(
      (request) =>
          _isAlgolia(request.uri) && request.uri.path.contains('/query'),
    );
    expect(query.headers['X-Algolia-API-Key'], 'search-key');
  });

  test('home view-more respects page size and loads subsequent pages', () async {
    final stub = _stubDio(paginateHome: true);
    final provider = _provider(stub.dio);
    final page = await provider.getHomeSectionPage('Latest', limit: 30);

    expect(page.items, isNotEmpty);
    expect(page.hasMore, isTrue);
    expect(page.nextOffset, 30);
    final query = stub.requests.singleWhere(
      (request) =>
          _isAlgolia(request.uri) &&
          request.uri.path.endsWith('/indexes/series/query'),
    );
    expect(query.method, 'POST');
    expect(query.headers['X-Algolia-API-Key'], 'search-key');
    final params = _queryParams(query);
    expect(params['hitsPerPage'], '30');
    expect(params['page'], '0');

    final extra = await provider.getHomeSectionPage(
      'Latest',
      offset: page.nextOffset,
      limit: 30,
    );
    expect(extra.items, isNotEmpty);
    expect(extra.items.single.url, isNot(page.items.single.url));
    expect(extra.nextOffset, 60);
    expect(extra.hasMore, isTrue);
    final nextQuery = stub.requests.lastWhere(
      (request) =>
          _isAlgolia(request.uri) &&
          request.uri.path.endsWith('/indexes/series/query'),
    );
    expect(_queryParams(nextQuery)['page'], '1');

    final last = await provider.getHomeSectionPage(
      'Latest',
      offset: extra.nextOffset,
      limit: 30,
    );
    expect(last.items, isNotEmpty);
    expect(last.hasMore, isFalse);
    final lastQuery = stub.requests.lastWhere(
      (request) =>
          _isAlgolia(request.uri) &&
          request.uri.path.endsWith('/indexes/series/query'),
    );
    expect(_queryParams(lastQuery)['page'], '2');
  });

  test('home view-more forwards a caller-specified page size', () async {
    final stub = _stubDio(paginateHome: true);
    final page = await _provider(stub.dio).getHomeSectionPage(
      'Latest',
      offset: 17,
      limit: 17,
    );
    final query = stub.requests.lastWhere(
      (request) =>
          _isAlgolia(request.uri) &&
          request.uri.path.endsWith('/indexes/series/query'),
    );
    expect(_queryParams(query)['hitsPerPage'], '17');
    expect(_queryParams(query)['page'], '1');
    expect(page.nextOffset, 34);
  });

  test('home view-more failures stay retryable', () async {
    final stub = _stubDio(
      statusFor: (options) => _isAlgolia(options.uri) ? 503 : 200,
    );
    await expectLater(
      _provider(stub.dio).getHomeSectionPage('Latest', offset: 30),
      throwsStateError,
    );
  });

  test('similar titles query series_similar with 11 hits and search key',
      () async {
    final stub = _stubDio();
    final provider = _provider(stub.dio);
    await provider.getDetails('https://animewitcher.com/watch/naruto');
    await provider.getRecommendations(
      'https://animewitcher.com/watch/naruto',
    );

    final similar = stub.requests.singleWhere(
      (request) =>
          _isAlgolia(request.uri) &&
          request.uri.path.endsWith('/indexes/series_similar/query'),
    );
    expect(similar.method, 'POST');
    expect(similar.headers['X-Algolia-API-Key'], 'search-key');
    final params = _queryParams(similar);
    expect(params['hitsPerPage'], '11');
    expect(params['query'], contains('اكشن'));
    final attrs = jsonDecode(params['attributesToRetrieve']!) as List<dynamic>;
    expect(
      attrs,
      <String>[
        'objectID',
        'name',
        'poster_uri',
        'order',
        'path',
        'type',
        'poster',
        'tags',
      ],
    );
  });

  test('home rails use Algolia search, not browse', () async {
    final stub = _stubDio();
    final home = await _provider(stub.dio).getHome();

    expect(home['Latest'], isNotEmpty);
    expect(
      stub.requests.any(
        (request) => request.uri.path.contains('Settings/home_sections'),
      ),
      isTrue,
    );
    expect(
      stub.requests.any(
        (request) =>
            _isAlgolia(request.uri) &&
            request.uri.path.endsWith('/indexes/series/query'),
      ),
      isTrue,
    );
    expect(
      stub.requests.any(
        (request) =>
            _isAlgolia(request.uri) && request.uri.path.contains('/browse'),
      ),
      isFalse,
    );
  });

  test('empty search uses series searchAsync, not series_name_asc browse',
      () async {
    final stub = _stubDio();
    await _provider(stub.dio).searchPage('', const ProviderSearchFilters());

    final query = stub.requests.singleWhere(
      (request) =>
          _isAlgolia(request.uri) && request.uri.path.contains('/query'),
    );
    expect(query.method, 'POST');
    expect(query.uri.path, endsWith('/indexes/series/query'));
    expect(query.headers['X-Algolia-API-Key'], 'search-key');
    expect(
      stub.requests.any(
        (request) => request.uri.path.contains('series_name_asc'),
      ),
      isFalse,
    );
    expect(
      stub.requests.any(
        (request) =>
            _isAlgolia(request.uri) && request.uri.path.contains('/browse'),
      ),
      isFalse,
    );
  });

  test('news list falls back to Firestore limit 5 when search is inactive',
      () async {
    final stub = _stubDio(searchActive: false);
    final page = await _provider(stub.dio).getNewsPage();

    expect(page.hasMore, isFalse);
    expect(
      stub.requests.any(
        (request) =>
            _isAlgolia(request.uri) && request.uri.path.contains('/indexes/news'),
      ),
      isFalse,
    );
    final query = stub.requests.singleWhere(
      (request) => request.uri.path.contains(':runQuery'),
    );
    final payload = Map<String, dynamic>.from(query.data as Map);
    final structured = Map<String, dynamic>.from(
      payload['structuredQuery'] as Map,
    );
    expect(structured['from'], <Map<String, dynamic>>[
      <String, dynamic>{'collectionId': 'news'},
    ]);
    expect(structured['limit'], 5);
    final order = (structured['orderBy'] as List).first as Map;
    expect(order['field'], <String, dynamic>{'fieldPath': 'date_created'});
    expect(order['direction'], 'DESCENDING');
  });

  test('anime details skip the is_search_active gate', () async {
    final stub = _stubDio(searchActive: false);
    final item = await _provider(stub.dio).getDetails(
      'https://animewitcher.com/watch/naruto',
    );

    expect(item.title, 'ناروتو');
    expect(
      stub.requests.any(
        (request) =>
            _isAlgolia(request.uri) &&
            request.uri.path.contains('/indexes/series/naruto'),
      ),
      isTrue,
    );
  });

  test('similar titles stay off Algolia when search is inactive', () async {
    final stub = _stubDio(searchActive: false);
    final provider = _provider(stub.dio);
    await provider.getDetails('https://animewitcher.com/watch/naruto');
    await expectLater(
      provider.getRecommendations('https://animewitcher.com/watch/naruto'),
      throwsA(
        isA<AnimeWitcherSearchDisabledException>().having(
          (error) => error.message,
          'message',
          animeWitcherSimilarSearchDisabledMessage,
        ),
      ),
    );
    expect(
      stub.requests.any(
        (request) => request.uri.path.contains('series_similar'),
      ),
      isFalse,
    );
  });
}
