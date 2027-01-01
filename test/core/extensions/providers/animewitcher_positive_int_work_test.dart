import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart'
    show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously, kIsWeb;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_POSITIVE_INT_STOCK');
const _root = 'projects/animewitcher-1c66d/databases/(default)/documents/';
const _mask = <String>[
  'doc_id', 'id', 'episode_id', 'name', 'episode_name', 'episodeName',
  'episode_number', 'episodeNumber', 'episode', 'ep', 'number',
  'sortOrder', 'sort_order', 'sort', 'title_translated', 'titleTranslated',
  'title_ar', 'titleAr', 'arabic_title', 'arabicTitle', 'title_en',
  'titleEn', 'title_english', 'titleEnglish', 'english_title',
  'englishTitle', 'episode_title', 'episodeTitle', 'title', 'thumb_uri',
  'image', 'image_url', 'poster', 'filler', 'is_filler', 'isFiller', 'intro',
];

// Only temporary paired jobs replace this with the real source counter.
int? _fallbacks(AnimeWitcherNativeProvider provider) => null;

AnimeWitcherNativeProvider _provider(Dio dio) =>
    AnimeWitcherNativeProvider(
      dio, SettingsRepository(MemoryStorageService()),
    );

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

String _requestDigest(FirestoreWireAdapter adapter) => _digest([
  for (final request in adapter.requests)
    {
      'method': request.method,
      'url': request.uri.toString(),
      'accept': request.headers['Accept'],
      'authorization': request.headers['Authorization'],
      'body': request.data,
    },
]);

void _auth(RequestOptions request) {
  expect(request.uri.host, 'firestore.googleapis.com');
  expect(request.headers['Accept'], 'application/json');
  expect(request.headers['Authorization'], isNull);
}

ResponseBody _wire(Object body, {int status = 200}) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
);

void _work(
  AnimeWitcherNativeProvider provider,
  int? before, {
  required String phase,
  required int oldCalls,
  required int newCalls,
  required int webCalls,
}) {
  final after = _fallbacks(provider);
  if (before == null || after == null) return;
  final calls = after - before;
  expect(calls, _stock ? oldCalls : (kIsWeb ? webCalls : newCalls), reason: phase);
  debugPrintSynchronously(
    'NATIVE_POSITIVE_INT_COUNT stock=$_stock phase=$phase fallback_calls=$calls',
  );
}

String _id(int n) => 'ep-${n.toString().padLeft(4, '0')}';
String _label(int n) => 'الحلقة $n${n == 3000 ? ' والأخيرة' : ''}';
String _poster(int n) => 'https://art.invalid/episode-$n.webp';

Map<String, dynamic> _document(
  String anime,
  String id,
  Map<String, dynamic> fields,
) => {
  'name': '${_root}anime_list/$anime/episodes/$id',
  'fields': fields,
};

Map<String, dynamic> _normalEpisode(String anime, int n) =>
    _document(anime, _id(n), FirestoreValueCodec.encodeFields({
      'doc_id': _id(n),
      'episode_number': n,
      // An earlier sortOrder key is absent. Stock unnecessarily parses
      // both that null and the already-decoded native integer.
      'sort_order': n,
      'name': _label(n),
      'title_translated': {'ar': 'قصة $n &amp; العودة', 'en': 'English $n'},
      'thumb_uri': _poster(n),
      'filler': n % 17 == 0,
      if (n % 50 == 0) 'intro': {'1_start': 12, '2_end': 101},
    }));

Episode _expectedEpisode(String anime, int n) => Episode(
  name: 'قصة $n & العودة',
  url: '$anime|${_id(n)}',
  season: 1,
  episode: n,
  serverName: _label(n),
  serverNumber: '$n',
  posterUrl: _poster(n),
  isFiller: n % 17 == 0,
  isFinal: n == 3000,
);

void _episodeQuery(RequestOptions request, String anime) {
  _auth(request);
  expect(request.method, 'GET');
  expect(request.uri.path, endsWith('/anime_list/$anime/episodes'));
  expect(request.uri.queryParameters['pageSize'], '1000');
  expect(request.uri.queryParametersAll['mask.fieldPaths'], _mask);
}

