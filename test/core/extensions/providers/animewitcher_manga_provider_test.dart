import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'firestore_wire_fixture.dart';

Map<String, dynamic> _stringField(String value) => <String, dynamic>{
  'stringValue': value,
};

Map<String, dynamic> _mapField(Map<String, dynamic> fields) =>
    <String, dynamic>{
      'mapValue': <String, dynamic>{'fields': fields},
    };

Map<String, dynamic> _intField(int value) => <String, dynamic>{
  'integerValue': value.toString(),
};

Map<String, dynamic> _homeSectionsDocument() => <String, dynamic>{
  'fields': <String, dynamic>{
    'sections': <String, dynamic>{
      'arrayValue': <String, dynamic>{
        'values': <Map<String, dynamic>>[
          _mapField(<String, dynamic>{
            'title': _stringField('فصول جديدة'),
            'type': _stringField('manga_recent'),
            'index_name': _stringField('manga_recent_live'),
            'hits_per_page': _intField(30),
            'order': _intField(2),
            'enabled': const <String, dynamic>{'booleanValue': true},
          }),
        ],
      },
    },
  },
};

Map<String, dynamic> _settingsDocument() => <String, dynamic>{
  'fields': <String, dynamic>{
    'search_settings': _mapField(<String, dynamic>{
      'app_id_v3': _stringField('MANGAAPP'),
      'api_key': _stringField('manga-search-key'),
      'is_search_active': const <String, dynamic>{'booleanValue': true},
    }),
  },
};

Map<String, dynamic> _mangaDocument() => <String, dynamic>{
  'name':
      'projects/animewitcher-1c66d/databases/(default)/documents/manga_list/m1',
  'fields': <String, dynamic>{
    'name': _stringField('Manga One'),
    'type': _stringField('مانهوا'),
    'story': _stringField('Story'),
    'mal_id': _stringField('42'),
    'aniList_id': _intField(84),
    'details': _mapField({
      'mal_mean': {'doubleValue': 8.72},
      'mal_num_scoring_users': _intField(12345),
      'mal_rank': _intField(27),
      'aniList_mean': _intField(86),
      'aniList_num_scoring_users': _intField(6789),
      'aniList_rank': _intField(31),
    }),
    'other_names': {
      'arrayValue': {
        'values': [
          _stringField(' Manga One '),
          _stringField('  اسم   بديل '),
          _stringField('عنوان، آخر'),
          _stringField('Alternative, Name'),
          _stringField('alternative, name'),
          _stringField('   '),
          _intField(999),
        ],
      },
    },
    'poster_uri': _stringField('https://img.example/m1.webp'),
    'mangalek_page_url': _stringField('https://mangalik.net/manga/manga-one/'),
  },
};

bool _isAlgolia(Uri uri) =>
    uri.host.contains('algolia.net') || uri.host.contains('algolianet.com');

class _TestStorageService extends StorageService {
  @override
  bool isHighQualityPostersEnabled() => true;

  @override
  bool isEpisodeImagesFromAniZipEnabled() => false;
}

