import 'dart:convert';
import 'dart:typed_data';

import 'package:animewitcher/core/account/firestore_rest_client.dart'
    show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_manga_mapping.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('AW_MANGA_SEARCH_HIGHLIGHT_STOCK');
const _query = 'أكشن + %';
const _filters = ProviderSearchFilters();
const _size = 30;
const _pageCount = 5;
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

Map<String, dynamic> _fields(int n, int revision) {
  final details = <String, dynamic>{
    'state': 'مستمر', 'year': 2024,
    'english_title': 'Nested English $n',
    'story': 'Nested story $n',
    'mal_mean': 8.5, 'mal_num_scoring_users': 1234,
  };
  final paragraph = List<String>.filled(8, 'Story $n &amp; detail ').join();
  final fields = <String, dynamic>{
    'objectID': 'm$n', 'name': '! Manga $n r$revision',
    'type': 'مانجا', 'story': '<p>$paragraph</p>',
    'english_title': 'English $n',
    'poster': {'large': 'https://fixture.invalid/large-$n.webp'},
    'poster_uri': 'https://fixture.invalid/small-$n.webp',
    'details': details, 'rating': {'rate': 8.2, 'count': 555},
    'tags': ['Drama', 'Drama', {'ar': 'خيال'}],
    'mangalek_page_url': 'https://fixture.invalid/source/m$n/',
    'mal_id': 1000 + n, 'aniList_id': 2000 + n,
  };
  switch (n % _size) {
    case 1:
      fields.remove('objectID');
      fields['mangaId'] = 'alt-$n';
      fields.remove('name');
      fields['manga_name'] = {'ar': 'عنوان $n', 'en': 'Ignored English'};
      fields.remove('story');
      fields['story_ar'] = {'ar': '<b>قصة $n &amp; تفاصيل</b>', 'en': 'Ignored'};
      fields.remove('english_title');
      details.remove('english_title');
      fields['manga_name_english'] = 'Alias English $n';
      fields.remove('poster_uri');
      fields.remove('poster');
      fields['posterUrl'] = 'https://fixture.invalid/legacy-$n.webp';
      break;
    case 2:
      fields['detailsState'] = null;
      details['state'] = 'مكتمل';
      fields['status'] = 'قادم';
      break;
    case 3:
      fields['english_title'] = null;
      fields['englishTitle'] = 'Explicit alternate $n';
      fields['story'] = '';
      break;
    case 4:
      fields['details'] = 'not a map';
      fields['rating'] = false;
      fields.remove('poster');
      fields.remove('poster_uri');
      fields['image'] = {'en': 'https://fixture.invalid/image-$n.webp'};
      fields['statictes'] = 'finished';
      fields['year'] = '2020';
      break;
    case 5:
      fields.remove('objectID');
      fields['path'] = 'arabic-$n-%20-مانجا';
      fields.remove('story');
      fields.remove('poster');
      fields.remove('poster_uri');
      fields['coverUrl'] = 'https://fixture.invalid/cover-$n.webp';
      break;
    default:
      break;
  }
  return fields;
}

Object? _rawHit(int n, int revision) {
  final local = n % _size;
  if (local == 6) return {..._fields(n - 6, revision), 'name': 'Discarded duplicate $n'};
  if (local == 7) return {..._fields(n, revision), 'name': ''};
  if (local == 8) return jsonEncode(_fields(n, revision));
  if (local == 9) return <String, dynamic>{};
  return _fields(n, revision);
}

// Synthetic match envelopes intentionally differ from raw card text.
// This is fixture wire evidence, not a claim about live searchable fields.
Map<String, dynamic> _match(String text) => {
  'value': '<em>أكشن</em> $text',
  'matchLevel': 'partial',
  'fullyHighlighted': false,
  'matchedWords': ['أكشن'],
};

