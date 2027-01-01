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

const _stock = bool.fromEnvironment('AW_EPISODE_LOCALIZED_TITLE_MAP_STOCK');
const _prefix =
    'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/';
const _mask = <String>[
  'doc_id', 'id', 'episode_id', 'name', 'episode_name', 'episodeName',
  'episode_number', 'episodeNumber', 'episode', 'ep', 'number',
  'sortOrder', 'sort_order', 'sort', 'title_translated', 'titleTranslated',
  'title_ar', 'titleAr', 'arabic_title', 'arabicTitle', 'title_en', 'titleEn',
  'title_english', 'titleEnglish', 'english_title', 'englishTitle',
  'episode_title', 'episodeTitle', 'title', 'thumb_uri', 'image', 'image_url',
  'poster', 'filler', 'is_filler', 'isFiller', 'intro',
];

String _id(int n) => 'ep-${n.toString().padLeft(4, '0')}';
String _url(String name) => 'https://animewitcher.com/watch/$name';
String _watch(String name, String id) => '$name|$id';
String _label(int n, int last) =>
    n == last ? 'الحلقة $n والأخيرة' : 'الحلقة $n';
String _poster(int n) => 'https://fixture.invalid/episode-$n.webp';
String _title(int n, int revision) => 'عنوان $n & قصة revision $revision';

Map<String, dynamic> _row(
  int n,
  int last, [
  Map<String, dynamic> titles = const {},
]) => {
  'doc_id': _id(n),
  'episode_number': n,
  'sort_order': n,
  'name': _label(n, last),
  'thumb_uri': _poster(n),
  'filler': n % 17 == 0,
  ...titles,
};

Map<String, dynamic> _summaryRow(int n, int revision) => _row(
  n,
  1000,
  {
    'title_translated': {
      'ar': '<b>عنوان $n &amp; قصة revision $revision</b>',
      'ar-SA': null,
      'en': 'Ignored English $n',
      'native': null,
    },
  },
);

Map<String, dynamic> _document(
  String anime,
  int n,
  Map<String, dynamic> fields,
) => {
  'name': '$_prefix$anime/episodes/${_id(n)}',
  'fields': FirestoreValueCodec.encodeFields(fields),
};

Episode _expected(String anime, int n, int last, String title) => Episode(
  name: title,
  url: _watch(anime, _id(n)),
  season: 1,
  episode: n,
  serverName: _label(n, last),
  serverNumber: '$n',
  posterUrl: _poster(n),
  isFiller: n % 17 == 0,
  isFinal: n == last,
);

ResponseBody _wire(Object body) => ResponseBody.fromString(
  jsonEncode(body),
  200,
  headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
);

