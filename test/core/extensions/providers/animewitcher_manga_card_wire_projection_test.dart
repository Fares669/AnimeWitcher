import 'dart:collection';
import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart'
    show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_MANGA_CARD_MASK_STOCK');
const _directHighlightStock =
    _stock || bool.fromEnvironment('AW_MANGA_SEARCH_HIGHLIGHT_STOCK');
const _title = 'المانجا الأكثر مشاهدة';
const _search = 'أكشن + %';
const _mask = <String>[
  'objectID', 'manga_id', 'mangaId', 'id', 'path',
  'name', 'manga_name', 'title', 'type', 'manga_type',
  'english_title', 'englishTitle', 'name_english', 'manga_name_english',
  'mangalek_page_url', 'mangalekPageUrl',
  'mal_id', 'malId', 'aniList_id', 'anilist_id', 'anilistId',
  'details', 'rating', 'poster',
  'image', 'poster_uri', 'posterUrl', 'poster_url', 'cover_uri', 'coverUrl',
  'detailsState', 'statictes', 'status', 'state', 'year', 'tags',
  'story', 'story_ar',
];
final _unused = List<String>.filled(280, 'x').join();

class _CountedHit extends MapView<String, dynamic> {
  _CountedHit(Map<String, dynamic> backing) : super(backing);
  int normalizations = 0;

  @override
  Map<K2, V2> map<K2, V2>(MapEntry<K2, V2> Function(String, dynamic) convert) {
    normalizations++;
    return super.map(convert);
  }
}

class _NameKey {
  @override
  String toString() => 'name';
}

