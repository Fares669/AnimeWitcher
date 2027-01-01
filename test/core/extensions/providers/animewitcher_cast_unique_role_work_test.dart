import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_CAST_ROLE_DEDUP_STOCK');
const _prefix = 'projects/animewitcher-1c66d/databases/(default)/documents/';
const _time = '2026-12-31T20:00:00Z';
const _dualUrl = 'https://animewitcher.com/watch/dual';

typedef _Work = ({
  int hydrateSets,
  int hydrateEntries,
  int projectSets,
  int projectEntries,
});

// Paired CI temporarily attaches actual Set construction counters. No
// production debug hook is needed by the normal functional regression.
_Work? _counts(AnimeWitcherNativeProvider provider) => null;

String _id(int number) => 'c${number.toString().padLeft(4, '0')}';
int _number(String id) => int.parse(id.substring(1));
int _likes(String id) => switch (_number(id)) {
  0 || 1 || 4 => 9,
  2 => 4,
  3 => 3,
  5 => 1,
  6 => 0,
  final value => value,
};

String? _image(String id) =>
    _number(id).isEven ? 'https://fixture.invalid/characters/$id.jpg' : null;

List<Map<String, dynamic>> _rows(Iterable<Actor> actor) => [
  for (final item in actor) item.toJson(),
];

List<Map<String, dynamic>> _expected(
  Iterable<String> ids,
  String role,
  Set<String> missing,
) {
  final sorted = ids.toSet().where((id) => !missing.contains(id)).toList()
    ..sort((a, b) {
      final order = _likes(b).compareTo(_likes(a));
      return order == 0 ? a.compareTo(b) : order;
    });
  return [
    for (final id in sorted)
      {
        'name': 'Character $id',
        'image': _image(id),
        'role': role,
        'voiceActor': null,
        'id': id,
        'likes': _likes(id),
      },
  ];
}

String _digest(Object input) =>
    sha256.convert(utf8.encode(jsonEncode(input))).toString();

class _Fixture {
  _Fixture() {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(
      dio, SettingsRepository(StorageService()),
    );
  }

  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;

  final groups = <String, Map<String, List<String>>>{
    'dual': {
      'Main': ['c0000', 'c0001', 'c0001', 'c0002', 'c0003'],
      'Supporting': ['c0001', 'c0001', 'c0004', 'c0005', 'c0006'],
    },
    'large': {
      'Main': [
        for (var i = 100; i < 340; i++) ...[_id(i), if (i == 100) _id(i)],
      ],
    },
  };
  final missing = <String>{'c0003', 'c0006'};

  List<RequestOptions> get requests => adapter.requests;
  List<RequestOptions> get references => [
    for (final request in requests)
      if (request.uri.path.endsWith(':runQuery')) request,
  ];
  List<RequestOptions> get batches => [
    for (final request in requests)
      if (request.uri.path.endsWith(':batchGet')) request,
  ];
  String get requestSha => _digest([
    for (final request in requests)
      {
        'method': request.method,
        'uri': request.uri.toString(),
        'accept': request.headers['Accept'],
        'authorization': request.headers['Authorization'],
        'body': request.data,
      },
  ]);

  List<Map<String, dynamic>> expected(String anime, String role) => _expected(
    groups[anime]![role]!,
    role == 'Main' ? 'شخصية رئيسية' : 'شخصية ثانوية',
    missing,
  );
  List<Map<String, dynamic>> get dualExpected => [
    ...expected('dual', 'Main'),
    ...expected('dual', 'Supporting'),
  ];

  Map<String, dynamic> _document(String id) => {
    'name': '${_prefix}characters_list/$id',
    'fields': {
      'likes': {'integerValue': '${_likes(id)}'},
      'data': {
        'mapValue': {
          'fields': {
            'name': {'stringValue': 'Character $id'},
            if (_image(id) case final image?)
              'images': {
                'mapValue': {
                  'fields': {
                    'jpg': {
                      'mapValue': {'fields': {'image_url': {'stringValue': image}}},
                    },
                  },
                },
              },
          },
        },
      },
    },
  };

