import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart'
    show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_FIRESTORE_RESOURCE_LAST_SEGMENT_STOCK');
const _root = 'projects/animewitcher-1c66d/databases/(default)/documents';
const _prefix = '$_root/anime_list';
const _names = <String?>[
  '$_prefix/canonical',
  'bare',
  '$_prefix//جزء %2F',
  '$_prefix/trailing/',
  '/',
  '',
  null,
  null, // Name field missing, as opposed to present null in row 6.
  '  $_prefix/trimmed  ',
  '$_prefix/alias-null',
  '$_prefix/alias-blank',
  '///multi//',
  '$_prefix/canonical', // Later duplicate, still parsed by stock.
];
const _segments = <String>[
  'canonical', 'bare', 'جزء %2F', '', '', '', '', '',
  'trimmed', 'alias-null', 'alias-blank', '', 'canonical',
];
const _fallbacks = <String?>[
  null, null, null, 'legacy-trailing', 'legacy-slash', 'legacy-empty',
  'legacy-null', 'legacy-missing', null, 'explicit-alias', '', null, null,
];
const _episodeIds = <String>[
  'canonical', 'bare', 'جزء %2F', 'legacy-trailing', 'legacy-slash',
  'legacy-empty', 'legacy-null', 'legacy-missing', 'trimmed',
  'explicit-alias', 'alias-blank', '012', 'canonical',
];
const _rankIds = <String>[
  'canonical', 'bare', 'جزء %2F', 'trailing-legacy', 'ref-fallback',
  'blank-path', 'null-id', 'object-only', 'trimmed',
  'legacy-object', 'legacy-route', '', 'canonical',
];
const _introFallbackRows = <int>[3, 4, 5, 6, 7, 9, 11];

class _Storage extends MemoryStorageService {
  @override
  bool isHighQualityPostersEnabled() => false;
}

