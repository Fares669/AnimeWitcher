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

const _stock = bool.fromEnvironment('AW_EPISODE_MAP_COPY_STOCK');
const _base =
    'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/';
const _mask = <String>[
  'doc_id', 'id', 'episode_id', 'name', 'episode_name', 'episodeName',
  'episode_number', 'episodeNumber', 'episode', 'ep', 'number',
  'sortOrder', 'sort_order', 'sort', 'title_translated', 'titleTranslated',
  'title_ar', 'titleAr', 'arabic_title', 'arabicTitle', 'title_en',
  'titleEn', 'title_english', 'titleEnglish', 'english_title',
  'englishTitle', 'episode_title', 'episodeTitle', 'title', 'thumb_uri',
  'image', 'image_url', 'poster', 'filler', 'is_filler', 'isFiller', 'intro',
];

String _id(int i) => 'ep-${i.toString().padLeft(4, '0')}';
String _url(String anime) => 'https://animewitcher.com/watch/$anime';
String _watch(String anime, String id) =>
    '${Uri.encodeComponent(anime)}|${Uri.encodeComponent(id)}';
String _name(int i) =>
    i % 1000 == 0 ? 'الحلقة $i والأخيرة' : 'الحلقة $i';
String _poster(int i) => 'https://fixture.invalid/episode-$i.webp';

Map<String, dynamic> _fields(int i) => {
  'doc_id': _id(i),
  'episode_number': i,
  'sort_order': i,
  'name': _name(i),
  'title_en': 'Story $i',
  'thumb_uri': _poster(i),
  'filler': i % 17 == 0,
};

Map<String, dynamic> _document(String anime, int i) => {
  'name': '$_base$anime/episodes/${_id(i)}',
  'fields': FirestoreValueCodec.encodeFields({
    ..._fields(i),
    if (i % 50 == 0)
      'intro': {'1_start': 12, '2_end': 101, 'future_field': 'kept whole'},
  }),
};

Map<String, dynamic> _summary(Iterable<Object?> rows) => {
  'fields': FirestoreValueCodec.encodeFields({'episodes': rows.toList()}),
};

Episode _expected(String anime, int i) => Episode(
  name: 'Story $i',
  url: _watch(anime, _id(i)),
  season: 1,
  episode: i,
  posterUrl: _poster(i),
  isFiller: i % 17 == 0,
  isFinal: i % 1000 == 0,
  serverName: _name(i),
  serverNumber: '$i',
);

Episode _emptyRecord(String anime, int i) => Episode(
  name: '',
  url: _watch(anime, '$i'.padLeft(3, '0')),
  season: 1,
  episode: i,
);

List<Map<String, dynamic>> _json(Iterable<Episode> episodes) =>
    episodes.map((episode) => episode.toJson()).toList();

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

ResponseBody _wire(Object body, {int status = 200}) =>
    ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
    );

class _CountingMap extends MapView<String, dynamic> {
  _CountingMap(Map<String, dynamic> backing) : super(backing);
  int normalizations = 0;

  @override
  Map<K2, V2> map<K2, V2>(MapEntry<K2, V2> Function(String, dynamic) convert) {
    normalizations++;
    return super.map(convert);
  }
}

class _AliasKey {
  @override
  String toString() => 'name';
}

