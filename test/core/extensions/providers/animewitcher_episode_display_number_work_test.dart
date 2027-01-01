import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart'
    show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/utils/episode_label.dart'
    show rawEpisodeNumberForDisplay;
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously, kIsWeb;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_EPISODE_DISPLAY_INTEGER_STOCK');
const _show = 'display-number-show';
const _url = 'https://animewitcher.com/watch/$_show';
const _root =
    'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/$_show/episodes/';
const _mask = <String>[
  'doc_id', 'id', 'episode_id', 'name', 'episode_name', 'episodeName',
  'episode_number', 'episodeNumber', 'episode', 'ep', 'number',
  'sortOrder', 'sort_order', 'sort', 'title_translated', 'titleTranslated',
  'title_ar', 'titleAr', 'arabic_title', 'arabicTitle', 'title_en', 'titleEn',
  'title_english', 'titleEnglish', 'english_title', 'englishTitle',
  'episode_title', 'episodeTitle', 'title', 'thumb_uri', 'image',
  'image_url', 'poster', 'filler', 'is_filler', 'isFiller', 'intro',
];

class _Case {
  const _Case(this.fields, this.number, this.raw);
  final Map<String, dynamic> fields;
  final int number;
  final String? raw;
}

List<_Case> _cases() => [
  const _Case({'episode_number': 0}, 0, '0'),
  _Case({'episode_number': int.parse('-9223372036854775808')},
      int.parse('-9223372036854775808'), '-9223372036854775808'),
  _Case({'episode_number': int.parse('9223372036854775807')},
      int.parse('9223372036854775807'), '9223372036854775807'),
  const _Case({'episode_number': -7}, -7, '-7'),
  const _Case({'episodeNumber': 42}, 42, '42'),
  const _Case({'episode_number': 'invalid', 'episodeNumber': 11}, 11, '11'),
  const _Case({'episode_number': ' ٠١٢ '}, 12, ' ٠١٢ '),
  // The primary display alias can be fractional even when the identity
  // parser uses the next integer alias. Keep them independent.
  const _Case({'episode_number': ' ٠١٢٫٥ ', 'episodeNumber': 16},
      16, ' ٠١٢٫٥ '),
  const _Case({'episode_number': 4.5}, 4, '4.5'),
  const _Case({'episode_number': -0.0}, 0, '-0.0'),
  _Case({'episode_number': 1e21, 'episodeNumber': '5'}, (1e21).toInt(), '5'),
  const _Case({'episode_number': '--2', 'episodeNumber': true, 'episode': 3},
      3, '3'),
  const _Case({
    'episode_number': '  ',
    'episodeNumber': {'unsupported': 'map'},
    'episode': 'NaN', 'ep': '1e3', 'number': -4,
  }, -4, '-4'),
  const _Case({
    'episode_number': null, 'episodeNumber': false, 'episode': {'a': 1},
  }, 14, null), // Canonical episode-14 id is last-resort numeric identity.
  const _Case({
    'episode_number': 'abc', 'episodeNumber': ' +3 ',
    'episode': '۰۵،۵', 'ep': '０５', 'number': '-۲',
  }, -2, '-۲'),
  const _Case({'episode_number': 123.0}, 123, '123.0'),
  const _Case({}, 0, null), // Nonnumeric variant id, no alias supplied.
  // Row 17 is injected as a geoPoint wrapper with a nested custom object.
  // The identity pass stringifies the Map once, the display helper rejects
  // it as non-num/non-String and then accepts the secondary int.
  const _Case({'episode_number': {'probe': 'placeholder'}, 'episodeNumber': 19},
      19, '19'),
];

String _id(int i) => i == 16 ? 'variant-17' : 'episode-${i + 1}';
String _label(int i) => 'الحلقة ${i + 1}';
String _title(int i) => 'عنوان ${i + 1}';
String _poster(int i) => 'https://fixture.invalid/episode-$i.webp';

Map<String, dynamic> _document(int i, _Case example, {bool injectCustom = false}) {
  final fields = FirestoreValueCodec.encodeFields({
    'doc_id': _id(i),
    'name': _label(i),
    'title_ar': _title(i),
    'sort_order': i + 1,
    'thumb_uri': _poster(i),
    'filler': i == 3,
    ...example.fields,
    if (i % 3 == 0) 'intro': {'1_start': i + 1, '2_end': i + 101},
  });
  if (injectCustom) {
    fields['episode_number'] = {'geoPointValue': {'probe': 'placeholder'}};
  }
  return {'name': '$_root${_id(i)}', 'fields': fields};
}

Episode _expected(int i, _Case example) => Episode(
  name: _title(i), url: '$_show|${_id(i)}',
  season: 1, episode: example.number,
  serverName: _label(i), serverNumber: example.raw,
  posterUrl: _poster(i), isFiller: i == 3,
);

class _ObservedValue {
  int calls = 0;
  @override
  String toString() {
    calls++;
    return '124';
  }
}

class _Fixture {
  _Fixture({this.mixed = false}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    if (mixed) {
      dio.interceptors.add(InterceptorsWrapper(onResponse: (response, handler) {
        if (response.statusCode == 200 &&
            response.requestOptions.uri.path.endsWith('/episodes')) {
          final body = response.data as Map<String, dynamic>;
          final documents = body['documents'] as List<dynamic>;
          final last = documents.last as Map<String, dynamic>;
          final fields = last['fields'] as Map<String, dynamic>;
          final wrapper = fields['episode_number'] as Map<String, dynamic>;
          final geo = wrapper['geoPointValue'] as Map<String, dynamic>;
          geo['probe'] = observed;
        }
        handler.next(response);
      }));
    }
    provider = AnimeWitcherNativeProvider(
      dio, SettingsRepository(MemoryStorageService()),
    );
  }

