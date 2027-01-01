import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart'
    show FirestoreValueCodec;
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_STRICT_NDJSON_LINE_STOCK');
const _prefix =
    'projects/animewitcher-1c66d/databases/(default)/documents/';
const _show = 'strict-cast';
const _readTime = '2026-12-29T20:00:00Z';
const _summaryMask = <String>[
  'data.name', 'data.images', 'name', 'images', 'image', 'likes',
];

String _refName(String id) => '${_prefix}anime_list/$_show/characters/$id';
String _characterName(String id) => '${_prefix}characters_list/$id';
int _likes(String id) => switch (id) {
  'a' => 1, 'b' => 2, 'c' => 3, _ => throw StateError('Unexpected id $id'),
};
String _name(String id) => 'Character $id\nSecond line';

Map<String, dynamic> _ref(String id) => {
  'document': {
    'name': _refName(id),
    'fields': FirestoreValueCodec.encodeFields({'role': 'Main'}),
  },
};

Map<String, dynamic> _found(String id) => {
  'found': {
    'name': _characterName(id),
    'fields': FirestoreValueCodec.encodeFields({
      'name': _name(id), 'likes': _likes(id),
    }),
  },
};

Map<String, dynamic> _missing(String id) => {'missing': _characterName(id)};
const _metadata = <String, dynamic>{'readTime': _readTime};
const _denied = <String, dynamic>{
  'error': {'code': 403, 'status': 'PERMISSION_DENIED'},
};

// The actual strict parser trims the outer body before line splitting.
// Between rows retain CRLF + whitespace line, LF + empty line, and CR.
// Strings within row JSON contain escaped newlines, never raw separators.
String _mixedLines(List<String> rows) {
  final buffer = StringBuffer('  \r\n\t');
  for (var i = 0; i < rows.length; i++) {
    buffer.write(rows[i]);
    if (i + 1 == rows.length) continue;
    buffer.write(switch (i % 3) {
      0 => '\r\n \t\r',
      1 => '\n\n',
      _ => '\r',
    });
  }
  buffer.write('\r\n \t');
  return buffer.toString();
}

String _ndjson(List<Object?> rows) =>
    _mixedLines(rows.map(jsonEncode).toList());

List<Map<String, dynamic>> _actors(AnimeWitcherCastPage page) =>
    page.items.map((actor) => actor.toJson()).toList();

List<Map<String, dynamic>> _expected(Iterable<String> ids) => [
  for (final id in ids)
    {
      'name': _name(id), 'image': null, 'role': 'شخصية رئيسية',
      'voiceActor': null, 'id': id, 'likes': _likes(id),
    },
];

class _Fixture {
  _Fixture({this.single = false}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(
      dio, SettingsRepository(MemoryStorageService()),
    );
  }

  final bool single;
  String relationMode = 'mixed';
  String batchMode = 'mixed';
  final missingIds = <String>{'b'};
  final bodies = <String>[];
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;

  List<String> get ids => single ? ['a'] : ['a', 'b', 'c'];

  int get relationCount =>
      adapter.requests.where((r) => r.path.endsWith(':runQuery')).length;
  int get batchCount =>
      adapter.requests.where((r) => r.path.endsWith(':batchGet')).length;

  String get requestSha => _sha([
    for (final r in adapter.requests)
      {
        'method': r.method, 'url': r.uri.toString(),
        'accept': r.headers['Accept'], 'auth': r.headers['Authorization'],
        'responseType': r.responseType.name, 'body': r.data,
      },
  ]);

  String get responseSha => _sha(bodies);

