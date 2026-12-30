import 'dart:collection';
import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_account_config.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../extensions/providers/firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_FIRESTORE_VALUE_WRAPPER_STOCK');
const _collection = 'users/fixture-user/user_anime';
const _resource = 'projects/${AnimeWitcherAccountConfig.projectId}/databases/(default)/documents';
const _nextPageToken = 'fixture cursor+/=%';
const _wrappersPerDocument = 18;

// Temporary paired instrumentation replaces only this line on test trees.
// The final regression suite has no production measurement seam.
int? _copyCount() => null;
int? _delta(int? before) => before == null ? null : _copyCount()! - before;
void _checkCopies(int? before, int stock, int candidate) {
  if (before != null) expect(_delta(before), _stock ? stock : candidate);
}

DateTime _date(int i) => DateTime.utc(2026, 1, 2, 3, 4, i % 60);
String _foreignRef(int i) => 'projects/fixture-foreign/databases/(default)/documents/anime_list/show-$i';
Map<String, dynamic> _wireFields(int i, int revision) => {
  'name': {'stringValue': 'عنوان $i rev$revision'},
  'watched': {'booleanValue': i.isEven},
  'position': {'integerValue': '${i * 1000}'},
  'progress': {'doubleValue': i.isEven ? 42.5 : '42.5'},
  'date': {'timestampValue': _date(i).toIso8601String()},
  'type': {'stringValue': 'watching', 'integerValue': '9'},
  'nullable': {'nullValue': null, 'stringValue': 17},
  'doc_ref': {'referenceValue': '$_resource/anime_list/show-$i'},
  'foreign_ref': {'referenceValue': _foreignRef(i)},
  'unrecognized': {'bytesValue': 'fixture-only'},
  'episodes': {'arrayValue': {'values': [
    {'stringValue': 'ep-$i'},
    {'integerValue': '$i'},
    {'mapValue': {'fields': {'watched': {'booleanValue': i.isEven}}}},
  ]}},
  'details': {'mapValue': {'fields': {
    'score': {'doubleValue': '8.25'},
    'note': {'stringValue': 'Detail $i rev$revision'},
  }}},
};
Map<String, Object?> _expectedFields(int i, int revision) => {
  'name': 'عنوان $i rev$revision',
  'watched': i.isEven,
  'position': i * 1000,
  'progress': 42.5,
  'date': _date(i),
  'type': 'watching',
  'nullable': null,
  'doc_ref': 'anime_list/show-$i',
  'foreign_ref': _foreignRef(i),
  'unrecognized': null,
  'episodes': <Object?>['ep-$i', i, {'watched': i.isEven}],
  'details': {'score': 8.25, 'note': 'Detail $i rev$revision'},
};
Map<String, dynamic> _wireDocument(int i, int revision) => {
  'name': '$_resource/$_collection/item-$i',
  'fields': _wireFields(i, revision),
};
List<Map<String, Object?>> _json(List<FirestoreDocument> rows) => [
  for (final row in rows) {'id': row.id, 'path': row.path, 'fields': row.fields},
];
List<Map<String, Object?>> _expected(int revision) => [
  for (var i = 0; i < 200; i++) {'id': 'item-$i', 'path': '$_collection/item-$i', 'fields': _expectedFields(i, revision)},
];
String _digest(List<FirestoreDocument> rows) => sha256.convert(utf8.encode(jsonEncode(_json(rows), toEncodable: (Object? value) {
  if (value is DateTime) return value.toIso8601String();
  throw StateError('Unexpected fixture value');
}))).toString();