  final bool mixed;
  final observed = _ObservedValue();
  final bodies = <String>[];
  String? bad;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;

  ResponseBody _respond(RequestOptions request) {
    expect(request.method, 'GET');
    expect(request.uri.host, 'firestore.googleapis.com');
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    expect(request.uri.path, endsWith('/anime_list/$_show/episodes'));
    expect(request.uri.queryParameters['pageSize'], '1000');
    expect(request.uri.queryParameters['pageToken'], isNull);
    expect(request.uri.queryParametersAll['mask.fieldPaths'], _mask);
    final examples = mixed ? _cases() : [const _Case({'episode_number': 10}, 10, '10')];
    final docs = [
      for (var i = 0; i < examples.length; i++)
        _document(i, examples[i], injectCustom: mixed && i == 17),
    ];
    if (!mixed && bad != null) {
      final fields = docs.single['fields'] as Map<String, dynamic>;
      fields['episode_number'] = {'doubleValue': bad};
    }
    final json = jsonEncode({'documents': docs});
    bodies.add(json);
    return ResponseBody.fromString(
      json, 200,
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

String _sha(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

List<Map<String, dynamic>> _json(Iterable<Episode> rows) =>
    rows.map((row) => row.toJson()).toList();

// Temporary paired CI only: actual old helper admissions and regex probes.
List<int>? _work() => null;

void _expectWork(
  List<int>? before, int oldCalls, int newCalls, int oldScans, int newScans,
  String phase,
) {
  final after = _work();
  if (before == null || after == null) return;
  final calls = after[0] - before[0];
  final scans = after[1] - before[1];
  expect([calls, scans], _stock ? [oldCalls, oldScans] : [newCalls, newScans],
      reason: phase);
  debugPrintSynchronously(
    'EPISODE_DISPLAY_COUNT stock=$_stock phase=$phase '
    'validator_calls=$calls regex_scans=$scans',
  );
}

void _report(_Fixture f, String phase, Object? json) {
  debugPrintSynchronously(
    'EPISODE_DISPLAY_RESULT stock=$_stock phase=$phase '
    'requests=${f.adapter.requests.length} json_sha=${_sha(json)} '
    'request_sha=${f.requestSha} response_sha=${f.responseSha}',
  );
}

void main() {
  test('native decimal int display keeps exact aliases, raw text and numeric identity',
      () async {
    final examples = _cases();
    final f = _Fixture(mixed: true);
    addTearDown(f.dio.close);
    // Independently establish the unchanged original validator's result
    // for every selected wire alias. Do this BEFORE the measured provider.
    // For the injected custom map the helper rejects all maps identically.
    const aliases = ['episode_number', 'episodeNumber', 'episode', 'ep', 'number'];
    for (final example in examples) {
      String? expected;
      for (final alias in aliases) {
        expected = rawEpisodeNumberForDisplay(example.fields[alias]);
        if (expected != null) break;
      }
      expect(expected, example.raw);
    }
    final before = _work();
    final rows = await f.provider.getEpisodes(_url);
    final json = _json(rows);
    expect(json, _json([
      for (var i = 0; i < examples.length; i++) _expected(i, examples[i]),
    ]));
    expect(rows, hasLength(18));
    expect(f.observed.calls, 1);
    expect(f.adapter.requests, hasLength(1));
    // 40 actual original alias helper calls, 26 accepted type checks reaching
    // its regex; nine native ints skip both. Nulls/maps/bools still go through
    // the original type checks, not the regex.
    _expectWork(before, 40, 31, 26, 17, 'mixed');
    expect(_json(await f.provider.getEpisodes(_url)), json);
    final intros = <Object?>[];
    for (var i = 0; i < rows.length; i++) {
      final intro = await f.provider.getEpisodeIntro(rows[i].url);
      expect(intro, i % 3 == 0 ? (start: i + 1, end: i + 101) : null);
      intros.add(intro == null ? null : [intro.start, intro.end]);
    }
    expect(f.observed.calls, 1);
    expect(f.adapter.requests, hasLength(1));
    _expectWork(before, 40, 31, 26, 17, 'mixed_warm');
    _report(f, 'mixed', [json, intros, f.observed.calls]);
  }, skip: kIsWeb);

  test('nonfinite identity errors precede display validation and each retry remains fresh',
      () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final before = _work();
    for (final bad in ['NaN', 'Infinity', '-Infinity']) {
      f.bad = bad;
      await expectLater(f.provider.getEpisodes(_url), throwsUnsupportedError);
    }
    _expectWork(before, 0, 0, 0, 0, 'nonfinite_errors');
    expect(f.adapter.requests, hasLength(3));
    f.bad = null;
    final freshBefore = _work();
    final rows = await f.provider.getEpisodes(_url);
    final json = _json(rows);
    expect(json, _json([_expected(0, const _Case({'episode_number': 10}, 10, '10'))]));
    expect(f.adapter.requests, hasLength(4));
    _expectWork(freshBefore, 1, 0, 1, 0, 'fresh_retry');
    expect(_json(await f.provider.getEpisodes(_url)), json);
    expect(await f.provider.getEpisodeIntro(rows.single.url), (start: 1, end: 101));
    expect(f.adapter.requests, hasLength(4));
    _expectWork(freshBefore, 1, 0, 1, 0, 'fresh_retry_warm');
    _report(f, 'nonfinite_retry', json);
  }, skip: kIsWeb);
}
