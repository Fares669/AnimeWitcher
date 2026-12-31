import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart'
    show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_MAL_BATCH_MASK_STOCK');
const _prefix =
    'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/';
const _mask = <String>[
  'objectID', 'anime_id', 'animeId', 'parent_anime_id', 'parentAnimeId',
  'series_id', 'seriesId', 'anime', 'series', 'doc_ref', 'docRef', 'id', 'path',
  'name', 'english_title', 'story', 'description', 'details', 'rating',
  'poster', 'poster_uri', 'cover_uri', 'poster_url_aniList', 'posterUrlAniList',
  'type', 'state', 'status', 'year', 'source', 'duration', 'tags', 'dubbed',
  'mal_id', 'malId', 'malID', 'aniList_id', 'anilist_id', 'aniListId', 'anilistId',
  'imdb_rate', 'imdbRate', 'imdb_score', 'imdbScore',
  'imdb_id', 'imdbId', 'imdbID',
];
const _mainIds = [101, 102, 103, 104, 105, 106, 107, 108, 109, 110];
const _visible = [101, 102, 103, 104, 106, 107, 109, 110];
final _unusedText = List<String>.filled(320, 'x').join();

class _Storage extends MemoryStorageService {
  @override
  bool isHighQualityPostersEnabled() => false;
}

class _CountedRow extends MapView<String, dynamic> {
  _CountedRow(Map<String, dynamic> backing) : super(backing);
  int normalizations = 0;

  @override
  Map<K2, V2> map<K2, V2>(MapEntry<K2, V2> Function(String, dynamic) convert) {
    normalizations++;
    return super.map(convert);
  }
}

class _DocumentKey {
  @override
  String toString() => 'document';
}

Map<String, dynamic> _fields(int id, int revision, {bool duplicate = false}) {
  final details = <String, dynamic>{
    'state': 'مستمر',
    'year': '2026',
    'season': 'شتاء',
    'eps_num': '24',
    'source': 'مانجا',
    'duration': '23',
    'age': '+17',
    'mal_mean': 8.4,
    'english_title': 'English $id',
    'studio': ['Full detail studio'],
    'mal_rank': 12,
  };
  final fields = <String, dynamic>{
    'name': duplicate ? 'Later duplicate $id' : 'Title $id revision $revision',
    'story': '<p>Story $id &amp; detail</p>',
    'type': 'مسلسل',
    'details': details,
    'poster_uri': 'https://fixture.invalid/$id.webp',
    'poster': {'large': 'https://fixture.invalid/large-$id.webp'},
    'cover_uri': 'https://fixture.invalid/banner-$id.webp',
    'rating': {'rate': 8.2, 'count': 555},
    'tags': id == 105 ? ['Ecchi'] : ['Drama', 'أكشن'],
    'dubbed': id == 101,
    'mal_id': '$id',
    'aniList_id': 2000 + id,
    'imdb_id': 'tt123$id',
    'imdb_rate': 7.8,
    'views': 12345,
    'statictes': {'fav_count': 400},
    'reviews_closed': true,
    'franchise_id': 'unused-franchise-$id',
    'related_anime_ids': [
      for (var j = 0; j < 12; j++)
        {'mal_id': 5000 + j, 'relation_type': 'SIDE_STORY'},
    ],
    // Synthetic unused full-detail document payload, not actual media.
    'episodes': [
      for (var j = 0; j < 40; j++)
        {'id': j + 1, 'label': 'Unused $j', 'metadata': _unusedText},
    ],
    'other_names': ['Unused legacy text', _unusedText],
  };
  if (id == 102) {
    // Whole legacy containers must survive projection, not a nested-field
    // mask which would discard these serialized maps.
    fields['details'] = jsonEncode(details);
    fields['rating'] = jsonEncode({'rate': 8.2});
    fields['poster'] = jsonEncode({
      'medium': 'https://fixture.invalid/legacy-medium.webp',
      'large': 'https://fixture.invalid/legacy-large.webp',
    });
    fields.remove('poster_uri');
    fields['description'] = fields.remove('story');
    fields.remove('mal_id');
    fields['malId'] = id;
    fields.remove('aniList_id');
    fields['aniListId'] = 2000 + id;
    fields['imdbId'] = fields.remove('imdb_id');
    fields['imdbScore'] = fields.remove('imdb_rate');
  }
  if (id == 103) {
    fields['mal_id'] = 'MAL-$id';
    fields['anime_id'] = '';
    fields['animeId'] = 'legacy-route-$id';
    fields['posterUrlAniList'] = 'https://fixture.invalid/legacy-anilist-$id.webp';
  }
  if (id == 106) {
    fields.remove('mal_id');
    details['malId'] = '$id';
  }
  if (id == 107) {
    fields['details'] = 'malformed legacy map';
    fields['rating'] = false;
    fields['poster'] = 12;
  }
  if (id == 109) {
    fields['anime_id'] = '';
    fields['animeId'] = '';
    fields['anime'] = {'id': 'nested-$id', 'legacy': 'retained'};
  }
  if (id == 110) {
    details.remove('mal_mean');
  }
  return fields;
}

