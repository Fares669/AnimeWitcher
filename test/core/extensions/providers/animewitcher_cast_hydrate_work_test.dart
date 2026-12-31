import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_CAST_HYDRATE_STOCK');
const _prefix =
    'projects/animewitcher-1c66d/databases/(default)/documents/';
const _readTime = '2026-12-29T20:00:00Z';

// CI comparison jobs temporarily replace this one function with real source
// instrumentation. Normal regression tests have no debug production seam.
({int completed, int waits})? _counts(AnimeWitcherNativeProvider provider) =>
    null;

String _id(int index) => 'c${index.toString().padLeft(4, '0')}';
int _index(String id) => int.parse(id.substring(1));
List<String> _ids(int start, int count) => [
  for (var i = start; i < start + count; i++) _id(i),
];

String? _image(String id) =>
    _index(id).isEven ? 'https://example.invalid/characters/$id.jpg' : null;

List<Map<String, dynamic>> _expected(
  Iterable<String> ids,
  Set<String> missing,
) {
  final ordered = ids.where((id) => !missing.contains(id)).toList()
    ..sort((a, b) => b.compareTo(a));
  return [
    for (final id in ordered)
      {
        'name': 'Character $id',
        'image': _image(id),
        'role': 'شخصية رئيسية',
        'voiceActor': null,
        'id': id,
        'likes': _index(id),
      },
  ];
}

List<Map<String, dynamic>> _rows(AnimeWitcherCastPage page) =>
    [for (final actor in page.items) actor.toJson()];

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

class _Fixture {
  _Fixture() {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(StorageService()),
    );
  }

  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;

  final groups = <String, List<String>>{
    'cast-a': _ids(0, 600),
    'cast-b': [..._ids(0, 12), ..._ids(600, 12)],
    'cast-c': [..._ids(0, 12), ..._ids(700, 12)],
  };
  final missing = <String>{_id(17)};
  final heldEntered = Completer<void>();
  final heldRelease = Completer<void>();
  bool holdDeniedBatch = false;

  List<RequestOptions> get requests => adapter.requests;
  int get relationCount =>
      requests.where((r) => r.path.endsWith(':runQuery')).length;
  int get batchCount =>
      requests.where((r) => r.path.endsWith(':batchGet')).length;

  String get requestDigest => _digest([
    for (final request in requests)
      {
        'method': request.method,
        'path': request.uri.path,
        'query': request.uri.query,
        'accept': request.headers['Accept'],
        'authorization': request.headers['Authorization'],
        'body': request.data,
      },
  ]);

  Map<String, dynamic> _document(String id) => {
    'name': '${_prefix}characters_list/$id',
    'fields': {
      'likes': {'integerValue': '${_index(id)}'},
      'data': {
        'mapValue': {
          'fields': {
            'name': {'stringValue': 'Character $id'},
            if (_image(id) case final image?)
              'images': {
                'mapValue': {
                  'fields': {
                    'jpg': {
                      'mapValue': {
                        'fields': {
                          'image_url': {'stringValue': image},
                        },
                      },
                    },
                  },
                },
              },
          },
        },
      },
    },
  };

  Future<ResponseBody> _respond(RequestOptions request) async {
    expect(request.method, 'POST');
    expect(request.uri.host, 'firestore.googleapis.com');
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    expect(request.responseType, ResponseType.plain);
    if (request.path.endsWith(':runQuery')) {
      final anime = request.uri.pathSegments.last.split(':').first;
      final group = groups[anime];
      expect(group, isNotNull);
      final safeGroup = group!;
      final body = request.data as Map<String, dynamic>;
      final query = body['structuredQuery'] as Map<String, dynamic>;
      final startAt = query['startAt'] as Map<String, dynamic>?;
      final values = startAt?['values'] as List<dynamic>?;
      final boundary = values == null
          ? null
          : (values.single as Map)['referenceValue'] as String;
      expect(body, {
        'structuredQuery': {
          'from': [
            {'collectionId': 'characters'},
          ],
          'select': {
            'fields': [
              {'fieldPath': 'role'},
            ],
          },
          'where': {
            'fieldFilter': {
              'field': {'fieldPath': 'role'},
              'op': 'EQUAL',
              'value': {'stringValue': 'Main'},
            },
          },
          'orderBy': [
            {
              'field': {'fieldPath': '__name__'},
              'direction': 'ASCENDING',
            },
          ],
          if (boundary != null)
            'startAt': {
              'values': [
                {'referenceValue': boundary},
              ],
              'before': false,
            },
          'limit': 24,
        },
      });
      if (boundary != null) {
        expect(
          boundary,
          '${_prefix}anime_list/$anime/characters/${boundary.split('/').last}',
        );
        expect(safeGroup, contains(boundary.split('/').last));
      }
      final selected = safeGroup
          .where((id) =>
              boundary == null ||
              id.compareTo(boundary.split('/').last) > 0)
          .take(24);
      return firestoreNdjson([
        for (final id in selected)
          {
            'document': {
              'name': '${_prefix}anime_list/$anime/characters/$id',
              'fields': {
                'role': {'stringValue': 'Main'},
              },
            },
          },
        {'readTime': _readTime},
      ]);
    }
    expect(request.path, endsWith(':batchGet'));
    final body = request.data as Map<String, dynamic>;
    final names = (body['documents'] as List<dynamic>).cast<String>();
    expect(names, isNotEmpty);
    expect(names.length, lessThanOrEqualTo(24));
    expect(names.toSet(), hasLength(names.length));
    expect(body, {
      'documents': names,
      'mask': {
        'fieldPaths': [
          'data.name',
          'data.images',
          'name',
          'images',
          'image',
          'likes',
        ],
      },
    });
    final ids = names.map((name) {
      expect(name, startsWith('${_prefix}characters_list/'));
      return name.split('/').last;
    }).toList();
    if (holdDeniedBatch && ids.contains(_id(700))) {
      expect(ids, _ids(700, 12));
      if (!heldEntered.isCompleted) heldEntered.complete();
      await heldRelease.future;
      return firestoreNdjson([
        {
          'error': {'code': 403, 'status': 'PERMISSION_DENIED'},
        },
      ], status: 403);
    }
    return firestoreNdjson([
      for (final id in ids.reversed)
        if (missing.contains(id))
          {'missing': '${_prefix}characters_list/$id'}
        else
          {'found': _document(id)},
    ]);
  }
}

