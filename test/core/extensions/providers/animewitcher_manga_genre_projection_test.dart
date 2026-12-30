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

const _stock = bool.fromEnvironment('AW_MANGA_GENRE_PROJECTION_STOCK');
const _action = ProviderSearchFilters(genres: {'اكشن', 'fantasy'});
const _horror = ProviderSearchFilters(genres: {'رعب'}, sort: 'name_desc');
const _overflowFilter = ProviderSearchFilters(genres: {'اكشن'});
final _longLabel = List.filled(300, 'ط').join();

List<Object?> _tags(int i, bool overflow) => overflow ? [
  'unique-$i', 'أكشن/دراما', 'unique-$i', _longLabel, _longLabel,
] : [
  i.isEven ? 'أكشن، دراما | FANTASY / أكشن' : 'رعب, دراما',
  '  شونين ', 'خيال علمى', 'Adventure', null, 7, ' |، / ', 'دراما',
];

Map<String, dynamic> _hit(int i, {bool overflow = false, int revision = 0}) => {
  'objectID': 'manga-$i',
  'name': 'Manga ${i.toString().padLeft(4, '0')} revision $revision',
  'poster_uri': 'https://fixture.invalid/$i.webp',
  'details': {'status': 'مستمر', 'year': '2025'},
  'tags': _tags(i, overflow),
};

class _Fixture {
  _Fixture({this.overflow = false}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(dio, SettingsRepository(MemoryStorageService()));
  }
  final bool overflow;
  int revision = 0;
  bool rejectNext = false;
  final params = <Map<String, String>>[];
  int get total => overflow ? 140 : 2000;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;

  ResponseBody _wire(Object body, {int status = 200}) => ResponseBody.fromString(jsonEncode(body), status,
    headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});

  ResponseBody _respond(RequestOptions request) {
    if (request.uri.path.endsWith('/Settings/constants')) {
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
    params.add(query);
    expect(query['query'], 'sample');
    expect(query['hitsPerPage'], '1000');
    expect(query['attributesToHighlight'], '[]');
    expect(jsonDecode(query['attributesToRetrieve']!), AnimeWitcherNativeProvider.mangaCatalogAttributes);
    expect(query['filters'], isNull);
    final page = int.parse(query['page']!);
    expect(page, inInclusiveRange(0, overflow ? 0 : 1));
    if (rejectNext) {
      rejectNext = false;
      return _wire({'message': 'Synthetic rejection'}, status: 403);
    }
    final start = page * 1000;
    final end = (start + 1000).clamp(0, total);
    return _wire({'hits': [for (var i = start; i < end; i++) _hit(i, overflow: overflow, revision: revision)], 'nbPages': overflow ? 1 : 2});
  }
}

int get _normalizations => AnimeWitcherNativeProvider.debugMangaGenreNormalizations;

List<Map<String, dynamic>> _json(Iterable<MultimediaItem> rows) => rows.map((row) => row.toJson()).toList();

Future<List<Map<String, dynamic>>> _all(_Fixture f, ProviderSearchFilters filters, List<int> expected) async {
  var offset = 0;
  final output = <MultimediaItem>[];
  while (true) {
    final page = await f.provider.searchMangaPage('sample', filters, offset: offset, limit: 50);
    expect(page.nextOffset, offset + page.items.length);
    output.addAll(page.items);
    expect(page.hasMore, output.length < expected.length);
    if (!page.hasMore) break;
    expect(page.items, isNotEmpty);
    offset = page.nextOffset;
  }
  final actual = _json(output);
  expect(actual, _json(expected.map((i) => mapAnimeWitcherMangaHit(_hit(i, overflow: f.overflow, revision: f.revision)))));
  return actual;
}

void _report(String mode, List<Map<String, dynamic>> rows, int normalizations, int requests) {
  final digest = sha256.convert(utf8.encode(jsonEncode(rows)));
  debugPrintSynchronously('MANGA_GENRE_PROJECTION stock=$_stock mode=$mode rows=${rows.length} normalizations=$normalizations requests=$requests json_sha=$digest');
}

void main() {
  test('two real wire catalogue pages reuse exact repeated genre normalization for one filtered view only', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final before = _normalizations;
    final first = await _all(f, _action, [for (var i = 0; i < 2000; i += 2) i]);
    // Eight labels per source row, nine distinct resulting strings, including
    // null, numeric and empty compound labels. Warm visible pages use the
    // same prepared view without another raw catalogue request/projection.
    final initialWork = _normalizations - before;
    expect(initialWork, _stock ? 16000 : 9);
    expect(f.params.map((query) => query['page']), ['0', '1']);
    _report('action-and-fantasy', first, initialWork, f.params.length);
    final beforeChanged = _normalizations;
    final changed = await _all(f, _horror, [for (var i = 1999; i >= 1; i -= 2) i]);
    final changedWork = _normalizations - beforeChanged;
    expect(changedWork, _stock ? 16000 : 9);
    expect(f.params, hasLength(2));
    _report('horror-descending', changed, changedWork, f.params.length);
    // An explicit generation change discards the raw catalog as before. A
    // rejected new request must not project or poison the next fresh read.
    f.provider.invalidateMangaCatalog();
    f.rejectNext = true;
    final beforeRetry = _normalizations;
    await expectLater(f.provider.searchMangaPage('sample', _action), throwsStateError);
    expect(_normalizations, beforeRetry);
    f.revision = 1;
    final refreshed = await f.provider.searchMangaPage('sample', _action, limit: 50);
    expect(refreshed.items.first.title, 'Manga 0000 revision 1');
    expect(_json(refreshed.items), _json([for (var i = 0; i < 100; i += 2) mapAnimeWitcherMangaHit(_hit(i, revision: 1))]));
    expect(refreshed.hasMore, isTrue);
    expect(_normalizations - beforeRetry, _stock ? 16000 : 9);
    expect(f.params.map((query) => query['page']), ['0', '1', '0', '0', '1']);
  });

  test('bounded genre memo leaves rare overflow and long labels on original parser', () async {
    final f = _Fixture(overflow: true);
    addTearDown(f.dio.close);
    final before = _normalizations;
    final rows = await _all(f, _overflowFilter, List.generate(140, (i) => i));
    // 140*5 old reads. First 127 unique keys + one shared compound fill
    // 128 slots; remaining 13 unique keys occur twice, and each long label
    // bypasses the memo twice for every row: 128+26+280=434.
    final work = _normalizations - before;
    expect(work, _stock ? 700 : 434);
    expect(f.params.map((query) => query['page']), ['0']);
    _report('bounded-overflow', rows, work, f.params.length);
  });
}