class _Fixture {
  _Fixture() {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    dio.interceptors.add(InterceptorsWrapper(onResponse: (response, handler) {
      if (response.statusCode != 200) { handler.next(response); return; }
      final data = response.data as Map<String, dynamic>;
      final row = (data['documents'] as List<dynamic>).first as Map<String, dynamic>;
      final fields = row['fields'] as Map<String, dynamic>;
      // Actual HTTP bytes are decoded by Dio; verify the optimization's
      // ordinary JSON runtime type at the source, not a stand-in.
      expect((fields['name'] as Map<String,dynamic>).runtimeType, <String, dynamic>{}.runtimeType);
      expect((fields['episodes'] as Map<String,dynamic>).runtimeType, <String, dynamic>{}.runtimeType);
      if (response.requestOptions.uri.queryParameters['pageToken'] == null) firstWireFields = fields;
      handler.next(response);
    }));
    client = FirestoreRestClient(dio: dio);
  }
  int revision = 0;
  bool denySecondPage = false;
  String token = 'fixture-id-token';
  final pageTokens = <String?>[];
  final copiesAtRequests = <int?>[];
  Map<String, dynamic>? firstWireFields;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final FirestoreRestClient client;

  ResponseBody _respond(RequestOptions options) {
    expect(options.method, 'GET');
    expect(options.uri.host, 'firestore.googleapis.com');
    expect(options.uri.path, '/v1/$_resource/$_collection');
    expect(options.headers['Authorization'], 'Bearer $token');
    final cursor = options.uri.queryParameters['pageToken'];
    expect(cursor, anyOf(isNull, _nextPageToken));
    expect(options.uri.queryParameters, {'pageSize': '100', if (cursor != null) 'pageToken': _nextPageToken});
    pageTokens.add(cursor);
    copiesAtRequests.add(_copyCount());
    if (cursor != null && denySecondPage) {
      return ResponseBody.fromString(jsonEncode({'error': {'status': 'PERMISSION_DENIED', 'message': 'Fixture denied'}}), 403, headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});
    }
    final start = cursor == null ? 0 : 100;
    return ResponseBody.fromString(jsonEncode({
      'documents': [for (var i = start; i < start + 100; i++) _wireDocument(i, revision)],
      if (cursor == null) 'nextPageToken': _nextPageToken,
    }), 200, headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});
  }
  Future<List<FirestoreDocument>> read() => client.listDocuments(_collection, token, pageSize: 100);
}

