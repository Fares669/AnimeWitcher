import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart' show FirestoreValueCodec;
import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'firestore_wire_fixture.dart';

class _TestStorageService extends StorageService {
  @override
  bool isHighQualityPostersEnabled() => false;

  @override
  bool isEpisodeImagesFromAniZipEnabled() => false;
}

AnimeWitcherNativeProvider _provider(Dio dio) =>
    AnimeWitcherNativeProvider(dio, SettingsRepository(_TestStorageService()));

class _RecordedDio {
  _RecordedDio(this.dio, this.requests);

  final Dio dio;
  final List<RequestOptions> requests;
}

Map<String, dynamic> _searchServiceDocument({
  bool active = true,
  String appId = 'TESTAPPID',
  String browseKey = 'browse-key',
  String error = 'البحث متوقف حاليا',
}) {
  return <String, dynamic>{
    'name': 'projects/animewitcher-1c66d/databases/(default)/documents/Settings/search_service',
    'fields': <String, dynamic>{
      'browseApiKey': <String, dynamic>{'stringValue': browseKey},
      'is_search_active': <String, dynamic>{'booleanValue': active},
      'app_id': <String, dynamic>{'stringValue': appId},
      'error_message': <String, dynamic>{'stringValue': error},
    },
  };
}

Map<String, dynamic> _constantsDocument() {
  return <String, dynamic>{
    'name': 'projects/animewitcher-1c66d/databases/(default)/documents/Settings/constants',
    'fields': <String, dynamic>{
      'search_settings': <String, dynamic>{
        'mapValue': <String, dynamic>{
          'fields': <String, dynamic>{
            'app_id': <String, dynamic>{'stringValue': 'SEARCHAPP'},
            'api_key': <String, dynamic>{'stringValue': 'search-key'},
          },
        },
      },
    },
  };
}

Map<String, dynamic> _characterDocument() {
  return <String, dynamic>{
    'name': 'projects/animewitcher-1c66d/databases/(default)/documents/characters_list/417',
    'fields': <String, dynamic>{
      'likes': <String, dynamic>{'integerValue': '42'},
      'data': <String, dynamic>{
        'mapValue': <String, dynamic>{
          'fields': <String, dynamic>{
            'name': <String, dynamic>{'stringValue': 'Lelouch Lamperouge'},
            'url': <String, dynamic>{
              'stringValue':
                  'https://myanimelist.net/character/417/Lelouch_Lamperouge',
            },
            'images': <String, dynamic>{
              'mapValue': <String, dynamic>{
                'fields': <String, dynamic>{
                  'jpg': <String, dynamic>{
                    'mapValue': <String, dynamic>{
                      'fields': <String, dynamic>{
                        'image_url': <String, dynamic>{
                          'stringValue': 'https://cdn.myanimelist.net/images/characters/8/l.jpg',
                        },
                      },
                    },
                  },
                },
              },
            },
            'anime': <String, dynamic>{
              'arrayValue': <String, dynamic>{
                'values': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'mapValue': <String, dynamic>{
                      'fields': <String, dynamic>{
                        'role': <String, dynamic>{'stringValue': 'Main'},
                        'anime': <String, dynamic>{
                          'mapValue': <String, dynamic>{
                            'fields': <String, dynamic>{
                              'mal_id': <String, dynamic>{
                                'integerValue': '1575',
                              },
                            },
                          },
                        },
                      },
                    },
                  },
                  <String, dynamic>{
                    'mapValue': <String, dynamic>{
                      'fields': <String, dynamic>{
                        'role': <String, dynamic>{'stringValue': 'Supporting'},
                        'anime': <String, dynamic>{
                          'mapValue': <String, dynamic>{
                            'fields': <String, dynamic>{
                              'mal_id': <String, dynamic>{
                                'stringValue': '13759',
                              },
                            },
                          },
                        },
                      },
                    },
                  },
                ],
              },
            },
          },
        },
      },
    },
  };
}

