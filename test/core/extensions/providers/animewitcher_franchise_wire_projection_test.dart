import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart' show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/utils/franchise_works.dart' show franchiseStartDateKey;
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_NATIVE_FRANCHISE_SELECT_STOCK');
const _group = ' exact franchise % group ';
const _otherGroup = 'other franchise';
const _anchor = 'https://animewitcher.com/watch/anchor';
const _same = 'https://animewitcher.com/watch/same-franchise';
const _other = 'https://animewitcher.com/watch/other-franchise';
const _prefix = 'projects/fixture/databases/(default)/documents/anime_list/';
const _mask = [
  'objectID', 'anime_id', 'animeId', 'parent_anime_id', 'parentAnimeId',
  'series_id', 'seriesId', 'anime', 'series', 'doc_ref', 'docRef', 'id', 'path',
  'name', 'english_title', 'story', 'description', 'details', 'rating',
  'poster', 'poster_uri', 'cover_uri', 'poster_url_aniList', 'posterUrlAniList',
  'type', 'state', 'status', 'year', 'source', 'duration', 'tags', 'dubbed',
  'mal_id', 'malId', 'malID', 'aniList_id', 'anilist_id', 'aniListId', 'anilistId',
  'imdb_rate', 'imdbRate', 'imdb_score', 'imdbScore',
  'imdb_id', 'imdbId', 'imdbID', 'franchise_id',
];

String _id(int i) => 'member-' + '$i'.padLeft(2, '0');
String _date(int i) => '${2020 + i ~/ 12}-${'${i % 12 + 1}'.padLeft(2, '0')}-01';

Map<String, dynamic> _fields(int i) {
  final details = <String, dynamic>{
    'start_date': _date(i),
    'state': 'مستمر', 'year': '2026', 'season': 'شتاء 2026',
    'eps_num': '12', 'source': 'Manga', 'duration': '24', 'age': 'PG-13',
    'mal_mean': 8.4, 'english_title': 'English $i',
  };
  final fields = <String, dynamic>{
    'anime_id': 'incorrect-old-$i', 'animeId': 'legacy-alias-$i',
    'franchise_id': _group,
    'name': 'Work $i', 'story': '<b>Summary $i</b>', 'type': 'مسلسل',
    'details': details, 'rating': {'rate': 8.2, 'count': 5},
    'poster_uri': 'https://fixture.invalid/$i.webp',
    'poster': {'large': 'https://fixture.invalid/large-$i.webp'},
    'cover_uri': 'https://fixture.invalid/banner-$i.webp',
    'tags': i == 10 ? ['Ecchi'] : i == 11 ? ['أكشن / إيتشي'] : ['أكشن'],
    'dubbed': i == 0, 'mal_id': 1000 + i, 'aniList_id': 2000 + i,
    'imdb_id': 'tt12345$i', 'imdb_rate': 7.8,
    'related_anime_ids': [
      for (var j = 0; j < 30; j++) {'mal_id': 3000 + j, 'relation_type': 'SIDE_STORY'},
    ],
    'reviews_closed': true, 'views': 10000,
    'statictes': {'fav_count': 400, 'views_count': 10000},
  };
  if (i == 3) {
    fields['details'] = jsonEncode(details);
    fields['rating'] = jsonEncode({'rate': 8.2});
    fields['poster'] = jsonEncode({'medium': 'https://fixture.invalid/legacy-medium.webp'});
    fields['description'] = fields.remove('story');
    fields['posterUrlAniList'] = 'https://fixture.invalid/legacy-anilist.webp';
    fields.remove('poster_uri');
    fields['malID'] = fields.remove('mal_id');
    fields['aniListId'] = fields.remove('aniList_id');
    fields['imdbId'] = fields.remove('imdb_id');
    fields['imdbScore'] = fields.remove('imdb_rate');
  }
  if (i == 4) {
    fields['details'] = 'malformed legacy data';
    fields['rating'] = false;
    fields['poster'] = 12;
    fields.remove('mal_id');
    fields.remove('aniList_id');
  }
  if (i == 5) details.remove('start_date');
  if (i == 6) details['start_date'] = '2020-02-31';
  if (i == 7) {
    fields.remove('name');
    fields['english_title'] = 'English fallback 7';
  }
  if (i == 8) {
    fields['name'] = '';
    fields['english_title'] = 'English fallback 8';
  }
  if (i == 9) fields['tags'] = jsonEncode(['Drama', 'أكشن']);
  if (i == 12) fields['type'] = 'فيلم';
  if (i == 14) {
    fields['details'] = null;
    fields['rating'] = null;
  }
  return fields;
}