  ResponseBody _wire(String body) {
    bodies.add(body);
    return ResponseBody.fromString(body, 200, headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    });
  }

  ResponseBody _respond(RequestOptions request) {
    expect(request.method, 'POST');
    expect(request.uri.host, 'firestore.googleapis.com');
    expect(request.uri.query, isEmpty);
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    expect(request.responseType, ResponseType.plain);
    if (request.path.endsWith(':runQuery')) {
      expect(request.uri.path, endsWith('/anime_list/$_show:runQuery'));
      expect(request.data, {
        'structuredQuery': {
          'from': [{'collectionId': 'characters'}],
          'select': {'fields': [{'fieldPath': 'role'}]},
          'where': {'fieldFilter': {
            'field': {'fieldPath': 'role'},
            'op': 'EQUAL', 'value': {'stringValue': 'Main'},
          }},
          'orderBy': [{'field': {'fieldPath': '__name__'}, 'direction': 'ASCENDING'}],
          'limit': 24,
        },
      });
      final rows = <Object?>[
        for (final id in ids) _ref(id),
        _ref(ids.first), // Duplicate relation must remain deduped, first order.
        _metadata,
      ];
      return switch (relationMode) {
        'mixed' => _wire(_ndjson(rows)),
        'array' => _wire(const JsonEncoder.withIndent('  ').convert(rows)),
        'object' => _wire(jsonEncode(_ref(ids.single))),
        'denied_suffix' => _wire(_mixedLines([
          jsonEncode(_ref(ids.first)), jsonEncode(_denied),
          '{malformed later', jsonEncode(_ref('c')),
        ])),
        'empty' => _wire(' \r\n \t\r '),
        _ => throw StateError('Unexpected relation fixture $relationMode'),
      };
    }
    expect(request.uri.path, endsWith('/documents:batchGet'));
    expect(request.data, {
      'documents': [for (final id in ids) _characterName(id)],
      'mask': {'fieldPaths': _summaryMask},
    });
    final rows = <Object?>[
      for (final id in ids.reversed)
        if (missingIds.contains(id)) _missing(id) else _found(id),
      _metadata,
    ];
    final first = jsonEncode(_found(ids.last));
    final tail = jsonEncode(_found(ids.first));
    return switch (batchMode) {
      'mixed' => _wire(_ndjson(rows)),
      'array' => _wire(const JsonEncoder.withIndent('  ').convert(rows)),
      'object' => _wire(jsonEncode(_found(ids.single))),
      // Error precedence must remain strict and the malformed suffix
      // must not replace the earlier explicit denial/duplicate error.
      'denied_suffix' => _wire(_mixedLines([
        first, jsonEncode(_denied), '{malformed later', tail,
      ])),
      'malformed' => _wire(_mixedLines([
        first, '{"bad":', jsonEncode(_denied), tail,
      ])),
      'scalar' => _wire(_mixedLines([
        first, '42', jsonEncode(_denied), tail,
      ])),
      'duplicate' => _wire(_mixedLines([
        first, first, '{malformed later', tail,
      ])),
      'bad_array' => _wire(const JsonEncoder.withIndent('  ').convert([
        _found(ids.last), 42, _denied, _found(ids.first),
      ])),
      'incomplete_object' => _wire(first),
      _ => throw StateError('Unexpected batch fixture $batchMode'),
    };
  }

  Future<AnimeWitcherCastPage> read({bool force = false}) =>
      provider.getAnimeCharacterPage(_show, role: 'Main', forceRefresh: force);
}