Object? _highlighted(Object? raw) {
  if (raw is! Map<String, dynamic> || raw.isEmpty) return raw;
  final details = raw['details'];
  final localized = raw['manga_name'];
  final localizedStory = raw['story_ar'];
  return <String, dynamic>{
    ...raw,
    '_highlightResult': {
      if (raw['name'] is String)
        'name': _match('Different highlighted title ${raw['name']}'),
      if (localized is Map)
        'manga_name': {'ar': _match('Wrong highlighted ${localized['ar']}')},
      if (raw['story'] is String)
        'story': _match('Wrong highlighted ${raw['story']}'),
      if (localizedStory is Map)
        'story_ar': {'ar': _match('Wrong highlighted ${localizedStory['ar']}')},
      if (details is Map)
        'details': {
          'english_title': _match('Wrong nested ${details['english_title']}'),
          'story': _match('Highlighted ${details['story']}'),
        },
      'tags': [_match('Different tag'), _match('Unrelated tag')],
    },
  };
}

class _WireAdapter implements HttpClientAdapter {
  _WireAdapter(this.respond);
  final ResponseBody Function(RequestOptions, List<int>) respond;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final bytes = <int>[];
    if (requestStream != null) {
      await for (final chunk in requestStream) {
        bytes.addAll(chunk);
      }
    }
    return respond(options, bytes);
  }

  @override
  void close({bool force = false}) {}
}

class _WirePage {
  const _WirePage({
    required this.query,
    required this.page,
    required this.requestBytes,
    required this.baseRequestBytes,
    required this.responseBytes,
    required this.fullResponseBytes,
    required this.omittedResponseBytes,
    required this.canonicalRequest,
  });
  final String query;
  final int page;
  final int requestBytes;
  final int baseRequestBytes;
  final int responseBytes;
  final int fullResponseBytes;
  final int omittedResponseBytes;
  final Map<String, Object?> canonicalRequest;
}

class _Fixture {
  _Fixture() {
    adapter = _WireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(
      dio, SettingsRepository(MemoryStorageService()), algoliaSearchApiKey: '',
    );
  }

  // Null honors the actual request. True/false simulate legacy highlights
  // or no highlights irrespective of the request option.
  bool? forceHighlights;
  bool denyNext = false;
  bool malformedNext = false;
  bool omitPageCount = false;
  int revision = 1;
  int constantsReads = 0;
  final wirePages = <_WirePage>[];
  final traces = <Map<String, Object?>>[];
  late final _WireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;