({Dio dio, List<RequestOptions> requests}) _stubDio() {
  final requests = <RequestOptions>[];
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        requests.add(options);
        if (options.uri.host.contains('firestore') &&
            options.uri.path.contains('Settings/home_sections')) {
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: _homeSectionsDocument(),
            ),
          );
          return;
        }
        if (options.uri.host.contains('firestore') &&
            options.uri.path.contains('Settings/constants')) {
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: _settingsDocument(),
            ),
          );
          return;
        }
        if (options.uri.host.contains('firestore') &&
            options.uri.path.endsWith('/documents:runQuery')) {
          final body = options.data;
          final query = body is Map ? body['structuredQuery'] : null;
          final from = query is Map ? query['from'] : null;
          final firstFrom = from is List && from.isNotEmpty ? from.first : null;
          final collectionId = firstFrom is Map
              ? firstFrom['collectionId']?.toString() ?? ''
              : '';
          if (collectionId == 'manga_recent') {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: <Map<String, dynamic>>[
                  <String, dynamic>{
                    'document': <String, dynamic>{
                      'name': 'projects/animewitcher-1c66d/databases/(default)/documents/manga_recent/recent-b-30',
                      'fields': <String, dynamic>{
                        'manga_id': _stringField('recent-b'),
                        'manga_name': _stringField('Recent B'),
                        'type': _stringField('مانهوا'),
                        'poster_url': _stringField(
                          'https://img.example/b.webp',
                        ),
                        'chapter_id': _stringField('30'),
                        'chapter_name': _stringField('الفصل 30'),
                        'date': <String, dynamic>{
                          'timestampValue': '2026-09-20T15:00:00Z',
                        },
                      },
                    },
                  },
                  <String, dynamic>{
                    'document': <String, dynamic>{
                      'name': 'projects/animewitcher-1c66d/databases/(default)/documents/manga_recent/recent-a-20',
                      'fields': <String, dynamic>{
                        'manga_id': _stringField('recent-a'),
                        'manga_name': _stringField('Recent A'),
                        'type': _stringField('مانجا'),
                        'poster_url': _stringField(
                          'https://img.example/a.webp',
                        ),
                        'chapter_id': _stringField('20'),
                        'chapter_name': _stringField('الفصل 20'),
                        'date': <String, dynamic>{
                          'timestampValue': '2026-09-20T14:00:00Z',
                        },
                      },
                    },
                  },
                ],
              ),
            );
            return;
          }
        }
        if (_isAlgolia(options.uri) &&
            options.uri.path.endsWith('/indexes/manga_recent_live/query')) {
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: <String, dynamic>{
                'hits': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'objectID': 'recent-b-30',
                    'manga_id': 'recent-b',
                    'manga_name': 'Recent B',
                    'type': 'مانهوا',
                    'poster_url': 'https://img.example/b.webp',
                    'chapter_id': '30',
                    'chapter_name': 'الفصل 30',
                    'date': 1789916400000,
                  },
                  <String, dynamic>{
                    'objectID': 'recent-a-20',
                    'manga_id': 'recent-a',
                    'manga_name': 'Recent A',
                    'type': 'مانجا',
                    'poster_url': 'https://img.example/a.webp',
                    'chapter_id': '20',
                    'chapter_name': 'الفصل 20',
                    'date': 1789912800000,
                  },
                ],
                'page': 0,
                'nbPages': 1,
                'nbHits': 2,
              },
            ),
          );
          return;
        }
        if (_isAlgolia(options.uri) &&
            options.uri.path.endsWith('/indexes/manga_views_desc/query')) {
          final body = options.data;
          final params = body is Map ? body['params']?.toString() ?? '' : '';
          final isRecentQuery = params.contains('lastmodified');
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: isRecentQuery
                  ? <String, dynamic>{
                      'hits': <Map<String, dynamic>>[
                        <String, dynamic>{
                          'objectID': 'recent-a',
                          'name': 'Recent A',
                          'type': 'مانجا',
                          'poster_uri': 'https://img.example/a.webp',
                          'mangalek_page_url':
                              'https://mangalik.net/manga/recent-a/',
                          'lastmodified': 200,
                        },
                        <String, dynamic>{
                          'objectID': 'recent-b',
                          'name': 'Recent B',
                          'type': 'مانهوا',
                          'poster_uri': 'https://img.example/b.webp',
                          'mangalek_page_url':
                              'https://mangalik.net/manga/recent-b/',
                          'lastmodified': 300,
                        },
                      ],
                      'page': 0,
                      'nbPages': 1,
                      'nbHits': 2,
                    }
                  : <String, dynamic>{
                      'hits': <Map<String, dynamic>>[
                        <String, dynamic>{
                          'objectID': 'm1',
                          'name': 'Manga One',
                          'type': 'مانهوا',
                          'poster_uri': 'https://img.example/m1.webp',
                          'mangalek_page_url':
                              'https://mangalik.net/manga/manga-one/',
                        },
                      ],
                      'page': 0,
                      'nbPages': 1,
                    },
            ),
          );
          return;
        }
        if (options.uri.host.contains('firestore') &&
            options.uri.path.endsWith('/manga_list/m1')) {
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: _mangaDocument(),
            ),
          );
          return;
        }
        if (options.uri.host == 'mangalik.net' &&
            (options.uri.path == '/manga/recent-a/' ||
                options.uri.path == '/manga/recent-b/')) {
          final isB = options.uri.path.contains('recent-b');
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data:
                  '''
<ul>
<li class="wp-manga-chapter">
<a href="${isB ? '/manga/recent-b/chapter-30/' : '/manga/recent-a/chapter-20/'}">
${isB ? 'الفصل 30' : 'الفصل 20'}
</a>
<span class="chapter-release-date">2026-09-20</span>
</li>
</ul>
''',
            ),
          );
          return;
        }
        if (options.uri.host == 'lekmanga.online' &&
            options.uri.path == '/manga/manga-one/') {
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: '''
<ul>
<li class="wp-manga-chapter">
<a href="/manga/manga-one/chapter-9/">الفصل 9</a>
</li>
</ul>
''',
            ),
          );
          return;
        }
        if (options.uri.host == 'mangalik.net' &&
            options.uri.path == '/manga/manga-one/') {
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: '''
<ul>
<li class="wp-manga-chapter">
<a href="/manga/manga-one/chapter-1/">الفصل 1</a>
<span class="chapter-release-date">2026-09-20</span>
</li>
</ul>
''',
            ),
          );
          return;
        }
        if (options.uri.host == 'mangalik.net' &&
            options.uri.path == '/manga/manga-one/chapter-1/') {
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: 200,
              data: '''
<div class="reading-content">
<div class="page-break"><img data-src="https://cdn.example/1.webp"></div>
<div class="page-break"><img data-src="https://cdn.example/2.webp"></div>
</div>
''',
            ),
          );
          return;
        }
        handler.resolve(
          Response<dynamic>(
            requestOptions: options,
            statusCode: 404,
            data: const <String, dynamic>{},
          ),
        );
      },
    ),
  );
  return (dio: dio, requests: requests);
}