Map<String, dynamic> _doc(String id, Map<String, dynamic> fields) => {
  'name': '$_prefix$id',
  'fields': FirestoreValueCodec.encodeFields(fields),
};

List<Map<String, dynamic>> _rows(String group) {
  if (group == _otherGroup) {
    return [
      {'document': _doc('other-member', {'name': 'Other group', 'franchise_id': _otherGroup})},
      {'readTime': '2026-01-01T00:00:00Z'},
    ];
  }
  final replacement = _fields(5);
  (replacement['details'] as Map<String, dynamic>)['start_date'] = '2019-01-01';
  replacement['name'] = 'Replacement dated 5';
  return [
    for (var i = 0; i < 60; i++) {'document': _doc(_id(i), _fields(i))},
    {'document': _doc(_id(5), replacement)},
    {'document': _doc('outside', {..._fields(0), 'franchise_id': _otherGroup})},
    {'document': _doc('wrong-group-type', {..._fields(0), 'franchise_id': 123})},
    {'document': _doc('missing-group', _fields(0)..remove('franchise_id'))},
    {'document': _doc('blank-title', {'name': '   ', 'franchise_id': _group})},
    {'document': {'fields': FirestoreValueCodec.encodeFields(_fields(0))}},
    {'document': false},
    {'readTime': '2026-01-01T00:00:00Z'},
  ];
}

List<String> _expectedIds({bool hide = false}) => [
  _id(5),
  for (var i = 0; i < 60; i++)
    if (![4, 5, 6, 14].contains(i) && (!hide || (i != 10 && i != 11))) _id(i),
  _id(4), _id(6), _id(14),
];
String _workId(MultimediaItem item) => Uri.parse(item.url).pathSegments.last;
List<String> _ids(Iterable<MultimediaItem> items) => items.map(_workId).toList();
List<Map<String, dynamic>> _json(Iterable<MultimediaItem> items) => items.map((item) => item.toJson()).toList();
List<Map<String, dynamic>?> _seeds(_Fixture f, Iterable<MultimediaItem> items) =>
    items.map((item) => f.provider.cachedDetailsSeed(item)?.toJson()).toList();
String _sha(Object value) => sha256.convert(utf8.encode(jsonEncode(value))).toString();

class _Fixture {
  _Fixture({this.applyProjection = true, this.holdMain = false}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(
      dio, SettingsRepository(MemoryStorageService()),
      algoliaSearchApiKey: '', isEcchiHidden: () => hidden,
    );
  }

  final bool applyProjection, holdMain;
  final started = Completer<void>();
  final release = Completer<void>();
  bool hidden = false;
  bool rejectNext = false;
  bool terminalErrorNext = false;
  int constantsReads = 0;
  int responseBytes = 0;
  final documentReads = <String>[];
  final groups = <String>[];
  final queries = <Map<String, dynamic>>[];
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;

