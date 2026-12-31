import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart' show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_MAL_BATCH_PROJECTION_STOCK');
const _maskStock = bool.fromEnvironment('AW_MAL_BATCH_MASK_STOCK');
const _prefix = 'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/';
final _mainIds = List.generate(10, (i) => i + 101);

class _Storage extends StorageService {
  @override
  bool isHighQualityPostersEnabled() => false;
}

Map<String, dynamic> _row(int id, int revision, {bool duplicate = false}) {
  final details = <String, dynamic>{'year': '2025', 'state': 'مستمر'};
  final fields = <String, dynamic>{
    'name': duplicate ? 'Later duplicate' : 'Title $id revision $revision',
    'poster_uri': 'https://fixture.invalid/$id.webp',
    'story': '<b>Story $id</b>',
    'type': 'مسلسل',
    'details': details,
    'rating': {'rate': 8.2},
    'tags': [id == 105 ? 'Ecchi' : 'Drama'],
    'related_anime_ids': [for (var i = 0; i < 8; i++) {'mal_id': 5000 + i, 'relation_type': 'SIDE_STORY'}],
  };
  if (id == 102) {
    fields['malId'] = id;
  } else if (id == 103) {
    fields['mal_id'] = 'MAL-$id';
  } else if (id == 106) {
    details['malId'] = '$id';
  } else {
    fields['mal_id'] = '$id';
  }
  return {'document': {'name': '$_prefix${duplicate ? 'duplicate' : 'show'}-$id', 'fields': FirestoreValueCodec.encodeFields(fields)}};
}

ResponseBody _wire(Object data, {int status = 200}) => ResponseBody.fromString(jsonEncode(data), status,
  headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});

class _Call {
  _Call(this.ids);
  final List<int> ids;
  final response = Completer<ResponseBody>();
  void succeed({int revision = 0}) {
    response.complete(_wire([
      for (final id in ids.reversed)
        if (id != 108) ...[
          _row(id, revision),
          if (id == 104) _row(id, revision, duplicate: true),
        ],
      {'readTime': '2026-01-01T00:00:00Z'},
    ]));
  }
  void deny({bool row = false}) {
    final error = {'error': {'code': 403, 'status': 'PERMISSION_DENIED'}};
    response.complete(_wire(row ? [error] : error, status: row ? 200 : 403));
  }
}

class _Fixture {
  _Fixture() {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(dio, SettingsRepository(_Storage()), isEcchiHidden: () => hideEcchi);
  }
  bool hideEcchi = false;
  final calls = <_Call>[];
  final _arrivals = <int, Completer<_Call>>{};
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  int get decodes => provider.debugMalIdBatchDocumentDecodes;

  Future<_Call> call(int i) => i < calls.length ? Future.value(calls[i]) : _arrivals.putIfAbsent(i, Completer<_Call>.new).future.timeout(const Duration(seconds: 5));

  Future<ResponseBody> _respond(RequestOptions request) {
    expect(request.method, 'POST');
    expect(request.uri.host, 'firestore.googleapis.com');
    expect(request.uri.path, endsWith('/documents:runQuery'));
    expect(request.uri.query, isEmpty);
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    final query = (request.data as Map<String, dynamic>)['structuredQuery'] as Map<String, dynamic>;
    final noMask = _stock || _maskStock;
    expect(query.keys, unorderedEquals([
      if (!noMask) 'select',
      'from', 'where',
    ]));
    if (!noMask) {
      expect(query['select'], {
        'fields': [
          for (final path in const [
            'objectID', 'anime_id', 'animeId', 'parent_anime_id', 'parentAnimeId',
            'series_id', 'seriesId', 'anime', 'series', 'doc_ref', 'docRef', 'id',
            'path', 'name', 'english_title', 'story', 'description', 'details',
            'rating', 'poster', 'poster_uri', 'cover_uri', 'poster_url_aniList',
            'posterUrlAniList', 'type', 'state', 'status', 'year', 'source',
            'duration', 'tags', 'dubbed', 'mal_id', 'malId', 'malID', 'aniList_id',
            'anilist_id', 'aniListId', 'anilistId', 'imdb_rate', 'imdbRate',
            'imdb_score', 'imdbScore', 'imdb_id', 'imdbId', 'imdbID',
          ])
            {'fieldPath': path},
        ],
      });
    }
    expect(query['from'], [{'collectionId': 'anime_list'}]);
    final filter = (query['where'] as Map<String, dynamic>)['fieldFilter'] as Map<String, dynamic>;
    expect(filter['field'], {'fieldPath': 'mal_id'});
    expect(filter['op'], 'IN');
    final entries = ((filter['value'] as Map<String, dynamic>)['arrayValue'] as Map<String, dynamic>)['values'] as List<dynamic>;
    final ids = entries.map((entry) => int.parse((entry as Map<String, dynamic>)['stringValue'] as String)).toList();
    expect(ids, hasLength(ids.toSet().length));
    expect(ids.length, inInclusiveRange(1, 10));
    final c = _Call(ids);
    final i = calls.length;
    calls.add(c);
    _arrivals.remove(i)?.complete(c);
    return c.response.future;
  }
}

List<Map<String, dynamic>> _json(Iterable<MultimediaItem> items) => items.map((item) => item.toJson()).toList();
List<int> _ids(Iterable<MultimediaItem> items) => items.map((item) => item.artworkLookupMalId!).toList();
List<int> _visible(Iterable<int> ids, {bool hideEcchi = true}) => ids.where((id) => id != 108 && (!hideEcchi || id != 105)).toSet().toList();