void _assertWork(
  _Fixture fixture,
  String label,
  ({int completed, int waits})? before, {
  required int stockCompleted,
  required int stockWaits,
  required int candidateWaits,
}) {
  final after = _counts(fixture.provider);
  if (before == null || after == null) return;
  final completed = after.completed - before.completed;
  final waits = after.waits - before.waits;
  expect(completed, _stock ? stockCompleted : 0, reason: label);
  expect(waits, _stock ? stockWaits : candidateWaits, reason: label);
  debugPrintSynchronously(
    'CAST_HYDRATE_COUNT stock=$_stock phase=$label '
    'completed_futures=$completed wait_inputs=$waits',
  );
}

Future<List<List<Map<String, dynamic>>>> _walk(_Fixture fixture) async {
  AnimeWitcherCastCursor? cursor;
  final rows = <List<Map<String, dynamic>>>[];
  // The last full underlying relation page has a continuation even if a
  // summary is explicitly missing. Page 26 is terminal, empty, no batch.
  for (var pageIndex = 0; pageIndex <= 25; pageIndex++) {
    final page = await fixture.provider.getAnimeCharacterPage(
      'cast-a',
      role: 'Main',
      cursor: cursor,
    );
    final items = _rows(page);
    expect(
      items,
      _expected(
        pageIndex == 25 ? const <String>[] : _ids(pageIndex * 24, 24),
        fixture.missing,
      ),
      reason: 'page $pageIndex',
    );
    expect(page.hasMore, pageIndex < 25);
    cursor = page.cursor;
    rows.add(items);
  }
  return rows;
}