String _sha(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

// Only temporary paired CI wires actual eager-list/entry and loop visits.
List<int>? _probe(AnimeWitcherNativeProvider provider) => null;

void _work(
  _Fixture f, List<int>? before, int lists, int slots, int visits, String phase,
) {
  final after = _probe(f.provider);
  if (before == null || after == null) return;
  final delta = [for (var i = 0; i < after.length; i++) after[i] - before[i]];
  expect(delta, _stock ? [lists, slots, visits] : [0, 0, visits],
      reason: phase);
  debugPrintSynchronously(
    'STRICT_NDJSON_LINE_COUNT stock=$_stock phase=$phase '
    'eager_lists=${delta[0]} eager_slots=${delta[1]} visited_lines=${delta[2]}',
  );
}

void _report(_Fixture f, String phase, Object? json) {
  debugPrintSynchronously(
    'STRICT_NDJSON_LINE_RESULT stock=$_stock phase=$phase '
    'requests=${f.adapter.requests.length} json_sha=${_sha(json)} '
    'request_sha=${f.requestSha} response_sha=${f.responseSha}',
  );
}

Matcher _state(String message) => throwsA(isA<StateError>().having(
    (error) => error.message, 'message', message));
Matcher _format(String message) => throwsA(isA<FormatException>().having(
    (error) => error.message, 'message', message));

void main() {
  test('pinned Dart split yields the exact same lines as eager convert', () {
    const cases = [
      '', 'one', 'one\r', '\r', '\n', '\r\n', '\r\r\n\n',
      'a\r\nb\rc\nd\r\n', '\ra\n \t\r\nb\r\r\n',
      'a\u0085b\u2028c\u2029d', 'a\r\n \t\r\n',
    ];
    for (final text in cases) {
      expect(LineSplitter.split(text).toList(), const LineSplitter().convert(text));
    }
    final mixed = _mixedLines(['a', 'b', 'c', 'd', 'e']).trim();
    expect(LineSplitter.split(mixed).toList(),
        ['a', ' \t', 'b', '', 'c', 'd', ' \t', 'e']);
  });

  test('mixed CR LF CRLF strict cast preserves DTO missing cache and full JSON array/object paths', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final before = _probe(f.provider);
    final cold = await f.read();
    final json = _actors(cold);
    expect(json, _expected(['c', 'a']));
    expect(cold.hasMore, isFalse);
    expect(() => cold.items.add(cold.items.first), throwsUnsupportedError);
    expect(f.relationCount, 1);
    expect(f.batchCount, 1);
    expect(f.adapter.requests, hasLength(2));
    // Relation: 5 rows +3 internal blanks; summary: 4 rows +2 blanks.
    _work(f, before, 2, 14, 14, 'mixed');
    final warmBefore = _probe(f.provider);
    final warm = await f.read();
    expect(_actors(warm), json);
    expect(identical(warm.items.first, cold.items.first), isFalse);
    expect(f.adapter.requests, hasLength(2));
    _work(f, warmBefore, 0, 0, 0, 'warm');

    // Exact full JSON array path (with embedded pretty-print newlines)
    // still succeeds on initial jsonDecode with no line splitting.
    f.relationMode = 'array';
    f.batchMode = 'array';
    f.missingIds.clear();
    final arrayBefore = _probe(f.provider);
    final fresh = await f.read(force: true);
    expect(_actors(fresh), _expected(['c', 'b', 'a']));
    expect(fresh.hasMore, isFalse);
    expect(f.adapter.requests, hasLength(4));
    _work(f, arrayBefore, 0, 0, 0, 'array_force');
    expect(_actors(await f.read()), _actors(fresh));
    expect(f.adapter.requests, hasLength(4));
    _work(f, arrayBefore, 0, 0, 0, 'array_warm');
    _report(f, 'mixed_array', [json, _actors(fresh)]);

    final single = _Fixture(single: true)
      ..relationMode = 'object'
      ..batchMode = 'object';
    addTearDown(single.dio.close);
    final singleBefore = _probe(single.provider);
    final page = await single.read();
    expect(_actors(page), _expected(['a']));
    expect(page.hasMore, isFalse);
    expect(single.adapter.requests, hasLength(2));
    _work(single, singleBefore, 0, 0, 0, 'single_object');
    _report(single, 'single_object', _actors(page));
  });

  test('strict batch errors retain first error precedence and do not publish earlier found rows', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final modes = <({String mode, Matcher error})>[
      (mode: 'denied_suffix', error: _state('AnimeWitcher Firestore batch failed.')),
      (mode: 'malformed', error: throwsFormatException),
      (mode: 'scalar', error: _format('Invalid Firestore stream row')),
      (mode: 'duplicate', error: _format('Unexpected Firestore batch document')),
      (mode: 'bad_array', error: _format('Invalid Firestore stream row')),
      (mode: 'incomplete_object', error: _format('Incomplete AnimeWitcher character batch')),
    ];
    for (var i = 0; i < modes.length; i++) {
      final mode = modes[i];
      f.batchMode = mode.mode;
      final before = _probe(f.provider);
      await expectLater(f.read(), mode.error);
      if (i == 0) {
        // Relation 8 full visited lines, batch 6 eagerly split but only
        // found row + whitespace line + terminal denial are visited.
        _work(f, before, 2, 14, 11, mode.mode);
      } else if (i < 4) {
        // Cached valid relation list; same early stop in each malformed,
        // scalar or duplicate stream. No partial summary cache is admitted.
        _work(f, before, 1, 6, 3, mode.mode);
      } else {
        // Valid full JSON array/non-map and incomplete object fail in the
        // untouched initial decode path, not the line iterator.
        _work(f, before, 0, 0, 0, mode.mode);
      }
      expect(f.relationCount, 1);
      expect(f.batchCount, i + 1);
      expect(f.adapter.requests, hasLength(i + 2));
      expect(f.adapter.requests.last.data['documents'],
          idsExpected(f));
    }
    f.batchMode = 'mixed';
    final retryBefore = _probe(f.provider);
    final fresh = await f.read();
    expect(_actors(fresh), _expected(['c', 'a']));
    expect(f.relationCount, 1);
    expect(f.batchCount, 7);
    expect(f.adapter.requests, hasLength(8));
    _work(f, retryBefore, 1, 6, 6, 'strict_batch_retry');
    expect(_actors(await f.read()), _actors(fresh));
    expect(f.adapter.requests, hasLength(8));
    _work(f, retryBefore, 1, 6, 6, 'strict_batch_retry_warm');
    _report(f, 'strict_batch_retry', _actors(fresh));
  });

  test('strict relation denial and empty body cannot poison refs before fresh retry', () async {
    final f = _Fixture()..relationMode = 'denied_suffix';
    addTearDown(f.dio.close);
    final deniedBefore = _probe(f.provider);
    await expectLater(f.read(), _state('AnimeWitcher character reference query failed.'));
    expect(f.relationCount, 1);
    expect(f.batchCount, 0);
    _work(f, deniedBefore, 1, 6, 3, 'relation_denied_suffix');

    f.relationMode = 'empty';
    final emptyBefore = _probe(f.provider);
    await expectLater(f.read(), throwsFormatException);
    expect(f.relationCount, 2);
    expect(f.batchCount, 0);
    _work(f, emptyBefore, 0, 0, 0, 'relation_empty');

    f.relationMode = 'mixed';
    final retryBefore = _probe(f.provider);
    final page = await f.read();
    expect(_actors(page), _expected(['c', 'a']));
    expect(f.relationCount, 3);
    expect(f.batchCount, 1);
    expect(f.adapter.requests, hasLength(4));
    _work(f, retryBefore, 2, 14, 14, 'relation_retry');
    expect(_actors(await f.read()), _actors(page));
    expect(f.adapter.requests, hasLength(4));
    _work(f, retryBefore, 2, 14, 14, 'relation_retry_warm');
    _report(f, 'relation_retry', _actors(page));
  });
}

List<String> idsExpected(_Fixture f) =>
    [for (final id in f.ids) _characterName(id)];
