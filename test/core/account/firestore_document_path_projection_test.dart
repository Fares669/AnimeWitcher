import 'dart:convert';

import 'package:animewitcher/core/account/animewitcher_account_config.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../extensions/providers/firestore_wire_fixture.dart';

const _resource =
    'projects/${AnimeWitcherAccountConfig.projectId}/databases/(default)/documents';
const _token = 'synthetic-fixture';

typedef _Reply = ({
  String path,
  Object body,
  int status,
  Map<String, String> query,
});

_Reply _reply(String path, Object body, {
  int status = 200,
  Map<String, String> query = const {},
}) => (path: path, body: body, status: status, query: query);

Map<String, Object?> _fields(int index, {
  int duration = 1000000,
  int progress = 25,
}) => {
  'anime_id': {'stringValue': 'anime-$index'},
  'episode_id': {'stringValue': 'episode-$index'},
  'position': {'integerValue': '0'},
  'duration': {'integerValue': '$duration'},
  'progress': {'integerValue': '$progress'},
};

Map<String, Object?> _decodedFields(int index, {
  int position = 0,
  int duration = 1000000,
  int progress = 25,
}) => {
  'anime_id': 'anime-$index',
  'episode_id': 'episode-$index',
  'position': position,
  'duration': duration,
  'progress': progress,
};

Map<String, Object?> _document(Object? name, Map<String, Object?> fields) =>
    {'name': name, 'fields': fields};

Map<String, Object?> _wire(FirestoreDocument document) =>
    {'id': document.id, 'path': document.path, 'fields': document.fields};

// Exact original path projection and resume gate on the decoded wire name.
// Include a null user only when the old path failed admission, not when the
// second segment was an empty String.
({String path, String id, String? user})? _oldProjection(Object? rawName) {
  final name = rawName?.toString().trim() ?? '';
  if (name.isEmpty) return null;
  const marker = '/documents/';
  final markerIndex = name.indexOf(marker);
  final path = markerIndex < 0
      ? name
      : name.substring(markerIndex + marker.length);
  final segments = path.split('/');
  return (
    path: path,
    id: segments.isEmpty ? path : segments.last,
    user: segments.length >= 4 &&
            segments[0] == 'users' &&
            segments[2] == 'continue_watching'
        ? segments[1]
        : null,
  );
}

String _stopPath(String user, int index) =>
    'users/$user/episodes_watched/anime-$index/stop_times/episode-$index';

