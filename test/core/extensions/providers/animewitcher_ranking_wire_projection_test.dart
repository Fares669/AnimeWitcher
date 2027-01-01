import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart' show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'firestore_wire_fixture.dart';

class _Settings extends SettingsRepository {
  _Settings() : super(StorageService());
  @override
  bool isHighQualityPostersEnabled() => false;
  @override
  Future<void> saveAnimeWitcherSearchSettings(Map<String, dynamic> value) async {}
}

Map<String, dynamic> _fields(int i) {
  final details = <String, dynamic>{
    'mal_rank': i + 1,
    'state': 'مستمر', 'year': '2026', 'season': 'شتاء 2026',
    'eps_num': '12', 'source': 'Manga', 'duration': '24', 'age': 'PG-13',
    'mal_mean': 8.4, 'english_title': 'English $i',
  };
  final fields = <String, dynamic>{
    'name': 'Rank $i', 'story': '<b>Summary $i</b>', 'type': 'مسلسل',
    'details': details, 'rating': {'rate': 8.2, 'count': 5},
    'poster_uri': 'https://fixture.invalid/$i.webp',
    'poster': {'large': 'https://fixture.invalid/large-$i.webp'},
    'cover_uri': 'https://fixture.invalid/banner-$i.webp',
    'tags': i == 1 ? ['أكشن / إيتشي'] : ['أكشن'],
    'dubbed': i == 0, 'mal_id': 1000 + i, 'aniList_id': 2000 + i,
    'imdb_id': 'tt12345$i', 'imdb_rate': 7.8,
    'related_anime_ids': [for (var j = 0; j < 12; j++) {'mal_id': 3000 + j, 'relation_type': 'SIDE_STORY'}],
    'franchise_id': 'franchise-$i', 'reviews_closed': true,
    'views': 10000, 'statictes': {'fav_count': 400},
  };
  if (i == 2) fields['anime_id'] = 'rank-1';
  if (i == 3) {
    fields['anime_id'] = '';
    fields['animeId'] = 'legacy-alias';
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
  if (i == 23) {
    return {'details': {'mal_rank': 24}, 'related_anime_ids': fields['related_anime_ids']};
  }
  return fields;
}

Map<String, dynamic> _document(int i, Map<String, dynamic> fields) => {
  'name': 'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/rank-$i',
  'fields': FirestoreValueCodec.encodeFields(fields),
};

class _Fixture {
  _Fixture({required this.applyProjection}) {
    server = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = server;
    provider = AnimeWitcherNativeProvider(dio, _Settings(), algoliaSearchApiKey: '', isEcchiHidden: () => true);
  }
  final bool applyProjection;
  late final FirestoreWireAdapter server;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  final queries = <Map<String, dynamic>>[];
  int responseBytes = 0;
  int detailReads = 0;
  bool rejectNext = false;

  ResponseBody _wire(Object body, {int status = 200, bool count = false}) {
    final json = jsonEncode(body);
    if (count) responseBytes += utf8.encode(json).length;
    return ResponseBody.fromString(json, status,
      headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});
  }

  ResponseBody _respond(RequestOptions request) {
    expect(request.uri.host, 'firestore.googleapis.com');
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    expect(request.uri.query, isEmpty);
    if (request.uri.path.endsWith('/Settings/constants')) {
      expect(request.method, 'GET');
      return _wire({'fields': FirestoreValueCodec.encodeFields({'search_settings': {'is_search_active': false}})});
    }
    if (request.uri.path.endsWith('/anime_list/rank-0')) {
      expect(request.method, 'GET');
      detailReads++;
      return _wire(_document(0, {..._fields(0), 'name': 'Fresh detail $detailReads', 'views': 12345}));
    }
    expect(request.method, 'POST');
    expect(request.uri.path, endsWith('/documents:runQuery'));
    final query = (request.data as Map<String, dynamic>)['structuredQuery'] as Map<String, dynamic>;
    queries.add(query);
    expect(query['from'], [{'collectionId': 'anime_list'}]);
    expect(query['orderBy'], [{'field': {'fieldPath': 'details.mal_rank'}, 'direction': 'ASCENDING'}]);
    expect(query['limit'], 24);
    expect([48, 72], contains(query['offset']));
    expect(query.containsKey('where'), isFalse);
    if (rejectNext) {
      rejectNext = false;
      return _wire({'error': {'code': 403, 'status': 'PERMISSION_DENIED'}}, status: 403);
    }
    final projection = query['select'] as Map<String, dynamic>?;
    final selected = ((projection?['fields'] as List<dynamic>?) ?? const <dynamic>[])
      .map((entry) => (entry as Map<String, dynamic>)['fieldPath'] as String).toSet();
    final rows = <Map<String, dynamic>>[];
    final indices = query['offset'] == 48 ? List<int>.generate(24, (i) => i) : [24];
    for (final i in indices) {
      final fields = _fields(i);
      final retained = applyProjection && selected.isNotEmpty
        ? <String, dynamic>{for (final entry in fields.entries) if (selected.contains(entry.key)) entry.key: entry.value}
        : fields;
      rows.add({'document': _document(i, retained)});
    }
    rows.add({'readTime': '2026-01-01T00:00:00Z'});
    return _wire(rows, count: true);
  }
}