String _sha(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

List<Map<String, dynamic>> _json(Iterable<Episode> rows) =>
    rows.map((row) => row.toJson()).toList();

class _CustomCounts {
  int initialMaps = 0;
  int normalizedMaps = 0;
  int alteredGetterReads = 0;
}

/// A custom decoder's normalized map may retain nonstandard getters.
/// It must still undergo original _map at the localized-title boundary.
class _NormalizedLocale<K, V> extends MapView<K, V> {
  _NormalizedLocale(this._backing, this.counts) : super(_backing);
  final Map<K, V> _backing;
  final _CustomCounts counts;

  @override
  V? operator [](Object? key) {
    if (key == 'ar') {
      counts.alteredGetterReads++;
      return 'Wrong if a custom getter bypasses normalization' as V;
    }
    return _backing[key];
  }

  @override
  Map<K2, V2> map<K2, V2>(MapEntry<K2, V2> Function(K, V) convert) {
    counts.normalizedMaps++;
    return _backing.map(convert);
  }
}

class _ReturningLocale extends MapView<String, dynamic> {
  _ReturningLocale(this._backing, this.counts) : super(_backing);
  final Map<String, dynamic> _backing;
  final _CustomCounts counts;

  @override
  Map<K2, V2> map<K2, V2>(MapEntry<K2, V2> Function(String, dynamic) convert) {
    counts.initialMaps++;
    return _NormalizedLocale<K2, V2>(_backing.map(convert), counts);
  }
}

class _LocaleKey {
  @override
  String toString() => 'ar';
}

const _mixedTitles = <Map<String, dynamic>>[
  {'title_translated': {'ar': ' <b>عنوان 1</b> ', 'en': 'Ignored'}},
  {'title_translated': {'ar': null, 'ar-SA': ' ', 'arabic': 'عنوان ثاني'}},
  {'title_translated': {'ar': 'الحلقة 3', 'en': 'Wrong inner alias'},
    'title_en': 'Real title 3'},
  {'title_ar': {'zz': null, 'ja': '未知'}},
  {'title_ar': {'ar': {'foo': 'bar'}}},
  {'title_ar': {'ar': ['alpha', 'beta']}},
  {'title_ar': {'ar': 17}, 'title_en': 'Numeric fallback'},
  {'title_ar': {'ar': false}},
  {'title_translated': <String, dynamic>{}, 'title_en': 'After empty'},
  {'title_translated': {'ar': null, 'en': null}, 'title': 'All null fallback'},
  {'title_translated': {'ar': 'Placeholder replaced by custom decoder'}},
  {'title_translated': {'ar': 'Placeholder replaced by collision'}},
  {'title_en': '<b>Plain &amp; title</b>'},
  {'title_translated': 42, 'title_en': 'Scalar alias fallback'},
];

const _mixedExpected = [
  'عنوان 1',
  'عنوان ثاني',
  'Real title 3',
  '未知',
  '{foo: bar}',
  '[alpha, beta]',
  'Numeric fallback',
  'false',
  'After empty',
  'All null fallback',
  'Normalized custom title',
  'Correct collision title',
  'Plain & title',
  'Scalar alias fallback',
];

List<Object?> _legacySummary() => [
  null,
  false,
  jsonEncode({
    'doc_id': 'json-3',
    'episode_number': 3,
    'name': 'الحلقة 3',
    'title_translated': {'ar': '<b>Decoded &amp; local</b>', 'en': null},
  }),
  {
    'doc_id': 'raw-special',
    'episode_number': 0,
    'name': 'مدبلج',
    'title_translated': {'ar': null, 'custom': '<b>Movie</b>'},
  },
  {
    'doc_id': 'bool-5',
    'episode_number': 5,
    'name': 'الحلقة 5',
    'title_ar': {'ar': false},
  },
];

class _Fixture {
  _Fixture() {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    dio.interceptors.add(InterceptorsWrapper(
      onResponse: (response, handler) {
        final path = response.requestOptions.uri.path;
        if (path.endsWith('/anime_list/mixed-title/episodes')) {
          final data = response.data as Map<String, dynamic>;
          final docs = data['documents'] as List<dynamic>;
          final customFields =
              (docs[10] as Map<String, dynamic>)['fields'] as Map<String, dynamic>;
          final collisionFields =
              (docs[11] as Map<String, dynamic>)['fields'] as Map<String, dynamic>;
          // Existing geoPointValue legacy branch normalizes via _map.
          // Inject unusual local decoded envelopes to prove the localized
          // title boundary retains the original custom map conversion.
          customFields['title_translated'] = {
            'geoPointValue': _ReturningLocale(
              {'ar': 'Normalized custom title', 'en': 'Ignored custom'},
              custom,
            ),
          };
          collisionFields['title_translated'] = {
            'geoPointValue': <Object?, Object?>{
              'ar': 'Discarded collision',
              _LocaleKey(): 'Correct collision title',
            },
          };
        }
        if (path.endsWith('/anime_list/summary-localized/episodes_summery/summery')) {
          final data = response.data as Map<String, dynamic>;
          final fields = data['fields'] as Map<String, dynamic>;
          final episodes = fields['episodes'] as Map<String, dynamic>;
          final array = episodes['arrayValue'] as Map<String, dynamic>;
          final rows = array['values'] as List<dynamic>;
          final first = rows.first as Map<String, dynamic>;
          final mapValue = first['mapValue'] as Map<String, dynamic>;
          final row = mapValue['fields'] as Map<String, dynamic>;
          final localized = row['title_translated'] as Map<String, dynamic>;
          final localizedMap = localized['mapValue'] as Map<String, dynamic>;
          firstLocaleWire = localizedMap['fields'] as Map<String, dynamic>;
        }
        handler.next(response);
      },
    ));
    provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(MemoryStorageService()),
      algoliaSearchApiKey: '',
    );
  }

  int revision = 0;
  final custom = _CustomCounts();
  Map<String, dynamic>? firstLocaleWire;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;

  ResponseBody _respond(RequestOptions request) {
    expect(request.method, 'GET');
    expect(request.uri.host, 'firestore.googleapis.com');
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    final path = request.uri.path;
    if (path.endsWith('/episodes')) {
      expect(request.uri.queryParameters['pageSize'], '1000');
      expect(request.uri.queryParametersAll['mask.fieldPaths'], _mask);
      expect(request.uri.queryParameters.containsKey('pageToken'), isFalse);
      if (path.endsWith('/anime_list/mixed-title/episodes')) {
        return _wire({
          'documents': [
            for (var n = 1; n <= _mixedTitles.length; n++)
              _document('mixed-title', n, _row(n, _mixedTitles.length, _mixedTitles[n - 1])),
          ],
        });
      }
      expect(
        path.endsWith('/anime_list/summary-localized/episodes') ||
            path.endsWith('/anime_list/legacy-localized/episodes'),
        isTrue,
      );
      return _wire({'documents': []});
    }
    expect(request.uri.query, isEmpty);
    if (path.endsWith('/anime_list/summary-localized/episodes_summery/summery')) {
      return _wire({
        'fields': FirestoreValueCodec.encodeFields({
          'episodes': [for (var n = 1; n <= 1000; n++) _summaryRow(n, revision)],
        }),
      });
    }
    if (path.endsWith('/anime_list/legacy-localized/episodes_summery/summery')) {
      return _wire({
        'fields': FirestoreValueCodec.encodeFields({'episodes': _legacySummary()}),
      });
    }
    if (path.endsWith('/anime_list/summary-localized/episodes/ep-0050')) {
      return _wire({
        'name': '${_prefix}summary-localized/episodes/ep-0050',
        'fields': FirestoreValueCodec.encodeFields({
          'intro': {'1_start': 12, '2_end': 101, 'future_field': 'unchanged'},
        }),
      });
    }
    if (path.endsWith('/anime_list/summary-localized/episodes/ep-0051')) {
      return _wire({
        'name': '${_prefix}summary-localized/episodes/ep-0051',
        'fields': FirestoreValueCodec.encodeFields({'name': 'No intro'}),
      });
    }
    fail('Unexpected fixture request: ${request.uri}');
  }

  List<Object?> get trace => [
    for (final request in adapter.requests)
      {
        'method': request.method,
        'url': request.uri.toString(),
        'accept': request.headers['Accept'],
        'authorization': request.headers['Authorization'],
        'data': request.data,
      },
  ];
}