Map<String, dynamic> _algoliaHits() {
  return <String, dynamic>{
    'hits': <Map<String, dynamic>>[
      <String, dynamic>{
        'objectID': '417',
        'name': 'Lelouch Lamperouge',
        'main_picture': 'https://cdn.myanimelist.net/images/characters/8/l.jpg',
        'likes': 12,
      },
    ],
    'page': 0,
    'nbPages': 3,
  };
}

Map<String, dynamic> _animeListHit({
  required String documentId,
  required String title,
  required String malId,
  bool integerMalId = false,
}) {
  return <String, dynamic>{
    'document': <String, dynamic>{
      'name':
          'projects/animewitcher-1c66d/databases/(default)'
          '/documents/anime_list/$documentId',
      'fields': <String, dynamic>{
        'mal_id': integerMalId
            ? <String, dynamic>{'integerValue': malId}
            : <String, dynamic>{'stringValue': malId},
        'name': <String, dynamic>{'stringValue': title},
      },
    },
  };
}

const Map<String, Map<String, dynamic>> _animeListByMalId =
    <String, Map<String, dynamic>>{
      '1575': <String, dynamic>{
        'id': 'code-geass',
        'title': 'Code Geass',
        'integer': false,
      },
      '13759': <String, dynamic>{
        'id': 'akito',
        'title': 'Code Geass: Akito the Exiled',
        'integer': true,
      },
      '16498': <String, dynamic>{
        'id': 'Attack on Titan S01',
        'title': 'هجوم العمالقة',
        'integer': false,
      },
    };

List<String> _malIdsFromQuery(Map<String, dynamic> query) {
  final where = Map<String, dynamic>.from(query['where'] as Map? ?? const {});
  final filter = Map<String, dynamic>.from(
    where['fieldFilter'] as Map? ?? const {},
  );
  final value = Map<String, dynamic>.from(filter['value'] as Map? ?? const {});
  final ids = <String>[];
  void add(dynamic raw) {
    if (raw is! Map) return;
    final id = '${raw['stringValue'] ?? raw['integerValue'] ?? ''}'.trim();
    if (id.isNotEmpty) ids.add(id);
  }

  final values = Map<String, dynamic>.from(
    value['arrayValue'] as Map? ?? const {},
  )['values'];
  if (values is List) {
    for (final item in values) {
      add(item);
    }
  } else {
    add(value);
  }
  return ids;
}

({int status, dynamic data}) _runQueryResponse(RequestOptions options) {
  final payload = options.data is Map
      ? Map<String, dynamic>.from(options.data as Map)
      : const <String, dynamic>{};
  final query = Map<String, dynamic>.from(
    payload['structuredQuery'] as Map? ?? const {},
  );
  final from = (query['from'] as List?)?.first;
  final collection = from is Map ? from['collectionId']?.toString() : '';
  if (collection == 'characters') {
    return (
      status: 200,
      data: <Map<String, dynamic>>[
        <String, dynamic>{
          'document': <String, dynamic>{
            'name':
                'projects/animewitcher-1c66d/databases/(default)'
                '/documents/anime_list/code-geass/characters/417',
            'fields': <String, dynamic>{
              'role': <String, dynamic>{'stringValue': 'Main'},
              'mal_id': <String, dynamic>{'stringValue': '1575'},
              'name': <String, dynamic>{'stringValue': 'Code Geass'},
            },
          },
        },
      ],
    );
  }
  if (collection == 'anime_list') {
    final filter = Map<String, dynamic>.from(
      Map<String, dynamic>.from(
                query['where'] as Map? ?? const {},
              )['fieldFilter']
              as Map? ??
          const {},
    );
    if (filter['op'] == 'EQUAL') {
      return (
        status: 403,
        data: <Map<String, dynamic>>[
          <String, dynamic>{
            'error': <String, dynamic>{
              'code': 403,
              'message': 'Missing or insufficient permissions.',
              'status': 'PERMISSION_DENIED',
            },
          },
        ],
      );
    }
    final hits = <Map<String, dynamic>>[];
    for (final malId in _malIdsFromQuery(query)) {
      final meta = _animeListByMalId[malId];
      if (meta == null) continue;
      hits.add(
        _animeListHit(
          documentId: meta['id'] as String,
          title: meta['title'] as String,
          malId: malId,
          integerMalId: meta['integer'] as bool,
        ),
      );
    }
    return (status: 200, data: hits);
  }
  return (status: 200, data: const <Map<String, dynamic>>[]);
}