List<Map<String, dynamic>> _episodesJson(Iterable<Episode> episodes) =>
    episodes.map((episode) => episode.toJson()).toList();

// Actual wire rows intentionally separate catalogue sort order from episode
// number, and retain all original odd alias conversion semantics.
const _edgeIds = <String>[
  'huge', 'malformed', 'double', 'zero', 'missing-first', 'negative',
  'arabic', 'mixed', 'fraction', 'all-null', 'map', 'min-fallback',
];

Map<String, dynamic> _edgeRow(String id) {
  final number = 101 + _edgeIds.indexOf(id);
  final fields = FirestoreValueCodec.encodeFields({
    'doc_id': id,
    'episode_number': number,
    'name': 'الحلقة $number',
    'title_en': 'Story $id',
    ...switch (id) {
      'malformed' => {'sortOrder': 'none', 'sort_order': 'bad', 'sort': 6},
      'double' => {'sortOrder': 3.75},
      'zero' => {'sortOrder': 0, 'sort_order': 4},
      'missing-first' => {'sort': 5},
      'negative' => {'sortOrder': -7},
      'arabic' => {'sortOrder': '١٢'},
      'mixed' => {'sortOrder': 'v9.8'},
      'fraction' => {'sortOrder': '1.5'},
      // Map stringification is odd but is part of the old tolerant parser.
      'map' => {'sortOrder': {'key': 2}},
      'min-fallback' => {
        'sort_order': 8,
        'intro': {'1_start': 2, '2_end': 87},
      },
      _ => <String, dynamic>{},
    },
  });
  // Exact native signed-int extrema without a web-unrepresentable literal.
  // The old negative-min magnitude does not parse as a positive native int,
  // so it falls through to sort_order=8.
  if (id == 'huge') fields['sortOrder'] = {'integerValue': '9223372036854775807'};
  if (id == 'min-fallback') {
    fields['sortOrder'] = {'integerValue': '-9223372036854775808'};
  }
  return _document('edge', id, fields);
}

Episode _edgeExpected(String id) {
  final number = 101 + _edgeIds.indexOf(id);
  return Episode(
    name: 'Story $id',
    url: 'edge|$id',
    season: 1,
    episode: number,
    serverName: 'الحلقة $number',
    serverNumber: '$number',
  );
}

String _characterId(int i) => 'c${i.toString().padLeft(2, '0')}';
String? _characterImage(int i) =>
    i.isEven ? 'https://art.invalid/character-$i.webp' : null;

Object? _likes(int i) => switch (i) {
  0 => null,
  1 => -5,
  2 => 2.75,
  3 => '٠٤',
  4 => 'none',
  _ => i,
};

int _expectedLikes(int i) => switch (i) {
  0 || 4 => 0,
  1 => 5,
  2 => 2,
  3 => 4,
  _ => i,
};

