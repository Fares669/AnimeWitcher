import 'dart:collection';
import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart' show FirestoreValueCodec;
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
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_MANGA_CATALOG_ROW_COPY_STOCK');
const _filters = ProviderSearchFilters(sort: 'name_asc');
const _total = 5000;

Map<String, dynamic> _hit(int i) => {
  'objectID': 'manga-$i',
  'name': 'Manga ${i.toString().padLeft(4, '0')}',
  'english_title': 'English $i',
  'poster_uri': 'https://fixture.invalid/$i.webp',
  'type': 'مانجا',
  'details': {'year': '${2000 + i % 25}', 'status': i.isEven ? 'مستمر' : 'مكتمل', 'mal_mean': '8.2'},
  'rating': {'rate': '9.1', 'num': 10},
  'tags': ['أكشن', 'خيال'],
  'mal_id': '${10000 + i}',
  'aniList_id': '${20000 + i}',
};

Map<String, dynamic> _edgeHit(String id, String name, int revision) => {
  'objectID': id,
  'name': '$name $revision',
  'poster_uri': 'https://fixture.invalid/$id.webp',
  'details': {'year': '2025'},
};

class _CountingMap extends MapView<String, dynamic> {
  _CountingMap(Map<String, dynamic> backing) : super(backing);
  int normalizations = 0;
  @override
  Map<K2, V2> map<K2, V2>(MapEntry<K2, V2> Function(String, dynamic) convert) {
    normalizations++;
    return super.map(convert);
  }
}

class _AliasKey {
  @override
  String toString() => 'name';
}

List<Map<String, dynamic>> _json(Iterable<MultimediaItem> rows) => rows.map((row) => row.toJson()).toList();

class _Fixture {
  _Fixture({this.edge = false}) {
    final adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    dio.interceptors.add(InterceptorsWrapper(onResponse: (response, handler) {
      if (response.statusCode == 200 && response.requestOptions.uri.host == 'synthapp1-dsn.algolia.net') {
        final data = response.data as Map<String, dynamic>;
        final hits = data['hits'] as List<dynamic>;
        expect(hits.first.runtimeType, <String, dynamic>{}.runtimeType);
        if (edge) {
          lastPlain = hits.first as Map<String, dynamic>;
          lastCustom = _CountingMap(_edgeHit('custom', 'Custom', revision));
          hits.add(lastCustom!);
          hits.add(<Object?, Object?>{
            ..._edgeHit('collision', 'Overwritten', revision),
            _AliasKey(): 'Collision $revision',
          });
        }
      }
      handler.next(response);
    }));
    provider = AnimeWitcherNativeProvider(dio, SettingsRepository(MemoryStorageService()));
  }

  final bool edge;
  int revision = 0;
  bool rejectNext = false;
  int constantsReads = 0;
  final pages = <int>[];
  final normalizationsAtRequests = <int>[];
  Map<String, dynamic>? lastPlain;
  _CountingMap? lastCustom;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;

  ResponseBody _wire(Object body, {int status = 200}) => ResponseBody.fromString(jsonEncode(body), status,
    headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});

  ResponseBody _respond(RequestOptions request) {
    if (request.uri.path.endsWith('/Settings/constants')) {
      constantsReads++;
      expect(request.method, 'GET');
      expect(request.uri.host, 'firestore.googleapis.com');
      return _wire({'fields': FirestoreValueCodec.encodeFields({'search_settings': {'app_id': 'SYNTHAPP1', 'api_key': 'SYNTHKEY1', 'is_search_active': true}})});
    }
    expect(request.method, 'POST');
    expect(request.uri.host, 'synthapp1-dsn.algolia.net');
    expect(request.uri.path, endsWith('/indexes/manga_views_desc/query'));
    expect(request.headers['X-Algolia-Application-Id'], 'SYNTHAPP1');
    expect(request.headers['X-Algolia-API-Key'], 'SYNTHKEY1');
    final query = Uri.splitQueryString((request.data as Map<String, dynamic>)['params'] as String);
    expect(query['query'], 'sample');
    expect(query['hitsPerPage'], '1000');
    expect(query['attributesToHighlight'], '[]');
    expect(jsonDecode(query['attributesToRetrieve']!), AnimeWitcherNativeProvider.mangaCatalogAttributes);
    expect(query['filters'], isNull);
    final page = int.parse(query['page']!);
    pages.add(page);
    normalizationsAtRequests.add(provider.debugMapNormalizations);
    if (rejectNext) {
      rejectNext = false;
      return _wire({'message': 'Synthetic rejection'}, status: 403);
    }
    if (edge) {
      expect(page, 0);
      return _wire({'hits': <Object?>[
        _edgeHit('plain', 'Alpha', revision),
        jsonEncode(_edgeHit('legacy', 'Legacy', revision)),
        'not valid JSON', null, 42, <String, dynamic>{}, <Object?>[],
        {'name': 'Missing ID'},
      ], 'nbPages': 1});
    }
    expect(page, inInclusiveRange(0, 4));
    final start = page * 1000;
    return _wire({'hits': [for (var i = start; i < start + 1000; i++) _hit(_total - 1 - i)], 'nbPages': 5});
  }
}