  ResponseBody _wire(String body, {int status = 200}) =>
      ResponseBody.fromString(body, status, headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      });

  ResponseBody _respond(RequestOptions request, List<int> bytes) {
    expect(request.headers['Authorization'], isNull);
    expect(request.headers['Accept'], 'application/json');
    expect(request.uri.query, isEmpty);
    if (request.uri.path.endsWith('/Settings/constants')) {
      constantsReads++;
      expect(request.method, 'GET');
      expect(request.uri.host, 'firestore.googleapis.com');
      expect(bytes, isEmpty);
      return _wire(jsonEncode({
        'fields': FirestoreValueCodec.encodeFields({
          'search_settings': {
            'app_id_v3': 'SYNTHAPP1', 'api_key': 'SYNTHKEY1',
            'is_search_active': true,
          },
        }),
      }));
    }
    expect(request.method, 'POST');
    expect(request.uri.host, 'synthapp1-dsn.algolia.net');
    expect(request.uri.path, '/1/indexes/manga_views_desc/query');
    expect(request.headers['X-Algolia-Application-Id'], 'SYNTHAPP1');
    expect(request.headers['X-Algolia-API-Key'], 'SYNTHKEY1');
    expect(request.headers['X-Algolia-Agent'],
        'Algolia for Android (3.27.0); Android (13)');
    expect(request.headers['User-Agent'],
        'Algolia for Android (3.27.0); Android (13)');
    expect(request.headers['Content-Type'], 'application/json; charset=UTF-8');
    expect(request.connectTimeout, const Duration(milliseconds: 2000));
    expect(request.sendTimeout, const Duration(milliseconds: 2000));
    expect(request.receiveTimeout, const Duration(milliseconds: 5000));
    final received = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    expect(received, request.data);
    expect(received.keys, ['params']);
    final rawParams = received['params'] as String;
    final params = Uri.splitQueryString(rawParams);
    final query = params['query']!;
    expect(query, anyOf(_query, ''));
    final optOut = !_stock && query.isNotEmpty;
    expect(params.keys, [
      'query', 'hitsPerPage', 'page', 'attributesToRetrieve',
      if (optOut) 'attributesToHighlight',
    ]);
    expect(params['attributesToHighlight'], optOut ? '[]' : isNull);
    expect(jsonDecode(params['attributesToRetrieve']!), _mask);
    expect(params['hitsPerPage'], '30');
    expect(params.containsKey('filters'), isFalse);
    expect(params.containsKey('clickAnalytics'), isFalse);
    final page = int.parse(params['page']!);
    expect(page, inInclusiveRange(0, omitPageCount ? 5 : 4));
    final baseParams = rawParams.split('&')
        .where((part) => !part.startsWith('attributesToHighlight=')).join('&');
    final baseRequest = {'params': baseParams};
    final baseBytes = utf8.encode(jsonEncode(baseRequest)).length;
    expect(bytes.length, baseBytes + (optOut ? 29 : 0));
    final canonical = <String, Object?>{
      'method': request.method, 'url': request.uri.toString(),
      'accept': request.headers['Accept'],
      'contentType': request.headers['Content-Type'],
      'app': request.headers['X-Algolia-Application-Id'],
      'key': request.headers['X-Algolia-API-Key'],
      'agent': request.headers['X-Algolia-Agent'],
      'ua': request.headers['User-Agent'],
      'auth': request.headers['Authorization'],
      'connectMs': request.connectTimeout?.inMilliseconds,
      'sendMs': request.sendTimeout?.inMilliseconds,
      'receiveMs': request.receiveTimeout?.inMilliseconds,
      'data': baseRequest,
    };
    traces.add(canonical);
    if (denyNext) {
      denyNext = false;
      return _wire(jsonEncode({'message': 'Synthetic denied'}), status: 403);
    }
    if (malformedNext) {
      malformedNext = false;
      return _wire(jsonEncode({'unexpected': 'no hits'}));
    }
    final start = page * _size;
    final count = page == 5 ? 4 : _size;
    final raw = <Object?>[
      for (var n = start; n < start + count; n++) _rawHit(n, revision),
    ];
    Map<String, dynamic> payload(List<Object?> hits) => {
      'hits': hits, 'page': page,
      if (!omitPageCount) 'nbPages': _pageCount,
      'nbHits': omitPageCount ? 154 : 150, 'queryID': 'fixture-$page',
    };
    final full = jsonEncode(payload(raw.map(_highlighted).toList()));
    final omitted = jsonEncode(payload(raw));
    final highlight = forceHighlights ?? (params['attributesToHighlight'] != '[]');
    final actual = highlight ? full : omitted;
    wirePages.add(_WirePage(
      query: query, page: page,
      requestBytes: bytes.length, baseRequestBytes: baseBytes,
      responseBytes: utf8.encode(actual).length,
      fullResponseBytes: utf8.encode(full).length,
      omittedResponseBytes: utf8.encode(omitted).length,
      canonicalRequest: canonical,
    ));
    return _wire(actual);
  }
}