AnimeWitcherNativeProvider _provider(Dio dio) =>
    AnimeWitcherNativeProvider(dio, SettingsRepository(_TestStorageService()));

MultimediaItem _mangaPreviewCard(String id, {String? provider}) =>
    MultimediaItem(
      title: 'Cached manga title',
      url: 'https://animewitcher.com/manga/${Uri.encodeComponent(id)}',
      posterUrl: '',
      provider: provider ?? animeWitcherNativeProviderId,
      contentType: MultimediaContentType.manga,
    );

void main() {
  for (final denied in [false, true]) {
    test(
      'manga preview and Details share the canonical read (denied=$denied)',
      () async {
        final started = Completer<void>();
        final release = Completer<void>();
        var reject = denied;
        final wire = FirestoreWireAdapter((request) async {
          expect(request.path, endsWith('/manga_list/m1'));
          if (!started.isCompleted) started.complete();
          await release.future;
          return ResponseBody.fromString(
            jsonEncode(
              reject
                  ? {
                      'error': {'code': 403},
                    }
                  : _mangaDocument(),
            ),
            reject ? 403 : 200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        });
        final dio = Dio()..httpClientAdapter = wire;
        addTearDown(dio.close);
        final provider = _provider(dio);
        final card = _mangaPreviewCard('m1');
        // Exercise both entry orders. In particular, if Details starts first,
        // speculative warmup must not issue a second masked read for this ID.
        final first = denied
            ? provider.getMangaDetails(card.url)
            : provider.loadMangaPreview(card);
        final firstCheck = denied
            ? expectLater(first, throwsStateError)
            : first.then<void>((item) => expect(item?.description, 'Story'));
        await started.future.timeout(const Duration(seconds: 5));
        final warmup = provider.prefetchMangaPreviewSeeds([card]);
        final details = provider.getMangaDetails(card.url);
        final detailsCheck = denied
            ? expectLater(details, throwsStateError)
            : details.then<void>((item) {
                expect(item.syncData, containsPair('awMalRank', '27'));
              });
        final preview = provider.loadMangaPreview(card);
        release.complete();
        await Future.wait<void>([firstCheck, detailsCheck, warmup]);
        final projected = await preview;
        if (denied) {
          expect(projected, isNull);
          expect(provider.cachedMangaPreview(card), isNull);
        } else {
          expect(projected?.description, 'Story');
          expect(projected?.syncData, isNot(contains('awOtherNames')));
        }
        expect(wire.requests, hasLength(1));
        reject = false;
        final reopened = await provider.getMangaDetails(card.url);
        expect(reopened.syncData, containsPair('awMalRank', '27'));
        expect(provider.cachedMangaPreview(card)?.description, 'Story');
        expect(wire.requests, hasLength(denied ? 2 : 1));
      },
    );
  }

  test('pending full manga read skips only its own speculative ID', () async {
    const prefix = 'projects/animewitcher-1c66d/databases/(default)/documents';
    final started = Completer<void>();
    final release = Completer<void>();
    final wire = FirestoreWireAdapter((request) async {
      if (request.path.endsWith(':batchGet')) {
        expect(request.data['documents'], ['$prefix/manga_list/m2']);
        return firestoreNdjson([
          {
            'found': {
              'name': '$prefix/manga_list/m2',
              'fields': {
                'name': _stringField('Masked two'),
                'story': _stringField('Preview two'),
              },
            },
          },
        ]);
      }
      if (request.path.endsWith('/manga_list/m1')) {
        started.complete();
        await release.future;
      } else {
        expect(request.path, endsWith('/manga_list/m2'));
      }
      return ResponseBody.fromString(
        jsonEncode(_mangaDocument()),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    });
    final dio = Dio()..httpClientAdapter = wire;
    addTearDown(dio.close);
    final provider = _provider(dio);
    final first = _mangaPreviewCard('m1');
    final other = _mangaPreviewCard('m2');
    final loading = provider.getMangaDetails(first.url);
    await started.future.timeout(const Duration(seconds: 5));
    try {
      await provider.prefetchMangaPreviewSeeds([first, other]);
      expect(provider.cachedMangaPreview(other)?.description, 'Preview two');
      expect(wire.requests, hasLength(2));
    } finally {
      release.complete();
    }
    await loading;
    final canonical = await provider.getMangaDetails(other.url);
    expect(canonical.syncData, containsPair('awMalRank', '27'));
    expect(wire.requests, hasLength(3));
  });

  test('manga preview warms exact masked catalog rows from NDJSON only', () async {
    const prefix =
        'projects/animewitcher-1c66d/databases/(default)/documents';
    final dio = Dio();
    addTearDown(dio.close);
    final requests = <RequestOptions>[];
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      requests.add(options);
      handler.resolve(Response<dynamic>(
        requestOptions: options,
        statusCode: 200,
        data: [
          jsonEncode({'found': {
            'name': '$prefix/anime_list/m1',
            'fields': {'name': _stringField('Wrong anime')},
          }}),
          jsonEncode({'found': _mangaDocument()}),
          '{"found":',
        ].join('\n'),
      ));
    }));
    final provider = _provider(dio);
    final nativeCard = _mangaPreviewCard('m1');
    await provider.prefetchMangaPreviewSeeds([
      _mangaPreviewCard('foreign', provider: 'unrelated'),
      nativeCard,
      nativeCard,
      for (var i = 2; i < 19; i++) _mangaPreviewCard('m$i'),
    ]);

    final request = requests.single;
    expect(request.responseType, ResponseType.plain);
    expect(request.uri.path, endsWith('/documents:batchGet'));
    final body = request.data as Map<String, dynamic>;
    final names = body['documents'] as List<String>;
    expect(names, hasLength(12));
    expect(names.toSet(), hasLength(12));
    expect(names, everyElement(startsWith('$prefix/manga_list/')));
    expect(names, isNot(contains('$prefix/manga_list/foreign')));
    final fields = (body['mask'] as Map)['fieldPaths'] as List<String>;
    expect(fields, containsAll(['name', 'story', 'tags', 'poster.large']));
    expect(fields, isNot(contains('other_names')));
    expect(fields, isNot(contains('mangalek_page_url')));
    final result = await provider.loadMangaPreview(nativeCard);
    expect(result?.description, 'Story');
    expect(result?.url, nativeCard.url);
    expect(result?.syncData, containsPair('malId', '42'));
    expect(result?.syncData, isNot(contains('awOtherNames')));
    expect(provider.cachedMangaPreview(_mangaPreviewCard('m2')), isNull);
    expect(requests, hasLength(1));
  });

  test('denied speculation does not block the normal on-open manga read', () async {
    final dio = Dio();
    addTearDown(dio.close);
    final requests = <RequestOptions>[];
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      requests.add(options);
      final batch = options.uri.path.endsWith('/documents:batchGet');
      handler.resolve(Response<dynamic>(
        requestOptions: options,
        statusCode: batch ? 403 : 200,
        data: batch ? {'error': 'permission denied'} : _mangaDocument(),
      ));
    }));
    final provider = _provider(dio);
    final card = _mangaPreviewCard('m1');
    await provider.prefetchMangaPreviewSeeds([card]);
    expect(provider.cachedMangaPreview(card), isNull);
    await provider.prefetchMangaPreviewSeeds([card]);
    expect(requests, hasLength(1));
    expect((await provider.loadMangaPreview(card))?.description, 'Story');
    expect(requests.last.uri.path, endsWith('/manga_list/m1'));
    expect(requests, hasLength(2));
  });

  test('native provider advertises manga support', () {
    final stub = _stubDio();
    expect(_provider(stub.dio).supportedTypes, contains(ProviderType.manga));
  });

  test('manga search uses the verified live manga index', () async {
    final stub = _stubDio();
    final page = await _provider(stub.dio)
        .searchMangaPage('one', const ProviderSearchFilters(sort: 'views'));

    expect(page.items, hasLength(1));
    expect(page.items.single.contentType, MultimediaContentType.manga);
    expect(page.items.single.title, 'Manga One');
    final request = stub.requests.singleWhere(
      (entry) => entry.uri.path.endsWith('/indexes/manga_views_desc/query'),
    );
    expect(request.headers['X-Algolia-API-Key'], 'manga-search-key');
  });

  test('manga details reads manga_list and never anime_list', () async {
    final stub = _stubDio();
    final item = await _provider(stub.dio)
        .getMangaDetails('https://animewitcher.com/manga/m1');

    expect(item.title, 'Manga One');
    expect(item.contentType, MultimediaContentType.manga);
    expect(item.syncData, containsPair('awMalScore', '8.72'));
    expect(item.syncData, containsPair('awMalScoringUsers', '12345'));
    expect(item.syncData, containsPair('awMalRank', '27'));
    expect(item.syncData, containsPair('awAniListScore', '86'));
    expect(item.syncData, containsPair('awAniListScoringUsers', '6789'));
    expect(item.syncData, containsPair('awAniListRank', '31'));
    expect(
      item.syncData,
      containsPair('awOtherNames', 'اسم بديل\nعنوان، آخر\nAlternative, Name'),
    );
    // Neither AniList nor MAL is fetched to render the reference metadata.
    expect(stub.requests.single.uri.path, endsWith('/manga_list/m1'));
  });

  test(
    'latest manga follows the official manga_recent home Algolia section',
    () async {
      final stub = _stubDio();
      final page = await _provider(stub.dio).getLatestMangaPage(limit: 2);

      expect(page.items, hasLength(2));
      expect(page.items.map((entry) => entry.manga.title), <String>[
        'Recent B',
        'Recent A',
      ]);
      expect(page.items[0].chapter.name, 'الفصل 30');
      expect(page.items[1].chapter.name, 'الفصل 20');
      expect(
        page.items[0].chapter.publishedAt,
        DateTime.fromMillisecondsSinceEpoch(1789916400000),
      );

      final recentRequest = stub.requests.singleWhere(
        (entry) =>
            _isAlgolia(entry.uri) &&
            entry.uri.path.endsWith('/indexes/manga_recent_live/query'),
      );
      final body = recentRequest.data as Map;
      final params = body['params']?.toString() ?? '';
      expect(params, contains('attributesToRetrieve'));
      expect(params, contains('chapter_name'));
      expect(params, contains('manga_name'));

      expect(
        stub.requests.any((entry) {
          if (!entry.uri.host.contains('firestore') ||
              !entry.uri.path.endsWith('/documents:runQuery')) {
            return false;
          }
          final body = entry.data;
          final query = body is Map ? body['structuredQuery'] : null;
          final from = query is Map ? query['from'] : null;
          final firstFrom = from is List && from.isNotEmpty ? from.first : null;
          return firstFrom is Map &&
              firstFrom['collectionId'] == 'manga_recent';
        }),
        isFalse,
      );
      expect(
        stub.requests.any(
          (entry) =>
              entry.uri.host == 'mangalik.net' ||
              entry.uri.host == 'manga-leko.net' ||
              entry.uri.host == 'lekmanga.online',
        ),
        isFalse,
      );
    },
  );

  test(
    'chapters use the original chapters_summery document before queries',
    () async {
      final stub = _stubDio();
      var queriedChaptersCollection = false;
      stub.dio.interceptors.insert(
        0,
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (!options.uri.host.contains('firestore')) {
              handler.next(options);
              return;
            }

            if (options.uri.path.endsWith(
              '/documents/manga_list/m1/chapters_summery/summery',
            )) {
              handler.resolve(
                Response<dynamic>(
                  requestOptions: options,
                  statusCode: 200,
                  data: <String, dynamic>{
                    'fields': <String, dynamic>{
                      'chapters': <String, dynamic>{
                        'arrayValue': <String, dynamic>{
                          'values': <Map<String, dynamic>>[
                            _mapField(<String, dynamic>{
                              'doc_id': _stringField('42.5'),
                              'name': _stringField('  ٠٤٢.٥ &amp; <b>خاص</b>  '),
                              'thumb_uri': _stringField(
                                'https://img.example/ch42.webp',
                              ),
                            }),
                          ],
                        },
                      },
                    },
                  },
                ),
              );
              return;
            }

            final body = options.data;
            final query = body is Map ? body['structuredQuery'] : null;
            final from = query is Map ? query['from'] : null;
            final firstFrom = from is List && from.isNotEmpty
                ? from.first
                : null;
            if (firstFrom is Map && firstFrom['collectionId'] == 'chapters') {
              queriedChaptersCollection = true;
            }
            handler.next(options);
          },
        ),
      );

      final chapters = await _provider(stub.dio)
          .getMangaChapters('https://animewitcher.com/manga/m1');

      expect(chapters, hasLength(1));
      expect(chapters.single.id, '42.5');
      expect(chapters.single.name, '  ٠٤٢.٥ &amp; <b>خاص</b>  ');
      expect(chapters.single.number, 42.5);
      expect(queriedChaptersCollection, isFalse);
      expect(
        stub.requests.any(
          (entry) =>
              entry.uri.host == 'mangalik.net' ||
              entry.uri.host == 'manga-leko.net' ||
              entry.uri.host == 'lekmanga.online',
        ),
        isFalse,
      );
    },
  );

  test(
    'chapters and pages use AnimeWitcher Firestore hierarchy first',
    () async {
      final stub = _stubDio();
      Map<dynamic, dynamic>? chapterStructuredQuery;
      stub.dio.interceptors.insert(
        0,
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (!options.uri.host.contains('firestore')) {
              handler.next(options);
              return;
            }

            final body = options.data;
            final query = body is Map ? body['structuredQuery'] : null;
            final from = query is Map ? query['from'] : null;
            final firstFrom = from is List && from.isNotEmpty
                ? from.first
                : null;
            final collectionId = firstFrom is Map
                ? firstFrom['collectionId']?.toString() ?? ''
                : '';

            if (options.uri.path.endsWith(
                  '/documents/manga_list/m1:runQuery',
                ) &&
                collectionId == 'chapters') {
              chapterStructuredQuery = query is Map ? Map.from(query) : null;
              handler.resolve(
                Response<dynamic>(
                  requestOptions: options,
                  statusCode: 200,
                  data: <Map<String, dynamic>>[
                    <String, dynamic>{
                      'document': <String, dynamic>{
                        'name': 'projects/animewitcher-1c66d/databases/(default)/documents/manga_list/m1/chapters/c77',
                        'fields': <String, dynamic>{
                          'doc_id': _stringField('77'),
                          'name': _stringField('الفصل 77.5'),
                          'thumb_uri': _stringField(
                            'https://img.example/ch77.webp',
                          ),
                        },
                      },
                    },
                  ],
                ),
              );
              return;
            }

            if (options.uri.path.endsWith(
                  '/documents/manga_list/m1/chapters/c77:runQuery',
                ) &&
                collectionId == 'pages') {
              handler.resolve(
                Response<dynamic>(
                  requestOptions: options,
                  statusCode: 200,
                  data: <Map<String, dynamic>>[
                    <String, dynamic>{
                      'document': <String, dynamic>{
                        'name': 'projects/animewitcher-1c66d/databases/(default)/documents/manga_list/m1/chapters/c77/pages/p2',
                        'fields': <String, dynamic>{
                          'name': _stringField('2'),
                          'image_url': _stringField(
                            'https://cdn.example/firestore-2.webp',
                          ),
                          'order': _intField(2),
                          'page_number': _intField(2),
                        },
                      },
                    },
                    <String, dynamic>{
                      'document': <String, dynamic>{
                        'name': 'projects/animewitcher-1c66d/databases/(default)/documents/manga_list/m1/chapters/c77/pages/p1',
                        'fields': <String, dynamic>{
                          'name': _stringField('1'),
                          'image_url': _stringField(
                            'https://cdn.example/firestore-1.webp',
                          ),
                          'order': _intField(1),
                          'page_number': _intField(1),
                        },
                      },
                    },
                  ],
                ),
              );
              return;
            }

            handler.next(options);
          },
        ),
      );

      final provider = _provider(stub.dio);
      final chapters = await provider.getMangaChapters(
        'https://animewitcher.com/manga/m1',
      );

      expect(chapters, hasLength(1));
      expect(chapters.single.id, 'c77');
      expect(chapters.single.name, 'الفصل 77.5');
      expect(chapters.single.number, 77.5);
      expect(chapterStructuredQuery, isNotNull);
      expect(chapterStructuredQuery!.containsKey('orderBy'), isFalse);

      final pages = await provider.getMangaChapterPages(
        'https://animewitcher.com/manga/m1',
        chapters.single,
      );
      expect(pages.map((page) => page.imageUrl), <String>[
        'https://cdn.example/firestore-1.webp',
        'https://cdn.example/firestore-2.webp',
      ]);
      expect(
        stub.requests.any(
          (entry) =>
              entry.uri.host == 'mangalik.net' ||
              entry.uri.host == 'manga-leko.net' ||
              entry.uri.host == 'lekmanga.online',
        ),
        isFalse,
      );
    },
  );

  test('chapters use stored source before archive fallback', () async {
    final stub = _stubDio();

    final chapters = await _provider(stub.dio)
        .getMangaChapters('https://animewitcher.com/manga/m1');

    expect(chapters, hasLength(1));
    expect(chapters.single.name, 'الفصل 1');
    final chapterRequestIndex = stub.requests.indexWhere(
      (entry) =>
          entry.uri.host == 'mangalik.net' &&
          entry.uri.path == '/manga/manga-one/',
    );
    expect(chapterRequestIndex, greaterThanOrEqualTo(0));
    expect(
      stub.requests.any((entry) => entry.uri.host == 'manga-leko.net'),
      isFalse,
    );
  });

  test(
    'chapters fall back to a MangaLek mirror when stored host fails',
    () async {
      final stub = _stubDio();
      stub.dio.interceptors.insert(
        0,
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.uri.host == 'mangalik.net' &&
                options.uri.path == '/manga/manga-one/') {
              handler.resolve(
                Response<dynamic>(
                  requestOptions: options,
                  statusCode: 503,
                  data: 'temporarily unavailable',
                ),
              );
              return;
            }
            handler.next(options);
          },
        ),
      );

      final chapters = await _provider(stub.dio)
          .getMangaChapters('https://animewitcher.com/manga/m1');

      expect(chapters, hasLength(1));
      expect(chapters.single.name, 'الفصل 9');
      expect(
        stub.requests.any((entry) => entry.uri.host == 'lekmanga.online'),
        isTrue,
      );
    },
  );

  test(
    'chapters ignore a 200 challenge page and try the next mirror',
    () async {
      final stub = _stubDio();
      stub.dio.interceptors.insert(
        0,
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.uri.host == 'mangalik.net' &&
                options.uri.path == '/manga/manga-one/') {
              handler.resolve(
                Response<dynamic>(
                  requestOptions: options,
                  statusCode: 200,
                  data: '<html><title>Just a moment...</title></html>',
                ),
              );
              return;
            }
            handler.next(options);
          },
        ),
      );

      final chapters = await _provider(stub.dio)
          .getMangaChapters('https://animewitcher.com/manga/m1');

      expect(chapters, hasLength(1));
      expect(chapters.single.name, 'الفصل 9');
      expect(
        stub.requests.any((entry) => entry.uri.host == 'lekmanga.online'),
        isTrue,
      );
    },
  );

  test('chapters fall back to current WordPress archive shape', () async {
    final stub = _stubDio();
    final archiveRequests = <Uri>[];
    stub.dio.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.uri.host == 'manga-leko.net') {
            archiveRequests.add(options.uri);
          }
          if (options.uri.path == '/manga/manga-one/' &&
              options.uri.host != 'manga-leko.net') {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: '<html><title>Moved</title></html>',
              ),
            );
            return;
          }
          if (options.uri.host == 'manga-leko.net' &&
              options.uri.path == '/tag/manga-one/') {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: '''
<main>
  <article><h2><a href="/manga-one-30-%D9%85%D8%AA%D8%B1%D8%AC%D9%85/">Manga One الفصل 30 مترجم</a></h2></article>
  <article><h2><a href="/manga-one-29-%D9%85%D8%AA%D8%B1%D8%AC%D9%85/">Manga One 29 مترجم</a></h2></article>
  <a class="next page-numbers" href="/tag/manga-one/page/2/">Next</a>
</main>
''',
              ),
            );
            return;
          }
          if (options.uri.host == 'manga-leko.net' &&
              options.uri.path == '/tag/manga-one/page/2/') {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: '''
<main>
  <article><h2><a href="/manga-one-28-%D9%85%D8%AA%D8%B1%D8%AC%D9%85/">Manga One الفصل 28 مترجم</a></h2></article>
</main>
''',
              ),
            );
            return;
          }
          if (options.uri.host == 'manga-leko.net' &&
              options.uri.path == '/tag/manga-one/page/3/') {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 404,
                data: 'not found',
              ),
            );
            return;
          }
          handler.next(options);
        },
      ),
    );

    final chapters = await _provider(stub.dio)
        .getMangaChapters('https://animewitcher.com/manga/m1');

    expect(chapters.map((chapter) => chapter.number), <double?>[30, 29, 28]);
    expect(
      archiveRequests.any(
        (uri) => uri.host == 'manga-leko.net' && uri.path == '/tag/manga-one/',
      ),
      isTrue,
    );
  });

  test(
    'reader falls back to MangaLek when Firestore page lookup throws',
    () async {
      final stub = _stubDio();
      stub.dio.interceptors.insert(
        0,
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.uri.host.contains('firestore') &&
                (options.uri.path.endsWith(
                      '/documents/manga_list/m1/chapters/c1/summary_pages/summery',
                    ) ||
                    options.uri.path.endsWith(
                      '/documents/manga_list/m1/chapters/c1:runQuery',
                    ))) {
              handler.reject(
                DioException(
                  requestOptions: options,
                  response: Response<dynamic>(
                    requestOptions: options,
                    statusCode: 503,
                    data: 'temporary firestore failure',
                  ),
                  type: DioExceptionType.badResponse,
                ),
              );
              return;
            }
            handler.next(options);
          },
        ),
      );

      final provider = _provider(stub.dio);
      const chapter = MangaChapter(
        id: 'c1',
        mangaId: 'm1',
        url: 'https://animewitcher.com/manga/m1/chapters/c1',
        name: 'الفصل 1',
        number: 1,
      );

      final pages = await provider.getMangaChapterPages(
        'https://animewitcher.com/manga/m1',
        chapter,
      );

      expect(pages.map((page) => page.imageUrl), <String>[
        'https://cdn.example/1.webp',
        'https://cdn.example/2.webp',
      ]);
      expect(
        pages.first.headers['Referer'],
        'https://mangalik.net/manga/manga-one/chapter-1/',
      );
    },
  );

  test(
    'reader falls back to MangaLek when Firestore chapter has no pages',
    () async {
      final stub = _stubDio();
      stub.dio.interceptors.insert(
        0,
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.uri.host.contains('firestore') &&
                options.uri.path.endsWith(
                  '/documents/manga_list/m1/chapters_summery/summery',
                )) {
              handler.resolve(
                Response<dynamic>(
                  requestOptions: options,
                  statusCode: 200,
                  data: <String, dynamic>{
                    'fields': <String, dynamic>{
                      'chapters': <String, dynamic>{
                        'arrayValue': <String, dynamic>{
                          'values': <Map<String, dynamic>>[
                            _mapField(<String, dynamic>{
                              'doc_id': _stringField('c1'),
                              'name': _stringField('الفصل 1'),
                            }),
                          ],
                        },
                      },
                    },
                  },
                ),
              );
              return;
            }
            handler.next(options);
          },
        ),
      );

      final provider = _provider(stub.dio);
      final chapter = (await provider.getMangaChapters(
        'https://animewitcher.com/manga/m1',
      )).single;

      expect(chapter.url, 'https://animewitcher.com/manga/m1/chapters/c1');

      final pages = await provider.getMangaChapterPages(
        'https://animewitcher.com/manga/m1',
        chapter,
      );

      expect(pages.map((page) => page.imageUrl), <String>[
        'https://cdn.example/1.webp',
        'https://cdn.example/2.webp',
      ]);
      expect(
        pages.first.headers['Referer'],
        'https://mangalik.net/manga/manga-one/chapter-1/',
      );
    },
  );

  test('chapters and pages follow AnimeWitcher MangaLek pointer', () async {
    final stub = _stubDio();
    final provider = _provider(stub.dio);

    final chapters = await provider.getMangaChapters(
      'https://animewitcher.com/manga/m1',
    );
    expect(chapters, hasLength(1));
    expect(chapters.single.name, 'الفصل 1');

    final pages = await provider.getMangaChapterPages(
      'https://animewitcher.com/manga/m1',
      chapters.single,
    );
    expect(pages, hasLength(2));
    expect(pages.first.imageUrl, 'https://cdn.example/1.webp');
    expect(
      pages.first.headers['Referer'],
      'https://mangalik.net/manga/manga-one/chapter-1/',
    );
  });

  test(
    'download refresh replaces stale Firestore page URLs with live source',
    () async {
      final stub = _stubDio();
      stub.dio.interceptors.insert(
        0,
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.uri.host.contains('firestore') &&
                options.uri.path.endsWith(
                  '/documents/manga_list/m1/chapters/c1/summary_pages/summery',
                )) {
              handler.resolve(
                Response<dynamic>(
                  requestOptions: options,
                  statusCode: 200,
                  data: <String, dynamic>{
                    'fields': <String, dynamic>{
                      'pages': <String, dynamic>{
                        'arrayValue': <String, dynamic>{
                          'values': <Map<String, dynamic>>[
                            _mapField(<String, dynamic>{
                              'image_url': _stringField(
                                'https://cdn.example/stale.webp',
                              ),
                              'order': _intField(1),
                            }),
                          ],
                        },
                      },
                    },
                  },
                ),
              );
              return;
            }
            handler.next(options);
          },
        ),
      );

      final provider = _provider(stub.dio);
      const chapter = MangaChapter(
        id: 'c1',
        mangaId: 'm1',
        url: 'https://animewitcher.com/manga/m1/chapters/c1',
        name: 'الفصل 1',
        number: 1,
      );

      final cached = await provider.getMangaChapterPages(
        'https://animewitcher.com/manga/m1',
        chapter,
      );
      final refreshed = await provider.refreshMangaChapterPages(
        'https://animewitcher.com/manga/m1',
        chapter,
      );

      expect(cached.single.imageUrl, 'https://cdn.example/stale.webp');
      expect(refreshed.first.imageUrl, 'https://cdn.example/1.webp');
      expect(
        refreshed.first.headers['Referer'],
        'https://mangalik.net/manga/manga-one/chapter-1/',
      );
    },
  );

  test('refreshMangaChapterPages bypasses the cached CDN page list', () async {
    final stub = _stubDio();
    var chapterLoads = 0;
    stub.dio.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.uri.host == 'mangalik.net' &&
              options.uri.path == '/manga/manga-one/chapter-1/') {
            chapterLoads++;
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data:
                    '<div class="reading-content">'
                        '<div class="page-break"><img data-src="https://cdn.example/fresh-' +
                    chapterLoads.toString() +
                    '.webp"></div></div>',
              ),
            );
            return;
          }
          handler.next(options);
        },
      ),
    );

    final provider = _provider(stub.dio);
    final chapters = await provider.getMangaChapters(
      'https://animewitcher.com/manga/m1',
    );
    final first = await provider.getMangaChapterPages(
      'https://animewitcher.com/manga/m1',
      chapters.single,
    );
    final cached = await provider.getMangaChapterPages(
      'https://animewitcher.com/manga/m1',
      chapters.single,
    );
    final refreshed = await provider.refreshMangaChapterPages(
      'https://animewitcher.com/manga/m1',
      chapters.single,
    );

    expect(first.single.imageUrl, 'https://cdn.example/fresh-1.webp');
    expect(cached.single.imageUrl, 'https://cdn.example/fresh-1.webp');
    expect(refreshed.single.imageUrl, 'https://cdn.example/fresh-2.webp');
    expect(chapterLoads, 2);
  });
}