void main() {
  test('ranking projection reduces wire bytes without altering cards, seeds or full detail reads', () async {
    final full = _Fixture(applyProjection: false);
    final selected = _Fixture(applyProjection: true);
    addTearDown(full.dio.close);
    addTearDown(selected.dio.close);
    final baseline = await full.provider.getGlobalRankingPage(AnimeWitcherGlobalRanking.all, offset: 48, limit: 30);
    final page = await selected.provider.getGlobalRankingPage(AnimeWitcherGlobalRanking.all, offset: 48, limit: 30);
    Iterable<Map<String, dynamic>> cards(Iterable<MultimediaItem> items) => items.map((item) => item.toJson());
    expect(cards(page.items), cards(baseline.items));
    expect(page.items, hasLength(22));
    expect(page.items.map((item) => item.title), isNot(contains('Rank 2')));
    expect(page.items.last.title, 'rank-23');
    expect(page.nextOffset, baseline.nextOffset);
    expect(page.nextOffset, 72);
    expect(page.hasMore, isTrue);
    expect(page.items.first.url, 'https://animewitcher.com/watch/rank-0');
    expect(page.items[1].url, 'https://animewitcher.com/watch/legacy-alias');
    expect(page.items[1].syncData?['malId'], '1003');
    expect(page.items[1].syncData?['anilistId'], '2003');
    expect(page.items[1].posterUrl, 'https://fixture.invalid/legacy-medium.webp');
    final seeds = page.items.map(selected.provider.cachedDetailsSeed).toList();
    expect(seeds.map((seed) => seed?.toJson()), baseline.items.map((item) => full.provider.cachedDetailsSeed(item)?.toJson()));
    expect(seeds.first, isNotNull);
    expect(seeds.first?.description, 'Summary 0');
    expect(seeds[1], isNotNull);
    expect(seeds.first?.nativeCatalogueIds, isNull);
    final query = selected.queries.single;
    final select = query['select'] as Map<String, dynamic>?;
    expect(select, isNotNull);
    final paths = (select!['fields'] as List<dynamic>).map((entry) => (entry as Map<String, dynamic>)['fieldPath']).toList();
    expect(paths, containsAll(['details', 'rating', 'poster', 'anime', 'series', 'tags', 'imdb_id', 'imdbId', 'imdbID', 'malID', 'aniListId', 'posterUrlAniList', 'animeId', 'parentAnimeId', 'docRef', 'description']));
    expect(paths, isNot(contains('related_anime_ids')));
    expect(paths, isNot(contains('franchise_id')));
    expect(paths.toSet().length, paths.length);
    debugPrint('ranking 24-row synthetic wire: ${full.responseBytes} -> ${selected.responseBytes} UTF-8 bytes');
    expect(selected.responseBytes + utf8.encode(jsonEncode(select)).length, lessThan(full.responseBytes));
    selected.rejectNext = true;
    await expectLater(selected.provider.getGlobalRankingPage(AnimeWitcherGlobalRanking.all, offset: page.nextOffset), throwsA(isA<StateError>()));
    final tail = await selected.provider.getGlobalRankingPage(AnimeWitcherGlobalRanking.all, offset: page.nextOffset);
    expect(tail.items.single.title, 'Rank 24');
    expect(tail.nextOffset, 73);
    expect(tail.hasMore, isFalse);
    expect(selected.queries, hasLength(3));
    expect(selected.queries[1], selected.queries[2]);
    final detail = await selected.provider.getDetails(page.items.first.url);
    expect(detail.title, 'Fresh detail 1');
    expect(detail.syncData?['awViews'], '12345');
    expect(detail.syncData?['awFavorites'], '400');
    expect(detail.nativeCatalogueIds?.malId, 1000);
    selected.provider.invalidateDetailCaches(page.items.first.url);
    expect((await selected.provider.getDetails(page.items.first.url)).title, 'Fresh detail 2');
    expect(selected.detailReads, 2);
  });
}