Map<String, dynamic> _fields(int n, int revision) {
  final details = <String, dynamic>{
    'state': 'مستمر',
    'year': 2024,
    'english_title': 'Nested English $n',
    'story': 'Nested story $n',
    'mal_mean': 8.5,
    'mal_num_scoring_users': 1234,
    'mal_rank': 27,
    'aniList_mean': 86,
    'aniList_num_scoring_users': 6789,
    'aniList_rank': 31,
  };
  final fields = <String, dynamic>{
    'objectID': 'm$n',
    'name': '! Manga $n revision $revision',
    'type': 'مانجا',
    'story': '<p>Story $n &amp; detail</p>',
    'english_title': 'English $n',
    'poster': {'large': 'https://fixture.invalid/large-$n.webp'},
    'poster_uri': 'https://fixture.invalid/small-$n.webp',
    'details': details,
    'rating': {'rate': 8.2, 'count': 555},
    'tags': ['Drama', 'Drama', {'ar': 'خيال'}],
    'mangalek_page_url': 'https://fixture.invalid/source/m$n/',
    'mal_id': 1000 + n,
    'aniList_id': 2000 + n,
    // The fixture deliberately includes unused complete-record data.
    // This is synthetic wire evidence, not a claim about live index shape.
    'chapters': [
      for (var j = 0; j < 24; j++)
        {'id': j + 1, 'label': 'Unused $j', 'metadata': _unused},
    ],
    'other_names': ['Alternative, Name $n', 'عنوان بديل $n'],
    'views': 12345,
    'unused_reference_blob': _unused,
    '_highlightResult': {
      'name': {'value': 'Highlighted $n'},
    },
  };

  switch (n) {
    case 1:
      fields.remove('objectID');
      fields['mangaId'] = 'alt-1';
      fields.remove('name');
      fields['manga_name'] = {'ar': 'عنوان بديل 1', 'en': 'Ignored English'};
      fields.remove('type');
      fields['manga_type'] = 'مانهوا';
      fields.remove('english_title');
      details.remove('english_title');
      fields['manga_name_english'] = 'Alias English 1';
      fields.remove('mangalek_page_url');
      fields['mangalekPageUrl'] = 'https://fixture.invalid/legacy-source/';
      fields.remove('mal_id');
      fields['malId'] = 1001;
      fields.remove('aniList_id');
      fields['anilistId'] = 2001;
      fields.remove('poster');
      fields.remove('poster_uri');
      fields['posterUrl'] = 'https://fixture.invalid/legacy-poster.webp';
      fields.remove('story');
      fields['story_ar'] = {'ar': '<b>قصة &amp; تفاصيل</b>', 'en': 'Ignored'};
    case 2:
      fields['detailsState'] = null;
      details['state'] = 'مكتمل';
      fields['status'] = 'قادم';
    case 3:
      fields['english_title'] = null;
      fields['englishTitle'] = 'Explicit alternate';
      fields['story'] = '';
    case 4:
      // Data shapes that the mapper already treats as malformed.
      fields['details'] = 'not a map';
      fields['rating'] = false;
      fields['poster'] = 'not a nested poster';
      fields.remove('poster_uri');
      fields['image'] = {'en': 'https://fixture.invalid/image-alias.webp'};
      fields['year'] = '2020';
      fields['statictes'] = 'finished';
    case 5:
      fields.remove('objectID');
      fields['path'] = 'arabic-%20-مانجا';
      fields.remove('story');
      fields.remove('poster');
      fields.remove('poster_uri');
      fields['coverUrl'] = 'https://fixture.invalid/cover-alias.webp';
    case 10:
      fields.remove('objectID');
      fields['manga_id'] = 'manga-id-alias';
      fields.remove('name');
      fields['title'] = 'Title alias 10';
      fields.remove('poster');
      fields.remove('poster_uri');
      fields['poster_url'] = 'https://fixture.invalid/poster-url.webp';
    case 11:
      fields.remove('objectID');
      fields['id'] = 'plain-id-alias';
      fields.remove('english_title');
      details.remove('english_title');
      fields['name_english'] = 'Name English 11';
      fields.remove('aniList_id');
      fields['anilist_id'] = 2011;
      fields['poster'] = {'small': 'https://fixture.invalid/nested-small.webp'};
    case 12:
      fields.remove('poster');
      fields.remove('poster_uri');
      fields['cover_uri'] = 'https://fixture.invalid/cover-uri.webp';
    case 13:
      fields['poster'] = {'url': 'https://fixture.invalid/nested-url.webp'};
    case 14:
      fields['poster'] = {'uri': 'https://fixture.invalid/nested-uri.webp'};
    case 15:
      fields['poster'] = {'medium': 'https://fixture.invalid/nested-medium.webp'};
      fields['state'] = 'مكتمل';
    case 16:
      fields['detailsState'] = '';
      fields['state'] = 'قادم';
    case 17:
      fields['details'] = jsonEncode(details);
    default:
      break;
  }
  return fields;
}

Object? _rawHit(int n, int revision) {
  if (n == 6) {
    return {..._fields(0, revision), 'name': 'Later duplicate'};
  }
  if (n == 7) {
    return {..._fields(n, revision), 'name': ''};
  }
  if (n == 8) {
    // A synthetic legacy string hit exercises the old JSON normalization;
    // no field projection is applied to this non-object response row.
    return jsonEncode(_fields(n, revision));
  }
  if (n == 9) return {'unused_only': 'Cannot become a card'};
  return _fields(n, revision);
}

ResponseBody _wire(String json, {int status = 200}) => ResponseBody.fromString(
  json,
  status,
  headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
);