_RecordedDio _stubDio({
  Map<String, dynamic>? searchService,
  Map<String, dynamic>? characterDocument,
  Map<String, dynamic>? algoliaPayload,
  List<Map<String, dynamic>>? runQuery,
}) {
  final requests = <RequestOptions>[];
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        requests.add(options);
        final path = options.uri.path;
        final host = options.uri.host;
        dynamic data = const <String, dynamic>{};
        var status = 200;
        if (path.contains('Settings/search_service')) {
          data = searchService ?? _searchServiceDocument();
        } else if (path.contains('Settings/constants')) {
          data = _constantsDocument();
        } else if (path.endsWith(':batchGet')) {
          final payload = options.data as Map;
          data = [
            for (final name in payload['documents'] as List)
              if ((name as String).endsWith('/characters_list/417'))
                {'found': characterDocument ?? _characterDocument()}
              else
                {'missing': name},
          ];
        } else if (path.contains('characters_list/417')) {
          data = characterDocument ?? _characterDocument();
        } else if (host.contains('algolia.net')) {
          data = algoliaPayload ?? _algoliaHits();
        } else if (path.endsWith(':runQuery')) {
          if (runQuery != null) {
            data = runQuery;
          } else {
            final result = _runQueryResponse(options);
            status = result.status;
            data = result.data;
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
  return _RecordedDio(dio, requests);
}

void main() {
  for (final mode in ['success', 'denied', 'missing', 'reset', 'provider']) {
    test('character profiles share only exact pending public reads ($mode)', () async {
      final restarting = mode == 'reset' || mode == 'provider';
      final firstStarted = Completer<void>();
      final secondStarted = Completer<void>();
      final release = Completer<void>();
      final releaseNewer = Completer<void>();
      final ids = <String>[];
      var targetReads = 0;
      var revision = 1;
      var reject = mode == 'denied';
      var missing = mode == 'missing';
      ResponseBody response(Object data, {int status = 200}) =>
          ResponseBody.fromString(jsonEncode(data), status,
            headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});
      Map<String, dynamic> document(String id, String name, {bool legacy = false}) {
        final profile = <String, dynamic>{
          'name': name,
          'url': 'https://myanimelist.net/character/$id',
          'images': {'jpg': {'image_url': 'https://fixture.invalid/$id.jpg'}},
          'about': 'Source biography',
          'name_kanji': '名前',
          'nicknames': ['Alias'],
          'favorites': 42,
          'anime': [
            {'role': 'Main', 'anime': {'mal_id': 1575}},
            {'role': 'Supporting', 'anime': {'mal_id': '13759'}},
          ],
          'voices': [{'language': 'Japanese', 'person': {'name': 'Voice'}}],
          'manga': [{'role': 'Main', 'manga': {'title': 'Manga'}}],
        };
        return {
          'name': 'projects/animewitcher-1c66d/databases/(default)/documents/characters_list/$id',
          'fields': FirestoreValueCodec.encodeFields({
            'likes': 57,
            'about_translated': {'ar': 'سيرة عربية'},
            ...(legacy ? profile : <String,dynamic>{'data': profile}),
          }),
        };
      }
      final adapter = FirestoreWireAdapter((request) async {
        final uri = request.uri;
        expect(request.method, 'GET');
        expect(request.headers['Accept'], 'application/json');
        expect(uri.host, 'firestore.googleapis.com');
        expect(uri.query, isEmpty);
        final id = uri.pathSegments.last;
        expect(['417', '418'], contains(id));
        expect(uri.path, endsWith('/documents/characters_list/$id'));
        ids.add(id);
        if (id == '418') return response(document(id, 'Legacy character', legacy: true));
        final ownRevision = revision;
        final ownReject = reject;
        final ownMissing = missing;
        if (++targetReads == 1) {
          firstStarted.complete();
          await release.future;
        } else {
          if (!secondStarted.isCompleted) secondStarted.complete();
          await (restarting ? releaseNewer.future : release.future);
        }
        if (ownReject) return response({'error': {'code': 403}}, status: 403);
        if (ownMissing) return response({'fields': {'likes': {'integerValue': '57'}}});
        return response(document(id, 'Character $ownRevision'));
      });
      final dio = Dio()..httpClientAdapter = adapter;
      addTearDown(dio.close);
      final provider = _provider(dio);
      final first = provider.getCharacterDocument(' 417 ');
      await firstStarted.future.timeout(const Duration(seconds: 5));
      if (restarting) revision = 2;
      if (mode == 'reset') provider.prepareForNetworkRetry();
      final target = mode == 'provider' ? _provider(dio) : provider;
      final second = target.getCharacterDocument('417');
      Future<AnimeWitcherCharacterDocument?>? afterOld;
      try {
        if (restarting) {
          await secondStarted.future.timeout(const Duration(seconds: 5));
          release.complete();
          expect((await first)?.name, 'Character 1');
          afterOld = target.getCharacterDocument('417');
        }
        final independent = await target.getCharacterDocument('418')
            .timeout(const Duration(seconds: 5));
        expect(independent?.id, '418');
        expect(independent?.name, 'Legacy character');
        expect(independent?.profile.biography, 'Source biography');
        expect(independent?.profile.arabicBiography, 'سيرة عربية');
        expect(independent?.animes.map((item) => item.malId), ['1575', '13759']);
      } finally {
        if (!release.isCompleted) release.complete();
        releaseNewer.complete();
      }
      final results = await Future.wait([
        first, second, if (afterOld case final joined?) joined,
      ]);
      if (reject || missing) {
        expect(results, everyElement(isNull));
      } else {
        expect(results.map((item) => item?.name), restarting
            ? ['Character 1', 'Character 2', 'Character 2']
            : ['Character 1', 'Character 1']);
        final a = results[results.length - 2]!;
        final b = results.last!;
        expect(a, isNot(same(b)));
        expect(a.profile, isNot(same(b.profile)));
        expect(a.animes, isNot(same(b.animes)));
        expect(b.likes, 57);
        expect(b.imageUrl, 'https://fixture.invalid/417.jpg');
        expect(b.profile.arabicBiography, 'سيرة عربية');
        expect(b.profile.nicknames, ['Alias']);
        expect(b.profile.voiceCredits, [(name: 'Voice', detail: 'Japanese')]);
        expect(b.profile.mangaAppearances, [(name: 'Manga', detail: 'Main')]);
        a.animes.clear();
        expect(b.animes.map((item) => item.malId), ['1575', '13759']);
      }
      expect(ids, restarting ? ['417', '417', '418'] : ['417', '418']);
      revision++;
      reject = false;
      missing = false;
      expect((await target.getCharacterDocument('417'))?.name, 'Character $revision');
      expect(ids, restarting ? ['417', '417', '418', '417'] : ['417', '418', '417']);
      expect(await target.getCharacterDocument('  '), isNull);
      expect(ids.length, restarting ? 4 : 3);
    });
  }


  for (final denied in [false, true]) {
    test(
      'rankings and character works join only exact pending MAL sets (denied=$denied)',
      () async {
        final firstStarted = Completer<void>();
        final release = Completer<void>();
        var reject = denied;
        final batches = <List<String>>[];
        final wire = FirestoreWireAdapter((request) async {
          expect(request.path, endsWith('/documents:runQuery'));
          final query = Map<String, dynamic>.from(
            (request.data as Map)['structuredQuery'] as Map,
          );
          final ids = _malIdsFromQuery(query);
          batches.add(ids);
          final sameSet = ids.length == 2 &&
              ids.contains('1575') && ids.contains('13759');
          if (sameSet) {
            if (!firstStarted.isCompleted) firstStarted.complete();
            await release.future;
            if (reject) {
              return ResponseBody.fromString(
                '{"error":{"code":403,"status":"PERMISSION_DENIED"}}', 403,
                headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
              );
            }
          }
          final result = _runQueryResponse(request);
          return ResponseBody.fromString(
            jsonEncode(result.data), result.status,
            headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
          );
        });
        final dio = Dio()..httpClientAdapter = wire;
        addTearDown(dio.close);
        final provider = _provider(dio);
        final ranked = provider.getAnimesByMalIds([1575, 13759]);
        final rankCheck = denied
            ? expectLater(ranked, throwsStateError)
            : ranked.then<void>((items) {
                expect(items.map((item) => item.title), [
                  'Code Geass', 'Code Geass: Akito the Exiled',
                ]);
              });
        await firstStarted.future.timeout(const Duration(seconds: 5));
        final character = AnimeWitcherCharacterDocument(
          id: '417', name: 'Character', likes: 0,
          animes: [
            AnimeWitcherCharacterAnimeRef(malId: '13759', role: 'Supporting'),
            AnimeWitcherCharacterAnimeRef(malId: '1575', role: 'Main'),
          ],
        );
        final works = provider.getCharacterAnimes(character);
        final worksCheck = denied
            ? expectLater(works, throwsStateError)
            : works.then<void>((shows) {
                expect(shows.map((show) => show.item.title), [
                  'Code Geass: Akito the Exiled', 'Code Geass',
                ]);
                expect(shows.map((show) => show.roleLabel), [
                  'شخصية ثانوية', 'شخصية رئيسية',
                ]);
              });
        try {
          // A partly overlapping, but not identical, set is independent. Its
          // result arrives while the first set is held, which proves overlap.
          final other = await provider.getAnimesByMalIds([16498, 1575])
              .timeout(const Duration(seconds: 5));
          expect(other.map((item) => item.title), ['هجوم العمالقة', 'Code Geass']);
        } finally {
          release.complete();
        }
        await Future.wait<void>([rankCheck, worksCheck]);
        expect(batches, [['1575', '13759'], ['16498', '1575']]);
        reject = false;
        final fresh = await provider.getAnimesByMalIds([13759, 1575]);
        expect(fresh.map((item) => item.title), [
          'Code Geass: Akito the Exiled', 'Code Geass',
        ]);
        expect(batches.last, ['13759', '1575']);
        expect(batches, hasLength(3));
      },
    );
  }

  test(
    'character catalog browses the characters index with the browse key',
    () async {
      final stub = _stubDio();
      final page = await _provider(stub.dio).getCharactersPage();

      expect(page.items, hasLength(1));
      expect(page.items.single.id, '417');
      expect(page.items.single.name, 'Lelouch Lamperouge');
      expect(page.hasMore, isTrue);

      final browse = stub.requests.singleWhere(
        (request) => request.uri.host.contains('algolia.net'),
      );
      expect(browse.method, 'GET');
      expect(browse.uri.path, endsWith('/indexes/characters/browse'));
      expect(browse.uri.host, startsWith('testappid-dsn.algolia.net'));
      expect(browse.headers['X-Algolia-API-Key'], 'browse-key');
      final params = browse.uri.queryParameters;
      expect(params['hitsPerPage'], '20');
      expect(params['page'], '0');
      expect(params['attributesToRetrieve'], contains('main_picture'));
      expect(params['attributesToRetrieve'], contains('objectID'));
    },
  );

  test('generic character search adapts native character hits', () async {
    final stub = _stubDio();
    final page = await _provider(stub.dio).searchCharacterPage('lelouch');

    expect(page.items, hasLength(1));
    expect(page.items.single.id, '417');
    expect(page.items.single.name, 'Lelouch Lamperouge');
    expect(page.items.single.image, isNotEmpty);
    expect(page.hasMore, isFalse);
  });

  test(
    'typed character search uses prefs keys and GET browse at 500 hits',
    () async {
      final stub = _stubDio();
      await _provider(stub.dio).searchCharacters('lelouch');

      final search = stub.requests.singleWhere(
        (request) =>
            request.uri.host.contains('algolia.net') &&
            request.uri.path.endsWith('/indexes/characters/browse') &&
            request.headers['X-Algolia-API-Key'] == 'search-key',
      );
      expect(search.method, 'GET');
      expect(search.uri.host, startsWith('searchapp-dsn.algolia.net'));
      expect(search.headers['X-Algolia-API-Key'], 'search-key');
      final params = search.uri.queryParameters;
      expect(params['query'], 'lelouch');
      expect(params['hitsPerPage'], '500');
    },
  );

  test('inactive search service surfaces error_message', () async {
    final stub = _stubDio(searchService: _searchServiceDocument(active: false));
    await expectLater(
      _provider(stub.dio).getCharactersPage(),
      throwsA(
        isA<AnimeWitcherSearchDisabledException>().having(
          (error) => error.message,
          'message',
          'البحث متوقف حاليا',
        ),
      ),
    );
    expect(
      stub.requests.where(
        (request) => request.uri.host.contains('algolia.net'),
      ),
      isEmpty,
    );
  });

  test(
    'character details parse data.anime mal_ids from the REST document',
    () async {
      final stub = _stubDio();
      final document = await _provider(stub.dio).getCharacterDocument('417');

      expect(document, isNotNull);
      expect(document!.likes, 42);
      expect(
        document.url,
        'https://myanimelist.net/character/417/Lelouch_Lamperouge',
      );
      expect(document.animes, hasLength(2));
      expect(document.animes.first.malId, '1575');
      expect(document.animes.last.malId, '13759');
      expect(
        stub.requests.any(
          (request) => request.uri.path.contains('characters_list/417'),
        ),
        isTrue,
      );
    },
  );

  test(
    'anime cast queries Main/Supporting under anime_list/{id}/characters',
    () async {
      final stub = _stubDio();
      final cast = await _provider(stub.dio)
          .getCast('https://animewitcher.com/watch/code-geass');

      expect(cast, isNotEmpty);
      expect(cast.first.id, '417');
      expect(cast.first.likes, 42);
      expect(
        cast.map((actor) => actor.role),
        containsAll(<String>['شخصية رئيسية', 'شخصية ثانوية']),
      );
      expect(cast.map((actor) => actor.role), isNot(contains('شخصية مساندة')));
      final queries = stub.requests.where(
        (request) =>
            request.uri.path.contains('anime_list/code-geass:runQuery'),
      );
      expect(queries.length, greaterThanOrEqualTo(2));
      for (final request in queries) {
        final payload = Map<String, dynamic>.from(request.data as Map);
        final query = Map<String, dynamic>.from(
          payload['structuredQuery'] as Map,
        );
        expect(query['from'], <Map<String, dynamic>>[
          <String, dynamic>{'collectionId': 'characters'},
        ]);
        expect(query['limit'], animeWitcherAnimeCastStripFetchLimit);
      }
    },
  );

  test('Eren-shaped integer mal_id resolves a catalog title via IN', () async {
    final stub = _stubDio();
    final document = AnimeWitcherCharacterDocument(
      id: '40882',
      name: 'Eren Yeager',
      likes: 40870,
      animes: const <AnimeWitcherCharacterAnimeRef>[
        AnimeWitcherCharacterAnimeRef(malId: '16498', role: 'Main'),
      ],
    );
    final shows = await _provider(stub.dio).getCharacterAnimes(document);
    expect(shows, hasLength(1));
    expect(shows.single.item.title, 'هجوم العمالقة');
    expect(shows.single.roleLabel, 'شخصية رئيسية');
    expect(
      _malIdsFromQuery(
        Map<String, dynamic>.from(
          (stub.requests.single.data as Map)['structuredQuery'] as Map,
        ),
      ),
      <String>['16498'],
    );
  });

  test('character animes resolve int and string mal_id via IN', () async {
    final stub = _stubDio();
    final document = await _provider(stub.dio).getCharacterDocument('417');
    final shows = await _provider(stub.dio).getCharacterAnimes(document!);

    expect(document.animes.map((item) => item.malId).toList(), <String>[
      '1575',
      '13759',
    ]);
    expect(shows, hasLength(2));
    expect(shows.first.item.title, 'Code Geass');
    expect(shows.first.roleLabel, 'شخصية رئيسية');
    expect(shows.last.item.title, 'Code Geass: Akito the Exiled');
    expect(shows.last.roleLabel, 'شخصية ثانوية');

    final malQueries = stub.requests
        .where((request) => request.uri.path.endsWith('/documents:runQuery'))
        .toList();
    expect(malQueries, hasLength(1));
    final payload = Map<String, dynamic>.from(malQueries.single.data as Map);
    final query = Map<String, dynamic>.from(payload['structuredQuery'] as Map);
    expect(query['from'], <Map<String, dynamic>>[
      <String, dynamic>{'collectionId': 'anime_list'},
    ]);
    final filter = Map<String, dynamic>.from(
      (query['where'] as Map)['fieldFilter'] as Map,
    );
    expect(filter['field'], <String, dynamic>{'fieldPath': 'mal_id'});
    expect(filter['op'], 'IN');
    expect(filter['op'], isNot('EQUAL'));
    expect(_malIdsFromQuery(query), <String>['1575', '13759']);
    expect(filter['value'], <String, dynamic>{
      'arrayValue': <String, dynamic>{
        'values': <Map<String, dynamic>>[
          <String, dynamic>{'stringValue': '1575'},
          <String, dynamic>{'stringValue': '13759'},
        ],
      },
    });
  });

  test('character animes batch mal_id IN queries by tens', () async {
    final stub = _stubDio();
    final document = AnimeWitcherCharacterDocument(
      id: '40882',
      name: 'Eren Yeager',
      likes: 40870,
      animes: <AnimeWitcherCharacterAnimeRef>[
        for (var index = 1; index <= 12; index++)
          AnimeWitcherCharacterAnimeRef(malId: '$index', role: 'Main'),
      ],
    );
    final shows = await _provider(stub.dio).getCharacterAnimes(document);
    expect(shows, isEmpty);

    final malQueries = stub.requests
        .where((request) => request.uri.path.endsWith('/documents:runQuery'))
        .toList();
    expect(malQueries, hasLength(2));
    expect(
      _malIdsFromQuery(
        Map<String, dynamic>.from(
          (malQueries.first.data as Map)['structuredQuery'] as Map,
        ),
      ),
      hasLength(10),
    );
    expect(
      _malIdsFromQuery(
        Map<String, dynamic>.from(
          (malQueries.last.data as Map)['structuredQuery'] as Map,
        ),
      ),
      <String>['11', '12'],
    );
  });

  test('full Main character list omits the strip limit of 10', () async {
    final stub = _stubDio();
    await _provider(stub.dio).getAnimeCharactersByRole('code-geass', 'Main');

    final queries = stub.requests.where(
      (request) => request.uri.path.contains('anime_list/code-geass:runQuery'),
    );
    expect(queries, isNotEmpty);
    for (final request in queries) {
      final payload = Map<String, dynamic>.from(request.data as Map);
      final query = Map<String, dynamic>.from(
        payload['structuredQuery'] as Map,
      );
      expect(query.containsKey('limit'), isFalse);
      final filter = Map<String, dynamic>.from(
        (query['where'] as Map)['fieldFilter'] as Map,
      );
      expect(filter['value'], <String, dynamic>{'stringValue': 'Main'});
    }
  });
}
