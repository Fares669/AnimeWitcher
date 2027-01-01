import 'dart:convert';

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
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_MANGA_DEFAULT_SORT_COPY_STOCK');
const _full = 5000;
const _allStatuses = <String>{'مستمر', 'مكتمل'};
const _allFilter = ProviderSearchFilters(statuses: _allStatuses);
const _halfFilter = ProviderSearchFilters(
  statuses: {'مستمر'}, sort: 'favorites',
);
const _unknownFilter = ProviderSearchFilters(
  statuses: _allStatuses, sort: ' NAME_ASC ',
);
const _nameSort = ProviderSearchFilters(
  statuses: _allStatuses, sort: 'name_asc',
);
const _yearSort = ProviderSearchFilters(
  statuses: _allStatuses, sort: 'year_desc',
);
const _oneFilter = ProviderSearchFilters(
  statuses: _allStatuses, types: {'special-only'},
);
const _noneFilter = ProviderSearchFilters(
  statuses: _allStatuses, types: {'not-present'},
);

class _Fixture {
  _Fixture({this.ties = false}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(
      dio, SettingsRepository(MemoryStorageService()),
    );
  }

  final bool ties;
  int revision = 0;
  int constantsReads = 0;
  bool rejectNext = false;
  final pages = <int>[];
  final responses = <String>[];
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;

  int get total => ties ? 12 : _full;

  Map<String, dynamic> hit(int i) => {
    'objectID': 'manga-$i',
    'name': ties ? 'Tie ${i % 3}' : 'Manga ${i.toString().padLeft(4, '0')} r$revision',
    'english_title': 'English $i',
    'poster_uri': 'https://fixture.invalid/$i.webp',
    'type': i == 0 ? 'special-only' : 'مانجا',
    'details': {
      'status': i.isEven ? 'مستمر' : 'مكتمل',
      if (i % 4 != 0) 'year': '${2020 + i % 3}',
      'mal_mean': '8.2',
    },
    'rating': {'rate': '9.1', 'num': 10},
    'tags': ['أكشن', 'خيال'],
    'mal_id': '${10000 + i}',
  };

  List<int> get rawOrder => [for (var i = total - 1; i >= 0; i--) i];
  List<int> get halfOrder => rawOrder.where((i) => i.isEven).toList();

  ResponseBody _wire(Object body, {int status = 200}) {
    final json = jsonEncode(body);
    responses.add(json);
    return ResponseBody.fromString(
      json, status,
      headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
    );
  }

  ResponseBody _respond(RequestOptions request) {
    expect(request.headers['Authorization'], isNull);
    if (request.uri.path.endsWith('/Settings/constants')) {
      constantsReads++;
      expect(request.method, 'GET');
      expect(request.uri.host, 'firestore.googleapis.com');
      expect(request.headers['Accept'], 'application/json');
      return _wire({'fields': FirestoreValueCodec.encodeFields({
        'search_settings': {
          'app_id': 'SYNTHAPP1', 'api_key': 'SYNTHKEY1',
          'is_search_active': true,
        },
      })});
    }
    expect(request.method, 'POST');
    expect(request.uri.host, 'synthapp1-dsn.algolia.net');
    expect(request.uri.path, endsWith('/indexes/manga_views_desc/query'));
    expect(request.headers['X-Algolia-Application-Id'], 'SYNTHAPP1');
    expect(request.headers['X-Algolia-API-Key'], 'SYNTHKEY1');
    final query = Uri.splitQueryString(
      (request.data as Map<String, dynamic>)['params'] as String,
    );
    expect(query['query'], 'sample');
    expect(query['hitsPerPage'], '1000');
    expect(query['attributesToHighlight'], '[]');
    expect(jsonDecode(query['attributesToRetrieve']!),
        AnimeWitcherNativeProvider.mangaCatalogAttributes);
    expect(query['filters'], isNull);
    final page = int.parse(query['page']!);
    expect(page, inInclusiveRange(0, ties ? 0 : 4));
    pages.add(page);
    if (rejectNext) {
      rejectNext = false;
      return _wire({'message': 'Synthetic rejection'}, status: 403);
    }
    final start = page * 1000;
    final end = (start + 1000).clamp(0, total).toInt();
    return _wire({
      'hits': [for (var i = start; i < end; i++) hit(total - 1 - i)],
      'nbPages': ties ? 1 : 5,
    });
  }

