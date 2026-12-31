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
