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

const _stock = bool.fromEnvironment('AW_MANGA_FACET_PROJECTION_STOCK');
const _total = 5000;
const _first = ProviderSearchFilters(
  statuses: {'مستمر'}, types: {'مانجا'}, years: {'2024', '2025'},
);
const _changed = ProviderSearchFilters(
  statuses: {'مكتمل'}, types: {'مانهوا'}, years: {'2023'},
);
const _statusOnly = ProviderSearchFilters(statuses: {'مستمر'});
const _otherStatus = ProviderSearchFilters(statuses: {'مكتمل'});
final _longLabel = List<String>.filled(257, 'ى').join();
final _boundaryLabel = List<String>.filled(256, 'أ').join();
final _edgeFilter = ProviderSearchFilters(statuses: {
  _longLabel, _boundaryLabel, 'unique-0', 'unique-126',
  'unique-127', 'unique-129', 'مكتمل', '7', 'ياا', 'false',
});

List<int> get _firstIndices => [
  for (var i = 0; i < _total; i++)
    if (i % 4 == 0 && (i % 5 == 3 || i % 5 == 4)) i,
];
List<int> get _changedIndices => [
  for (var i = 0; i < _total; i++)
    if (i % 4 == 3 && i % 5 == 2) i,
];

Map<String, dynamic> _hit(int i, int revision) => {
  'objectID': 'manga-$i',
  'name': 'Manga ${i.toString().padLeft(4, '0')} revision $revision',
  'english_title': 'English $i',
  'poster_uri': 'https://fixture.invalid/$i.webp',
  'type': i % 4 < 2 ? 'مانجا' : 'مانهوا',
  'details': {
    'status': i.isEven ? 'مستمر' : 'مكتمل',
    'year': '${2021 + i % 5}',
    'mal_mean': '8.2',
  },
  'rating': {'rate': '9.1', 'num': 10},
  'tags': ['أكشن', 'خيال'],
  'mal_id': '${10000 + i}',
};

Map<String, dynamic> _edgeDetails(int i) {
  if (i < 2) return {'status': _longLabel};
  if (i < 4) return {'status': _boundaryLabel};
  if (i < 264) return {'status': 'unique-${(i - 4) % 130}'};
  return switch (i) {
    264 => {'status': null, 'state': 'مكتمل'},
    265 => {'status': '', 'state': 'مكتمل'},
    266 => {'year': 2025},
    267 => {'status': 7},
    268 => {'status': ' ىأإ '},
    269 => {'status': false},
    270 => {'status': ['مستمر']},
    271 => {'status': ' unique-0 '},
    _ => throw StateError('Unexpected edge hit $i'),
  };
}

Map<String, dynamic> _edgeHit(int i, int revision) => {
  ..._hit(i, revision),
  'details': _edgeDetails(i),
};

const _edgeIndices = <int>[
  0, 1, 2, 3,
  4, 130, 131, 133,
  134, 260, 261, 263,
  264, 267, 268, 269, 271,
];

Map<String, dynamic> _customHit(int i, int revision) => {
  ..._hit(i, revision),
  'details': {'status': i < 2 ? 'replace-me' : 'مستمر'},
};

class _ObservedStatus {
  String label = 'مرفوض مخصص';
  int calls = 0;
  int? throwAt;
  @override
  String toString() {
    calls++;
    if (calls == throwAt) throw StateError('Synthetic status coercion failure');
    return label;
  }
}

class _Fixture {
  _Fixture({this.mode = 'canonical'}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    if (mode == 'custom') {
      dio.interceptors.add(InterceptorsWrapper(onResponse: (response, handler) {
        if (response.statusCode == 200 &&
            response.requestOptions.uri.host == 'synthapp1-dsn.algolia.net') {
          final payload = response.data as Map<String, dynamic>;
          final hits = payload['hits'] as List<dynamic>;
          for (var i = 0; i < 2; i++) {
            final hit = hits[i] as Map<String, dynamic>;
            final details = hit['details'] as Map<String, dynamic>;
            details['status'] = observedStatus;
          }
        }
        handler.next(response);
      }));
    }
    provider = AnimeWitcherNativeProvider(
      dio, SettingsRepository(MemoryStorageService()),
    );
  }

  final String mode;
  int revision = 0;
  int constantsReads = 0;
  bool rejectNext = false;
  final _ObservedStatus observedStatus = _ObservedStatus();
  final pages = <int>[];
  final bodies = <String>[];
  int get total => switch (mode) {
    'canonical' => _total,
    'edge' => 272,
    'custom' => 4,
    _ => throw StateError('Unexpected fixture $mode'),
  };
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;