void main() {
  test('three canonical localized episode wire pages avoid integer text parsing', () async {
    final adapter = FirestoreWireAdapter((request) {
      _episodeQuery(request, 'localized');
      final page = switch (request.uri.queryParameters['pageToken']) {
        null => 0,
        'next + / % 1' => 1,
        'next + / % 2' => 2,
        _ => throw StateError('Unexpected token'),
      };
      return _wire({
        'documents': [
          for (var n = page * 1000 + 1; n <= (page + 1) * 1000; n++)
            _normalEpisode('localized', n),
        ],
        if (page < 2) 'nextPageToken': 'next + / % ${page + 1}',
      });
    });
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final provider = _provider(dio);
    final before = _fallbacks(provider);
    const url = 'https://animewitcher.com/watch/localized';
    final episodes = await provider.getEpisodes(url);
    final actual = _episodesJson(episodes);
    expect(actual, _episodesJson([
      for (var n = 1; n <= 3000; n++) _expectedEpisode('localized', n),
    ]));
    expect(adapter.requests, hasLength(3));
    _work(provider, before,
      phase: 'canonical', oldCalls: 6000, newCalls: 0, webCalls: 3000,
    );
    expect(() => episodes.add(episodes.first), throwsUnsupportedError);

    final warm = await provider.getEpisodes(url);
    expect(_episodesJson(warm), actual);
    final intros = <Object?>[];
    for (final n in [1, 50, 1000, 3000]) {
      final intro = await provider.getEpisodeIntro('localized|${_id(n)}');
      expect(intro, n % 50 == 0 ? (start: 12, end: 101) : null);
      intros.add(intro == null ? null : [intro.start, intro.end]);
    }
    expect(adapter.requests, hasLength(3));
    _work(provider, before,
      phase: 'canonical_warm', oldCalls: 6000, newCalls: 0, webCalls: 3000,
    );
    debugPrintSynchronously(
      'NATIVE_POSITIVE_INT_EPISODES stock=$_stock rows=${actual.length} '
      'requests=${adapter.requests.length} json_sha=${_digest([actual, intros])} '
      'request_sha=${_requestDigest(adapter)}',
    );
  });

  test('mixed sort aliases preserve legacy numeric interpretation and native extrema', () async {
    final adapter = FirestoreWireAdapter((request) {
      _episodeQuery(request, 'edge');
      expect(request.uri.queryParameters['pageToken'], isNull);
      return _wire({
        'documents': [for (final id in _edgeIds) _edgeRow(id)],
      });
    });
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final provider = _provider(dio);
    final before = _fallbacks(provider);
    const url = 'https://animewitcher.com/watch/edge';
    final rows = await provider.getEpisodes(url);
    const expectedOrder = [
      'fraction', 'map', 'double', 'zero', 'missing-first', 'malformed',
      'negative', 'min-fallback', 'mixed', 'all-null', 'arabic', 'huge',
    ];
    final actual = _episodesJson(rows);
    expect(actual, _episodesJson([for (final id in expectedOrder) _edgeExpected(id)]));
    _work(provider, before,
      phase: 'mixed_aliases', oldCalls: 20, newCalls: 9, webCalls: 15,
    );
    expect(adapter.requests, hasLength(1));
    expect(_episodesJson(await provider.getEpisodes(url)), actual);
    final intro = await provider.getEpisodeIntro('edge|min-fallback');
    expect(intro, (start: 2, end: 87));
    expect(await provider.getEpisodeIntro('edge|huge'), isNull);
    expect(adapter.requests, hasLength(1));
    _work(provider, before,
      phase: 'mixed_aliases_warm', oldCalls: 20, newCalls: 9, webCalls: 15,
    );
    final retainedIntro = intro!;
    debugPrintSynchronously(
      'NATIVE_POSITIVE_INT_ALIASES stock=$_stock requests=1 '
      'json_sha=${_digest([actual, [retainedIntro.start, retainedIntro.end]])} '
      'request_sha=${_requestDigest(adapter)}',
    );
  }, skip: kIsWeb ? 'Signed native int64 extrema differ on JS' : false);

  test('actual cast page preserves mixed likes and exact tie ordering', () async {
    final adapter = FirestoreWireAdapter((request) {
      _auth(request);
      expect(request.method, 'POST');
      expect(request.responseType, ResponseType.plain);
      if (request.path.endsWith(':runQuery')) {
        expect(request.path, endsWith('/anime_list/cast:runQuery'));
        expect(request.data, {
          'structuredQuery': {
            'from': [{'collectionId': 'characters'}],
            'select': {
              'fields': [{'fieldPath': 'role'}],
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
            'limit': 24,
          },
        });
        return firestoreNdjson([
          for (var i = 0; i < 24; i++)
            {
              'document': {
                'name': '${_root}anime_list/cast/characters/${_characterId(i)}',
                'fields': {'role': {'stringValue': 'Main'}},
              },
            },
          {'readTime': '2026-12-29T20:00:00Z'},
        ]);
      }
      expect(request.path, endsWith('/documents:batchGet'));
      expect(request.data, {
        'documents': [
          for (var i = 0; i < 24; i++)
            '${_root}characters_list/${_characterId(i)}',
        ],
        'mask': {
          'fieldPaths': [
            'data.name', 'data.images', 'name', 'images', 'image', 'likes',
          ],
        },
      });
      return firestoreNdjson([
        for (var i = 23; i >= 0; i--)
          {
            'found': {
              'name': '${_root}characters_list/${_characterId(i)}',
              'fields': FirestoreValueCodec.encodeFields({
                'name': 'Character ${_characterId(i)}',
                'likes': _likes(i),
                if (_characterImage(i) case final image?) 'image': image,
              }),
            },
          },
      ]);
    });
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final provider = _provider(dio);
    final before = _fallbacks(provider);
    final page = await provider.getAnimeCharacterPage('cast', role: 'Main');
    expect(page.hasMore, isTrue);
    expect(page.items, hasLength(24));
    final expectedOrder = List.generate(24, (i) => i)..sort((a, b) {
      final order = _expectedLikes(b).compareTo(_expectedLikes(a));
      return order != 0 ? order : a.compareTo(b);
    });
    final actual = page.items.map((a) => a.toJson()).toList();
    expect(actual, [
      for (final i in expectedOrder)
        Actor(
          id: _characterId(i),
          name: 'Character ${_characterId(i)}',
          image: _characterImage(i),
          role: 'شخصية رئيسية',
          likes: _expectedLikes(i),
        ).toJson(),
    ]);
    expect(adapter.requests, hasLength(2));
    _work(provider, before,
      phase: 'cast', oldCalls: 24, newCalls: 4, webCalls: 23,
    );

    final warm = await provider.getAnimeCharacterPage('cast', role: 'Main');
    expect(warm.hasMore, isTrue);
    expect(warm.items.map((a) => a.toJson()).toList(), actual);
    expect(identical(warm.items.first, page.items.first), isFalse);
    expect(adapter.requests, hasLength(2));
    _work(provider, before,
      phase: 'cast_warm', oldCalls: 24, newCalls: 4, webCalls: 23,
    );
    debugPrintSynchronously(
      'NATIVE_POSITIVE_INT_CAST stock=$_stock requests=2 '
      'json_sha=${_digest(actual)} request_sha=${_requestDigest(adapter)}',
    );
  });

  test('failed episode reads still fail and retry before parsing fresh rows', () async {
    var denied = true;
    final adapter = FirestoreWireAdapter((request) {
      _auth(request);
      if (request.path.endsWith('/episodes_summery/summery')) {
        expect(denied, isTrue);
        expect(request.method, 'GET');
        expect(request.uri.query, isEmpty);
        return _wire({'error': {'code': 403}}, status: 403);
      }
      _episodeQuery(request, 'retry');
      if (denied) return _wire({'error': {'code': 403}}, status: 403);
      return _wire({'documents': [_normalEpisode('retry', 1)]});
    });
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final provider = _provider(dio);
    final before = _fallbacks(provider);
    const url = 'https://animewitcher.com/watch/retry';
    await expectLater(
      provider.getEpisodes(url),
      throwsA(isA<StateError>().having(
        (e) => e.message, 'message', 'AnimeWitcher episode summary request failed.',
      )),
    );
    expect(adapter.requests, hasLength(2));
    expect(_fallbacks(provider), before);

    denied = false;
    final rows = await provider.getEpisodes(url);
    final actual = _episodesJson(rows);
    expect(actual, [_expectedEpisode('retry', 1).toJson()]);
    expect(adapter.requests, hasLength(3));
    _work(provider, before,
      phase: 'retry', oldCalls: 2, newCalls: 0, webCalls: 1,
    );
    expect(_episodesJson(await provider.getEpisodes(url)), actual);
    expect(adapter.requests, hasLength(3));
    _work(provider, before,
      phase: 'retry_warm', oldCalls: 2, newCalls: 0, webCalls: 1,
    );
    debugPrintSynchronously(
      'NATIVE_POSITIVE_INT_RETRY stock=$_stock requests=3 '
      'json_sha=${_digest(actual)} request_sha=${_requestDigest(adapter)}',
    );
  });
}