  String get requestSha => _sha([
    for (final r in adapter.requests)
      {
        'method': r.method, 'url': r.uri.toString(),
        'accept': r.headers['Accept'], 'auth': r.headers['Authorization'],
        'app': r.headers['X-Algolia-Application-Id'],
        'key': r.headers['X-Algolia-API-Key'],
        'body': r.data,
      },
  ]);

  String get responseSha => _sha(responses);
}

String _sha(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

List<Map<String, dynamic>> _json(Iterable<MultimediaItem> rows) =>
    rows.map((row) => row.toJson()).toList();

List<Map<String, dynamic>> _expected(_Fixture f, Iterable<int> indices) =>
    _json(indices.map((i) => mapAnimeWitcherMangaHit(f.hit(i))));

// Paired CI temporarily observes real default-branch List.of allocations.
List<int>? _copies() => null;

void _work(List<int>? before, int oldCopies, int oldSlots, String phase) {
  final after = _copies();
  if (before == null || after == null) return;
  final copies = after[0] - before[0];
  final slots = after[1] - before[1];
  expect([copies, slots], _stock ? [oldCopies, oldSlots] : [0, 0],
      reason: phase);
  debugPrintSynchronously(
    'MANGA_DEFAULT_SORT_COUNT stock=$_stock phase=$phase '
    'copied_lists=$copies copied_slots=$slots',
  );
}

void _report(_Fixture f, String phase, Object? json) {
  debugPrintSynchronously(
    'MANGA_DEFAULT_SORT_RESULT stock=$_stock phase=$phase '
    'requests=${f.adapter.requests.length} algolia=${f.pages.length} '
    'json_sha=${_sha(json)} request_sha=${f.requestSha} '
    'response_sha=${f.responseSha}',
  );
}

Future<List<Map<String, dynamic>>> _all(
  _Fixture f,
  ProviderSearchFilters filters,
  List<Map<String, dynamic>> expected,
) async {
  var offset = 0;
  final output = <MultimediaItem>[];
  while (true) {
    final page = await f.provider.searchMangaPage(
      'sample', filters, offset: offset, limit: 50,
    );
    expect(page.nextOffset, offset + page.items.length);
    output.addAll(page.items);
    expect(page.hasMore, output.length < expected.length);
    if (!page.hasMore) break;
    expect(page.items, isNotEmpty);
    offset = page.nextOffset;
  }
  final actual = _json(output);
  expect(actual, expected);
  return actual;
}

void main() {
  test('5 raw catalogue pages keep one owned no-sort projection with independent visible pages', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final before = _copies();
    final all = await _all(f, _allFilter, _expected(f, f.rawOrder));
    expect(all, hasLength(5000));
    _work(before, 1, 5000, 'all');
    expect(f.pages, [0, 1, 2, 3, 4]);
    expect(f.constantsReads, 1);
    expect(f.adapter.requests, hasLength(6));
    _report(f, 'all', all);

    // The public page is separate and growable. Mutating it cannot change
    // the internal prepared list or any other caller's result.
    final warmBefore = _copies();
    final mutable = await f.provider.searchMangaPage('sample', _allFilter, limit: 50);
    expect(_json(mutable.items), all.take(50).toList());
    mutable.items.clear();
    expect(mutable.items, isEmpty);
    final warm = await f.provider.searchMangaPage('sample', _allFilter, limit: 50);
    expect(_json(warm.items), all.take(50).toList());
    expect(warm.nextOffset, 50);
    expect(warm.hasMore, isTrue);
    _work(warmBefore, 0, 0, 'warm_page_mutation');
    expect(f.adapter.requests, hasLength(6));

    final halfBefore = _copies();
    final half = await _all(f, _halfFilter, _expected(f, f.halfOrder));
    expect(half, hasLength(2500));
    _work(halfBefore, 1, 2500, 'favorites_half');
    expect(f.adapter.requests, hasLength(6));
    _report(f, 'favorites_half', half);

    // A case/whitespace variant is an unknown raw sort to the existing
    // switch, even though its normalized spelling resembles a supported sort.
    final unknownBefore = _copies();
    final unknown = await _all(f, _unknownFilter, all);
    _work(unknownBefore, 1, 5000, 'unknown_sort');
    expect(f.adapter.requests, hasLength(6));
    expect(unknown, all);
    _report(f, 'unknown_sort', unknown);

    // Explicit sorting remains the original key/comparator implementation.
    final sortedBefore = _copies();
    final sorted = await _all(
      f, _nameSort, _expected(f, List<int>.generate(_full, (i) => i)),
    );
    _work(sortedBefore, 0, 0, 'name_sorted');
    expect(f.adapter.requests, hasLength(6));
    _report(f, 'name_sorted', sorted);

    // The preexisting length<2 branch is not the default sort switch.
    final smallBefore = _copies();
    expect(await _all(f, _oneFilter, _expected(f, [0])),
        _expected(f, [0]));
    expect(await _all(f, _noneFilter, <Map<String, dynamic>>[]), isEmpty);
    _work(smallBefore, 0, 0, 'small_views');
    expect(f.adapter.requests, hasLength(6));

    // The previously prepared default view was replaced, not retained.
    final restoreBefore = _copies();
    final restored = await f.provider.searchMangaPage('sample', _allFilter, limit: 50);
    expect(_json(restored.items), all.take(50).toList());
    _work(restoreBefore, 1, 5000, 'restored');
    expect(f.adapter.requests, hasLength(6));

    f.provider.invalidateMangaCatalog();
    f.rejectNext = true;
    final denialBefore = _copies();
    await expectLater(f.provider.searchMangaPage('sample', _allFilter), throwsStateError);
    _work(denialBefore, 0, 0, 'denial');
    expect(f.pages, [0, 1, 2, 3, 4, 0]);
    f.revision = 1;
    final retryBefore = _copies();
    final fresh = await _all(f, _allFilter, _expected(f, f.rawOrder));
    _work(retryBefore, 1, 5000, 'retry');
    expect(all.first['title'], 'Manga 4999 r0');
    expect(fresh.first['title'], 'Manga 4999 r1');
    expect(f.pages, [0, 1, 2, 3, 4, 0, 0, 1, 2, 3, 4]);
    expect(f.constantsReads, 1);
    expect(f.adapter.requests, hasLength(12));
    _report(f, 'denial_retry', [all, half, unknown, sorted, fresh]);
  });

  test('explicit name and year ties retain pinned ordering and public sort returns independent lists', () async {
    final f = _Fixture(ties: true);
    addTearDown(f.dio.close);
    final raw = <Map<String, Object?>>[for (final i in f.rawOrder) f.hit(i)];
    final nameOracle = _json(
      AnimeWitcherNativeProvider.sortMangaHits(raw, 'name_asc')
          .map((hit) => mapAnimeWitcherMangaHit(hit)),
    );
    final yearOracle = _json(
      AnimeWitcherNativeProvider.sortMangaHits(raw, 'year_desc')
          .map((hit) => mapAnimeWitcherMangaHit(hit)),
    );
    final before = _copies();
    final byName = await _all(f, _nameSort, nameOracle);
    final byYear = await _all(f, _yearSort, yearOracle);
    _work(before, 0, 0, 'explicit_ties');
    expect(f.pages, [0]);
    expect(f.adapter.requests, hasLength(2));
    expect(raw.first['objectID'], 'manga-11');
    expect(raw.last['objectID'], 'manga-0');
    _report(f, 'explicit_ties', [byName, byYear]);

    // Public helper keeps its original independent growable List.of result.
    final original = List<Map<String, Object?>>.of(raw, growable: false);
    for (final sort in ['', 'favorites', 'unknown']) {
      final copy = AnimeWitcherNativeProvider.sortMangaHits(original, sort);
      expect(identical(copy, original), isFalse);
      expect(copy, original);
      copy.removeLast();
      expect(copy, hasLength(11));
      expect(original, hasLength(12));
    }
    final singleton = <Map<String, Object?>>[original.first];
    final singleCopy = AnimeWitcherNativeProvider.sortMangaHits(singleton, '');
    expect(identical(singleCopy, singleton), isFalse);
    singleCopy.clear();
    expect(singleton, hasLength(1));
    final empty = <Map<String, Object?>>[];
    final emptyCopy = AnimeWitcherNativeProvider.sortMangaHits(empty, '');
    expect(identical(emptyCopy, empty), isFalse);
    emptyCopy.add(original.first);
    expect(empty, isEmpty);
    expect(f.adapter.requests, hasLength(2));
  });
}