  ResponseBody _respond(RequestOptions request) {
    expect(request.method, 'POST');
    expect(request.uri.host, 'firestore.googleapis.com');
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    expect(request.responseType, ResponseType.plain);
    final body = request.data as Map<String, dynamic>;
    if (request.uri.path.endsWith(':runQuery')) {
      final anime = request.uri.pathSegments.last.split(':').first;
      final query = body['structuredQuery'] as Map<String, dynamic>;
      final role = query['where']['fieldFilter']['value']['stringValue'] as String;
      final limit = query['limit'] as int?;
      expect(limit, anyOf(isNull, 11, 24));
      expect(body, {
        'structuredQuery': {
          'from': [{'collectionId': 'characters'}],
          'select': {'fields': [{'fieldPath': 'role'}]},
          'where': {
            'fieldFilter': {
              'field': {'fieldPath': 'role'},
              'op': 'EQUAL',
              'value': {'stringValue': role},
            },
          },
          'orderBy': [
            {'field': {'fieldPath': '__name__'}, 'direction': 'ASCENDING'},
          ],
          if (limit != null) 'limit': limit,
        },
      });
      final ids = groups[anime]![role]!;
      if (anime == 'large') {
        expect(role, 'Main');
        expect(limit, isNull);
      }
      return firestoreNdjson([
        for (final id in limit == null ? ids : ids.take(limit))
          {
            'document': {
              'name': '${_prefix}anime_list/$anime/characters/$id',
              'fields': {'role': {'stringValue': role}},
            },
          },
        {'readTime': _time},
      ]);
    }
    expect(request.uri.path, endsWith(':batchGet'));
    final names = (body['documents'] as List<dynamic>).cast<String>();
    expect(names, isNotEmpty);
    expect(names.length, lessThanOrEqualTo(24));
    expect(names.toSet(), hasLength(names.length));
    expect(body, {
      'documents': names,
      'mask': {
        'fieldPaths': [
          'data.name', 'data.images', 'name', 'images', 'image', 'likes',
        ],
      },
    });
    return firestoreNdjson([
      for (final name in names.reversed)
        if (missing.contains(name.split('/').last))
          {'missing': name}
        else
          {'found': _document(name.split('/').last)},
    ]);
  }
}

void _assertWork(
  _Fixture f,
  String phase,
  _Work? before, {
  required int hydrateSets,
  required int hydrateEntries,
  required int projectSets,
  required int projectEntries,
  int candidateHydrateSets = 0,
  int candidateHydrateEntries = 0,
}) {
  final after = _counts(f.provider);
  if (before == null || after == null) return;
  final hs = after.hydrateSets - before.hydrateSets;
  final he = after.hydrateEntries - before.hydrateEntries;
  final ps = after.projectSets - before.projectSets;
  final pe = after.projectEntries - before.projectEntries;
  expect(hs, _stock ? hydrateSets : candidateHydrateSets, reason: phase);
  expect(he, _stock ? hydrateEntries : candidateHydrateEntries, reason: phase);
  expect(ps, _stock ? projectSets : 0, reason: phase);
  expect(pe, _stock ? projectEntries : 0, reason: phase);
  debugPrintSynchronously(
    'CAST_ROLE_DEDUP_COUNT stock=$_stock phase=$phase '
    'hydrate_sets=$hs hydrate_entries=$he project_sets=$ps project_entries=$pe',
  );
}

