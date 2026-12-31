import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:animewitcher/core/account/animewitcher_character_models.dart'
    show AnimeWitcherSearchDisabledException, animeWitcherSimilarSearchDisabledMessage;
import 'package:animewitcher/core/account/firestore_rest_client.dart'
    show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/network/dio_client_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('AW_SIMILAR_HIGHLIGHT_STOCK');
const _source = 'https://animewitcher.com/watch/similar-source';
const _query = 'أكشن Drama';
const _attributes = <String>[
  'objectID', 'name', 'poster_uri', 'order', 'path', 'type', 'poster', 'tags',
  // The actual production Dio interceptor retains these on the same request.
  'details', 'rating', 'year', 'imdb_rate', 'imdbRate', 'imdb_score',
  'imdbScore', 'mal_id', 'malId',
];

class _Storage extends MemoryStorageService {
  @override
  bool isHighQualityPostersEnabled() => false;
}

String _url(String id) => 'https://animewitcher.com/watch/$id';
String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();
List<Map<String, dynamic>> _json(Iterable<MultimediaItem> rows) =>
    [for (final row in rows) row.toJson()];
List<String> _ids(SimilarAnimePage page) => [
  for (final row in page.items) Uri.parse(row.url).pathSegments.last,
];

Map<String, dynamic> _hit(
  int number, {
  String? id,
  String? name,
  bool? adult,
  bool complete = false,
  int revision = 1,
}) {
  final key = id ?? 'show-$number';
  return {
    'objectID': key,
    'name': name ?? '<i>Anime & title</i> $number r$revision',
    'poster_uri': 'https://fixture.invalid/$key-small.webp',
    'poster': {'large': 'https://fixture.invalid/$key-large.webp'},
    'path': key,
    'order': number,
    'type': 'مسلسل',
    'tags': ['أكشن', 'Drama', if (adult ?? number % 10 == 0) 'Ecchi'],
    'details': {
      'state': 'مستمر',
      'year': 2026,
      'season': 'شتاء',
      'eps_num': 24,
      'source': 'مانجا',
      'duration': 23,
      'age': '+17',
      'mal_mean': 8.4,
      'english_title': 'Anime title number $number',
    },
    'year': 2026,
    'rating': {'rate': 8.2, 'count': 77},
    'mal_id': '${100000 + number}',
    // Deliberate legacy extra columns in the small complete-seed control.
    // Normal fixture rows contain only the requested card attributes.
    if (complete) 'cover_uri': 'https://fixture.invalid/$key-banner.webp',
    if (complete) 'story': '<p>Story $number r$revision &amp; detail</p>',
  };
}

Map<String, dynamic> _match(
  String value, {
  String matchedWord = 'Drama',
}) => {
  'value': value,
  'matchLevel': 'full',
  'fullyHighlighted': false,
  'matchedWords': [matchedWord],
};

Object? _highlighted(Object? raw, bool highlight) {
  if (!highlight || raw is! Map<String, dynamic> || raw.isEmpty ||
      raw['name'] is! String) {
    return raw;
  }
  final tags = raw['tags'];
  return <String, dynamic>{
    ...raw,
    '_highlightResult': {
      'name': _match('<em>Different highlight</em> ${raw['name']}'),
      if (tags is List)
        'tags': [
          for (final tag in tags)
            _match('<em>$tag</em>', matchedWord: '$tag'),
        ],
      'details': {
        'english_title': _match('<em>Match metadata</em> ${raw['name']}'),
      },
    },
  };
}

/// Captures the actual serialized Dart/Dio request body, not a re-encoded
/// approximation. Only the synthetic responses below are ever returned.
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
    required this.page,
    required this.size,
    required this.requestBytes,
    required this.baseRequestBytes,
    required this.responseBytes,
    required this.canonicalRequest,
  });

  final int page;
  final int size;
  final int requestBytes;
  final int baseRequestBytes;
  final int responseBytes;
  final Map<String, Object?> canonicalRequest;
}