String _sha(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

List<Map<String, dynamic>> _json(Iterable<MultimediaItem> rows) =>
    rows.map((row) => row.toJson()).toList();

List<Map<String, dynamic>> _expected(int page, int revision, {int count = _size}) {
  final rows = <MultimediaItem>[];
  final seen = <String>{};
  final start = page * _size;
  for (var n = start; n < start + count; n++) {
    final raw = _rawHit(n, revision);
    final decoded = raw is String ? jsonDecode(raw) : raw;
    if (decoded is! Map<String, dynamic> || decoded.isEmpty) continue;
    final item = mapAnimeWitcherMangaHit(decoded);
    if (item.title.isEmpty || item.url.endsWith('/manga/')) continue;
    if (seen.add(item.url)) rows.add(item);
  }
  return _json(rows);
}

class _Read {
  const _Read(this.pages, this.wire);
  final List<Map<String, Object?>> pages;
  final List<_WirePage> wire;
  int get requestBytes => wire.fold(0, (sum, p) => sum + p.requestBytes);
  int get baseBytes => wire.fold(0, (sum, p) => sum + p.baseRequestBytes);
  int get responseBytes => wire.fold(0, (sum, p) => sum + p.responseBytes);
  int get fullBytes => wire.fold(0, (sum, p) => sum + p.fullResponseBytes);
  int get omittedBytes => wire.fold(0, (sum, p) => sum + p.omittedResponseBytes);
  String get dtoSha => _sha(pages);
  String get requestSha => _sha([for (final p in wire) p.canonicalRequest]);
}

Future<_Read> _readAll(_Fixture f, String phase) async {
  final start = f.wirePages.length;
  final pages = <Map<String, Object?>>[];
  for (var page = 0; page < _pageCount; page++) {
    final result = await f.provider.searchMangaPage(
      page == 0 ? '  $_query  ' : _query, _filters, offset: page * _size,
    );
    final json = _json(result.items);
    expect(json, _expected(page, f.revision));
    expect(result.items, hasLength(27));
    expect(result.nextOffset, (page + 1) * _size);
    expect(result.hasMore, page + 1 < _pageCount);
    final n = page * _size;
    expect(result.items[0].title, 'Manga $n r${f.revision}');
    expect(result.items[1].title, 'عنوان ${n + 1}');
    expect(result.items[1].description, 'قصة ${n + 1} & تفاصيل');
    expect(result.items[1].syncData?['englishTitle'], 'Alias English ${n + 1}');
    final arabicId = 'arabic-${n + 5}-%20-مانجا';
    expect(result.items[5].url,
        'https://animewitcher.com/manga/${Uri.encodeComponent(arabicId)}');
    pages.add({
      'items': json, 'nextOffset': result.nextOffset, 'hasMore': result.hasMore,
    });
  }
  final wire = f.wirePages.skip(start).toList();
  expect(wire.map((p) => p.page), [0, 1, 2, 3, 4]);
  expect(wire.map((p) => p.query), List<String>.filled(5, _query));
  final read = _Read(pages, wire);
  debugPrintSynchronously(
    'MANGA_SEARCH_HIGHLIGHT_WIRE stock=$_stock phase=$phase '
    'raw_rows=150 cards=135 requests=${wire.length} '
    'request_bytes=${read.requestBytes} base_bytes=${read.baseBytes} '
    'response_bytes=${read.responseBytes} full_bytes=${read.fullBytes} '
    'omitted_bytes=${read.omittedBytes} '
    'dto_sha=${read.dtoSha} request_sha=${read.requestSha}',
  );
  return read;
}

void main() {
  test('actual five direct manga text search wire pages do not need highlight envelopes', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final actual = await _readAll(f, 'honored');
    f.forceHighlights = true;
    final legacy = await _readAll(f, 'force_legacy');
    f.forceHighlights = false;
    final omitted = await _readAll(f, 'force_omitted');
    expect(legacy.pages, actual.pages);
    expect(omitted.pages, actual.pages);
    for (final other in [legacy, omitted]) {
      expect(other.requestSha, actual.requestSha);
      expect(other.dtoSha, actual.dtoSha);
      expect(other.requestBytes, actual.requestBytes);
      expect(other.baseBytes, actual.baseBytes);
      expect(other.fullBytes, actual.fullBytes);
      expect(other.omittedBytes, actual.omittedBytes);
    }
    expect(actual.requestBytes, actual.baseBytes + (_stock ? 0 : 5 * 29));
    expect(actual.responseBytes, _stock ? actual.fullBytes : actual.omittedBytes);
    expect(legacy.responseBytes, actual.fullBytes);
    expect(omitted.responseBytes, actual.omittedBytes);
    expect(actual.fullBytes - actual.omittedBytes, greaterThan(5 * 29));
    expect(f.constantsReads, 1);
    expect(f.wirePages, hasLength(15));
    expect(f.adapter.requests, hasLength(16));

    // Empty direct search (all-whitespace input) is outside this change.
    // Neither version sets attributesToHighlight for this request.
    f.forceHighlights = null;
    final empty = await f.provider.searchMangaPage('   ', _filters);
    expect(_json(empty.items), _expected(0, f.revision));
    expect(empty.nextOffset, 30);
    expect(empty.hasMore, isTrue);
    final emptyWire = f.wirePages.last;
    expect(emptyWire.query, '');
    expect(emptyWire.requestBytes, emptyWire.baseRequestBytes);
    expect(emptyWire.responseBytes, emptyWire.fullResponseBytes);
    expect(f.adapter.requests, hasLength(17));
    debugPrintSynchronously(
      'MANGA_SEARCH_HIGHLIGHT_EMPTY_CONTROL stock=$_stock '
      'json_sha=${_sha(_json(empty.items))} '
      'request_sha=${_sha(emptyWire.canonicalRequest)} '
      'request_bytes=${emptyWire.requestBytes} response_bytes=${emptyWire.responseBytes}',
    );
  });

  test('direct manga denial malformed cancellation fresh retry and raw-count pagination stay exact', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final p = f.provider;
    f.denyNext = true;
    await expectLater(p.searchMangaPage(_query, _filters), throwsStateError);
    f.malformedNext = true;
    await expectLater(p.searchMangaPage(_query, _filters), throwsStateError);
    final first = await p.searchMangaPage(_query, _filters);
    final old = _json(first.items);
    expect(old, _expected(0, 1));
    final cancelled = CancelToken()..cancel('Fixture already cancelled');
    await expectLater(
      p.searchMangaPage(_query, _filters, cancelToken: cancelled),
      throwsA(isA<DioException>().having((error) => error.type,
          'type', DioExceptionType.cancel)),
    );
    expect(f.traces, hasLength(3));
    f.revision = 2;
    final retry = await p.searchMangaPage(_query, _filters);
    expect(_json(retry.items), _expected(0, 2));
    expect(first.items.first.title, 'Manga 0 r1');
    expect(retry.items.first.title, 'Manga 0 r2');
    expect(identical(first.items.first, retry.items.first), isFalse);
    expect(retry.nextOffset, first.nextOffset);
    expect(retry.hasMore, first.hasMore);
    expect(f.traces, List.filled(4, f.traces.first));

    // Without nbPages, original fallback uses raw hit count, not deduped
    // visible card count, and keeps its full page-size offset.
    f.omitPageCount = true;
    final full = await p.searchMangaPage(_query, _filters, offset: 120);
    expect(full.items, hasLength(27));
    expect(_json(full.items), _expected(4, 2));
    expect(full.nextOffset, 150);
    expect(full.hasMore, isTrue);
    final tail = await p.searchMangaPage(_query, _filters, offset: full.nextOffset);
    expect(tail.items, hasLength(4));
    expect(_json(tail.items), _expected(5, 2, count: 4));
    expect(tail.nextOffset, 180);
    expect(tail.hasMore, isFalse);
    expect(f.constantsReads, 1);
    expect(f.traces, hasLength(6));
    expect(f.adapter.requests, hasLength(7));
    debugPrintSynchronously(
      'MANGA_SEARCH_HIGHLIGHT_RETRY stock=$_stock requests=${f.traces.length} '
      'dto_sha=${_sha([old, _json(retry.items), _json(full.items), _json(tail.items), full.nextOffset, full.hasMore, tail.nextOffset, tail.hasMore])} '
      'request_sha=${_sha(f.traces)}',
    );
  });
}