  ResponseBody _wire(Object body, {int status = 200, bool count = false}) {
    final json = jsonEncode(body);
    if (count) responseBytes += utf8.encode(json).length;
    return ResponseBody.fromString(json, status,
      headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});
  }

  Future<ResponseBody> _respond(RequestOptions request) async {
    expect(request.uri.host, 'firestore.googleapis.com');
    expect(request.headers['Authorization'], isNull);
    expect(request.headers['Accept'], 'application/json');
    expect(request.uri.query, isEmpty);
    if (request.uri.path.endsWith('/Settings/constants')) {
      expect(request.method, 'GET');
      constantsReads++;
      return _wire({'fields': FirestoreValueCodec.encodeFields({'search_settings': {'is_search_active': false}})});
    }
    if (request.method == 'GET') {
      final id = request.uri.pathSegments.last;
      expect(request.uri.path, endsWith('/anime_list/$id'));
      documentReads.add(id);
      if (id == _id(0)) {
        return _wire(_doc(id, {..._fields(0), 'name': 'Fresh full details', 'views': 54321, 'statictes': {'fav_count': 456}}));
      }
      expect(['anchor', 'same-franchise', 'other-franchise'], contains(id));
      return _wire(_doc(id, {'name': 'Source $id', 'franchise_id': id == 'other-franchise' ? _otherGroup : _group}));
    }

    expect(request.method, 'POST');
    expect(request.uri.path, endsWith('/documents:runQuery'));
    final query = (request.data as Map<String, dynamic>)['structuredQuery'] as Map<String, dynamic>;
    queries.add(query);
    final rest = Map<String, dynamic>.of(query);
    final projection = rest.remove('select');
    final selected = projection == null
        ? const <String>[]
        : ((projection as Map<String, dynamic>)['fields'] as List<dynamic>)
            .map((row) => (row as Map<String, dynamic>)['fieldPath'] as String)
            .toList(growable: false);
    if (_stock) {
      expect(projection, isNull);
    } else {
      expect(selected, _mask);
      expect(selected.toSet().length, selected.length);
    }
    final filter = (rest['where'] as Map<String, dynamic>)['fieldFilter'] as Map<String, dynamic>;
    final group = (filter['value'] as Map<String, dynamic>)['stringValue'] as String;
    expect([_group, _otherGroup], contains(group));
    expect(rest, {
      'from': [{'collectionId': 'anime_list'}],
      'where': {'fieldFilter': {'field': {'fieldPath': 'franchise_id'}, 'op': 'EQUAL', 'value': {'stringValue': group}}},
    });
    groups.add(group);

    if (holdMain && group == _group && !release.isCompleted) {
      if (!started.isCompleted) started.complete();
      await release.future;
    }
    if (rejectNext) {
      rejectNext = false;
      return _wire({'error': {'code': 403, 'status': 'PERMISSION_DENIED'}}, status: 403);
    }
    final rows = <Map<String, dynamic>>[];
    for (final row in _rows(group)) {
      // Model the documented Firestore top-level select: retain entire
      // typed Value wrappers, even a scalar legacy JSON string. Keep document
      // resource name and row metadata unchanged; no fabricated missing fields.
      final document = row['document'];
      final fields = document is Map<String, dynamic> ? document['fields'] : null;
      rows.add(applyProjection && selected.isNotEmpty && document is Map<String, dynamic> && fields is Map<String, dynamic>
          ? {...row, 'document': {...document, 'fields': <String, dynamic>{
              for (final entry in fields.entries) if (selected.contains(entry.key)) entry.key: entry.value,
            }}}
          : row);
    }
    if (terminalErrorNext) {
      terminalErrorNext = false;
      rows.add({'error': {'code': 403, 'message': 'Fixture terminal denial'}});
    }
    return _wire(rows, count: true);
  }

  Future<List<MultimediaItem>> read(String url) async =>
      (await provider.getNativeFranchiseWorks(url))!;
}