class _Fixture {
  _Fixture({this.searchActive = true, this.sourceHasTags = true}) {
    container = ProviderContainer();
    dio = container.read(dioClientProvider);
    adapter = _WireAdapter(_respond);
    dio.httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(_Storage()),
      isEcchiHidden: () => hidden,
    );
  }

  final bool searchActive;
  final bool sourceHasTags;
  bool hidden = false;
  bool forceLegacyHighlights = false;
  bool? flipAtPageFive;
  int? denyPage;
  List<Object?>? overrideHits;
  int settingsReads = 0;
  int sourceReads = 0;
  final wirePages = <_WirePage>[];
  late final ProviderContainer container;
  late final Dio dio;
  late final _WireAdapter adapter;
  late final AnimeWitcherNativeProvider provider;

  void close() {
    dio.close(force: true);
    container.dispose();
  }

  ResponseBody _wire(Object? body, {int status = 200}) =>
      ResponseBody.fromString(
        jsonEncode(body),
        status,
        headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
      );

  ResponseBody _respond(RequestOptions request, List<int> bytes) {
    expect(request.headers['Authorization'], isNull);
    expect(request.uri.query, isEmpty);
    if (request.uri.path.endsWith('/Settings/constants')) {
      settingsReads++;
      expect(request.method, 'GET');
      expect(request.uri.host, 'firestore.googleapis.com');
      expect(bytes, isEmpty);
      return _wire({
        'fields': FirestoreValueCodec.encodeFields({
          'search_settings': {
            'app_id': 'SYNTHAPP1',
            'api_key': 'SYNTHKEY1',
            'is_search_active': searchActive,
          },
        }),
      });
    }
    expect(request.uri.host, 'synthapp1-dsn.algolia.net');
    expect(request.headers['X-Algolia-Application-Id'], 'SYNTHAPP1');
    expect(request.headers['X-Algolia-API-Key'], 'SYNTHKEY1');
    expect(request.headers['X-Algolia-Agent'],
        'Algolia for Android (3.27.0); Android (13)');
    expect(request.headers['User-Agent'],
        'Algolia for Android (3.27.0); Android (13)');
    expect(request.headers['Accept'], 'application/json');
    if (request.uri.path.endsWith('/indexes/series/similar-source')) {
      sourceReads++;
      expect(request.method, 'GET');
      expect(bytes, isEmpty);
      return _wire({
        'objectID': 'similar-source',
        'name': 'Source work',
        'tags': sourceHasTags ? ['أكشن', 'Drama'] : <String>[],
      });
    }
    expect(request.uri.path, '/1/indexes/series_similar/query');
    expect(request.method, 'POST');
    expect(request.headers['Content-Type'], 'application/json; charset=UTF-8');
    expect(request.connectTimeout, const Duration(milliseconds: 2000));
    expect(request.sendTimeout, const Duration(milliseconds: 2000));
    expect(request.receiveTimeout, const Duration(milliseconds: 5000));
    final received = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    expect(received, request.data);
    expect(received.keys, ['params']);
    final rawParams = received['params'] as String;
    final params = Uri.splitQueryString(rawParams);
    expect(params.keys, [
      'query', 'hitsPerPage', 'page', 'attributesToRetrieve',
      if (!_stock) 'attributesToHighlight',
    ]);
    expect(params['query'], _query);
    expect(params['attributesToHighlight'], _stock ? isNull : '[]');
    expect(jsonDecode(params['attributesToRetrieve']!), _attributes);
    expect(params.containsKey('filters'), isFalse);
    expect(params.containsKey('clickAnalytics'), isFalse);
    final page = int.parse(params['page']!);
    final size = int.parse(params['hitsPerPage']!);
    expect(size, anyOf(11, 100));
    final baseParams = rawParams.split('&')
        .where((part) => !part.startsWith('attributesToHighlight='))
        .join('&');
    final baseRequest = {'params': baseParams};
    final baseBytes = utf8.encode(jsonEncode(baseRequest)).length;
    // Actual request stream shows exactly the one encoded query option.
    expect(bytes.length, baseBytes + (_stock ? 0 : 29));
    if (page == 5 && flipAtPageFive != null) hidden = flipAtPageFive!;
    final denied = page == denyPage;
    final highlight =
        forceLegacyHighlights || params['attributesToHighlight'] != '[]';
    final total = overrideHits?.length ?? 1000;
    final start = page * size;
    final stop = (start + size).clamp(0, total).toInt();
    final List<Object?> raw = denied
        ? const []
        : overrideHits != null
        ? overrideHits!.sublist(start, stop)
        : [for (var n = start; n < stop; n++) _hit(n)];
    final Object payload = denied
        ? {'message': 'Synthetic denial'}
        : {
            'page': page,
            'nbPages': (total + size - 1) ~/ size,
            'queryID': 'fixture-query-$page',
            'hits': [for (final hit in raw) _highlighted(hit, highlight)],
          };
    final wire = jsonEncode(payload);
    wirePages.add(_WirePage(
      page: page,
      size: size,
      requestBytes: bytes.length,
      baseRequestBytes: baseBytes,
      responseBytes: utf8.encode(wire).length,
      canonicalRequest: {
        'method': request.method,
        'url': request.uri.toString(),
        'accept': request.headers['Accept'],
        'contentType': request.headers['Content-Type'],
        'appId': request.headers['X-Algolia-Application-Id'],
        'apiKey': request.headers['X-Algolia-API-Key'],
        'agent': request.headers['X-Algolia-Agent'],
        'ua': request.headers['User-Agent'],
        'authorization': request.headers['Authorization'],
        'connectMs': request.connectTimeout?.inMilliseconds,
        'sendMs': request.sendTimeout?.inMilliseconds,
        'receiveMs': request.receiveTimeout?.inMilliseconds,
        'data': baseRequest,
      },
    ));
    return ResponseBody.fromString(
      wire,
      denied ? 403 : 200,
      headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
    );
  }

  MultimediaItem bare(String id) => MultimediaItem(
    title: 'Bare card',
    url: _url(id),
    posterUrl: '',
    contentType: MultimediaContentType.anime,
    provider: provider.packageName,
  );

  List<Object?> seeds(Iterable<MultimediaItem> items) => [
    for (final item in items)
      provider.cachedDetailsSeed(item)?.toJson(),
  ];
}