class _Fixture {
  _Fixture() {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    dio.interceptors.add(
      InterceptorsWrapper(onResponse: (response, handler) {
        final path = response.requestOptions.uri.pathSegments;
        if (response.statusCode == 200 && path.last == 'episodes') {
          final result = response.data as Map<String, dynamic>;
          final docs = result['documents'] as List<dynamic>;
          if (path[path.length - 2] == 'collection') {
            expect(docs.first.runtimeType, <String, dynamic>{}.runtimeType);
          }
          if (path[path.length - 2] == 'edge') {
            lastPlain = docs.first as Map<String, dynamic>;
            expect(lastPlain.runtimeType, <String, dynamic>{}.runtimeType);
            // Keep source order 1, 2, 3, 4, 5, 6. The custom row must still
            // invoke its original .map implementation exactly once.
            lastCustom = _CountingMap(_document('edge', 2));
            docs.insert(1, lastCustom!);
            // Stringification of a non-string key still collides with the
            // ordinary name entry; canonical intro identity must stay exact.
            docs.insert(3, <Object?, Object?>{
              ..._document('edge', 4),
              'name': '$_base' 'edge/episodes/wrong-name',
              _AliasKey(): '$_base' 'edge/episodes/${_id(4)}',
            });
          }
        }
        handler.next(response);
      }),
    );
    provider = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(MemoryStorageService()),
    );
  }

  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  _CountingMap? lastCustom;
  Map<String, dynamic>? lastPlain;
  bool deny = true;
  final List<String> traces = [];
  final masks = <List<String>>[];

  String get requestDigest => _digest([
    for (final request in adapter.requests)
      {
        'method': request.method,
        'url': request.uri.toString(),
        'authorization': request.headers['Authorization'],
        'accept': request.headers['Accept'],
      },
  ]);

  ResponseBody _respond(RequestOptions request) {
    expect(request.method, 'GET');
    expect(request.uri.host, 'firestore.googleapis.com');
    expect(request.headers['Authorization'], isNull);
    expect(request.headers['Accept'], 'application/json');
    final path = request.uri.pathSegments;
    if (path.last == 'episodes') {
      final anime = path[path.length - 2];
      final mask = request.uri.queryParametersAll['mask.fieldPaths'];
      expect(mask, _mask);
      masks.add(mask!);
      expect(request.uri.queryParameters['pageSize'], '1000');
      final token = request.uri.queryParameters['pageToken'];
      traces.add('$anime:episodes:${token ?? 'first'}');
      if (anime == 'collection') {
        final page = switch (token) {
          null => 0,
          'next + / % 1' => 1,
          'next + / % 2' => 2,
          _ => throw StateError('Unexpected token'),
        };
        return _wire({
          'documents': [
            for (var i = page * 1000 + 1; i <= (page + 1) * 1000; i++)
              _document(anime, i),
          ],
          if (page < 2) 'nextPageToken': 'next + / % ${page + 1}',
        });
      }
      expect(token, isNull);
      if (anime == 'summary' || anime == 'mixed-summary') {
        return _wire({'documents': <Object?>[]});
      }
      if (anime == 'edge') {
        // Two additional nonordinary rows are inserted by the interceptor
        // after this actual raw JSON response has been decoded.
        return _wire({
          'documents': <Object?>[
            _document(anime, 1),
            jsonEncode(_document(anime, 3)),
            'not valid JSON',
            null,
          ],
        });
      }
      expect(anime, 'denied');
      if (deny) return _wire({'error': {'code': 403}}, status: 403);
      return _wire({'documents': [_document(anime, 1)]});
    }

    if (path.last == 'summery' && path[path.length - 2] == 'episodes_summery') {
      final anime = path[path.length - 3];
      traces.add('$anime:summary');
      expect(request.uri.query, isEmpty);
      if (anime == 'summary') {
        return _wire(_summary([for (var i = 1; i <= 1000; i++) _fields(i)]));
      }
      if (anime == 'mixed-summary') {
        return _wire(_summary([
          _fields(1),
          jsonEncode(_fields(2)),
          _fields(3),
          42,
        ]));
      }
      expect(anime, 'denied');
      expect(deny, isTrue);
      return _wire({'error': {'code': 403}}, status: 403);
    }

    // Summary fallback cannot certify canonical intro presence; preserve the
    // one exact direct episode-document request on playback.
    expect(path[path.length - 3], 'summary');
    expect(path[path.length - 2], 'episodes');
    expect(path.last, _id(50));
    expect(request.uri.query, isEmpty);
    traces.add('summary:intro:${path.last}');
    return _wire(_document('summary', 50));
  }
}

void _report(
  _Fixture f,
  String phase,
  int calls,
  List<Map<String, dynamic>> actual,
  List<Object?> intros,
) {
  debugPrintSynchronously(
    'EPISODE_MAP_COPY_FIXTURE stock=$_stock phase=$phase '
    'normalizations=$calls rows=${actual.length} requests=${f.traces.length} '
    'json_sha=${_digest([actual, intros])} request_sha=${f.requestDigest}',
  );
}

