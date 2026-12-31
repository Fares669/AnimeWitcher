import 'dart:collection';
import 'dart:convert';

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

const _stock = bool.fromEnvironment('AW_FIRESTORE_COMPOSITE_STOCK');
const _localizedTitleStock =
    bool.fromEnvironment('AW_EPISODE_LOCALIZED_TITLE_MAP_STOCK');
const _prefix =
    'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/';
const _episodeMask = <String>[
  'doc_id', 'id', 'episode_id', 'name', 'episode_name', 'episodeName',
  'episode_number', 'episodeNumber', 'episode', 'ep', 'number',
  'sortOrder', 'sort_order', 'sort', 'title_translated', 'titleTranslated',
  'title_ar', 'titleAr', 'arabic_title', 'arabicTitle', 'title_en',
  'titleEn', 'title_english', 'titleEnglish', 'english_title',
  'englishTitle', 'episode_title', 'episodeTitle', 'title', 'thumb_uri',
  'image', 'image_url', 'poster', 'filler', 'is_filler', 'isFiller', 'intro',
];
const _seedMask = <String>[
  'name', 'english_title', 'story', 'description',
  'details.story', 'details.description', 'details.english_title',
  'poster.original', 'poster.full', 'poster.extraLarge', 'poster.extra_large',
  'poster.extralarge', 'poster.xlarge', 'poster.large', 'poster.medium',
  'poster_uri', 'cover_uri', 'poster_url_aniList', 'posterUrlAniList',
  'type', 'details.type', 'state', 'status', 'details.state',
  'details.status', 'year', 'details.year', 'details.season',
  'details.season_name', 'details.seasonName', 'details.eps_num',
  'details.episodes', 'details.source', 'source', 'details.duration',
  'duration', 'details.age', 'details.age_rating', 'details.content_rating',
  'tags', 'details.mal_mean', 'details.mal_score', 'mal_id', 'malId',
  'malID', 'details.mal_id', 'details.malId', 'details.malID', 'rating.rate',
  'imdb_id', 'imdbId', 'imdbID', 'details.imdb_id', 'details.imdbId',
  'details.imdbID', 'imdb_rate', 'imdbRate', 'imdb_score', 'imdbScore',
  'details.imdb_rate', 'details.imdbRate', 'details.imdb_score',
  'details.imdbScore',
];

// Paired jobs temporarily wire the actual scoped source counter. Default
// regular regression needs no new production debug seam.
int? _emptyReads(AnimeWitcherNativeProvider provider) => null;

class _Storage extends MemoryStorageService {
  @override
  bool isHighQualityPostersEnabled() => false;
}