class _Read {
  const _Read(this.page, this.wire, this.seeds);
  final SimilarAnimePage page;
  final List<_WirePage> wire;
  final List<Object?> seeds;
  int get requestBytes => wire.fold(0, (sum, item) => sum + item.requestBytes);
  int get baseRequestBytes =>
      wire.fold(0, (sum, item) => sum + item.baseRequestBytes);
  int get responseBytes => wire.fold(0, (sum, item) => sum + item.responseBytes);
  String get requestSha => _digest([
    for (final row in wire) row.canonicalRequest,
  ]);
  String get dtoSha => _digest({
    'items': _json(page.items),
    'hasMore': page.hasMore,
  });
  String get seedSha => _digest(seeds);
}

Future<_Read> _read(
  _Fixture f, {
  required String phase,
  required bool includeAll,
  required List<int> pages,
}) async {
  final start = f.wirePages.length;
  final page = await f.provider.getRecommendationsPage(
    _source, includeAll: includeAll,
  );
  final wire = f.wirePages.skip(start).toList();
  expect([for (final row in wire) row.page], pages);
  expect([for (final row in wire) row.size],
      List<int>.filled(pages.length, includeAll ? 100 : 11));
  final beforeSeeds = f.adapter.requests.length;
  final seeds = f.seeds(page.items);
  expect(f.adapter.requests, hasLength(beforeSeeds));
  final result = _Read(page, wire, seeds);
  debugPrintSynchronously(
    'SIMILAR_HIGHLIGHT_WIRE stock=$_stock phase=$phase '
    'rows=${page.items.length} requests=${wire.length} '
    'request_bytes=${result.requestBytes} '
    'base_request_bytes=${result.baseRequestBytes} '
    'response_bytes=${result.responseBytes} '
    'dto_sha=${result.dtoSha} seed_sha=${result.seedSha} '
    'request_sha=${result.requestSha}',
  );
  return result;
}

void _expectLegacyParity(_Read plain, _Read legacy) {
  expect(_json(legacy.page.items), _json(plain.page.items));
  expect(legacy.page.hasMore, plain.page.hasMore);
  expect(legacy.seeds, plain.seeds);
  expect(legacy.dtoSha, plain.dtoSha);
  expect(legacy.seedSha, plain.seedSha);
  expect(legacy.requestSha, plain.requestSha);
  expect(legacy.requestBytes, plain.requestBytes);
  expect(legacy.baseRequestBytes, plain.baseRequestBytes);
  if (_stock) {
    expect(legacy.responseBytes, plain.responseBytes);
  } else {
    expect(legacy.responseBytes, greaterThan(plain.responseBytes));
  }
}