String _sha(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

class _Harness {
  _Harness(ResponseBody Function(RequestOptions, _Harness) respond) {
    adapter = FirestoreWireAdapter((request) {
      expect(request.uri.host, 'firestore.googleapis.com');
      expect(request.headers['Accept'], 'application/json');
      expect(request.headers['Authorization'], isNull);
      return respond(request, this);
    });
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(
      dio, SettingsRepository(_Storage()),
      algoliaSearchApiKey: '', isEcchiHidden: () => false,
    );
  }

  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  final bodies = <String>[];

  ResponseBody wire(Object body, {int status = 200}) {
    final json = jsonEncode(body);
    bodies.add(json);
    return ResponseBody.fromString(
      json, status,
      headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
    );
  }

  String get requestSha => _sha([
    for (final r in adapter.requests)
      {
        'method': r.method, 'url': r.uri.toString(),
        'accept': r.headers['Accept'], 'auth': r.headers['Authorization'],
        'body': r.data,
      },
  ]);

  String get responseSha => _sha(bodies);
}

// Only temporarily instrument the actual production callsites in paired CI.
List<int>? _resourceWork(AnimeWitcherNativeProvider provider) => null;

void _work(_Harness f, int calls, int slots, String phase) {
  final observed = _resourceWork(f.provider);
  if (observed == null) return;
  expect(observed, _stock ? [calls, slots, 0] : [0, 0, calls],
      reason: phase);
  debugPrintSynchronously(
    'RESOURCE_SEGMENT_COUNT stock=$_stock phase=$phase '
    'split_lists=${observed[0]} split_slots=${observed[1]} '
    'last_index_lookups=${observed[2]}',
  );
}

Map<String, dynamic> _document(
  int i,
  Map<String, dynamic> fields, {
  bool equivalent = false,
}) => {
  if (!equivalent && i != 7) 'name': _names[i],
  'fields': FirestoreValueCodec.encodeFields(fields),
};

Map<String, dynamic> _rankFields(int i) => {
  'name': 'Rank row $i',
  'story': '<b>Story $i &amp; detail</b>',
  'type': 'مسلسل',
  'details': {
    'mal_rank': i + 1, 'state': 'مستمر', 'year': 2026,
    'eps_num': '12', 'age': 'PG-13', 'mal_mean': 8.4,
    'duration': '24', 'source': 'Manga', 'english_title': 'English $i',
  },
  'rating': {'rate': 8.2},
  'poster_uri': 'https://fixture.invalid/poster-$i.webp',
  'cover_uri': 'https://fixture.invalid/banner-$i.webp',
  'tags': ['Action'],
  ...switch (i) {
    3 => {'anime_id': 'trailing-legacy'},
    // The separate legacy docRef parser *does* trim trailing slashes.
    4 => {'docRef': 'legacy/container/ref-fallback/'},
    5 => {'path': 'blank-path'},
    6 => {'id': 'null-id'},
    7 => {'objectID': 'object-only'},
    // A present null or blank still blocks putIfAbsent on that field.
    9 => {'anime_id': null, 'objectID': 'legacy-object', 'path': ''},
    10 => {'anime_id': '', 'animeId': 'legacy-route',
      'objectID': null, 'path': null},
    _ => <String, dynamic>{},
  },
};

_Harness _rank({required bool equivalent}) => _Harness((request, f) {
  expect(request.method, 'POST');
  expect(request.uri.path, endsWith('/documents:runQuery'));
  expect(request.uri.query, isEmpty);
  final query = (request.data as Map<String, dynamic>)['structuredQuery']
      as Map<String, dynamic>;
  expect(query.keys, unorderedEquals(['select', 'from', 'orderBy', 'limit']));
  expect(query['from'], [{'collectionId': 'anime_list'}]);
  expect(query['orderBy'], [
    {'field': {'fieldPath': 'details.mal_rank'}, 'direction': 'ASCENDING'},
  ]);
  expect(query['limit'], 24);
  final mask = (query['select'] as Map)['fields'] as List;
  expect(mask.map((entry) => (entry as Map)['fieldPath']), containsAll([
    'objectID', 'anime_id', 'animeId', 'id', 'path', 'docRef',
    'name', 'story', 'details', 'rating', 'poster_uri', 'cover_uri', 'tags',
  ]));
  return f.wire([
    for (var i = 0; i < _names.length; i++)
      {
        'document': _document(i, (() {
          final fields = _rankFields(i);
          if (equivalent && _segments[i].isNotEmpty) {
            for (final alias in ['objectID', 'anime_id', 'path']) {
              fields.putIfAbsent(alias, () => _segments[i]);
            }
          }
          return fields;
        })(), equivalent: equivalent),
      },
    {'readTime': '2026-01-01T00:00:00Z'},
  ]);
});

Map<String, dynamic> _episodeFields(int i) => {
  if (_fallbacks[i] != null) 'doc_id': _fallbacks[i],
  if (i == 10) 'id': 'ignored-secondary',
  'name': 'الحلقة ${i + 1}',
  'episode_number': i + 1,
  'sort_order': i + 1,
  'title_translated': {'ar': 'عنوان ${i + 1}', 'en': 'Title ${i + 1}'},
  'thumb_uri': 'https://fixture.invalid/episode-$i.webp',
  'filler': i == 3,
  if (i != 1) 'intro': {'1_start': i + 1, '2_end': i + 101},
};

Episode _expectedEpisode(int i) => Episode(
  name: 'عنوان ${i + 1}',
  url: 'resource-show|${Uri.encodeComponent(_episodeIds[i])}',
  season: 1, episode: i + 1, isFiller: i == 3,
  serverName: 'الحلقة ${i + 1}', serverNumber: '${i + 1}',
  posterUrl: 'https://fixture.invalid/episode-$i.webp',
);

_Harness _episodes() => _Harness((request, f) {
  expect(request.method, 'GET');
  if (request.uri.path.endsWith('/anime_list/resource-show/episodes')) {
    expect(request.uri.queryParameters['pageSize'], '1000');
    expect(request.uri.queryParametersAll['mask.fieldPaths'],
        containsAll(['doc_id', 'episode_number', 'name', 'intro']));
    expect(request.uri.queryParameters['pageToken'], isNull);
    return f.wire({
      'documents': [
        for (var i = 0; i < _names.length; i++)
          _document(i, _episodeFields(i)),
      ],
    });
  }
  expect(request.uri.query, isEmpty);
  expect(request.uri.pathSegments.sublist(request.uri.pathSegments.length - 4,
      request.uri.pathSegments.length - 1), ['anime_list', 'resource-show', 'episodes']);
  final i = _episodeIds.indexOf(request.uri.pathSegments.last);
  expect(_introFallbackRows, contains(i));
  return f.wire({
    'fields': FirestoreValueCodec.encodeFields({
      'intro': {'1_start': i + 50, '2_end': i + 150},
    }),
  });
});

const _mangaId = 'resource-manga';
const _mangaUrl = 'https://animewitcher.com/manga/$_mangaId';
Map<String, dynamic> _chapterFields(int i) => {
  if (_fallbacks[i] != null) 'doc_id': _fallbacks[i],
  'name': 'Chapter ${i + 1}',
  'date': '2026-01-02T03:04:05Z',
};
String _chapterId(int i) =>
    _segments[i].isNotEmpty ? _segments[i] : (_fallbacks[i] ?? '');
MangaChapter _expectedChapter(int i) => MangaChapter(
  id: _chapterId(i), mangaId: _mangaId,
  name: 'Chapter ${i + 1}', number: (i + 1).toDouble(),
  url: '$_mangaUrl/chapters/${Uri.encodeComponent(_chapterId(i))}',
  publishedAt: DateTime.parse('2026-01-02T03:04:05Z'),
);

_Harness _manga() => _Harness((request, f) {
  expect(request.uri.query, isEmpty);
  if (request.uri.path.endsWith('/chapters_summery/summery')) {
    expect(request.method, 'GET');
    expect(request.uri.path, endsWith('/manga_list/$_mangaId/chapters_summery/summery'));
    return f.wire({'fields': FirestoreValueCodec.encodeFields({'chapters': []})});
  }
  expect(request.method, 'POST');
  expect(request.uri.path, endsWith('/manga_list/$_mangaId:runQuery'));
  expect(request.data, {'structuredQuery': {'from': [{'collectionId': 'chapters'}]}});
  return f.wire([
    for (var i = 0; i < _names.length; i++)
      {'document': _document(i, _chapterFields(i))},
    {'readTime': '2026-01-01T00:00:00Z'},
  ]);
});

void main() {
  test('literal rank document IDs retain alias precedence and empty tails', () async {
    final f = _rank(equivalent: false);
    final oracle = _rank(equivalent: true);
    addTearDown(f.dio.close);
    addTearDown(oracle.dio.close);
    final page = await f.provider.getGlobalRankingPage(AnimeWitcherGlobalRanking.all);
    final expected = await oracle.provider.getGlobalRankingPage(AnimeWitcherGlobalRanking.all);
    expect(page.items.map((item) => item.title), [for (var i = 0; i < 12; i++) 'Rank row $i']);
    expect(page.items.map((item) => item.url), [
      for (final id in _rankIds.take(12))
        'https://animewitcher.com/watch/${Uri.encodeComponent(id)}',
    ]);
    expect(page.nextOffset, 13);
    expect(page.hasMore, isFalse);
    expect(page.nextOffset, expected.nextOffset);
    expect(page.hasMore, expected.hasMore);
    final cards = page.items.map((item) => item.toJson()).toList();
    expect(cards, expected.items.map((item) => item.toJson()).toList());
    final seeds = page.items.map((item) => f.provider.cachedDetailsSeed(item)?.toJson()).toList();
    expect(seeds, expected.items.map((item) => oracle.provider.cachedDetailsSeed(item)?.toJson()).toList());
    expect(f.adapter.requests, hasLength(1));
    expect(oracle.adapter.requests, hasLength(1));
    expect(f.requestSha, oracle.requestSha);
    _work(f, 10, 60, 'rank_mixed');
    _work(oracle, 0, 0, 'rank_explicit_alias_oracle');
    debugPrintSynchronously(
      'RESOURCE_SEGMENT_RANK stock=$_stock rows=${page.items.length} '
      'card_sha=${_sha(cards)} seed_sha=${_sha(seeds)} request_sha=${f.requestSha} '
      'response_sha=${f.responseSha}',
    );
  });

  test('literal episode IDs preserve numbered fallback and intro document authority', () async {
    final f = _episodes();
    addTearDown(f.dio.close);
    const url = 'https://animewitcher.com/watch/resource-show';
    final rows = await f.provider.getEpisodes(url);
    final json = rows.map((row) => row.toJson()).toList();
    expect(json, [for (var i = 0; i < 12; i++) _expectedEpisode(i).toJson()]);
    expect(f.adapter.requests, hasLength(1));
    _work(f, 13, 63, 'episode_mixed');
    expect((await f.provider.getEpisodes(url)).map((row) => row.toJson()).toList(), json);
    final intros = <Object?>[];
    for (var i = 0; i < rows.length; i++) {
      final intro = await f.provider.getEpisodeIntro(rows[i].url);
      expect(intro, i == 1 ? null : _introFallbackRows.contains(i)
          ? (start: i + 50, end: i + 150)
          : (start: i + 1, end: i + 101));
      intros.add(intro == null ? null : [intro.start, intro.end]);
    }
    expect(f.adapter.requests, hasLength(8));
    expect(f.adapter.requests.skip(1).map((r) => r.uri.pathSegments.last),
        _introFallbackRows.map((i) => _episodeIds[i]));
    for (final bad in ['resource-show|', 'resource-show|..', 'resource-show|a%2Fb']) {
      expect(await f.provider.getEpisodeIntro(bad), isNull);
    }
    expect(f.adapter.requests, hasLength(8));
    _work(f, 13, 63, 'episode_mixed_warm_and_intro');
    debugPrintSynchronously(
      'RESOURCE_SEGMENT_EPISODE stock=$_stock rows=${rows.length} '
      'json_sha=${_sha([json, intros])} request_sha=${f.requestSha} '
      'response_sha=${f.responseSha}',
    );
  });

  test('literal manga chapter IDs retain fallback, skip and first duplicate', () async {
    final f = _manga();
    addTearDown(f.dio.close);
    final rows = await f.provider.getMangaChapters(_mangaUrl);
    final json = rows.map((row) => row.toJson()).toList();
    expect(json, [for (var i = 10; i >= 0; i--) _expectedChapter(i).toJson()]);
    expect(f.adapter.requests, hasLength(2));
    _work(f, 10, 60, 'manga_mixed');
    expect((await f.provider.getMangaChapters('$_mangaUrl/')).map((row) => row.toJson()).toList(), json);
    expect(f.adapter.requests, hasLength(2));
    _work(f, 10, 60, 'manga_mixed_warm');
    debugPrintSynchronously(
      'RESOURCE_SEGMENT_MANGA stock=$_stock rows=${rows.length} '
      'json_sha=${_sha(json)} request_sha=${f.requestSha} '
      'response_sha=${f.responseSha}',
    );
  });
}