void main() {
  test('shared-role duplicate references retain both actors, one summary and cache ownership', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final snapshots = <Object?>[];

    // Both role lists have one duplicate row and one explicitly missing
    // summary; c0001 belongs to both roles. Main/Supporting tie sort remains.
    var before = _counts(f.provider);
    final first = await f.provider.getCast(_dualUrl);
    expect(_rows(first), f.dualExpected);
    expect(first.map((actor) => actor.id), [
      'c0000', 'c0001', 'c0002', 'c0001', 'c0004', 'c0005',
    ]);
    expect(first[1].role, 'شخصية رئيسية');
    expect(first[3].role, 'شخصية ثانوية');
    expect(identical(first[1], first[3]), isFalse);
    expect(() => first.add(first.first), throwsUnsupportedError);
    expect(f.requests, hasLength(3));
    expect(f.references, hasLength(2));
    expect(f.batches, hasLength(1));
    expect(f.batches.single.data['documents'], [
      for (var i = 0; i < 7; i++) '${_prefix}characters_list/${_id(i)}',
    ]);
    snapshots.add(_rows(first));
    _assertWork(f, 'dual_cold', before,
        hydrateSets: 1, hydrateEntries: 7, projectSets: 2, projectEntries: 8,
        candidateHydrateSets: 1, candidateHydrateEntries: 7);

    before = _counts(f.provider);
    final warm = await f.provider.getCast(_dualUrl);
    expect(_rows(warm), _rows(first));
    expect(identical(warm.first, first.first), isFalse);
    expect(f.requests, hasLength(3));
    snapshots.add(_rows(warm));
    _assertWork(f, 'dual_warm', before,
        hydrateSets: 1, hydrateEntries: 7, projectSets: 2, projectEntries: 8,
        candidateHydrateSets: 1, candidateHydrateEntries: 7);

    before = _counts(f.provider);
    final bothPreview = f.provider.cachedAnimeCharacterPreview('dual');
    final mainPreview = f.provider.cachedAnimeCharacterPreview('dual', role: 'Main');
    final supportPreview = f.provider.cachedAnimeCharacterPreview('dual', role: 'Supporting');
    final emptyPreview = f.provider.cachedAnimeCharacterPreview('never-loaded');
    expect(_rows(bothPreview), f.dualExpected);
    expect(_rows(mainPreview), f.expected('dual', 'Main'));
    expect(_rows(supportPreview), f.expected('dual', 'Supporting'));
    expect(emptyPreview, isEmpty);
    expect(f.requests, hasLength(3));
    snapshots.addAll([_rows(bothPreview), _rows(mainPreview), _rows(supportPreview), _rows(emptyPreview)]);
    _assertWork(f, 'cached_previews', before,
        hydrateSets: 0, hydrateEntries: 0, projectSets: 4, projectEntries: 16);

    before = _counts(f.provider);
    final bounded = await f.provider.getAnimeCharacters('dual', role: 'Main', limit: 11);
    expect(_rows(bounded), f.expected('dual', 'Main'));
    expect(f.requests, hasLength(3));
    snapshots.add(_rows(bounded));
    _assertWork(f, 'single_bounded', before,
        hydrateSets: 1, hydrateEntries: 4, projectSets: 1, projectEntries: 4);

    // Full-list legacy request has a different ref key, but shares the
    // same authoritative positive and explicit missing summary entries.
    before = _counts(f.provider);
    final fullSupporting = await f.provider.getAnimeCharactersByRole('dual', 'Supporting');
    expect(_rows(fullSupporting), f.expected('dual', 'Supporting'));
    expect(f.requests, hasLength(4));
    expect(f.batches, hasLength(1));
    snapshots.add(_rows(fullSupporting));
    _assertWork(f, 'single_full', before,
        hydrateSets: 1, hydrateEntries: 4, projectSets: 1, projectEntries: 4);

    before = _counts(f.provider);
    final page = await f.provider.getAnimeCharacterPage('dual');
    expect(_rows(page.items), f.dualExpected);
    expect(page.hasMore, isFalse);
    expect(page.cursor, isNull);
    expect(f.requests, hasLength(6));
    expect(f.batches, hasLength(1));
    snapshots.add(_rows(page.items));
    _assertWork(f, 'dual_page', before,
        hydrateSets: 1, hydrateEntries: 7, projectSets: 2, projectEntries: 8,
        candidateHydrateSets: 1, candidateHydrateEntries: 7);

    f.missing.clear();
    before = _counts(f.provider);
    final forced = await f.provider.getAnimeCharacterPage('dual', forceRefresh: true);
    expect(_rows(forced.items), f.dualExpected);
    expect(forced.items, hasLength(8));
    expect(forced.hasMore, isFalse);
    expect(f.requests, hasLength(9));
    expect(f.batches, hasLength(2));
    expect(f.batches.last.data['documents'], [
      for (var i = 0; i < 7; i++) '${_prefix}characters_list/${_id(i)}',
    ]);
    snapshots.add(_rows(forced.items));
    _assertWork(f, 'dual_forced', before,
        hydrateSets: 1, hydrateEntries: 7, projectSets: 2, projectEntries: 8,
        candidateHydrateSets: 1, candidateHydrateEntries: 7);

    before = _counts(f.provider);
    final reread = await f.provider.getCast(_dualUrl);
    final preview = f.provider.cachedAnimeCharacterPreview('dual');
    expect(_rows(reread), _rows(forced.items));
    expect(_rows(preview), _rows(forced.items));
    expect(f.requests, hasLength(9));
    expect(f.references, hasLength(7));
    expect(f.batches, hasLength(2));
    snapshots.addAll([_rows(reread), _rows(preview)]);
    _assertWork(f, 'refreshed_strip_preview', before,
        hydrateSets: 1, hydrateEntries: 7, projectSets: 4, projectEntries: 16,
        candidateHydrateSets: 1, candidateHydrateEntries: 7);

    debugPrintSynchronously('CAST_ROLE_DEDUP_DUAL stock=$_stock '
        'requests=${f.requests.length} card_sha=${_digest(snapshots)} '
        'request_sha=${f.requestSha}');
  });

  test('240-row full legacy role keeps one unique reference sequence and bounded reads', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    var before = _counts(f.provider);
    final first = await f.provider.getAnimeCharactersByRole('large', 'Main');
    expect(_rows(first), f.expected('large', 'Main'));
    expect(first, hasLength(240));
    expect(first.first.id, 'c0339');
    expect(first.last.id, 'c0100');
    expect(f.references, hasLength(1));
    expect(f.batches, hasLength(10));
    expect(f.requests, hasLength(11));
    expect(
      f.batches.expand((request) => (request.data['documents'] as List).cast<String>()),
      [for (var i = 100; i < 340; i++) '${_prefix}characters_list/${_id(i)}'],
    );
    _assertWork(f, 'large_cold', before,
        hydrateSets: 1, hydrateEntries: 240, projectSets: 1, projectEntries: 240);

    before = _counts(f.provider);
    final warm = await f.provider.getAnimeCharactersByRole('large', 'Main');
    expect(_rows(warm), _rows(first));
    expect(identical(warm.first, first.first), isFalse);
    expect(f.requests, hasLength(11));
    _assertWork(f, 'large_warm', before,
        hydrateSets: 1, hydrateEntries: 240, projectSets: 1, projectEntries: 240);

    debugPrintSynchronously('CAST_ROLE_DEDUP_LARGE stock=$_stock '
        'requests=${f.requests.length} card_sha=${_digest([_rows(first), _rows(warm)])} '
        'request_sha=${f.requestSha}');
  });
}