class _RouteParentMap<K> extends MapBase<K, dynamic> {
  _RouteParentMap(this._entries);

  final Map<K, dynamic> _entries;
  final reads = <Object?>[];
  int normalizations = 0;
  Object? failure;

  @override
  dynamic operator [](Object? key) {
    reads.add(key);
    return _entries[key];
  }

  @override
  void operator []=(K key, dynamic value) {
    _entries[key] = value;
  }

  @override
  void clear() => _entries.clear();

  @override
  Iterable<K> get keys => _entries.keys;

  @override
  dynamic remove(Object? key) => _entries.remove(key);

  @override
  Map<K2, V2> map<K2, V2>(
    MapEntry<K2, V2> Function(K key, dynamic value) convert,
  ) {
    normalizations++;
    final error = failure;
    if (error != null) throw error;
    return _entries.map<K2, V2>(convert);
  }
}


void main() {
  test('real Dio Similar preview and ten View All pages need no match envelopes', () async {
    final f = _Fixture();
    addTearDown(f.close);
    final preview = await _read(
      f, phase: 'preview', includeAll: false, pages: const [0],
    );
    expect(_ids(preview.page), [
      for (var i = 0; i < 5; i++) 'show-$i',
    ]);
    expect(preview.page.hasMore, isTrue);
    expect(preview.page.items.first.title, '<i>Anime & title</i> 0 r1');
    expect(preview.page.items.first.year, 2026);
    expect(preview.page.items.first.syncData?['awMalScore'], '8.4');
    expect(preview.seeds, everyElement(isNull));

    f.forceLegacyHighlights = true;
    final legacyPreview = await _read(
      f, phase: 'preview_legacy', includeAll: false, pages: const [0],
    );
    _expectLegacyParity(preview, legacyPreview);

    f.forceLegacyHighlights = false;
    final pages = List<int>.generate(10, (i) => i);
    final all = await _read(
      f, phase: 'all', includeAll: true, pages: pages,
    );
    expect(_ids(all.page), [
      for (var i = 0; i < 1000; i++) 'show-$i',
    ]);
    expect(all.page.hasMore, isFalse);
    expect(all.seeds, everyElement(isNull));
    expect(_json(all.page.items.take(5)), _json(preview.page.items));

    f.forceLegacyHighlights = true;
    final legacyAll = await _read(
      f, phase: 'all_legacy', includeAll: true, pages: pages,
    );
    _expectLegacyParity(all, legacyAll);
    expect(f.settingsReads, 1);
    expect(f.sourceReads, 1);
    expect(f.adapter.requests, hasLength(24));
    expect(f.wirePages, hasLength(22));
  });

  test('partial denial, retry, final live filter and initial filter stay exact', () async {
    final f = _Fixture()..hidden = true;
    addTearDown(f.close);
    f.denyPage = 2;
    final partial = await _read(
      f, phase: 'partial_denial', includeAll: true, pages: const [0, 1, 2],
    );
    expect(_ids(partial.page), [
      for (var i = 0; i < 200; i++) if (i % 10 != 0) 'show-$i',
    ]);
    expect(partial.page.hasMore, isFalse);
    f.denyPage = null;
    final pages = List<int>.generate(10, (i) => i);
    final retry = await _read(
      f, phase: 'retry', includeAll: true, pages: pages,
    );
    final ids = [
      for (var i = 0; i < 1000; i++) if (i % 10 != 0) 'show-$i',
    ];
    expect(_ids(retry.page), ids);
    expect(retry.page.hasMore, isFalse);
    expect(_json(retry.page.items.take(180)), _json(partial.page.items));

    f.hidden = false;
    f.flipAtPageFive = true;
    final live = await _read(
      f, phase: 'enabled_during_load', includeAll: true, pages: pages,
    );
    expect(f.hidden, isTrue);
    expect(_ids(live.page), ids);
    expect(_json(live.page.items), _json(retry.page.items));

    f.hidden = true;
    f.flipAtPageFive = false;
    final initial = await _read(
      f, phase: 'disabled_during_load', includeAll: true, pages: pages,
    );
    expect(f.hidden, isFalse);
    expect(_ids(initial.page), ids);
    expect(_json(initial.page.items), _json(retry.page.items));
    expect(f.settingsReads, 1);
    expect(f.sourceReads, 1);
    expect(f.adapter.requests, hasLength(35));
  });

  test('legacy alias rows, first wins, complete cached seed ownership and invalidation', () async {
    final f = _Fixture()..hidden = true;
    addTearDown(f.close);
    List<Object?> mixed(int revision) => [
      _hit(900, id: 'similar-source', adult: false),
      _hit(41, complete: true, revision: revision),
      _hit(41, id: 'SHOW-41', name: 'Wrong later duplicate'),
      _hit(42, adult: true),
      _hit(42, id: 'SHOW-42', adult: false),
      <String, dynamic>{},
      // Existing _map also supports a serialized object row. Do not convert
      // its actual source title or create a highlight-based title.
      jsonEncode(_hit(43, name: ' Raw <b>legacy</b> name ')),
      _hit(44, id: '', adult: false),
    ];
    f.overrideHits = mixed(1);
    final first = await _read(
      f, phase: 'mixed', includeAll: false, pages: const [0],
    );
    expect(_ids(first.page), ['show-41', 'show-43']);
    expect(first.page.hasMore, isFalse);
    expect(first.page.items.last.title, 'Raw <b>legacy</b> name');
    final bare = f.bare('show-41');
    final seed = f.provider.cachedDetailsSeed(bare);
    expect(seed, isNotNull);
    expect(seed?.description, 'Story 41 r1 & detail');
    expect(seed?.bannerUrl, 'https://fixture.invalid/show-41-banner.webp');
    expect(seed?.contentRating, '+17');
    expect(seed?.syncData?['awScore'], '8.2');
    expect(seed?.syncData?['awEpisodes'], '24');
    expect(seed?.nativeCatalogueIds, isNull);
    expect(first.seeds.first, isNotNull);
    expect(first.seeds.last, isNull);
    final originalSeed = seed!.toJson();
    expect(f.provider.cachedDetailsSeed(f.bare('show-42')), isNull);

    f.forceLegacyHighlights = true;
    final legacy = await _read(
      f, phase: 'mixed_legacy', includeAll: false, pages: const [0],
    );
    _expectLegacyParity(first, legacy);
    expect(f.provider.cachedDetailsSeed(bare)?.toJson(), originalSeed);

    // Cards are read fresh but already accepted bounded seed remains
    // authoritative at this cache boundary until invalidation, as stock.
    f.forceLegacyHighlights = false;
    f.overrideHits = mixed(2);
    final revised = await _read(
      f, phase: 'mixed_new_card', includeAll: false, pages: const [0],
    );
    expect(revised.page.items.first.title, '<i>Anime & title</i> 41 r2');
    expect(f.provider.cachedDetailsSeed(bare)?.toJson(), originalSeed);
    f.provider.invalidateDetailCaches(bare.url);
    expect(f.provider.cachedDetailsSeed(bare), isNull);
    final refreshed = await _read(
      f, phase: 'mixed_reseed', includeAll: false, pages: const [0],
    );
    expect(_json(refreshed.page.items), _json(revised.page.items));
    final refreshedSeed = f.provider.cachedDetailsSeed(bare);
    expect(refreshedSeed?.description, 'Story 41 r2 & detail');
    expect(refreshedSeed?.title, '<i>Anime & title</i> 41 r2');
    expect(f.settingsReads, 1);
    expect(f.sourceReads, 1);
    expect(f.adapter.requests, hasLength(6));
    debugPrintSynchronously(
      'SIMILAR_HIGHLIGHT_SEED stock=$_stock '
      'old_sha=${_digest(originalSeed)} new_sha=${_digest(refreshedSeed!.toJson())}',
    );
  });

  test('nested route parents preserve all primary, legacy, null and URL aliases', () async {
    final f = _Fixture()..hidden = true;
    addTearDown(f.close);

    Map<String, dynamic> row(
      int n,
      String id,
      Map<String, dynamic> fields, {
      bool adult = false,
      bool complete = false,
    }) => {
      ..._hit(n, id: id, adult: adult, complete: complete),
      ...fields,
    };

    f.overrideHits = [
      row(101, 'primary-loser', {
        'anime_id': '  primary-id  ',
        'animeId': 'ignored-primary',
        'anime': {'id': 'ignored-nested'},
        'series': '{broken',
      }, complete: true),
      row(102, 'alias-loser', {
        'anime_id': ' ',
        'animeId': ' alias-id ',
        'parent_anime_id': 'ignored-parent',
        'anime': '{broken',
      }),
      row(103, 'parent-loser', {
        'parentAnimeId': ' parent-id ',
        'series': false,
      }),
      row(104, 'object-only', {'anime': null, 'series': null}),
      row(105, 'missing-both', {}),
      row(106, 'nested-loser', {
        'anime': {'anime_id': ' ', 'animeId': ' nested-id ', 'id': 'wrong-id'},
        'series': {'id': 'wrong-series'},
      }),
      row(107, 'legacy-loser', {
        'anime': jsonEncode({'anime_id': '', 'id': ' legacy-id '}),
      }),
      row(108, 'series-loser', {
        'anime': '{broken',
        'series': {'anime_id': '', 'id': ' from-series '},
      }),
      row(109, 'serialized-loser', {
        'anime': false,
        'series': jsonEncode({'id': ' serialized-series '}),
      }),
      row(110, 'name-loser', {
        'anime': ['not-a-map'],
        'series': {'name': ' series-name '},
      }),
      row(111, 'nested-name-loser', {
        'anime': {'anime_id': '', 'animeId': '', 'id': '', 'name': ' nested-name '},
        'series': false,
      }),
      row(112, 'doc-loser', {
        'anime': <String, dynamic>{},
        'series': false,
        'doc_ref': 'projects/fixture/documents/anime_list/id%2F عربي///',
      }),
      row(113, '', {
        'anime': null,
        'series': null,
        'doc_ref': '',
        'docRef': 'ignored-by-explicit-blank',
        'id': ' fallback-id ',
        'path': 'later-path',
      }),
      row(114, 'path-loser', {
        'anime': null,
        'series': 'null',
        'objectID': null,
        'id': ' ',
        'path': ' path-id ',
      }),
      // A nonempty hit with no resolvable route is still excluded.
      row(115, '', {}),
      // Case-folded duplicate route identities remain first-wins.
      row(116, 'primary-duplicate', {'anime_id': 'PRIMARY-ID'}),
      row(117, 'nested-duplicate', {'anime': {'id': 'NESTED-ID'}}),
      row(118, 'hidden', {'anime': null, 'series': null}, adult: true),
      row(119, 'source-loser', {'anime': {'id': 'similar-source'}}),
      // All of these have no nonempty normalized hit at all.
      '{broken',
      null,
      <String, dynamic>{},
    ];

    final first = await _read(
      f, phase: 'nested_aliases', includeAll: true, pages: const [0],
    );
    expect(_ids(first.page), [
      'primary-id',
      'alias-id',
      'parent-id',
      'object-only',
      'missing-both',
      'nested-id',
      'legacy-id',
      'from-series',
      'serialized-series',
      'series-name',
      'nested-name',
      'id%2F عربي',
      'fallback-id',
      'path-id',
    ]);
    expect(first.page.hasMore, isFalse);
    expect(first.page.items[11].url,
        'https://animewitcher.com/watch/${Uri.encodeComponent('id%2F عربي')}');
    expect(first.page.items.first.title, '<i>Anime & title</i> 101 r1');
    expect(first.page.items[5].title, '<i>Anime & title</i> 106 r1');
    final seed = f.provider.cachedDetailsSeed(f.bare('primary-id'));
    expect(seed?.description, 'Story 101 r1 & detail');
    expect(seed?.title, '<i>Anime & title</i> 101 r1');
    expect(f.provider.cachedDetailsSeed(f.bare('hidden')), isNull);
    expect(first.seeds.first, isNotNull);

    f.forceLegacyHighlights = true;
    final legacy = await _read(
      f, phase: 'nested_aliases_legacy', includeAll: true, pages: const [0],
    );
    _expectLegacyParity(first, legacy);
    expect(f.settingsReads, 1);
    expect(f.sourceReads, 1);
    expect(f.adapter.requests, hasLength(4));
  });

  test('nonnull custom route parents preserve the original getter and normalization paths', () async {
    final f = _Fixture();
    addTearDown(f.close);
    final typed = _RouteParentMap<String>({
      'anime_id': ' ',
      'animeId': ' typed-route ',
      'id': 'must-not-read',
    });
    final untyped = _RouteParentMap<Object?>({
      700: 'not-an-id',
      'id': ' untyped-route ',
    });
    final failure = StateError('Injected legacy parent normalization failure');
    final throwing = _RouteParentMap<Object?>({'id': 'wrong-route'})
      ..failure = failure;
    var failSecond = false;

    f.overrideHits = [
      _hit(510, id: 'typed-probe', adult: false),
      _hit(511, id: 'untyped-probe', adult: false),
    ];
    // This is a post-decode control only; the actual request and raw
    // synthetic body still travel through the same Dio HTTP adapter.
    f.dio.interceptors.add(InterceptorsWrapper(onResponse: (response, handler) {
      if (response.requestOptions.uri.path.endsWith('/indexes/series_similar/query')) {
        final payload = response.data as Map<String, dynamic>;
        final hits = payload['hits'] as List<dynamic>;
        final first = hits[0] as Map<String, dynamic>;
        final second = hits[1] as Map<String, dynamic>;
        first['anime'] = typed;
        first['series'] = throwing; // Must never be read after anime wins.
        second['anime'] = null;
        second['series'] = failSecond ? throwing : untyped;
      }
      handler.next(response);
    }));

    final first = await _read(
      f, phase: 'nested_custom', includeAll: true, pages: const [0],
    );
    expect(_ids(first.page), ['typed-route', 'untyped-route']);
    expect(typed.reads, ['anime_id', 'animeId', 'anime_id', 'animeId']);
    expect(typed.normalizations, 0);
    expect(untyped.normalizations, 2);
    expect(untyped.reads, isEmpty);
    expect(throwing.normalizations, 0);
    expect(throwing.reads, isEmpty);

    failSecond = true;
    await expectLater(
      f.provider.getRecommendationsPage(_source, includeAll: true),
      throwsA(same(failure)),
    );
    expect(typed.reads, [
      'anime_id', 'animeId',
      'anime_id', 'animeId',
      'anime_id', 'animeId',
    ]);
    expect(typed.normalizations, 0);
    expect(untyped.normalizations, 2);
    expect(throwing.normalizations, 1);
    expect(throwing.reads, isEmpty);

    failSecond = false;
    final retry = await _read(
      f, phase: 'nested_custom_retry', includeAll: true, pages: const [0],
    );
    expect(_json(retry.page.items), _json(first.page.items));
    expect(retry.seeds, first.seeds);
    expect(retry.dtoSha, first.dtoSha);
    expect(retry.seedSha, first.seedSha);
    expect(retry.requestSha, first.requestSha);
    expect(retry.requestBytes, first.requestBytes);
    expect(retry.responseBytes, first.responseBytes);
    expect(typed.reads, [
      for (var i = 0; i < 5; i++) ...['anime_id', 'animeId'],
    ]);
    expect(typed.normalizations, 0);
    expect(untyped.normalizations, 4);
    expect(untyped.reads, isEmpty);
    expect(throwing.normalizations, 1);
    expect(throwing.reads, isEmpty);
    expect(f.settingsReads, 1);
    expect(f.sourceReads, 1);
    expect(f.adapter.requests, hasLength(5));
  });


  test('disabled search or source with no tags never requests similar index', () async {
    final disabled = _Fixture(searchActive: false);
    addTearDown(disabled.close);
    await expectLater(
      disabled.provider.getRecommendationsPage(_source),
      throwsA(isA<AnimeWitcherSearchDisabledException>().having(
        (error) => error.message,
        'message',
        animeWitcherSimilarSearchDisabledMessage,
      )),
    );
    expect(disabled.wirePages, isEmpty);
    expect(disabled.adapter.requests, hasLength(2));

    final empty = _Fixture(sourceHasTags: false);
    addTearDown(empty.close);
    final result = await empty.provider.getRecommendationsPage(
      _source, includeAll: true,
    );
    expect(result.items, isEmpty);
    expect(result.hasMore, isFalse);
    expect(empty.wirePages, isEmpty);
    expect(empty.adapter.requests, hasLength(2));
    debugPrintSynchronously('SIMILAR_HIGHLIGHT_DISABLED stock=$_stock '
      'disabled_requests=2 no_tags_requests=2 similar_requests=0');
  });
}