void main() {
  test('joined public MAL lookup decodes actual raw rows once while caller models remain independent', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final a = f.provider.getAnimesByMalIds(_mainIds);
    final first = await f.call(0);
    expect(first.ids, _mainIds);
    final reversed = _mainIds.reversed.toList();
    final rotated = [..._mainIds.skip(3), ..._mainIds.take(3), 101];
    final b = f.provider.getAnimesByMalIds(reversed);
    final c = f.provider.getAnimesByMalIds(rotated);
    final character = AnimeWitcherCharacterDocument(id: 'fixture', name: 'Character', likes: 0, animes: [
      for (final id in reversed) AnimeWitcherCharacterAnimeRef(malId: '$id', role: id.isEven ? 'Main' : 'Supporting'),
    ]);
    final work = f.provider.getCharacterAnimes(character);
    final distinctFuture = f.provider.getAnimesByMalIds([110, 111]);
    final distinct = await f.call(1);
    expect(distinct.ids, [110, 111]);
    distinct.succeed();
    expect(_ids(await distinctFuture), [110, 111]);
    expect(f.decodes, 3);
    final before = f.decodes;
    f.hideEcchi = true;
    first.succeed();
    final joined = await Future.wait([a, b, c]);
    final rank = joined[0];
    final backwards = joined[1];
    final shifted = joined[2];
    final shows = await work;
    expect(_ids(rank), _visible(_mainIds));
    expect(_ids(backwards), _visible(reversed));
    expect(_ids(shifted), _visible(rotated));
    expect(_ids(shows.map((show) => show.item)), _visible(reversed));
    expect(shows.map((show) => show.roleLabel), [for (final id in _visible(reversed)) id.isEven ? 'شخصية رئيسية' : 'شخصية ثانوية']);
    final byId = {for (final item in rank) item.artworkLookupMalId!: item.toJson()};
    expect(_json(backwards), [for (final id in _visible(reversed)) byId[id]!]);
    expect(_json(shifted), [for (final id in _visible(rotated)) byId[id]!]);
    expect(_json(shows.map((show) => show.item)), _json(backwards));
    expect(rank.map((item) => item.title), [for (final id in _visible(_mainIds)) 'Title $id revision 0']);
    expect(rank.map((item) => item.url), [for (final id in _visible(_mainIds)) 'https://animewitcher.com/watch/show-$id']);
    final workCount = f.decodes - before;
    expect(workCount, _stock ? 44 : 11);
    expect(f.calls, hasLength(2));
    final digest = sha256.convert(utf8.encode(jsonEncode(_json(rank))));
    debugPrintSynchronously('MAL_BATCH_PROJECTION stock=$_stock consumers=4 docs_per_response=10 rows=${rank.length} decode_calls=$workCount requests=${f.calls.length} json_sha=$digest');
    expect(identical(rank.first, backwards.last), isFalse);
    rank.first.syncData!['localOnly'] = 'caller-specific';
    rank.first.tags![0] = 'Caller edit';
    expect(backwards.last.syncData?['localOnly'], isNull);
    expect(backwards.last.tags, ['Drama']);
    expect(shows.last.item.syncData?['localOnly'], isNull);
    f.hideEcchi = false;
    final fresh = f.provider.getAnimesByMalIds(_mainIds);
    (await f.call(2)).succeed(revision: 1);
    final current = await fresh;
    expect(_ids(current), _visible(_mainIds, hideEcchi: false));
    expect(current.first.title, 'Title 101 revision 1');
    expect(current.first.syncData?['localOnly'], isNull);
    expect(current.first.tags, ['Drama']);
    expect(f.decodes - before - workCount, 11);
  });

  test('a failed sibling batch does not decode any successful raw rows; denial stays retryable', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final ids = [..._mainIds, 111];
    final failed = f.provider.getAnimesByMalIds(ids);
    final rejected = expectLater(failed, throwsStateError);
    final first = await f.call(0);
    final tail = await f.call(1);
    expect(first.ids, _mainIds);
    expect(tail.ids, [111]);
    first.succeed();
    await Future<void>.delayed(Duration.zero);
    expect(f.decodes, 0);
    tail.deny(row: true);
    await rejected;
    expect(f.decodes, 0);
    final retry = f.provider.getAnimesByMalIds(ids);
    (await f.call(2)).succeed();
    (await f.call(3)).succeed();
    expect(_ids(await retry), _visible(ids, hideEcchi: false));
    expect(f.decodes, 13);
    final denied = f.provider.getAnimesByMalIds([101]);
    final deniedCheck = expectLater(denied, throwsStateError);
    (await f.call(4)).deny();
    await deniedCheck;
    expect(f.decodes, 13);
    final fresh = f.provider.getAnimesByMalIds([101]);
    (await f.call(5)).succeed(revision: 1);
    expect((await fresh).single.title, 'Title 101 revision 1');
    expect(f.decodes, 15);
  });

  test('reset during pending batch detaches old completion and keeps the new exact set joinable', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final old = f.provider.getAnimesByMalIds([101]);
    final oldCall = await f.call(0);
    f.provider.prepareForNetworkRetry();
    final current = f.provider.getAnimesByMalIds([101]);
    final currentCall = await f.call(1);
    oldCall.succeed();
    expect((await old).single.title, 'Title 101 revision 0');
    final joined = f.provider.getAnimesByMalIds([101]);
    currentCall.succeed(revision: 1);
    final results = await Future.wait([current, joined]);
    expect(results.map((items) => items.single.title), ['Title 101 revision 1', 'Title 101 revision 1']);
    expect(_json(results.first), _json(results.last));
    expect(identical(results.first.single, results.last.single), isFalse);
    expect(f.calls, hasLength(2));
    expect(f.decodes, _stock ? 6 : 4);
  });
}