AnimeWitcherNativeProvider _provider(Dio dio) =>
    AnimeWitcherNativeProvider(
      dio, SettingsRepository(_Storage()), isEcchiHidden: () => false,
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

void _expectWork(
  AnimeWitcherNativeProvider provider,
  int? before,
  int oldCalls,
  String phase,
) {
  final after = _emptyReads(provider);
  if (before == null || after == null) return;
  final calls = after - before;
  expect(calls, _stock ? oldCalls : 0, reason: phase);
  debugPrintSynchronously(
    'FIRESTORE_COMPOSITE_COUNT stock=$_stock phase=$phase empty_reads=$calls',
  );
}

String _episodeId(int n) => 'ep-${n.toString().padLeft(4, '0')}';
String _episodeName(int n) =>
    'الحلقة $n${n == 3000 ? ' والأخيرة' : ''}';
String _episodePoster(int n) => 'https://art.invalid/episode-$n.webp';

Map<String, dynamic> _episodeDocument(int n) => {
  'name': '${_prefix}localized/episodes/${_episodeId(n)}',
  'fields': FirestoreValueCodec.encodeFields({
    'doc_id': _episodeId(n),
    'episode_number': n,
    'sort_order': n,
    'name': _episodeName(n),
    'title_translated': {
      'ar': 'المغامرة $n &amp; العودة',
      'en': 'English $n',
    },
    'thumb_uri': _episodePoster(n),
    'filler': n % 17 == 0,
    if (n % 50 == 0)
      'intro': {'1_start': 12, '2_end': 101, 'kept_raw': 'yes'},
  }),
};

Episode _episodeExpected(int n) => Episode(
  name: 'المغامرة $n & العودة',
  url: 'localized|${_episodeId(n)}',
  season: 1,
  episode: n,
  serverName: _episodeName(n),
  serverNumber: '$n',
  posterUrl: _episodePoster(n),
  isFiller: n % 17 == 0,
  isFinal: n == 3000,
);

Map<String, dynamic> _details(int i) => {
  'status': 'مكتمل',
  'year': 2024,
  'duration': 24,
  'age_rating': '+13',
  'mal_score': 8.21,
  'malId': '34567',
  'english_title': 'English $i',
  'studio': ['Excluded'],
};

Map<String, dynamic> _poster(int i) => {
  'large': 'https://art.invalid/full-$i.webp',
  'medium': 'https://art.invalid/medium-$i.webp',
};

const _rating = <String, dynamic>{'rate': 8.4};
const _tags = ['Action', 'Drama'];

Map<String, dynamic> _mapWrapper(Map<String, dynamic> fields) =>
    {'fields': FirestoreValueCodec.encodeFields(fields)};
Map<String, dynamic> _arrayWrapper(List<Object?> values) =>
    {'values': values.map(FirestoreValueCodec.encode).toList()};

String _seedDoc(int i) => '${_prefix}composite-$i';

MultimediaItem _card(int i) => MultimediaItem(
  title: 'Original $i',
  url: 'https://animewitcher.com/watch/composite-$i',
  posterUrl: 'https://art.invalid/original-$i.webp',
  contentType: MultimediaContentType.anime,
  status: ShowStatus.upcoming,
  provider: 'com.fares669.animewitcher.native',
  tags: const ['Original tag'],
  episodeBadge: '12',
  syncData: const {'existing': 'kept'},
);

Map<String, dynamic> _seedFields(int i, {required bool equivalent}) {
  final fields = FirestoreValueCodec.encodeFields({
    'name': 'Title $i',
    'story': '<b>Story &amp; detail $i</b>',
    'type': 'مسلسل',
    'cover_uri': 'https://art.invalid/banner-$i.webp',
    'poster_uri': 'https://art.invalid/poster-$i.webp',
  });
  final details = _details(i);
  final poster = _poster(i);
  if (equivalent) {
    // Independently encode the values expected after the original wrapper
    // precedence, without the unusual wire shapes.
    if (i % 6 != 5) fields['details'] = FirestoreValueCodec.encode(details);
    if (i % 6 != 2 && i % 6 != 5) {
      fields['poster'] = FirestoreValueCodec.encode(poster);
    }
    if (i % 6 != 1) fields['rating'] = FirestoreValueCodec.encode(_rating);
    if (i % 6 == 4) {
      fields['tags'] = FirestoreValueCodec.encode(null);
    } else if (i % 6 != 2) {
      fields['tags'] = FirestoreValueCodec.encode(_tags);
    }
    return fields;
  }

  fields.addAll(FirestoreValueCodec.encodeFields({
    'details': details, 'poster': poster, 'rating': _rating, 'tags': _tags,
  }));
  switch (i % 6) {
    case 0:
      // Three canonical mapValue rows; absent arrayValue each.
      break;
    case 1:
      fields['details'] = {
        'arrayValue': 42,
        'mapValue': _mapWrapper(details),
      };
      fields['poster'] = {
        'arrayValue': [1, 2],
        'mapValue': _mapWrapper(poster),
      };
      fields['rating'] = {'arrayValue': false, 'mapValue': 3.25};
    case 2:
      fields['details'] = {
        'arrayValue': <String, dynamic>{},
        'mapValue': _mapWrapper(details),
      };
      // Nonempty array wrapper has priority even without a usable values
      // list. It must mask the valid poster map rather than fall through.
      fields['poster'] = {
        'arrayValue': {'ignored': true},
        'mapValue': _mapWrapper(poster),
      };
      // Empty array wrapper falls through to a map; a map is not tags.
      fields['tags'] = {
        'arrayValue': <String, dynamic>{},
        'mapValue': _mapWrapper({'value': 'Wrong tag'}),
      };
    case 3:
      fields['details'] = {
        'arrayValue': '{}',
        'mapValue': jsonEncode(_mapWrapper(details)),
      };
      fields['poster'] = {
        'mapValue': jsonEncode(_mapWrapper(poster)),
      };
      fields['rating'] = {
        'arrayValue': 'not JSON',
        'mapValue': jsonEncode(_mapWrapper(_rating)),
      };
      fields['tags'] = {
        'arrayValue': jsonEncode(_arrayWrapper(_tags)),
      };
    case 4:
      // Earlier primitive arms still win over every composite alias.
      fields['details'] = {
        'stringValue': jsonEncode(details),
        'arrayValue': {'ignored': true},
        'mapValue': _mapWrapper({'year': 9999}),
      };
      fields['poster'] = {
        'stringValue': jsonEncode(poster),
        'mapValue': _mapWrapper({'large': 'wrong'}),
      };
      fields['rating'] = {
        'stringValue': jsonEncode(_rating),
        'arrayValue': _arrayWrapper([1]),
      };
      fields['tags'] = {
        'nullValue': null,
        'arrayValue': _arrayWrapper(['Wrong tag']),
      };
    case 5:
      fields['details'] = {'arrayValue': null, 'mapValue': null};
      fields['poster'] = {'mapValue': 'not JSON'};
      fields['rating'] = {
        'arrayValue': '[]',
        'mapValue': _mapWrapper(_rating),
      };
      fields['tags'] = {
        'arrayValue': {
          'values': [
            ...(_arrayWrapper(_tags)['values'] as List<dynamic>),
            {'mapValue': _mapWrapper({'not_tag': 'ignored'})},
            {'arrayValue': false, 'mapValue': 42},
          ],
        },
      };
  }
  return fields;
}

class _ValuesKey {
  @override
  String toString() => 'values';
}

// Typed custom maps already bypass _map at the read boundary. Preserve their
// direct field lookup rather than forcing any new normalization. This custom
// field map deliberately differs from its entries.
class _FieldsView extends MapView<String, dynamic> {
  _FieldsView(Map<String, dynamic> actual)
      : _actual = actual,
        super({'fields': FirestoreValueCodec.encodeFields({'year': 9999})});

  final Map<String, dynamic> _actual;
  int fieldReads = 0;

  @override
  dynamic operator [](Object? key) {
    if (key == 'fields') {
      fieldReads++;
      return _actual;
    }
    return super[key];
  }
}

class _SeedFixture {
  _SeedFixture({this.equivalent = false, this.custom = false}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    if (custom) {
      // Real NDJSON response passes through Dio. Then inject the authorized
      // test-only custom/non-string-key legacy map shapes in decoded data.
      dio.interceptors.add(InterceptorsWrapper(onResponse: (response, handler) {
        final raw = response.data as String;
        final rows = const LineSplitter().convert(raw).map(jsonDecode).toList();
        final found = (rows.first as Map<String, dynamic>)['found']
            as Map<String, dynamic>;
        final fields = found['fields'] as Map<String, dynamic>;
        final details = fields['details'] as Map<String, dynamic>;
        lastView = _FieldsView(FirestoreValueCodec.encodeFields(_details(0)));
        details['mapValue'] = lastView;
        final tags = fields['tags'] as Map<String, dynamic>;
        tags['arrayValue'] = <Object?, Object?>{
          'values': [FirestoreValueCodec.encode('Wrong tag')],
          _ValuesKey(): _arrayWrapper(_tags)['values'],
        };
        response.data = rows;
        handler.next(response);
      }));
    }
    provider = _provider(dio);
  }

  final bool equivalent;
  final bool custom;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  _FieldsView? lastView;
  String nextResponse = 'ok';

  ResponseBody _respond(RequestOptions request) {
    _auth(request);
    expect(request.method, 'POST');
    expect(request.uri.path, endsWith('/documents:batchGet'));
    expect(request.responseType, ResponseType.plain);
    final body = request.data as Map<String, dynamic>;
    final names = (body['documents'] as List<dynamic>).cast<String>();
    final ids = [
      for (final name in names) int.parse(name.split('/').last.substring(10)),
    ];
    expect(names, [for (final i in ids) _seedDoc(i)]);
    expect(body, {
      'documents': names,
      'mask': {'fieldPaths': _seedMask},
    });
    final mode = nextResponse;
    nextResponse = 'ok';
    if (mode == 'http_denied') {
      return firestoreNdjson([
        {'error': {'code': 403, 'status': 'PERMISSION_DENIED'}},
      ], status: 403);
    }
    if (mode == 'terminal_denied') {
      return firestoreNdjson([
        {'status': 'PERMISSION_DENIED', 'code': 7},
      ]);
    }
    return firestoreNdjson([
      for (final i in ids.reversed)
        {
          'found': {
            'name': _seedDoc(i),
            'fields': _seedFields(i, equivalent: equivalent),
          },
        },
      {'readTime': '2026-12-29T20:00:00Z'},
      if (mode == 'partial_denied')
        {'status': 'PERMISSION_DENIED', 'code': 7},
    ]);
  }
}

void _checkSeed(MultimediaItem seed, int i) {
  expect(seed.title, 'Title $i');
  expect(seed.description, 'Story & detail $i');
  expect(seed.bannerUrl, 'https://art.invalid/banner-$i.webp');
  expect(seed.syncData?['existing'], 'kept');
  expect(seed.episodeBadge, '12');
  expect(seed.episodes, isNull);
  expect(seed.syncData?['awStudio'], isNull);
  if (i % 6 == 5) {
    expect(seed.status, ShowStatus.upcoming);
    expect(seed.year, isNull);
    expect(seed.syncData?['malId'], isNull);
  } else {
    expect(seed.status, ShowStatus.completed);
    expect(seed.year, 2024);
    expect(seed.contentRating, '+13');
    expect(seed.syncData?['malId'], '34567');
  }
  expect(seed.fullPosterUrl, i % 6 == 2 || i % 6 == 5
      ? 'https://art.invalid/poster-$i.webp'
      : 'https://art.invalid/full-$i.webp');
  expect(seed.syncData?['awScore'], i % 6 == 1 ? null : '8.4');
  expect(seed.tags, i % 6 == 2 || i % 6 == 4 ? ['Original tag'] : _tags);
}

List<Map<String, dynamic>> _seedJson(
  _SeedFixture fixture,
  List<MultimediaItem> cards,
) => [
  for (final card in cards) fixture.provider.cachedDetailsSeed(card)!.toJson(),
];

void main() {
  test('three actual canonical episode pages avoid absent composite probes', () async {
    final adapter = FirestoreWireAdapter((request) {
      _auth(request);
      expect(request.method, 'GET');
      expect(request.uri.path, endsWith('/anime_list/localized/episodes'));
      expect(request.uri.queryParameters['pageSize'], '1000');
      expect(request.uri.queryParametersAll['mask.fieldPaths'], _episodeMask);
      final page = switch (request.uri.queryParameters['pageToken']) {
        null => 0,
        'page + / % 1' => 1,
        'page + / % 2' => 2,
        _ => throw StateError('Unexpected token'),
      };
      return _wire({
        'documents': [
          for (var n = page * 1000 + 1; n <= (page + 1) * 1000; n++)
            _episodeDocument(n),
        ],
        if (page < 2) 'nextPageToken': 'page + / % ${page + 1}',
      });
    });
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final provider = _provider(dio);
    final before = provider.debugMapNormalizations;
    final beforeEmpty = _emptyReads(provider);
    const url = 'https://animewitcher.com/watch/localized';
    final episodes = await provider.getEpisodes(url);
    final maps = provider.debugMapNormalizations - before;
    expect(maps, _stock ? 6003 : _localizedTitleStock ? 3003 : 3);
    _expectWork(provider, beforeEmpty, 3000, 'canonical');
    final actual = episodes.map((e) => e.toJson()).toList();
    expect(actual, [
      for (var n = 1; n <= 3000; n++) _episodeExpected(n).toJson(),
    ]);
    expect(adapter.requests, hasLength(3));
    expect(() => episodes.add(episodes.first), throwsUnsupportedError);
    final reread = await provider.getEpisodes(url);
    expect(reread.map((e) => e.toJson()).toList(), actual);
    final intros = <Object?>[];
    for (final n in [1, 50, 1000, 3000]) {
      final intro = await provider.getEpisodeIntro('localized|${_episodeId(n)}');
      expect(intro, n % 50 == 0 ? (start: 12, end: 101) : null);
      intros.add(intro == null ? null : [intro.start, intro.end]);
    }
    expect(provider.debugMapNormalizations - before, maps);
    _expectWork(provider, beforeEmpty, 3000, 'canonical_warm');
    expect(adapter.requests, hasLength(3));
    debugPrintSynchronously(
      'FIRESTORE_COMPOSITE_EPISODES stock=$_stock rows=${actual.length} '
      'map_calls=$maps requests=${adapter.requests.length} '
      'json_sha=${_digest([actual, intros])} request_sha=${_requestDigest(adapter)}',
    );
  });

  test('masked composite children retain exact array-first and legacy precedence', () async {
    final mixed = _SeedFixture();
    final equivalent = _SeedFixture(equivalent: true);
    addTearDown(mixed.dio.close);
    addTearDown(equivalent.dio.close);
    final cards = List.generate(30, _card);
    final before = _emptyReads(mixed.provider);
    await mixed.provider.prefetchDetailsSeeds(cards);
    await equivalent.provider.prefetchDetailsSeeds(cards);
    _expectWork(mixed.provider, before, 75, 'masked');
    expect(mixed.adapter.requests, hasLength(1));
    expect(equivalent.adapter.requests, hasLength(1));
    expect(mixed.adapter.requests.single.data, equivalent.adapter.requests.single.data);
    final actual = _seedJson(mixed, cards);
    expect(actual, _seedJson(equivalent, cards));
    for (var i = 0; i < cards.length; i++) {
      _checkSeed(mixed.provider.cachedDetailsSeed(cards[i])!, i);
    }
    final after = _emptyReads(mixed.provider);
    await mixed.provider.prefetchDetailsSeeds(cards);
    expect(_seedJson(mixed, cards), actual);
    expect(_emptyReads(mixed.provider), after);
    expect(mixed.adapter.requests, hasLength(1));
    debugPrintSynchronously(
      'FIRESTORE_COMPOSITE_MASKED stock=$_stock rows=30 requests=1 '
      'json_sha=${_digest(actual)} '
      'request_sha=${_requestDigest(mixed.adapter)}',
    );
  });

  test('typed custom fields and non-string-key wrapper normalization remain exact', () async {
    final f = _SeedFixture(custom: true);
    addTearDown(f.dio.close);
    final before = _emptyReads(f.provider);
    final seed = (await f.provider.loadDetailsSeed(_card(0)))!;
    _checkSeed(seed, 0);
    expect(f.lastView!.fieldReads, 1);
    expect(f.adapter.requests, hasLength(1));
    _expectWork(f.provider, before, 3, 'custom');
    final result = seed.toJson();
    expect(f.provider.cachedDetailsSeed(_card(0))?.toJson(), result);
    expect(f.lastView!.fieldReads, 1);
    expect(f.adapter.requests, hasLength(1));
    debugPrintSynchronously(
      'FIRESTORE_COMPOSITE_CUSTOM stock=$_stock json_sha=${_digest(result)} '
      'request_sha=${_requestDigest(f.adapter)}',
    );
  });

  test('denied and partial terminal masked streams remain unpublished and retry', () async {
    final f = _SeedFixture();
    addTearDown(f.dio.close);
    final card = _card(0);
    final before = _emptyReads(f.provider);
    for (final mode in ['http_denied', 'terminal_denied', 'partial_denied']) {
      f.nextResponse = mode;
      expect(await f.provider.loadDetailsSeed(card), isNull);
      expect(f.provider.cachedDetailsSeed(card), isNull);
    }
    // The old batch decoder may have decoded the valid row preceding a
    // terminal error, but it must never publish it. Both versions retry.
    final retryBefore = _emptyReads(f.provider);
    final seed = (await f.provider.loadDetailsSeed(card))!;
    _checkSeed(seed, 0);
    expect(f.adapter.requests, hasLength(4));
    for (final request in f.adapter.requests.skip(1)) {
      expect(request.data, f.adapter.requests.first.data);
    }
    _expectWork(f.provider, retryBefore, 3, 'fresh_retry');
    _expectWork(f.provider, before, 6, 'denied_then_retry');
    expect(f.provider.cachedDetailsSeed(card)?.toJson(), seed.toJson());
    expect(f.adapter.requests, hasLength(4));
    debugPrintSynchronously(
      'FIRESTORE_COMPOSITE_RETRY stock=$_stock requests=4 '
      'json_sha=${_digest(seed.toJson())} '
      'request_sha=${_requestDigest(f.adapter)}',
    );
  });
}