void main() {
  test('warm cursor pages bypass only completed summary futures', () async {
    final fixture = _Fixture();
    addTearDown(fixture.dio.close);
    var before = _counts(fixture.provider);
    final cold = await _walk(fixture);
    expect(cold.expand((page) => page), hasLength(599));
    expect(fixture.relationCount, 26);
    expect(fixture.batchCount, 25);
    expect(fixture.requests, hasLength(51));
    _assertWork(
      fixture, 'cold', before,
      stockCompleted: 0, stockWaits: 600, candidateWaits: 600,
    );

    before = _counts(fixture.provider);
    final warm = await _walk(fixture);
    expect(warm, cold);
    expect(fixture.requests, hasLength(51));
    _assertWork(
      fixture, 'warm', before,
      stockCompleted: 600, stockWaits: 600, candidateWaits: 0,
    );

    before = _counts(fixture.provider);
    final mixed = await fixture.provider.getAnimeCharacterPage(
      'cast-b', role: 'Main',
    );
    expect(_rows(mixed), _expected(fixture.groups['cast-b']!, fixture.missing));
    expect(mixed.hasMore, isTrue);
    expect(fixture.requests, hasLength(53));
    expect(
      fixture.requests.last.data['documents'],
      [for (final id in _ids(600, 12)) '${_prefix}characters_list/$id'],
    );
    _assertWork(
      fixture, 'mixed', before,
      stockCompleted: 12, stockWaits: 24, candidateWaits: 12,
    );

    // Negative hit remains cached until explicit refresh; refresh must replace
    // it and fetch all refs/summaries, including cached positive summaries.
    fixture.missing.clear();
    before = _counts(fixture.provider);
    final refreshed = await fixture.provider.getAnimeCharacterPage(
      'cast-a', role: 'Main', forceRefresh: true,
    );
    expect(_rows(refreshed), _expected(_ids(0, 24), fixture.missing));
    expect(refreshed.hasMore, isTrue);
    expect(fixture.requests, hasLength(55));
    expect(
      fixture.requests.last.data['documents'],
      [for (final id in _ids(0, 24)) '${_prefix}characters_list/$id'],
    );
    _assertWork(
      fixture, 'forced', before,
      stockCompleted: 0, stockWaits: 24, candidateWaits: 24,
    );

    before = _counts(fixture.provider);
    var done = false;
    final pending = fixture.provider.getAnimeCharacterPage(
      'cast-a', role: 'Main',
    ).then((page) {
      done = true;
      return page;
    });
    expect(done, isFalse);
    final reread = await pending;
    expect(_rows(reread), _rows(refreshed));
    expect(identical(reread.items.first, refreshed.items.first), isFalse);
    expect(fixture.requests, hasLength(55));
    _assertWork(
      fixture, 'refresh_warm', before,
      stockCompleted: 24, stockWaits: 24, candidateWaits: 0,
    );

    final independent = AnimeWitcherNativeProvider(
      fixture.dio,
      SettingsRepository(StorageService()),
    );
    await expectLater(
      independent.getAnimeCharacterPage(
        'cast-a', role: 'Main', cursor: refreshed.cursor,
      ),
      throwsArgumentError,
    );
    expect(fixture.requests, hasLength(55));

    debugPrintSynchronously(
      'CAST_HYDRATE_WORK_FIXTURE stock=$_stock '
      'requests=${fixture.requests.length} actors=599 '
      'card_sha=${_digest([cold, warm, _rows(mixed), _rows(refreshed), _rows(reread)])} '
      'request_sha=${fixture.requestDigest}',
    );
  });

  test('mixed pending denial still fails both callers and permits a fresh retry',
      () async {
    final fixture = _Fixture();
    addTearDown(fixture.dio.close);
    final warm = await fixture.provider.getAnimeCharacterPage(
      'cast-a', role: 'Main',
    );
    expect(_rows(warm), _expected(_ids(0, 24), fixture.missing));
    expect(fixture.requests, hasLength(2));
    fixture.holdDeniedBatch = true;
    var before = _counts(fixture.provider);

    final denied = throwsA(
      isA<DioException>()
          .having((error) => error.response?.statusCode, 'status', 403),
    );
    final first = expectLater(
      fixture.provider.getAnimeCharacterPage('cast-c', role: 'Main'),
      denied,
    );
    await fixture.heldEntered.future;

    // A second actual page read joins the already-running 12 summaries,
    // while retaining the cached 12 snapshots. Let its ref-cache future
    // and real join run before releasing the first batch.
    final second = expectLater(
      fixture.provider.getAnimeCharacterPage('cast-c', role: 'Main'),
      denied,
    );
    try {
      await Future<void>.delayed(Duration.zero);
      expect(fixture.requests, hasLength(4));
      _assertWork(
        fixture, 'held_denial_pair', before,
        stockCompleted: 24, stockWaits: 48, candidateWaits: 24,
      );
    } finally {
      fixture.heldRelease.complete();
    }
    await Future.wait([first, second]);
    expect(fixture.requests, hasLength(4));
    expect(fixture.relationCount, 2);
    expect(fixture.batchCount, 2);

    fixture.holdDeniedBatch = false;
    before = _counts(fixture.provider);
    final retried = await fixture.provider.getAnimeCharacterPage(
      'cast-c', role: 'Main',
    );
    expect(_rows(retried), _expected(fixture.groups['cast-c']!, fixture.missing));
    expect(retried.hasMore, isTrue);
    expect(fixture.requests, hasLength(5));
    expect(
      fixture.requests.last.data['documents'],
      [for (final id in _ids(700, 12)) '${_prefix}characters_list/$id'],
    );
    _assertWork(
      fixture, 'retry', before,
      stockCompleted: 12, stockWaits: 24, candidateWaits: 12,
    );
    before = _counts(fixture.provider);
    final repeated = await fixture.provider.getAnimeCharacterPage(
      'cast-c', role: 'Main',
    );
    expect(_rows(repeated), _rows(retried));
    expect(fixture.requests, hasLength(5));
    expect(fixture.relationCount, 2);
    expect(fixture.batchCount, 3);
    _assertWork(
      fixture, 'retry_warm', before,
      stockCompleted: 24, stockWaits: 24, candidateWaits: 0,
    );
    debugPrintSynchronously(
      'CAST_HYDRATE_MIXED_FAILURE stock=$_stock '
      'requests=${fixture.requests.length} '
      'card_sha=${_digest([_rows(warm), _rows(retried), _rows(repeated)])} '
      'request_sha=${fixture.requestDigest}',
    );
  });
}