void main() {
  test('three actual collection wire pages avoid only ordinary wrappers', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final p = f.provider;
    final before = p.debugMapNormalizations;
    final rows = await p.getEpisodes(_url('collection'));
    final calls = p.debugMapNormalizations - before;
    expect(calls, _stock ? 3003 : 3);
    final actual = _json(rows);
    expect(
      actual,
      _json([for (var i = 1; i <= 3000; i++) _expected('collection', i)]),
    );
    expect(f.traces, [
      'collection:episodes:first',
      'collection:episodes:next + / % 1',
      'collection:episodes:next + / % 2',
    ]);
    expect(f.masks, List<List<String>>.filled(3, _mask));
    expect(() => rows.add(rows.first), throwsUnsupportedError);

    final again = await p.getEpisodes(_url('collection'));
    expect(_json(again), actual);
    expect(identical(again.first, rows.first), isFalse);
    final intros = <Object?>[];
    for (final i in [1, 50, 1000, 3000]) {
      final intro = await p.getEpisodeIntro(_watch('collection', _id(i)));
      expect(intro, i % 50 == 0 ? (start: 12, end: 101) : null);
      intros.add(intro == null ? null : [intro.start, intro.end]);
    }
    expect(f.traces, hasLength(3));
    expect(p.debugMapNormalizations - before, calls);
    _report(f, 'collection', calls, actual, intros);
  });

  test('legacy summary wire rows avoid ordinary decoded field copies', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final p = f.provider;
    final before = p.debugMapNormalizations;
    final rows = await p.getEpisodes(_url('summary'));
    final calls = p.debugMapNormalizations - before;
    // C41 also removes the 1000 absent composite-array probes. Historical
    // C38 pinned stock still includes row copies and these probes.
    expect(calls, _stock ? 2002 : 2);
    final actual = _json(rows);
    expect(
      actual,
      _json([for (var i = 1; i <= 1000; i++) _expected('summary', i)]),
    );
    expect(f.traces, ['summary:episodes:first', 'summary:summary']);
    expect(_json(await p.getEpisodes(_url('summary'))), actual);
    expect(f.traces, hasLength(2));
    expect(p.debugMapNormalizations - before, calls);

    final intro = await p.getEpisodeIntro(_watch('summary', _id(50)));
    expect(intro, (start: 12, end: 101));
    expect(f.traces, [
      'summary:episodes:first',
      'summary:summary',
      'summary:intro:ep-0050',
    ]);
    final verifiedIntro = intro!;
    _report(f, 'summary', calls, actual, [[verifiedIntro.start, verifiedIntro.end]]);
  });

  test('custom, colliding keys, legacy JSON and malformed collection rows retain fallback', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final p = f.provider;
    final before = p.debugMapNormalizations;
    final rows = await p.getEpisodes(_url('edge'));
    final calls = p.debugMapNormalizations - before;
    expect(calls, _stock ? 9 : 8);
    final actual = _json(rows);
    expect(actual, _json([
      for (var i = 1; i <= 4; i++) _expected('edge', i),
      _emptyRecord('edge', 5),
      _emptyRecord('edge', 6),
    ]));
    expect(f.lastCustom!.normalizations, 1);
    expect(f.traces, ['edge:episodes:first']);
    // Decoded records must retain no transport wrappers, even where stock
    // normalized a row and candidate directly read it.
    f.lastPlain!['name'] = 'mutated';
    f.lastPlain!['fields'] = <String, dynamic>{};
    f.lastCustom!['fields'] = <String, dynamic>{};
    expect(_json(await p.getEpisodes(_url('edge'))), actual);
    expect(f.lastCustom!.normalizations, 1);
    expect(f.traces, hasLength(1));
    // This exact identity would be lost if custom/non-string normalization
    // were bypassed and the overwritten document name were chosen instead.
    expect(await p.getEpisodeIntro(_watch('edge', _id(4))), isNull);
    expect(f.traces, hasLength(1));
    expect(p.debugMapNormalizations - before, calls);
    _report(f, 'edge', calls, actual, [null]);
  });

  test('legacy JSON and scalar summary rows keep original normalization', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final p = f.provider;
    final before = p.debugMapNormalizations;
    final rows = await p.getEpisodes(_url('mixed-summary'));
    final calls = p.debugMapNormalizations - before;
    // C41 removes the two composite-array probes on typed mapValue rows.
    expect(calls, _stock ? 8 : 4);
    final actual = _json(rows);
    expect(actual, _json([
      _expected('mixed-summary', 1),
      _expected('mixed-summary', 2),
      _expected('mixed-summary', 3),
      _emptyRecord('mixed-summary', 4),
    ]));
    expect(f.traces, [
      'mixed-summary:episodes:first', 'mixed-summary:summary',
    ]);
    expect(_json(await p.getEpisodes(_url('mixed-summary'))), actual);
    expect(p.debugMapNormalizations - before, calls);
    expect(f.traces, hasLength(2));
    _report(f, 'mixed_summary', calls, actual, []);
  });

  test('failed collection and summary preserve the error and a fresh retry', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final p = f.provider;
    final before = p.debugMapNormalizations;
    await expectLater(
      p.getEpisodes(_url('denied')),
      throwsA(isA<StateError>().having(
        (error) => error.message, 'message',
        'AnimeWitcher episode summary request failed.',
      )),
    );
    expect(p.debugMapNormalizations, before);
    expect(f.traces, ['denied:episodes:first', 'denied:summary']);
    f.deny = false;
    final rows = await p.getEpisodes(_url('denied'));
    final calls = p.debugMapNormalizations - before;
    expect(calls, _stock ? 2 : 1);
    final actual = _json(rows);
    expect(actual, _json([_expected('denied', 1)]));
    expect(f.traces, [
      'denied:episodes:first', 'denied:summary', 'denied:episodes:first',
    ]);
    expect(_json(await p.getEpisodes(_url('denied'))), actual);
    expect(p.debugMapNormalizations - before, calls);
    expect(f.traces, hasLength(3));
    debugPrintSynchronously(
      'EPISODE_MAP_COPY_DENIAL stock=$_stock retry_normalizations=$calls '
      'requests=${f.traces.length} json_sha=${_digest(actual)} '
      'request_sha=${f.requestDigest}',
    );
  });
}