void main() {
  test('authenticated two-page library decodes exact nested value payloads without copying ordinary read-only wrappers', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final before = _copyCount();
    final rows = await f.read();
    expect(f.pageTokens, [null, _nextPageToken]);
    expect(f.adapter.requests, hasLength(2));
    expect(rows, hasLength(200));
    expect(_json(rows), _expected(0));
    if (before != null) {
      expect(f.copiesAtRequests.first, before);
      expect(f.copiesAtRequests.last! - before, _stock ? 100 * _wrappersPerDocument : 0);
    }
    _checkCopies(before, 200 * _wrappersPerDocument, 0);
    debugPrintSynchronously('FIRESTORE_VALUE_WRAPPER_FIXTURE stock=$_stock wrapper_copies=${_delta(before)} documents=${rows.length} requests=${f.pageTokens.length} json_sha=${_digest(rows)}');

    final raw = f.firstWireFields!;
    final decoded = rows.first.fields;
    final rawMetadata = ((raw['details'] as Map<String, dynamic>)['mapValue'] as Map<String, dynamic>)['fields'] as Map<String, dynamic>;
    final rawEpisodes = ((raw['episodes'] as Map<String, dynamic>)['arrayValue'] as Map<String, dynamic>)['values'] as List<dynamic>;
    final decodedMetadata = decoded['details'] as Map<String, dynamic>;
    final decodedEpisodes = decoded['episodes'] as List<dynamic>;
    (raw['name'] as Map<String, dynamic>)['stringValue'] = 'Changed wire';
    (rawMetadata['score'] as Map<String, dynamic>)['doubleValue'] = '1.0';
    (rawEpisodes[1] as Map<String, dynamic>)['integerValue'] = '999';
    expect(decoded['name'], 'عنوان 0 rev0');
    expect(decodedMetadata['score'], 8.25);
    expect(decodedEpisodes[1], 0);
    decoded['name'] = 'Changed result';
    decodedMetadata['note'] = 'Changed decoded note';
    decodedEpisodes[0] = 'Changed decoded episode';
    expect((raw['name'] as Map<String, dynamic>)['stringValue'], 'Changed wire');
    expect((rawMetadata['note'] as Map<String, dynamic>)['stringValue'], 'Detail 0 rev0');
    expect((rawEpisodes[0] as Map<String, dynamic>)['stringValue'], 'ep-0');
    expect(rows[1].fields, _expectedFields(1, 0));
  });

  test('permission denied second page remains terminal, new authenticated retry reads exact fresh pages', () async {
    final f = _Fixture()..denySecondPage = true;
    addTearDown(f.dio.close);
    final before = _copyCount();
    await expectLater(f.read(), throwsA(isA<AnimeWitcherAccountException>().having((e) => e.code, 'code', 'permission-denied')));
    expect(f.pageTokens, [null, _nextPageToken]);
    _checkCopies(before, 100 * _wrappersPerDocument, 0);
    f.denySecondPage = false;
    f.token = 'fixture-refreshed-id-token';
    f.revision = 1;
    final retryBefore = _copyCount();
    final rows = await f.read();
    expect(f.pageTokens, [null, _nextPageToken, null, _nextPageToken]);
    expect(_json(rows), _expected(1));
    _checkCopies(retryBefore, 200 * _wrappersPerDocument, 0);
    debugPrintSynchronously('FIRESTORE_VALUE_WRAPPER_RETRY stock=$_stock denied_copies=${before == null ? null : retryBefore! - before} retry_copies=${_delta(retryBefore)} requests=${f.pageTokens.length} json_sha=${_digest(rows)}');
  });

  test('nonstandard typed maps retain normalized key equality and wrong-key errors', () {
    final folded = LinkedHashMap<String, dynamic>(
      equals: (a, b) => a.toLowerCase() == b.toLowerCase(),
      hashCode: (value) => value.toLowerCase().hashCode,
      isValidKey: (value) => value is String,
    )..['NULLVALUE'] = null
     ..['stringValue'] = 'Normalized';
    expect(folded.containsKey('nullValue'), isTrue);
    final before = _copyCount();
    expect(FirestoreValueCodec.decode(folded), 'Normalized');
    expect(FirestoreValueCodec.decode(MapView<String, dynamic>(folded)), 'Normalized');
    expect(() => FirestoreValueCodec.decode(<Object?, Object?>{'stringValue': 'Not accepted', 7: 'Unexpected key'}), throwsA(isA<TypeError>()));
    _checkCopies(before, 3, 3);
  });

  test('ordinary value aliases, malformed values and owned nested output keep strict decoding', () {
    final before = _copyCount();
    expect(FirestoreValueCodec.decode(<String, dynamic>{'nullValue': null, 'stringValue': 42}), isNull);
    expect(FirestoreValueCodec.decode(<String, dynamic>{'stringValue': 'Text', 'integerValue': '19'}), 'Text');
    expect(() => FirestoreValueCodec.decode(<String, dynamic>{'stringValue': 17}), throwsA(isA<TypeError>()));
    expect(FirestoreValueCodec.decode(<String, dynamic>{'integerValue': 'bad'}), 0);
    expect(FirestoreValueCodec.decode(<String, dynamic>{'doubleValue': 'bad'}), isNull);
    expect(FirestoreValueCodec.decode(<String, dynamic>{'timestampValue': 'bad'}), isNull);
    expect(FirestoreValueCodec.decode(<String, dynamic>{'arrayValue': <String, dynamic>{}}), isEmpty);
    expect(FirestoreValueCodec.decode(<String, dynamic>{'arrayValue': <String, dynamic>{'values': <Object?>[17, <String, dynamic>{'booleanValue': true}]}}), [null, true]);
    expect(FirestoreValueCodec.decode(17), isNull);
    expect(FirestoreValueCodec.decode(null), isNull);
    _checkCopies(before, 9, 0);
  });
}