class _Fixture {
  _Fixture({required this.applyProjection}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    dio.interceptors.add(InterceptorsWrapper(
      onResponse: (response, handler) {
        if (response.requestOptions.uri.path.endsWith('/manga_views_desc/query') &&
            response.statusCode == 200 &&
            response.data is Map<String, dynamic>) {
          final body = response.data as Map<String, dynamic>;
          final rows = body['hits'];
          if (rows is List && rows.isNotEmpty && rows.first is Map<String, dynamic>) {
            final counted = _CountedHit(rows.first as Map<String, dynamic>);
            wrapped.add(counted);
            rows[0] = counted;
            // On rows where the second item actually has a name, protect
            // original non-string key collision normalization separately
            // from the server's projection. Last normalized name still wins.
            if (rows.length > 1 &&
                rows[1] is Map<String, dynamic> &&
                (rows[1] as Map<String, dynamic>).containsKey('name')) {
              final second = rows[1] as Map<String, dynamic>;
              rows[1] = <Object?, Object?>{
                ...second,
                'name': 'Discarded collision',
                _NameKey(): second['name'],
              };
            }
          }
        }
        handler.next(response);
      },
    ));
    provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(MemoryStorageService()),
      algoliaSearchApiKey: '',
    );
  }

  final bool applyProjection;
  bool denyNext = false;
  bool malformedNext = false;
  int revision = 0;
  int detailReads = 0;
  final traces = <Map<String, dynamic>>[];
  final queryParams = <Map<String, String>>[];
  final wrapped = <_CountedHit>[];
  final bytes = <({String phase, int full, int response, int overhead})>[];
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;

  ResponseBody _respond(RequestOptions request) {
    expect(request.headers['Authorization'], isNull);
    expect(request.headers['Accept'], 'application/json');
    expect(request.uri.query, isEmpty);
    final path = request.uri.path;
    if (request.uri.host == 'firestore.googleapis.com') {
      expect(request.method, 'GET');
      if (path.endsWith('/Settings/constants')) {
        return _wire(jsonEncode({
          'fields': FirestoreValueCodec.encodeFields({
            'search_settings': {
              'app_id_v3': 'SYNTHAPP1',
              'api_key': 'SYNTHKEY1',
              'is_search_active': true,
            },
          }),
        }));
      }
      if (path.endsWith('/Settings/home_sections2')) {
        return _wire(jsonEncode({
          'fields': FirestoreValueCodec.encodeFields({
            'sections': [
              {
                'title': _title,
                'type': 'manga',
                'index_name': 'manga_views_desc',
                'hits_per_page': 10,
                'order': 1,
                'enabled': true,
              },
            ],
          }),
        }));
      }
      if (path.endsWith('/manga_list/m0')) {
        detailReads++;
        return _wire(jsonEncode({
          'name':
              'projects/animewitcher-1c66d/databases/(default)/documents/manga_list/m0',
          'fields': FirestoreValueCodec.encodeFields({
            ..._fields(0, revision),
            'name': 'Full manga $detailReads',
          }),
        }));
      }
      fail('Unexpected Firestore fixture request: $path');
    }

    expect(request.uri.host, 'synthapp1-dsn.algolia.net');
    expect(request.method, 'POST');
    expect(path, '/1/indexes/manga_views_desc/query');
    expect(request.headers['X-Algolia-Application-Id'], 'SYNTHAPP1');
    expect(request.headers['X-Algolia-API-Key'], 'SYNTHKEY1');
    final body = request.data as Map<String, dynamic>;
    expect(body.keys, ['params']);
    final rawParams = body['params'] as String;
    final params = Uri.splitQueryString(rawParams);
    queryParams.add(params);
    final search = params['query']!;
    final home = search.isEmpty;
    if (home) {
      expect(params['attributesToHighlight'], '[]');
      expect(params['hitsPerPage'], '10');
    } else {
      expect(search, _search);
      expect(params.containsKey('attributesToHighlight'), !_directHighlightStock);
      expect(params['attributesToHighlight'], _directHighlightStock ? null : '[]');
      expect(params['hitsPerPage'], '30');
    }
    expect(params.containsKey('filters'), isFalse);
    final page = int.parse(params['page']!);
    expect(page, inInclusiveRange(0, 1));
    final attrs = params['attributesToRetrieve'];
    final paths = attrs == null
        ? const <String>[]
        : (jsonDecode(attrs) as List<dynamic>).cast<String>();
    expect(paths, _stock ? isEmpty : _mask);
    expect(paths.toSet().length, paths.length);
    final stripped = rawParams
        .split('&')
        .where((part) => !part.startsWith('attributesToRetrieve='))
        .join('&');
    final strippedBody = <String, dynamic>{'params': stripped};
    // Keep the historical C49 mask-only trace canonical across the later
    // direct-search highlight option. Assert the actual option above;
    // mask overhead below must still compare against strippedBody.
    final canonicalTraceBody = <String, dynamic>{
      'params': home ? stripped : stripped
          .split('&')
          .where((part) => !part.startsWith('attributesToHighlight='))
          .join('&'),
    };
    traces.add({
      'method': request.method,
      'url': request.uri.toString(),
      'body': canonicalTraceBody,
      'accept': request.headers['Accept'],
      'app': request.headers['X-Algolia-Application-Id'],
      'key': request.headers['X-Algolia-API-Key'],
      'auth': request.headers['Authorization'],
    });

    if (denyNext) {
      denyNext = false;
      return _wire(jsonEncode({'error': 'synthetic forbidden'}), status: 403);
    }
    if (malformedNext) {
      malformedNext = false;
      return _wire(jsonEncode({'unexpected': 'no hits'}));
    }

    final start = home ? page * 10 : page * 30;
    final count = home ? 10 : page == 0 ? 30 : 4;
    final fullHits = <Object?>[
      for (var n = start; n < start + count; n++) _rawHit(n, revision),
    ];
    Map<String, dynamic> payload(List<Object?> hits) => {
      'hits': hits,
      'page': page,
      if (home) 'nbPages': 3,
      // No nbPages on direct search: raw-hit-count fallback stays exact.
      'nbHits': 34,
      'queryID': 'fixture-query-$page',
    };
    final full = jsonEncode(payload(fullHits));
    final actual = applyProjection && paths.isNotEmpty
        ? jsonEncode(payload([
            for (final raw in fullHits)
              if (raw is Map<String, dynamic>)
                {
                  for (final entry in raw.entries)
                    if (paths.contains(entry.key) ||
                        entry.key == '_highlightResult')
                      entry.key: entry.value,
                }
              else
                raw,
          ]))
        : full;
    bytes.add((
      phase: '${home ? 'home' : 'search'}-$page',
      full: utf8.encode(full).length,
      response: utf8.encode(actual).length,
      overhead: utf8.encode(jsonEncode(body)).length -
          utf8.encode(jsonEncode(strippedBody)).length,
    ));
    return _wire(actual);
  }
}