void main() {
  test('C74 real Firestore document projections preserve IDs, legacy paths and hydration requests', () async {
    const collection = 'users/fixture/user_anime';
    final names = <Object?>[
      null, '', ' \t ',
      42, true, 'leaf', ' /documents/ ', '$_resource/',
      '$_resource/a//', '$_resource//leaf', '$_resource/a/documents/leaf',
      '$_resource/ユーザー/名',
      'users/alpha/continue_watching',
      'users/alpha/continue_watching_next/b',
      'prefix/users/alpha/continue_watching/b',
      'users/alpha//continue_watching/b',
      'Users/alpha/continue_watching/b',
      '$_resource/users/alpha/continue_watching/b',
      'users//continue_watching/',
      '$_resource/users/beta/continue_watching/a/nested/',
      'users/مستخدم/continue_watching/a',
      'users/alpha/continue_watching//deep',
      'users/alpha/continue_watching/b?x=1#part',
    ];
    final steps = <_Reply>[
      _reply(collection, {
        'documents': [
          for (final (index, name) in names.indexed)
            _document(name, _fields(index)),
        ],
      }, query: {'pageSize': '100'}),
    ];
    final expected = <Map<String, Object?>>[];
    for (final (index, name) in names.indexed) {
      final old = _oldProjection(name);
      if (old == null) continue;
      final user = old.user;
      final position = user == null ? 0 : 10000 + index;
      if (user != null) {
        final path = _stopPath(user, index);
        steps.add(_reply(path, _document('$_resource/$path', {
          'stop_time': {'integerValue': '$position'},
        })));
      }
      expected.add({
        'id': old.id,
        'path': old.path,
        'fields': _decodedFields(index, position: position),
      });
    }
    expect(expected, hasLength(20));
    expect(steps, hasLength(7));

    // A real single-document read with a missing stop-time document must
    // retain its original episode then anime duration fallback. The next
    // read still checks stop-time but uses the existing duration cache.
    const resume = 'users/get-owner/continue_watching/resume';
    const denied = 'users/get-owner/continue_watching/denied';
    const episode = 'anime_list/anime-100/episodes/episode-100';
    const anime = 'anime_list/anime-100';
    final missingStop = _reply(_stopPath('get-owner', 100), {}, status: 404);
    final resumeReply = _reply(resume, _document('$_resource/$resume',
        _fields(100, duration: 0, progress: 50)));
    steps.addAll([
      resumeReply,
      missingStop,
      _reply(episode, _document('$_resource/$episode', {
        'duration': {'stringValue': '0'},
      })),
      _reply(anime, _document('$_resource/$anime', {
        'duration': {'stringValue': '24 دقيقة'},
      })),
      resumeReply,
      missingStop,
      _reply(denied, _document('$_resource/$denied', _fields(101))),
      _reply(_stopPath('get-owner', 101), {
        'error': {'status': 'PERMISSION_DENIED', 'message': 'fixture denial'},
      }, status: 403),
      _reply('fixture/malformed', _document('$_resource/fixture/malformed', {
        'bad': {'stringValue': 17},
      })),
    ]);

    final requestWire = <Object?>[];
    var next = 0;
    final adapter = FirestoreWireAdapter((options) {
      expect(next, lessThan(steps.length), reason: 'no unexpected network');
      final step = steps[next++];
      // The original request builder filters empty path segments and
      // encodes the remaining literal components. Do not add validation to
      // the decoded-path projection (including legacy empty user IDs).
      final path = ['v1', ..._resource.split('/'),
        ...step.path.split('/').where((part) => part.isNotEmpty)];
      expect(options.method, 'GET');
      expect(options.uri.host, 'firestore.googleapis.com');
      expect(options.uri.pathSegments, path);
      expect(options.uri.queryParameters, step.query);
      expect(options.headers['Authorization'], 'Bearer $_token');
      requestWire.add([options.method, options.uri.pathSegments, options.uri.queryParameters]);
      return ResponseBody.fromString(
        jsonEncode(step.body), step.status,
        headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
      );
    });
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final client = FirestoreRestClient(dio: dio);

    // C74_EDGE_WORK_BEGIN
    final rows = await client.listDocuments(collection, _token);
    expect(rows.map(_wire).toList(), expected);
    expect(next, 7);
    final first = (await client.getDocument(resume, _token))!;
    final second = (await client.getDocument(resume, _token))!;
    final resumed = {
      'id': 'resume',
      'path': resume,
      'fields': _decodedFields(100, position: 727200,
          duration: 1440000, progress: 50),
    };
    expect(_wire(first), resumed);
    expect(_wire(second), resumed);
    // A server denial is not a missing row, and must not be retried as a
    // catalogue request or turned into a partial resume projection.
    await expectLater(client.getDocument(denied, _token), throwsA(
      isA<AnimeWitcherAccountException>().having(
        (error) => error.code, 'code', 'permission-denied',
      ),
    ));
    await expectLater(client.getDocument('fixture/malformed', _token),
        throwsA(isA<TypeError>()));
    // C74_EDGE_WORK_END
    expect(next, steps.length);
    expect(adapter.requests, hasLength(16));
    final actual = [rows.map(_wire).toList(), _wire(first), _wire(second),
      requestWire];
    final digest = sha256.convert(utf8.encode(jsonEncode(actual)));
    debugPrintSynchronously('C74_FIRESTORE_PATH_WIRE rows=${rows.length} '
        'requests=${requestWire.length} $digest');
  });
}