Map<String, dynamic> _document(
  int id,
  Map<String, dynamic> fields, {
  bool duplicate = false,
}) => {
  'name': '$_prefix${duplicate ? 'duplicate' : 'show'}-$id',
  'fields': FirestoreValueCodec.encodeFields(fields),
};

ResponseBody _wire(String body, {int status = 200}) => ResponseBody.fromString(
  body,
  status,
  headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
);

class _Fixture {
  _Fixture({required this.applyProjection}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    dio.interceptors.add(InterceptorsWrapper(
      onResponse: (response, handler) {
        if (response.requestOptions.uri.path.endsWith(':runQuery') &&
            response.statusCode == 200 &&
            response.data is List) {
          final rows = response.data as List<dynamic>;
          if (rows.isNotEmpty && rows.first is Map<String, dynamic>) {
            final first = rows.first as Map<String, dynamic>;
            if (first['document'] is Map) {
              final counted = _CountedRow(first);
              countedRows.add(counted);
              rows[0] = counted;
              // Exercise legacy non-string raw envelope key normalization
              // separately from the real response projection. The last
              // stringified document key must still supply the same row.
              if (rows.length > 2 && rows[1] is Map<String, dynamic>) {
                final second = rows[1] as Map<String, dynamic>;
                if (second['document'] is Map) {
                  rows[1] = <Object?, Object?>{
                    ...second,
                    'document': {'name': 'discarded alias', 'fields': {}},
                    _DocumentKey(): second['document'],
                  };
                }
              }
            }
          }
        }
        handler.next(response);
      },
    ));
    provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(_Storage()),
      algoliaSearchApiKey: '',
      isEcchiHidden: () => hideEcchi,
    );
  }

  final bool applyProjection;
  bool hideEcchi = false;
  bool rejectNext = false;
  bool rejectErrorRow = false;
  int revision = 0;
  int detailReads = 0;
  int responseBytes = 0;
  int fullResponseBytes = 0;
  int maskOverheadBytes = 0;
  final queries = <Map<String, dynamic>>[];
  final strippedTrace = <Map<String, dynamic>>[];
  final countedRows = <_CountedRow>[];
  final arrived = Completer<void>();
  final release = Completer<void>();
  bool holdNext = false;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;

  Future<ResponseBody> _respond(RequestOptions request) async {
    expect(request.uri.host, 'firestore.googleapis.com');
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    expect(request.uri.query, isEmpty);
    final path = request.uri.path;
    if (path.endsWith('/Settings/constants')) {
      expect(request.method, 'GET');
      return _wire(jsonEncode({
        'fields': FirestoreValueCodec.encodeFields({
          'search_settings': {'is_search_active': false},
        }),
      }));
    }
    if (path.endsWith('/anime_list/show-101')) {
      expect(request.method, 'GET');
      detailReads++;
      return _wire(jsonEncode(_document(101, {
        ..._fields(101, revision),
        'name': 'Fresh authoritative $detailReads',
      })));
    }

    expect(request.method, 'POST');
    expect(path, endsWith('/documents:runQuery'));
    final body = request.data as Map<String, dynamic>;
    final query = body['structuredQuery'] as Map<String, dynamic>;
    queries.add(query);
    expect(query.keys, unorderedEquals([
      if (!_stock) 'select', 'from', 'where',
    ]));
    expect(query['from'], [{'collectionId': 'anime_list'}]);
    final filter = (query['where'] as Map<String, dynamic>)['fieldFilter']
        as Map<String, dynamic>;
    expect(filter['field'], {'fieldPath': 'mal_id'});
    expect(filter['op'], 'IN');
    final idValues = ((filter['value'] as Map<String, dynamic>)['arrayValue']
        as Map<String, dynamic>)['values'] as List<dynamic>;
    final ids = idValues.map((entry) =>
        int.parse((entry as Map<String, dynamic>)['stringValue'] as String)).toList();
    expect(ids, hasLength(ids.toSet().length));
    expect(ids.length, inInclusiveRange(1, 10));

    final projection = query['select'] as Map<String, dynamic>?;
    final paths = ((projection?['fields'] as List<dynamic>?) ?? const <dynamic>[])
        .map((entry) => (entry as Map<String, dynamic>)['fieldPath'] as String)
        .toList();
    expect(paths, _stock ? isEmpty : _mask);
    expect(paths.toSet().length, paths.length);
    final stripped = <String, dynamic>{...query}..remove('select');
    final strippedBody = <String, dynamic>{'structuredQuery': stripped};
    strippedTrace.add({
      'method': request.method,
      'url': request.uri.toString(),
      'accept': request.headers['Accept'],
      'auth': request.headers['Authorization'],
      'body': strippedBody,
    });

    if (rejectNext) {
      rejectNext = false;
      return _wire(jsonEncode({
        'error': {'code': 403, 'status': 'PERMISSION_DENIED'},
      }), status: 403);
    }
    if (rejectErrorRow) {
      rejectErrorRow = false;
      return _wire(jsonEncode([
        {'error': {'code': 403, 'status': 'PERMISSION_DENIED'}},
      ]));
    }

    List<Object?> rows({required bool project}) {
      Map<String, dynamic> fieldsFor(int id, {bool duplicate = false}) {
        final fields = _fields(id, revision, duplicate: duplicate);
        if (!project || paths.isEmpty) return fields;
        // These are whole top-level field paths; nested containers must
        // survive exactly as provided (including serialized legacy strings).
        return {
          for (final entry in fields.entries)
            if (paths.contains(entry.key)) entry.key: entry.value,
        };
      }

      return [
        for (final id in ids.reversed)
          if (id != 108) ...[
            {'document': _document(id, fieldsFor(id))},
            if (id == 104)
              {
                'document': _document(id, fieldsFor(id, duplicate: true),
                    duplicate: true),
              },
          ],
        // Metadata/readTime and an unusable row cannot resolve any MAL ID.
        {
          'document': {
            'name': '',
            'fields': project && paths.isNotEmpty
                ? <String, dynamic>{}
                : FirestoreValueCodec.encodeFields({'unused': 'ignored'}),
          },
        },
        {'readTime': '2026-01-01T00:00:00Z'},
      ];
    }

    if (holdNext) {
      holdNext = false;
      arrived.complete();
      await release.future;
    }
    final full = jsonEncode(rows(project: false));
    final actual = applyProjection && paths.isNotEmpty
        ? jsonEncode(rows(project: true))
        : full;
    fullResponseBytes += utf8.encode(full).length;
    responseBytes += utf8.encode(actual).length;
    maskOverheadBytes += utf8.encode(jsonEncode(body)).length -
        utf8.encode(jsonEncode(strippedBody)).length;
    return _wire(actual);
  }
}