String _sha(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

List<Map<String, dynamic>> _json(Iterable<MultimediaItem> rows) =>
    rows.map((row) => row.toJson()).toList();

String _url(String id) => 'https://animewitcher.com/manga/${Uri.encodeComponent(id)}';

List<String> get _firstUrls => [
  _url('m0'),
  _url('alt-1'),
  _url('m2'),
  _url('m3'),
  _url('m4'),
  _url('arabic-%20-مانجا'),
  _url('m8'),
];

void _checkFirst(List<MultimediaItem> cards) {
  expect(cards.take(7).map((row) => row.url), _firstUrls);
  expect(cards.every((row) => row.contentType == MultimediaContentType.manga), isTrue);
  final first = cards[0];
  expect(first.title, 'Manga 0 revision 0');
  expect(first.description, 'Story 0 & detail');
  expect(first.posterUrl, 'https://fixture.invalid/large-0.webp');
  expect(first.tags, ['Drama', 'خيال']);
  expect(first.syncData?['awMalScore'], '8.5');
  expect(first.syncData?['awScoreCount'], '555');
  expect(first.syncData?['awMalRank'], isNull);
  expect(first.syncData?['awOtherNames'], isNull);
  expect(cards[1].title, 'عنوان بديل 1');
  expect(cards[1].catalogType, 'مانهوا');
  expect(cards[1].description, 'قصة & تفاصيل');
  expect(cards[1].posterUrl, 'https://fixture.invalid/legacy-poster.webp');
  expect(cards[1].syncData?['englishTitle'], 'Alias English 1');
  expect(cards[1].syncData?['mangalekPageUrl'], 'https://fixture.invalid/legacy-source/');
  expect(cards[1].syncData?['malId'], '1001');
  expect(cards[1].syncData?['anilistId'], '2001');
  expect(cards[2].status, ShowStatus.upcoming);
  // Present null detailsState masks nested status in the status resolver,
  // while sync metadata follows its separate existing alias precedence.
  expect(cards[2].syncData?['awState'], 'مكتمل');
  expect(cards[3].description, isNull);
  expect(cards[3].syncData?['englishTitle'], 'Explicit alternate');
  expect(cards[4].posterUrl, 'https://fixture.invalid/image-alias.webp');
  expect(cards[4].year, 2020);
  expect(cards[4].status, ShowStatus.completed);
  expect(cards[4].syncData?['awScore'], isNull);
  expect(cards[5].description, 'Nested story 5');
  expect(cards[5].posterUrl, 'https://fixture.invalid/cover-alias.webp');
  expect(cards[6].description, 'Story 8 & detail');
  expect(cards.map((row) => row.title), isNot(contains('Later duplicate')));
}

Future<Map<String, Object?>> _load(_Fixture f) async {
  final home = await f.provider.getHome();
  expect(home.keys, [_title]);
  final shelf = home[_title]!;
  expect(shelf, hasLength(7));
  _checkFirst(shelf);

  final more = await f.provider.getHomeSectionPage(
    _title,
    offset: 10,
    limit: 10,
  );
  expect(more.items, hasLength(10));
  expect(more.nextOffset, 20);
  expect(more.hasMore, isTrue);
  expect(more.items.first.url, _url('manga-id-alias'));
  expect(more.items.first.title, 'Title alias 10');
  expect(more.items[1].url, _url('plain-id-alias'));
  expect(more.items[1].syncData?['englishTitle'], 'Name English 11');
  expect(more.items[2].posterUrl, 'https://fixture.invalid/cover-uri.webp');

  final page = await f.provider.searchMangaPage(
    '  $_search  ',
    const ProviderSearchFilters(),
    offset: 0,
    limit: 30,
  );
  expect(page.items, hasLength(27));
  expect(page.nextOffset, 30);
  expect(page.hasMore, isTrue);
  _checkFirst(page.items);
  expect(_json(page.items.take(7)), _json(shelf));
  expect(_json(page.items.skip(7).take(10)), _json(more.items));

  final tail = await f.provider.searchMangaPage(
    _search,
    const ProviderSearchFilters(),
    offset: page.nextOffset,
    limit: 30,
  );
  expect(tail.items, hasLength(4));
  expect(tail.nextOffset, 60);
  expect(tail.hasMore, isFalse);
  expect(tail.items.map((row) => row.url), [
    for (var n = 30; n < 34; n++) _url('m$n'),
  ]);

  expect(f.adapter.requests.map((r) => r.uri.path), [
    '/v1/projects/animewitcher-1c66d/databases/(default)/documents/Settings/home_sections2',
    '/v1/projects/animewitcher-1c66d/databases/(default)/documents/Settings/constants',
    for (var i = 0; i < 4; i++) '/1/indexes/manga_views_desc/query',
  ]);
  expect(f.traces, hasLength(4));
  expect(f.wrapped.map((row) => row.normalizations), [1, 1, 1, 1]);
  return {
    'home': _json(shelf),
    'more': {'items': _json(more.items), 'next': more.nextOffset, 'more': more.hasMore},
    'search': {'items': _json(page.items), 'next': page.nextOffset, 'more': page.hasMore},
    'tail': {'items': _json(tail.items), 'next': tail.nextOffset, 'more': tail.hasMore},
  };
}

void main() {
  test('Home and direct manga search project full card aliases and synopsis exactly',
      () async {
    final full = _Fixture(applyProjection: false);
    final selected = _Fixture(applyProjection: true);
    addTearDown(full.dio.close);
    addTearDown(selected.dio.close);
    final old = await _load(full);
    final actual = await _load(selected);
    expect(actual, old);
    expect(selected.traces, full.traces);
    expect(selected.bytes.map((row) => row.phase), [
      'home-0', 'home-1', 'search-0', 'search-1',
    ]);
    expect(selected.bytes.map((row) => row.full), full.bytes.map((row) => row.response));
    for (final row in selected.bytes) {
      if (_stock) {
        expect(row.response, row.full);
        expect(row.overhead, 0);
      } else {
        expect(row.response + row.overhead, lessThan(row.full));
        expect(row.overhead, greaterThan(0));
      }
      debugPrintSynchronously(
        'MANGA_CARD_WIRE stock=$_stock phase=${row.phase} '
        'full_bytes=${row.full} response_bytes=${row.response} overhead=${row.overhead}',
      );
    }
    debugPrintSynchronously(
      'MANGA_CARD_WIRE_PARITY stock=$_stock requests=${selected.traces.length} '
      'dto_sha=${_sha(actual)} request_sha=${_sha(selected.traces)}',
    );

    // The actual full manga route is still authoritative and has reference
    // details omitted from cards. Opening it again keeps the original cache.
    final detail = await selected.provider.getMangaDetails(_url('m0'));
    final baselineDetail = await full.provider.getMangaDetails(_url('m0'));
    expect(detail.toJson(), baselineDetail.toJson());
    expect(detail.title, 'Full manga 1');
    expect(detail.description, 'Story 0 & detail');
    expect(detail.syncData?['awMalRank'], '27');
    expect(detail.syncData?['awAniListScore'], '86');
    expect(detail.syncData?['awOtherNames'], 'Alternative, Name 0\nعنوان بديل 0');
    expect(await selected.provider.getMangaDetails(_url('m0')), same(detail));
    expect(selected.detailReads, 1);
    expect(selected.adapter.requests, hasLength(7));
    expect(selected.traces, hasLength(4));
    debugPrintSynchronously(
      'MANGA_CARD_FULL_DETAIL stock=$_stock reads=${selected.detailReads} '
      'dto_sha=${_sha(detail.toJson())}',
    );
  });

  test('direct manga denial malformed response cancellation and fresh retries are unchanged',
      () async {
    final f = _Fixture(applyProjection: true);
    addTearDown(f.dio.close);
    final p = f.provider;
    f.denyNext = true;
    await expectLater(
      p.searchMangaPage(_search, const ProviderSearchFilters()),
      throwsStateError,
    );
    expect(f.traces, hasLength(1));
    f.malformedNext = true;
    await expectLater(
      p.searchMangaPage(_search, const ProviderSearchFilters()),
      throwsStateError,
    );
    expect(f.traces, hasLength(2));
    final first = await p.searchMangaPage(_search, const ProviderSearchFilters());
    expect(first.items, hasLength(27));
    _checkFirst(first.items);
    final cancelled = CancelToken()..cancel('Fixture already cancelled');
    await expectLater(
      p.searchMangaPage(_search, const ProviderSearchFilters(),
          cancelToken: cancelled),
      throwsA(isA<DioException>().having(
        (error) => error.type, 'type', DioExceptionType.cancel,
      )),
    );
    expect(f.traces, hasLength(3));
    f.revision = 1;
    final retry = await p.searchMangaPage(_search, const ProviderSearchFilters());
    expect(retry.items, hasLength(27));
    expect(retry.items.first.title, 'Manga 0 revision 1');
    expect(first.items.first.title, 'Manga 0 revision 0');
    expect(identical(first.items.first, retry.items.first), isFalse);
    expect(retry.nextOffset, first.nextOffset);
    expect(retry.hasMore, first.hasMore);
    expect(f.traces, hasLength(4));
    expect(f.adapter.requests, hasLength(5)); // constants plus 4 Algolia requests
    expect(f.traces, List.filled(4, f.traces.first));
    expect(f.wrapped.map((row) => row.normalizations), [1, 1]);
    debugPrintSynchronously(
      'MANGA_CARD_RETRY stock=$_stock requests=${f.traces.length} '
      'dto_sha=${_sha([_json(first.items), _json(retry.items)])} '
      'request_sha=${_sha(f.traces)}',
    );
  });
}