void main() {
  test('1000 actual localized summary rows keep exact titles and avoid ordinary map copies',
      () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final p = f.provider;
    const anime = 'summary-localized';
    final url = _url(anime);
    final before = p.debugMapNormalizations;
    final beforeHtml = p.debugHtmlDecodeCalls;
    final rows = await p.getEpisodes(url);
    final maps = p.debugMapNormalizations - before;
    final html = p.debugHtmlDecodeCalls - beforeHtml;
    expect(maps, _stock ? 1002 : 2);
    expect(html, 1000);
    final actual = _json(rows);
    expect(actual, _json([
      for (var n = 1; n <= 1000; n++) _expected(anime, n, 1000, _title(n, 0)),
    ]));
    expect(f.adapter.requests, hasLength(2));
    expect(() => rows.add(rows.first), throwsUnsupportedError);

    // Mutating an adapter's old raw wire map must not affect warm records.
    f.firstLocaleWire!['ar'] = {'stringValue': 'Mutated old transport value'};
    final warm = await p.getEpisodes(url);
    expect(_json(warm), actual);
    expect(identical(warm.first, rows.first), isFalse);
    expect(p.debugMapNormalizations - before, maps);
    expect(p.debugHtmlDecodeCalls - beforeHtml, html);
    expect(f.adapter.requests, hasLength(2));

    // Summary is not authoritative intro: exact selected-episode GET still
    // resolves both actual intro and legitimate no-intro document.
    final intro = await p.getEpisodeIntro(_watch(anime, _id(50)));
    final none = await p.getEpisodeIntro(_watch(anime, _id(51)));
    expect(intro, (start: 12, end: 101));
    expect(none, isNull);
    expect(f.adapter.requests, hasLength(4));

    p.invalidateDetailCaches(url);
    f.revision = 1;
    final beforeFresh = p.debugMapNormalizations;
    final beforeFreshHtml = p.debugHtmlDecodeCalls;
    final fresh = await p.getEpisodes(url);
    final freshMaps = p.debugMapNormalizations - beforeFresh;
    final freshHtml = p.debugHtmlDecodeCalls - beforeFreshHtml;
    expect(freshMaps, _stock ? 1002 : 2);
    expect(freshHtml, 1000);
    expect(_json(fresh), _json([
      for (var n = 1; n <= 1000; n++) _expected(anime, n, 1000, _title(n, 1)),
    ]));
    expect(rows.first.name, _title(1, 0));
    expect(fresh.first.name, _title(1, 1));
    expect(f.adapter.requests, hasLength(6));
    expect(f.adapter.requests.map((r) => r.uri.path), [
      '/v1/$_prefix$anime/episodes',
      '/v1/$_prefix$anime/episodes_summery/summery',
      '/v1/$_prefix$anime/episodes/ep-0050',
      '/v1/$_prefix$anime/episodes/ep-0051',
      '/v1/$_prefix$anime/episodes',
      '/v1/$_prefix$anime/episodes_summery/summery',
    ]);
    final verifiedIntro = intro!;
    debugPrintSynchronously(
      'LOCALIZED_TITLE_SUMMARY stock=$_stock maps=$maps fresh_maps=$freshMaps '
      'html=$html fresh_html=$freshHtml requests=${f.adapter.requests.length} '
      'dto_sha=${_sha([actual, _json(fresh), [verifiedIntro.start, verifiedIntro.end], none])} '
      'request_sha=${_sha(f.trace)}',
    );
  });

  test('mixed localized maps, custom getters and malformed alias values preserve original normalization',
      () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final p = f.provider;
    const anime = 'mixed-title';
    final before = p.debugMapNormalizations;
    final beforeHtml = p.debugHtmlDecodeCalls;
    final rows = await p.getEpisodes(_url(anime));
    final maps = p.debugMapNormalizations - before;
    final html = p.debugHtmlDecodeCalls - beforeHtml;
    // 12 locale-map reads, two legacy geo wrappers, one response root.
    // Retain four complex/non-string locale maps and the custom map.
    expect(maps, _stock ? 15 : 8);
    expect(html, 17);
    final actual = _json(rows);
    expect(actual, _json([
      for (var n = 1; n <= _mixedExpected.length; n++)
        _expected(anime, n, _mixedExpected.length, _mixedExpected[n - 1]),
    ]));
    expect(f.custom.initialMaps, 1);
    expect(f.custom.normalizedMaps, 1);
    expect(f.custom.alteredGetterReads, 0);
    expect(f.adapter.requests, hasLength(1));
    expect(_json(await p.getEpisodes(_url(anime))), actual);
    expect(p.debugMapNormalizations - before, maps);
    expect(p.debugHtmlDecodeCalls - beforeHtml, html);
    expect(f.custom.normalizedMaps, 1);
    debugPrintSynchronously(
      'LOCALIZED_TITLE_MIXED stock=$_stock maps=$maps html=$html '
      'custom_maps=${f.custom.initialMaps}/${f.custom.normalizedMaps} '
      'altered_getters=${f.custom.alteredGetterReads} requests=${f.adapter.requests.length} '
      'dto_sha=${_sha(actual)} request_sha=${_sha(f.trace)}',
    );
  });

  test('legacy JSON string and scalar summary rows preserve exact localized fallbacks',
      () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final p = f.provider;
    const anime = 'legacy-localized';
    final before = p.debugMapNormalizations;
    final beforeHtml = p.debugHtmlDecodeCalls;
    final rows = await p.getEpisodes(_url(anime));
    final maps = p.debugMapNormalizations - before;
    final html = p.debugHtmlDecodeCalls - beforeHtml;
    // Two response roots + three legacy row normalizations. Two ordinary
    // localized maps disappear; bool locale still uses original _map.
    expect(maps, _stock ? 8 : 6);
    expect(html, 3);
    final actual = _json(rows);
    expect(actual, _json([
      Episode(name: '', url: '$anime|001', season: 1, episode: 1),
      Episode(name: '', url: '$anime|002', season: 1, episode: 2),
      Episode(
        name: 'Decoded & local', url: '$anime|json-3', season: 1,
        episode: 3, serverName: 'الحلقة 3', serverNumber: '3',
      ),
      Episode(
        name: 'Movie', url: '$anime|raw-special', season: 1, episode: 0,
        serverName: 'مدبلج', serverNumber: '0', dubStatus: DubStatus.dubbed,
      ),
      Episode(
        name: 'false', url: '$anime|bool-5', season: 1, episode: 5,
        serverName: 'الحلقة 5', serverNumber: '5',
      ),
    ]));
    expect(f.adapter.requests, hasLength(2));
    expect(_json(await p.getEpisodes(_url(anime))), actual);
    expect(p.debugMapNormalizations - before, maps);
    expect(p.debugHtmlDecodeCalls - beforeHtml, html);
    debugPrintSynchronously(
      'LOCALIZED_TITLE_LEGACY stock=$_stock maps=$maps html=$html '
      'requests=${f.adapter.requests.length} '
      'dto_sha=${_sha(actual)} request_sha=${_sha(f.trace)}',
    );
  });
}