void main() {
  test('franchise select reduces actual response bytes with exact ordered cards, legacy values, and detail seeds', () async {
    final full = _Fixture(applyProjection: false);
    final selected = _Fixture();
    addTearDown(full.dio.close);
    addTearDown(selected.dio.close);

    final original = await full.read(_anchor);
    final actual = await selected.read(_anchor);
    expect(_ids(actual), _expectedIds());
    expect(_json(actual), _json(original));
    expect(_json(actual), hasLength(60));
    expect(actual.first.title, 'Replacement dated 5');
    expect(actual.first.syncData?[franchiseStartDateKey], '2019-01-01');
    MultimediaItem item(int i) => actual.singleWhere((row) => _workId(row) == _id(i));
    expect(item(0).url, 'https://animewitcher.com/watch/${_id(0)}');
    expect(item(3).description, 'Summary 3');
    expect(item(3).syncData?['malId'], '1003');
    expect(item(3).syncData?['anilistId'], '2003');
    expect(item(3).syncData?[franchiseStartDateKey], _date(3));
    expect(item(7).title, 'English fallback 7');
    expect(item(8).title, 'AnimeWitcher');
    expect(item(9).tags, ['Drama', 'أكشن']);
    expect(item(12).contentType, MultimediaContentType.movie);

    final seeds = _seeds(selected, actual);
    expect(seeds, _seeds(full, original));
    final seed0 = selected.provider.cachedDetailsSeed(item(0));
    final seed3 = selected.provider.cachedDetailsSeed(item(3));
    expect(seed0?.description, 'Summary 0');
    expect(seed3?.description, 'Summary 3');
    expect(seed0?.nativeCatalogueIds, isNull);
    expect(seed3?.nativeCatalogueIds, isNull);
    expect(selected.provider.cachedDetailsSeed(item(4)), isNull);
    expect(selected.provider.cachedDetailsSeed(item(14)), isNull);
    expect(full.groups, [_group]);
    expect(selected.groups, [_group]);
    expect(full.documentReads, ['anchor']);
    expect(selected.documentReads, ['anchor']);
    expect(full.constantsReads, 1);
    expect(selected.constantsReads, 1);
    expect(full.adapter.requests.length, selected.adapter.requests.length);
    if (_stock) {
      expect(selected.responseBytes, full.responseBytes);
    } else {
      final maskBytes = utf8.encode(jsonEncode(selected.queries.single['select'])).length;
      expect(selected.responseBytes + maskBytes, lessThan(full.responseBytes));
    }
    debugPrintSynchronously('NATIVE_FRANCHISE_SELECT_FIXTURE stock=$_stock full_bytes=${full.responseBytes} wire_bytes=${selected.responseBytes} rows=${actual.length} requests=${selected.adapter.requests.length} card_sha=${_sha(_json(actual))} seed_sha=${_sha(seeds)}');

    // A card seed cannot satisfy a full Details read or lose server-only
    // fields through accidental use of the masked group as a full cache.
    final refreshed = await selected.provider.getDetails(item(0).url);
    expect(refreshed.title, 'Fresh full details');
    expect(refreshed.syncData?['awViews'], '54321');
    expect(refreshed.syncData?['awFavorites'], '456');
    expect(refreshed.nativeCatalogueIds?.malId, 1000);
    expect(selected.documentReads, ['anchor', _id(0)]);
    expect(selected.groups, [_group]);
  });

  test('same pending group joins, unrelated group is independent, live filter and fresh read stay exact', () async {
    final f = _Fixture(holdMain: true);
    addTearDown(f.dio.close);
    await f.provider.getDetails(_same);
    final first = f.read(_anchor);
    await f.started.future.timeout(const Duration(seconds: 5));
    final joined = f.read(_same);
    try {
      final unrelated = await f.read(_other).timeout(const Duration(seconds: 5));
      expect(_ids(unrelated), ['other-member']);
      f.hidden = true;
    } finally {
      if (!f.release.isCompleted) f.release.complete();
    }
    final results = await Future.wait([first, joined]);
    expect(_ids(results[0]), _expectedIds(hide: true));
    expect(_json(results[0]), _json(results[1]));
    expect(f.groups, [_group, _otherGroup]);
    f.hidden = false;
    final fresh = await f.read(_anchor);
    expect(_ids(fresh), _expectedIds());
    expect(_json(results.first), _json(fresh.where((item) => ![_id(10), _id(11)].contains(_workId(item)))));
    expect(f.groups, [_group, _otherGroup, _group]);
    expect(f.documentReads, ['same-franchise', 'anchor', 'other-franchise']);
    expect(f.constantsReads, 1);
    debugPrintSynchronously('NATIVE_FRANCHISE_SELECT_JOIN stock=$_stock groups=${f.groups.length} hidden_sha=${_sha(_json(results.first))} fresh_sha=${_sha(_json(fresh))}');
  });

  test('403 and terminal error rows remain fail-closed and retry the same exact query', () async {
    final f = _Fixture()..rejectNext = true;
    addTearDown(f.dio.close);
    await expectLater(f.read(_anchor), throwsStateError);
    f.terminalErrorNext = true;
    await expectLater(f.read(_anchor), throwsA(isA<StateError>().having((e) => e.message, 'message', 'Fixture terminal denial')));
    final fresh = await f.read(_anchor);
    expect(_ids(fresh), _expectedIds());
    expect(f.groups, [_group, _group, _group]);
    expect(f.queries.every((query) => jsonEncode(query) == jsonEncode(f.queries.first)), isTrue);
    expect(f.documentReads, ['anchor']);
    expect(f.constantsReads, 1);
    debugPrintSynchronously('NATIVE_FRANCHISE_SELECT_RETRY stock=$_stock groups=${f.groups.length} fresh_sha=${_sha(_json(fresh))}');
  });
}