String _sha(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

List<Map<String, dynamic>> _json(Iterable<MultimediaItem> rows) =>
    rows.map((row) => row.toJson()).toList();
List<int?> _ids(Iterable<MultimediaItem> rows) =>
    rows.map((row) => row.artworkLookupMalId).toList();
List<Object?> _seeds(_Fixture f, Iterable<MultimediaItem> rows) => [
  for (final row in rows) f.provider.cachedDetailsSeed(row)?.toJson(),
];

AnimeWitcherCharacterDocument _character() => AnimeWitcherCharacterDocument(
  id: 'character-fixture',
  name: 'Character',
  likes: 0,
  animes: [
    for (final id in _mainIds.reversed)
      AnimeWitcherCharacterAnimeRef(
        malId: '$id',
        role: id.isEven ? 'Main' : 'Supporting',
      ),
    const AnimeWitcherCharacterAnimeRef(malId: '101', role: 'Main'),
  ],
);

Future<({
  List<MultimediaItem> rank,
  List<AnimeWitcherCharacterShow> character,
  List<Object?> seeds,
})> _loadJoined(_Fixture f) async {
  f.holdNext = true;
  final rankFuture = f.provider.getAnimesByMalIds(_mainIds);
  await f.arrived.future.timeout(const Duration(seconds: 5));
  final characterFuture = f.provider.getCharacterAnimes(_character());
  await Future<void>.delayed(Duration.zero);
  expect(f.queries, hasLength(1));
  f.hideEcchi = true;
  f.release.complete();

  final rank = await rankFuture;
  final character = await characterFuture;
  expect(_ids(rank), _visible);
  expect(_ids(character.map((row) => row.item)), _visible.reversed.toList());
  expect(character.map((row) => row.roleLabel), [
    for (final id in _visible.reversed)
      id.isEven ? 'شخصية رئيسية' : 'شخصية ثانوية',
  ]);
  expect(rank.map((row) => row.title), [
    for (final id in _visible) 'Title $id revision 0',
  ]);
  expect(rank.map((row) => row.url), [
    'https://animewitcher.com/watch/show-101',
    'https://animewitcher.com/watch/show-102',
    'https://animewitcher.com/watch/legacy-route-103',
    'https://animewitcher.com/watch/show-104',
    'https://animewitcher.com/watch/show-106',
    'https://animewitcher.com/watch/show-107',
    'https://animewitcher.com/watch/nested-109',
    'https://animewitcher.com/watch/show-110',
  ]);
  expect(rank[1].posterUrl, 'https://fixture.invalid/legacy-medium.webp');
  expect(rank[1].fullPosterUrl, 'https://fixture.invalid/legacy-large.webp');
  expect(rank[1].syncData?['anilistId'], '2102');
  final seeds = _seeds(f, rank);
  final seedById = {
    for (final row in rank) row.artworkLookupMalId: f.provider.cachedDetailsSeed(row),
  };
  for (final id in _visible) {
    final seed = seedById[id];
    if (id == 107) {
      expect(seed, isNull);
      continue;
    }
    expect(seed, isNotNull, reason: 'Complete real card $id retains its seed');
    expect(seed?.description, 'Story $id & detail');
    expect(seed?.contentRating, '+17');
    expect(seed?.syncData?['awState'], 'مستمر');
    expect(seed?.syncData?['awEpisodes'], '24');
    expect(seed?.syncData?['awScore'], '8.2');
    expect(seed?.syncData?['awStudio'], isNull);
    expect(seed?.syncData?['awViews'], isNull);
    expect(seed?.nativeCatalogueIds, isNull);
  }
  expect(seedById[110]?.syncData?['awImdbId'], 'tt123110');
  expect(seedById[110]?.syncData?['awImdbScore'], '7.8');
  expect(seedById[110]?.score, 8.2);
  expect(f.queries, hasLength(1));
  expect(f.adapter.requests, hasLength(1));
  expect(f.countedRows.single.normalizations, 2);
  // One shared raw IN response is decoded once, but callers own the mutable
  // display models separately (including role, sync map, and tags).
  expect(identical(rank.first, character.last.item), isFalse);
  expect(_json(character.map((row) => row.item)), _json(rank.reversed));
  return (rank: rank, character: character, seeds: seeds);
}

void main() {
  test('actual MAL IN projection preserves joined ranking/character cards and complete seeds',
      () async {
    final full = _Fixture(applyProjection: false);
    final selected = _Fixture(applyProjection: true);
    addTearDown(full.dio.close);
    addTearDown(selected.dio.close);

    final baseline = await _loadJoined(full);
    final candidate = await _loadJoined(selected);
    expect(_json(candidate.rank), _json(baseline.rank));
    expect(_json(candidate.character.map((row) => row.item)),
        _json(baseline.character.map((row) => row.item)));
    expect(candidate.character.map((row) => row.roleLabel),
        baseline.character.map((row) => row.roleLabel));
    expect(candidate.seeds, baseline.seeds);
    expect(selected.strippedTrace, full.strippedTrace);
    expect(selected.fullResponseBytes, full.responseBytes);
    final selectedBytes = selected.responseBytes;
    final fullBytes = full.responseBytes;
    final extra = selected.maskOverheadBytes;
    if (_stock) {
      expect(selectedBytes, fullBytes);
      expect(extra, 0);
    } else {
      expect(selectedBytes + extra, lessThan(fullBytes));
      expect(extra, greaterThan(0));
    }
    final cardHash = _sha(_json(candidate.rank));
    final seedHash = _sha(candidate.seeds);
    final characterHash = _sha([
      for (final row in candidate.character)
        {'item': row.item.toJson(), 'role': row.roleLabel},
    ]);
    final requestHash = _sha(selected.strippedTrace);
    debugPrintSynchronously(
      'MAL_IN_WIRE_PROJECTION stock=$_stock rows=${candidate.rank.length} '
      'requests=${selected.adapter.requests.length} full_bytes=$fullBytes '
      'response_bytes=$selectedBytes mask_overhead=$extra '
      'card_sha=$cardHash seed_sha=$seedHash character_sha=$characterHash '
      'request_sha=$requestHash',
    );

    candidate.rank.first.syncData!['localOnly'] = 'Caller mutation';
    candidate.rank.first.tags![0] = 'Changed by caller';
    expect(candidate.character.last.item.syncData?['localOnly'], isNull);
    expect(candidate.character.last.item.tags, ['Drama', 'أكشن']);
    // The complete canonical GET is still independent of the masked card
    // seed/cache. All omitted runtime fields remain available when requested.
    final detail = await selected.provider.getDetails(candidate.rank.first.url);
    expect(detail.title, 'Fresh authoritative 1');
    expect(detail.syncData?['awViews'], '12345');
    expect(detail.syncData?['awFavorites'], '400');
    expect(detail.syncData?['awStudio'], 'Full detail studio');
    expect(detail.nativeCatalogueIds?.malId, 101);
    expect(selected.detailReads, 1);
    expect(selected.adapter.requests, hasLength(3));
    expect(selected.queries, hasLength(1));
    final fullDetail = await full.provider.getDetails(baseline.rank.first.url);
    expect(detail.toJson(), fullDetail.toJson());
    expect(detail.nativeCatalogueIds, fullDetail.nativeCatalogueIds);
    debugPrintSynchronously(
      'MAL_IN_FULL_DETAIL stock=$_stock reads=${selected.detailReads} '
      'detail_sha=${_sha(detail.toJson())}',
    );
  });

  test('masked IN denial/error rows stay retryable, live filter and fresh revision unchanged',
      () async {
    final f = _Fixture(applyProjection: true);
    addTearDown(f.dio.close);
    final p = f.provider;
    f.rejectNext = true;
    await expectLater(p.getAnimesByMalIds([101]), throwsStateError);
    expect(p.debugMalIdBatchDocumentDecodes, 0);
    f.rejectErrorRow = true;
    await expectLater(p.getAnimesByMalIds([101]), throwsStateError);
    expect(p.debugMalIdBatchDocumentDecodes, 0);
    f.revision = 1;
    final first = await p.getAnimesByMalIds(_mainIds);
    expect(_ids(first), _mainIds.where((id) => id != 108).toList());
    expect(first.first.title, 'Title 101 revision 1');
    f.hideEcchi = true;
    f.revision = 2;
    final retry = await p.getAnimesByMalIds(_mainIds);
    expect(_ids(retry), _visible);
    expect(retry.first.title, 'Title 101 revision 2');
    expect(first.first.title, 'Title 101 revision 1');
    expect(identical(first.first, retry.first), isFalse);
    expect(f.countedRows.map((row) => row.normalizations), [2, 2]);
    expect(f.queries, hasLength(4));
    expect(f.adapter.requests, hasLength(4));
    final seeds = _seeds(f, retry);
    debugPrintSynchronously(
      'MAL_IN_RETRY stock=$_stock requests=${f.queries.length} '
      'card_sha=${_sha([_json(first), _json(retry)])} seed_sha=${_sha(seeds)} '
      'request_sha=${_sha(f.strippedTrace)}',
    );
  });
}