void main() {
  test('five wire pages avoid duplicate catalogue row normalization, with exact full sorted output', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final rows = <MultimediaItem>[];
    final first = await f.provider.searchMangaPage('sample', _filters, limit: 50);
    expect(first.nextOffset, 50);
    expect(first.hasMore, isTrue);
    rows.addAll(first.items);
    final afterCold = f.provider.debugMapNormalizations;
    expect(f.pages, [0, 1, 2, 3, 4]);
    expect(f.constantsReads, 1);
    final boundaries = [...f.normalizationsAtRequests, afterCold];
    final perPage = [for (var i = 1; i < boundaries.length; i++) boundaries[i] - boundaries[i - 1]];
    expect(perPage, List<int>.filled(5, _stock ? 1001 : 1));
    final work = afterCold - f.normalizationsAtRequests.first;
    expect(work, _stock ? 5005 : 5);
    for (var offset = 50; offset < _total; offset += 50) {
      final page = await f.provider.searchMangaPage('sample', _filters, offset: offset, limit: 50);
      expect(page.nextOffset, offset + 50);
      expect(page.hasMore, offset + 50 < _total);
      rows.addAll(page.items);
    }
    expect(rows, hasLength(_total));
    final actual = _json(rows);
    expect(actual, _json([for (var i = 0; i < _total; i++) mapAnimeWitcherMangaHit(_hit(i))]));
    expect(f.pages, [0, 1, 2, 3, 4]);
    expect(f.constantsReads, 1);
    expect(f.provider.debugMapNormalizations, afterCold);
    final digest = sha256.convert(utf8.encode(jsonEncode(actual)));
    debugPrintSynchronously('MANGA_CATALOG_ROW_COPY_FIXTURE stock=$_stock raw_rows=$_total normalizations=$work algolia_requests=${f.pages.length} json_sha=$digest');
  });

  test('legacy JSON strings, malformed, custom/non-string maps and owned fresh cache stay exact', () async {
    final f = _Fixture(edge: true);
    addTearDown(f.dio.close);
    List<Map<String, dynamic>> expected(int revision) => _json([
      mapAnimeWitcherMangaHit(_edgeHit('plain', 'Alpha', revision)),
      mapAnimeWitcherMangaHit(_edgeHit('collision', 'Collision', revision)),
      mapAnimeWitcherMangaHit(_edgeHit('custom', 'Custom', revision)),
      mapAnimeWitcherMangaHit(_edgeHit('legacy', 'Legacy', revision)),
    ]);
    final first = await f.provider.searchMangaPage('sample', _filters);
    expect(_json(first.items), expected(0));
    expect(first.nextOffset, 5);
    expect(first.hasMore, isFalse);
    expect(f.lastCustom!.normalizations, 1);
    final coldWork = f.provider.debugMapNormalizations - f.normalizationsAtRequests.single;
    expect(coldWork, _stock ? 11 : 8);
    f.lastPlain!['name'] = 'Mutated transport row';
    f.lastCustom!['name'] = 'Mutated custom row';
    final cached = await f.provider.searchMangaPage(' SAMPLE ', _filters);
    expect(_json(cached.items), expected(0));
    expect(f.pages, [0]);
    expect(f.lastCustom!.normalizations, 1);
    f.provider.invalidateMangaCatalog();
    f.rejectNext = true;
    await expectLater(f.provider.searchMangaPage('sample', _filters), throwsStateError);
    expect(f.provider.debugMapNormalizations, f.normalizationsAtRequests.last);
    f.revision = 1;
    final refreshed = await f.provider.searchMangaPage('sample', _filters);
    expect(_json(refreshed.items), expected(1));
    expect(_json(first.items), expected(0));
    expect(refreshed.nextOffset, 5);
    expect(refreshed.hasMore, isFalse);
    expect(f.lastCustom!.normalizations, 1);
    expect(f.pages, [0, 0, 0]);
    expect(f.constantsReads, 1);
    final retryWork = f.provider.debugMapNormalizations - f.normalizationsAtRequests.last;
    expect(retryWork, coldWork);
    final firstHash = sha256.convert(utf8.encode(jsonEncode(_json(first.items))));
    final retryHash = sha256.convert(utf8.encode(jsonEncode(_json(refreshed.items))));
    debugPrintSynchronously('MANGA_CATALOG_ROW_COPY_EDGE stock=$_stock cold_normalizations=$coldWork retry_normalizations=$retryWork first_sha=$firstHash retry_sha=$retryHash requests=${f.pages.length}');
  });
}