  Map<String, dynamic> hit(int i) => switch (mode) {
    'canonical' => _hit(i, revision),
    'edge' => _edgeHit(i, revision),
    'custom' => _customHit(i, revision),
    _ => throw StateError('Unexpected fixture $mode'),
  };

  ResponseBody _wire(Object body, {int status = 200}) {
    final json = jsonEncode(body);
    bodies.add(json);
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
    expect(page, inInclusiveRange(0, mode == 'canonical' ? 4 : 0));
    pages.add(page);
    if (rejectNext) {
      rejectNext = false;
      return _wire({'message': 'Synthetic rejection'}, status: 403);
    }
    final start = page * 1000;
    final end = (start + 1000).clamp(0, total).toInt();
    return _wire({
      'hits': [for (var i = start; i < end; i++) hit(i)],
      'nbPages': mode == 'canonical' ? 5 : 1,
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

  String get responseSha => _sha(bodies);
}

String _sha(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

List<Map<String, dynamic>> _json(Iterable<MultimediaItem> rows) =>
    rows.map((row) => row.toJson()).toList();

List<Map<String, dynamic>> _expected(_Fixture f, Iterable<int> indices) =>
    _json(indices.map((i) => mapAnimeWitcherMangaHit(f.hit(i))));

// Only the temporary actual source probe in paired CI enables this getter.
int? _normalizations() => null;

void _work(int? before, int oldCalls, int newCalls, String phase) {
  final after = _normalizations();
  if (before == null || after == null) return;
  final calls = after - before;
  expect(calls, _stock ? oldCalls : newCalls, reason: phase);
  debugPrintSynchronously(
    'MANGA_FACET_COUNT stock=$_stock phase=$phase normalizations=$calls',
  );
}

void _report(_Fixture f, String phase, Object? json) {
  debugPrintSynchronously(
    'MANGA_FACET_RESULT stock=$_stock phase=$phase '
    'requests=${f.adapter.requests.length} algolia=${f.pages.length} '
    'json_sha=${_sha(json)} request_sha=${f.requestSha} '
    'response_sha=${f.responseSha}',
  );
}

Future<List<Map<String, dynamic>>> _all(
  _Fixture f,
  ProviderSearchFilters filters,
  List<int> indices,
) async {
  var offset = 0;
  final result = <MultimediaItem>[];
  while (true) {
    final page = await f.provider.searchMangaPage(
      'sample', filters, offset: offset, limit: 50,
    );
    expect(page.nextOffset, offset + page.items.length);
    result.addAll(page.items);
    expect(page.hasMore, result.length < indices.length);
    if (!page.hasMore) break;
    expect(page.items, isNotEmpty);
    offset = page.nextOffset;
  }
  final actual = _json(result);
  expect(actual, _expected(f, indices));
  return actual;
}

void main() {
  test('5 wire catalogue pages normalize repeated status type year once per prepared view', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    expect(_firstIndices, hasLength(500));
    expect(_changedIndices, hasLength(250));
    final before = _normalizations();
    final first = await _all(f, _first, _firstIndices);
    // Every 5000 rows reaches status, 2500 reaches type, 1250 year.
    // Exactly two status, two type and five year strings are normalized.
    _work(before, 8750, 9, 'canonical');
    expect(f.pages, [0, 1, 2, 3, 4]);
    expect(f.constantsReads, 1);
    final warmBefore = _normalizations();
    expect(await _all(f, _first, _firstIndices), first);
    _work(warmBefore, 0, 0, 'canonical_warm');
    expect(f.adapter.requests, hasLength(6));
    _report(f, 'canonical', first);

    final changedBefore = _normalizations();
    final changed = await _all(f, _changed, _changedIndices);
    _work(changedBefore, 8750, 9, 'changed_filter');
    // New prepared projection, same authenticated transport plan/raw cache.
    expect(f.pages, [0, 1, 2, 3, 4]);
    expect(f.adapter.requests, hasLength(6));
    _report(f, 'changed_filter', changed);

    // A sort-only view has no status/type/year filter work.
    final sortBefore = _normalizations();
    final sorted = await f.provider.searchMangaPage(
      'sample', const ProviderSearchFilters(sort: 'name_asc'), limit: 50,
    );
    _work(sortBefore, 0, 0, 'no_facets');
    expect(_json(sorted.items), _expected(f, List<int>.generate(50, (i) => i)));
    expect(sorted.nextOffset, 50);
    expect(sorted.hasMore, isTrue);
    expect(f.adapter.requests, hasLength(6));

    // The previous view is not retained as an additional memo.
    final restoreBefore = _normalizations();
    final restored = await f.provider.searchMangaPage('sample', _first, limit: 50);
    _work(restoreBefore, 8750, 9, 'restored_filter');
    expect(_json(restored.items), first.take(50).toList());
    expect(f.adapter.requests, hasLength(6));

    f.provider.invalidateMangaCatalog();
    f.rejectNext = true;
    final denialBefore = _normalizations();
    await expectLater(f.provider.searchMangaPage('sample', _first), throwsStateError);
    _work(denialBefore, 0, 0, 'denied');
    expect(f.pages, [0, 1, 2, 3, 4, 0]);
    f.revision = 1;
    final retryBefore = _normalizations();
    final fresh = await _all(f, _first, _firstIndices);
    _work(retryBefore, 8750, 9, 'fresh_retry');
    expect(fresh, isNot(first));
    expect(first.first['title'], 'Manga 0004 revision 0');
    expect(fresh.first['title'], 'Manga 0004 revision 1');
    expect(f.pages, [0, 1, 2, 3, 4, 0, 0, 1, 2, 3, 4]);
    expect(f.constantsReads, 1);
    expect(f.adapter.requests, hasLength(12));
    _report(f, 'denied_retry', [first, changed, fresh]);
  });

  test('bounded memo preserves long labels, overflow, malformed values and null/blank precedence', () async {
    final f = _Fixture(mode: 'edge');
    addTearDown(f.dio.close);
    final before = _normalizations();
    final rows = await _all(f, _edgeFilter, _edgeIndices);
    // 272 raw labels. Two >256 labels always normalize; one exact-256
    // key fills a slot and repeats once. Unique 0..126 fill the other
    // slots, 127..129 are never admitted and each repeats. Eight new
    // malformed/legacy strings at the end still normalize normally.
    // Actual calls: 2 + 1 + 130 + 3 + 8 = 144.
    _work(before, 272, 144, 'bounded_edge');
    expect(rows, hasLength(17));
    expect(f.pages, [0]);
    expect(f.adapter.requests, hasLength(2));
    final warmBefore = _normalizations();
    expect(await _all(f, _edgeFilter, _edgeIndices), rows);
    _work(warmBefore, 0, 0, 'bounded_edge_warm');
    expect(f.adapter.requests, hasLength(2));
    _report(f, 'bounded_edge', rows);
  });

  test('custom raw status stringifies every row before memo lookup, and changes on reprojection', () async {
    final f = _Fixture(mode: 'custom');
    addTearDown(f.dio.close);
    final before = _normalizations();
    final first = await _all(f, _statusOnly, [2, 3]);
    expect(f.observedStatus.calls, 2);
    _work(before, 4, 2, 'custom');
    final warmBefore = _normalizations();
    expect(await _all(f, _statusOnly, [2, 3]), first);
    expect(f.observedStatus.calls, 2);
    _work(warmBefore, 0, 0, 'custom_warm');
    f.observedStatus.label = 'مرفوض آخر';
    final changedBefore = _normalizations();
    final changed = await _all(f, _otherStatus, <int>[]);
    expect(changed, isEmpty);
    expect(f.observedStatus.calls, 4);
    _work(changedBefore, 4, 2, 'custom_changed_filter');
    expect(f.pages, [0]);
    expect(f.adapter.requests, hasLength(2));
    _report(f, 'custom', [first, changed, f.observedStatus.calls]);
  });

  test('a repeated custom conversion error still propagates and permits retry with no poisoned prepared view', () async {
    final f = _Fixture(mode: 'custom');
    addTearDown(f.dio.close);
    f.observedStatus.throwAt = 2;
    final before = _normalizations();
    await expectLater(
      f.provider.searchMangaPage('sample', _statusOnly),
      throwsA(isA<StateError>().having((error) => error.message,
          'message', 'Synthetic status coercion failure')),
    );
    // First row normalized, second row failed before reaching normalization.
    expect(f.observedStatus.calls, 2);
    _work(before, 1, 1, 'custom_error');
    final retryBefore = _normalizations();
    final fresh = await _all(f, _statusOnly, [2, 3]);
    expect(f.observedStatus.calls, 4);
    _work(retryBefore, 4, 2, 'custom_error_retry');
    final warmBefore = _normalizations();
    expect(await _all(f, _statusOnly, [2, 3]), fresh);
    expect(f.observedStatus.calls, 4);
    _work(warmBefore, 0, 0, 'custom_error_retry_warm');
    expect(f.pages, [0]);
    expect(f.adapter.requests, hasLength(2));
    _report(f, 'custom_error_retry', [fresh, f.observedStatus.calls]);
  });
}
