import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/services/animap_service.dart';
import 'package:animewitcher/features/skip/data/anime_id_mappings.dart';
import 'package:animewitcher/features/skip/data/mal_id_resolver.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../core/extensions/providers/firestore_wire_fixture.dart';
import '../../support/memory_storage_service.dart';

const _mal = 700000;
const _ani = 710000;
const _tmdb = 730000;
const _tvdb = 750000;
const _url = 'https://animap.id/api/map';
const _tag1 = '"fixture-v1"';
const _tag2 = 'W/"fixture-v2"';
const _titleMarker = 'Raw title must not remain in ID-only snapshot';

List<Map<String, Object?>> _rows({bool updated = false}) => [
  // Deliberately unsorted wire order; source aliases are retained, not guessed.
  {
    'mal_id': _mal + 4,
    'anilist_id': [_ani + 3],
    'tmdb_id': [
      {'id': _tmdb + 3, 'type': 'tv'},
    ],
    'tvdb_id': [_tvdb + 3],
    'imdb_id': ['tt1234567'],
  },
  {
    'mal_id': _mal + 1,
    'anilist_id': [_ani + 1],
    'tmdb_id': [
      {'id': _tmdb + (updated ? 99 : 1), 'type': 'tv'},
      {'id': _tmdb + (updated ? 99 : 1), 'type': 'tv'},
    ],
    'tvdb_id': [_tvdb + 1, _tvdb + 1],
    'imdb_id': ['tt0012345', 'tt0054321'],
    'title': _titleMarker,
    'synonyms': List.filled(100, _titleMarker),
    'unused_artwork': 'https://fixture.invalid/unused.webp',
  },
  {
    'mal_id': _mal + 2,
    'anilist_id': [_ani + 22, _ani + 2],
    'tmdb_id': [
      {'id': _tmdb + 2, 'type': 'movie'},
    ],
    'imdb_id': ['tt48276204', 'tt48276204'],
    'tvdb_id': [_tvdb + 2],
  },
  {
    'mal_id': _mal + 3,
    'anilist_id': [_ani + 3],
    'tmdb_id': [
      {'id': _tmdb + 3, 'type': 'tv'},
    ],
    'tvdb_id': [_tvdb + 3],
    'imdb_id': ['tt1234567'],
  },
  {
    'mal_id': _mal + 5,
    'anilist_id': [_ani + 5],
    'tmdb_id': [
      {'id': _tmdb + 55, 'type': 'movie'},
      {'id': _tmdb + 5, 'type': 'tv'},
      {'id': _tmdb + 5, 'type': 'movie'},
    ],
    'tvdb_id': [_tvdb + 55, _tvdb + 5],
  },
  {
    'mal_id': _mal + 6,
    'anilist_id': [],
    'tmdb_id': [],
    'tvdb_id': [_tvdb + 6],
  },
  // Optional absence/null is defensively an empty alias set.
  {'mal_id': _mal + 7, 'anilist_id': null},
];

String? _header(RequestOptions request, String name) {
  for (final entry in request.headers.entries) {
    if (entry.key.toLowerCase() == name.toLowerCase()) {
      return entry.value?.toString();
    }
  }
  return null;
}

void _expectExport(RequestOptions request, String? etag) {
  expect(request.uri.toString(), _url);
  expect(request.method, 'GET');
  expect(request.responseType, ResponseType.stream);
  expect(request.followRedirects, isFalse);
  expect(_header(request, 'Accept'), 'application/json');
  expect(_header(request, 'Accept-Encoding'), 'gzip');
  expect(_header(request, 'If-None-Match'), etag);
  expect(_header(request, 'Authorization'), isNull);
  expect(_header(request, 'Cookie'), isNull);
}

ResponseBody _wire(
  String body, {
  int status = 200,
  String? tag,
  String? length,
  String? encoding,
}) => ResponseBody.fromString(
  body,
  status,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
    if (tag != null) 'etag': [tag],
    if (length != null) 'content-length': [length],
    if (encoding != null) 'content-encoding': [encoding],
  },
);

class _Run {
  _Run(
    this.dir,
    FutureOr<ResponseBody> Function(RequestOptions) respond, {
    int maximumBodyBytes = 24 * 1024 * 1024,
  }) {
    adapter = FirestoreWireAdapter(respond);
    dio = Dio()..httpClientAdapter = adapter;
    service = AniMapService(
      dio: dio,
      directory: () async => dir,
      minimumRows: 1,
      maximumBodyBytes: maximumBodyBytes,
    );
    addTearDown(dio.close);
  }

  final Directory dir;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AniMapService service;
  File get disk => File(p.join(dir.path, aniMapCacheFileName));
}

Future<Directory> _directory() async {
  final dir = await Directory.systemTemp.createTemp('animap-fixture-');
  addTearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });
  return dir;
}

Future<_Run> _seed(Directory dir) async {
  final run = _Run(dir, (request) {
    _expectExport(request, null);
    return _wire(jsonEncode(_rows()), tag: _tag1);
  });
  await run.service.refreshOnLaunch();
  expect(run.adapter.requests, hasLength(1));
  expect(await run.disk.exists(), isTrue);
  return run;
}

Future<AniMapMatch> _first(
  AniMapService service, {
  bool updated = false,
}) async {
  final match = (await service.lookup(malId: _mal + 1))!;
  expect(match.malId, _mal + 1);
  expect(match.aniListIds, [_ani + 1]);
  expect(match.tmdb, hasLength(1));
  expect(match.tmdb.single.id, _tmdb + (updated ? 99 : 1));
  expect(match.tmdb.single.type, AniMapMediaType.tv);
  expect(match.tmdb.single.sharedAcrossMal, isFalse);
  expect(match.tvdbIds, [_tvdb + 1]);
  return match;
}

void main() {
  test('cold launch joins only one download, no lookup waits on network, compact exact IDs', () async {
    final dir = await _directory();
    final arrived = Completer<void>();
    final release = Completer<void>();
    final run = _Run(dir, (request) async {
      _expectExport(request, null);
      arrived.complete();
      await release.future;
      // Native Dio decompresses gzip. Here the adapter supplies that decoded
      // stream and preserves a smaller compressed Content-Length.
      return _wire(
        jsonEncode(_rows()),
        tag: _tag1,
        length: '123',
        encoding: 'gzip',
      );
    });
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    final starting = run.service.refreshOnLaunch();
    expect(identical(starting, run.service.refreshOnLaunch()), isTrue);
    await arrived.future.timeout(const Duration(seconds: 5));
    expect(
      await run.service
          .lookup(malId: _mal + 1)
          .timeout(const Duration(seconds: 2)),
      isNull,
    );
    expect(run.adapter.requests, hasLength(1));
    release.complete();
    await starting;
    expect(run.adapter.requests, hasLength(1));
    await run.service.refreshOnLaunch();
    expect(run.adapter.requests, hasLength(1));

    final first = await _first(run.service);
    final reverse = (await run.service.lookup(aniListId: _ani + 1))!;
    expect(reverse.malId, first.malId);
    expect(
      (await run.service.lookup(
        malId: _mal + 2,
        aniListId: _ani + 22,
      ))!.tmdb.single.type,
      AniMapMediaType.movie,
    );
    expect((await run.service.lookup(aniListId: _ani + 22))!.malId, _mal + 2);
    expect(await run.service.lookup(aniListId: _ani + 3), isNull);
    expect(
      (await run.service.lookup(
        malId: _mal + 3,
        aniListId: _ani + 3,
      ))!.tmdb.single.sharedAcrossMal,
      isTrue,
    );
    expect(
      (await run.service.lookup(
        malId: _mal + 4,
        aniListId: _ani + 3,
      ))!.tmdb.single.sharedAcrossMal,
      isTrue,
    );
    expect(
      await run.service.lookup(malId: _mal + 1, aniListId: _ani + 2),
      isNull,
    );
    final multiple = (await run.service.lookup(malId: _mal + 5))!;
    expect(multiple.tmdb.map((target) => (target.id, target.type)), [
      (_tmdb + 5, AniMapMediaType.tv),
      (_tmdb + 5, AniMapMediaType.movie),
      (_tmdb + 55, AniMapMediaType.movie),
    ]);
    expect(multiple.tvdbIds, [_tvdb + 5, _tvdb + 55]);
    final empty = (await run.service.lookup(malId: _mal + 7))!;
    expect(empty.tmdb, isEmpty);
    expect(empty.aniListIds, isEmpty);
    expect(empty.tvdbIds, isEmpty);
    expect(await run.service.lookup(malId: 0), isNull);
    expect(await run.service.lookup(aniListId: 99), isNull);
    expect(() => first.tvdbIds.add(1), throwsUnsupportedError);

    final bytes = await run.disk.readAsBytes();
    final saved = utf8.decode(bytes, allowMalformed: true);
    expect(saved, isNot(contains(_titleMarker)));
    expect(saved, isNot(contains('https://fixture.invalid/unused.webp')));
    expect(saved, isNot(contains('tt0012345')));
    expect(saved, isNot(contains('tt48276204')));
    expect(bytes.length, lessThan(utf8.encode(jsonEncode(_rows())).length));
  });

  test('IMDb resolves only one canonical alias and rejects shared or contradictory work IDs', () async {
    final run = await _seed(await _directory());
    final service = run.service;
    expect((await service.lookup(malId: _mal + 2))!.imdbId, 'tt48276204');
    expect((await service.lookup(malId: _mal + 1))!.hasImdbAliases, isTrue);
    expect((await service.lookup(malId: _mal + 1))!.imdbId, isNull);
    expect((await service.lookup(malId: _mal + 3))!.imdbId, isNull);
    expect((await service.lookup(malId: _mal + 4))!.imdbId, isNull);
    expect(
      await service.resolveImdbId(malId: _mal + 2, aniListId: _ani + 22),
      'tt48276204',
    );
    expect(
      await service.resolveImdbId(malId: _mal + 2, declared: 'tt1234567'),
      isNull,
    );
    expect(
      await service.resolveImdbId(malId: _mal + 1, declared: 'tt0012345'),
      isNull,
    );
    expect(
      await service.resolveImdbId(malId: _mal + 6, declared: 'tt1234567'),
      isNull,
    );
    expect(
      await service.resolveImdbId(malId: _mal + 6, declared: 'tt48276204'),
      isNull,
    );
    expect(
      await service.resolveImdbId(malId: _mal + 6, declared: 'tt0012345'),
      isNull,
    );
    expect(
      await service.resolveImdbId(malId: _mal + 6, declared: 'tt0000001'),
      'tt0000001',
    );
    expect(
      await service.resolveImdbId(aniListId: _ani + 3, declared: 'tt0000001'),
      isNull,
    );
    expect(
      await service.resolveImdbId(
        malId: _mal + 2,
        aniListId: _ani + 1,
        declared: 'tt48276204',
      ),
      isNull,
    );
    expect(await service.resolveImdbId(declared: 'tt123'), isNull);
    expect(await service.resolveImdbId(declared: 'tt4294967296'), isNull);
    final reopened = _Run(run.dir, (_) => throw StateError('offline lookup'));
    expect(await reopened.service.resolveImdbId(malId: _mal + 2), 'tt48276204');
    expect(reopened.adapter.requests, isEmpty);
  });

  test('show logos reuse exact shared seasonal IMDb and corroborated television identities without weakening strict resolution', () async {
    final rows = <Map<String, Object?>>[
      {'mal_id': 16498, 'anilist_id': [16498], 'imdb_id': ['tt2560140', 'tt6811662'],
        'tmdb_id': [{'id': 1429, 'type': 'tv'}], 'tvdb_id': [267440]},
      {'mal_id': 25777, 'anilist_id': [20958], 'imdb_id': ['tt2560140'],
        'tmdb_id': [{'id': 1429, 'type': 'tv'}], 'tvdb_id': [267440]},
      {'mal_id': 35760, 'anilist_id': [99147], 'imdb_id': ['tt2560140'],
        'tmdb_id': [{'id': 1429, 'type': 'tv'}], 'tvdb_id': [267440]},
      {'mal_id': 40028, 'anilist_id': [110277],
        'tmdb_id': [{'id': 1429, 'type': 'tv'}]},
      {'mal_id': 50000, 'anilist_id': [150000], 'tvdb_id': [267440]},
      {'mal_id': 50001, 'anilist_id': [], 'imdb_id': ['tt1234567']},
      {'mal_id': 50002, 'anilist_id': [150002]},
      {'mal_id': 50003, 'anilist_id': [150003], 'imdb_id': ['tt0000123'],
        'tmdb_id': [{'id': 1430, 'type': 'tv'}], 'tvdb_id': [267441]},
      {'mal_id': 50004, 'anilist_id': [150004], 'imdb_id': ['tt0000456'],
        'tmdb_id': [{'id': 1430, 'type': 'tv'}], 'tvdb_id': [267441]},
      {'mal_id': 50005, 'anilist_id': [150005],
        'tmdb_id': [{'id': 1430, 'type': 'tv'}], 'tvdb_id': [267441]},
      {'mal_id': 50006, 'anilist_id': [150006], 'imdb_id': ['tt0000789'],
        'tmdb_id': [{'id': 1431, 'type': 'tv'}], 'tvdb_id': [267442]},
      {'mal_id': 50007, 'anilist_id': [150007],
        'tmdb_id': [{'id': 1431, 'type': 'movie'}], 'tvdb_id': [267442]},
      {'mal_id': 50008, 'anilist_id': [150008], 'tvdb_id': [267442]},
      {'mal_id': 50009, 'anilist_id': [150009],
        'imdb_id': ['tt0000111', 'tt0000222']},
    ];
    final run = _Run(await _directory(), (_) => _wire(jsonEncode(rows)));
    await run.service.refreshOnLaunch();
    final service = run.service;
    // Real Attack on Titan mapping pattern.
    expect(await service.resolveImdbId(malId: 25777), isNull);
    expect(await service.resolveLogoImdbId(malId: 25777, aniListId: 20958), 'tt2560140');
    expect(await service.resolveLogoImdbId(aniListId: 99147), 'tt2560140');
    expect(await service.resolveLogoImdbId(malId: 16498), 'tt2560140');
    expect(await service.resolveLogoImdbId(malId: 40028), 'tt2560140');
    expect(await service.resolveLogoImdbId(malId: 50000), 'tt2560140');
    expect(await service.resolveLogoImdbId(malId: 50000, allowSeriesFallback: false), isNull);
    expect(await service.resolveLogoImdbId(malId: 25777, aniListId: 99147), isNull);
    // Exact MAL and absent AniList alias differ from a known contradiction.
    expect(await service.resolveLogoImdbId(malId: 50001, aniListId: 999999), 'tt1234567');
    expect(await service.resolveLogoImdbId(malId: 50001, aniListId: 20958), isNull);
    expect(await service.resolveLogoImdbId(malId: 25777, aniListId: 999999), isNull);
    // Missing row alias can use a reconciled explicit native declaration.
    expect(await service.resolveLogoImdbId(malId: 50002, declared: 'tt2560140'), isNull);
    expect(await service.resolveLogoImdbId(malId: 50002, declared: 'tt2560140', verifiedNativeImdb: true), 'tt2560140');
    // Known contradicting local aliases cannot be overridden.
    expect(await service.resolveLogoImdbId(malId: 25777, declared: 'tt6811662', verifiedNativeImdb: true), isNull);
    expect(await service.resolveLogoImdbId(malId: 50009), isNull);
    expect(await service.resolveLogoImdbId(malId: 50009, declared: 'tt0000222'), isNull);
    expect(await service.resolveLogoImdbId(malId: 50009, declared: 'tt0000222', verifiedNativeImdb: true), 'tt0000222');
    expect(await service.resolveLogoImdbId(malId: 50009, declared: 'tt0000333', verifiedNativeImdb: true), isNull);
    // Conflicting mapped siblings and TV/movie TVDB collisions must not guess.
    expect(await service.resolveLogoImdbId(malId: 50005), isNull);
    expect(await service.resolveLogoImdbId(malId: 50007), isNull);
    expect(await service.resolveLogoImdbId(malId: 50008), isNull);
    final reopened = _Run(run.dir, (_) => throw StateError('offline lookup'));
    expect(await reopened.service.resolveLogoImdbId(malId: 40028), 'tt2560140');
    expect(reopened.adapter.requests, isEmpty);
  });

  test('v1 snapshot still resolves skip IDs, migrates without ETag, and then resumes 304', () async {
    final dir = await _directory();
    // The precise original v1 header, row layout, checksum, and validator.
    final tag = utf8.encode(_tag1);
    final words = [1, _mal + 1, 1, 1, 1, _ani + 1, (_tmdb + 1) * 2, _tvdb + 1];
    final end = 16 + tag.length + words.length * 4;
    final bytes = Uint8List(end + 32);
    final data = ByteData.sublistView(bytes);
    data.setUint32(0, 0x41574d50, Endian.little);
    data.setUint32(4, 1, Endian.little);
    data.setUint32(8, tag.length, Endian.little);
    data.setUint32(12, words.length, Endian.little);
    bytes.setRange(16, 16 + tag.length, tag);
    for (var i = 0; i < words.length; i++) {
      data.setUint32(16 + tag.length + i * 4, words[i], Endian.little);
    }
    bytes.setRange(
      end,
      bytes.length,
      sha256.convert(Uint8List.sublistView(bytes, 0, end)).bytes,
    );
    final disk = File(p.join(dir.path, aniMapCacheFileName));
    await disk.writeAsBytes(bytes, flush: true);

    final failed = _Run(dir, (request) {
      _expectExport(request, null);
      return _wire('offline', status: 503);
    });
    final old = await _first(failed.service);
    expect(old.imdbId, isNull);
    expect(old.hasImdbAliases, isFalse);
    await failed.service.refreshOnLaunch();
    expect(await disk.readAsBytes(), bytes);
    await _first(failed.service);

    final migrated = _Run(dir, (request) {
      _expectExport(request, null);
      return _wire(jsonEncode(_rows()), tag: _tag1);
    });
    await _first(migrated.service);
    await migrated.service.refreshOnLaunch();
    expect(await migrated.service.resolveImdbId(malId: _mal + 2), 'tt48276204');
    final upgraded = await disk.readAsBytes();
    expect(ByteData.sublistView(upgraded).getUint32(4, Endian.little), 2);

    final reopened = _Run(dir, (request) {
      _expectExport(request, _tag1);
      return _wire('', status: 304, tag: _tag1);
    });
    await reopened.service.refreshOnLaunch();
    expect(await reopened.service.resolveImdbId(malId: _mal + 2), 'tt48276204');
  });

  test('native Dio gzip stream bounds decoded bytes and replays a real 304 validator', () async {
    final dir = await _directory();
    final plain = utf8.encode(jsonEncode(_rows()));
    final compressed = gzip.encode(plain);
    expect(compressed.length, lessThan(plain.length));
    final cap = (compressed.length + plain.length) ~/ 2;
    final requests = <String?>[];
    final sentBytes = <int>[];
    final encodings = <String?>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.autoCompress = false;
    final sub = server.listen((request) async {
      final validator = request.headers.value(HttpHeaders.ifNoneMatchHeader);
      requests.add(validator);
      encodings.add(request.headers.value(HttpHeaders.acceptEncodingHeader));
      final response = request.response;
      response.headers.set(HttpHeaders.etagHeader, _tag1);
      try {
        if (validator == _tag1) {
          response.statusCode = 304;
          response.contentLength = 0;
          sentBytes.add(0);
        } else {
          response.statusCode = 200;
          response.headers.set(
            HttpHeaders.contentTypeHeader,
            'application/json',
          );
          response.headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
          response.contentLength = compressed.length;
          response.add(compressed);
          sentBytes.add(compressed.length);
        }
        await response.close();
      } on HttpException {
        // The deliberately capped consumer is allowed to abort the stream.
      } on SocketException {
        // Same cancellation path on different native OSes.
      }
    });
    addTearDown(() async {
      await sub.cancel();
      await server.close(force: true);
    });

    AniMapService native(String? expectedEtag, {int? max}) {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            _expectExport(options, expectedEtag);
            // Rewire only this synthetic test request before the native adapter.
            // It still exercises the production service's streaming/options.
            options.path = 'http://127.0.0.1:${server.port}/export';
            handler.next(options);
          },
        ),
      );
      addTearDown(dio.close);
      return AniMapService(
        dio: dio,
        directory: () async => dir,
        minimumRows: 1,
        maximumBodyBytes: max ?? 24 * 1024 * 1024,
      );
    }

    final tooBig = native(null, max: cap);
    await tooBig.refreshOnLaunch();
    expect(await tooBig.lookup(malId: _mal + 1), isNull);
    final file = File(p.join(dir.path, aniMapCacheFileName));
    expect(
      await file.exists(),
      isFalse,
      reason: 'Compressed length passed cap; actual decoded stream did not',
    );

    final good = native(null);
    await good.refreshOnLaunch();
    await _first(good);
    final previous = await file.readAsBytes();
    final checkedAgain = native(_tag1);
    await checkedAgain.refreshOnLaunch();
    await _first(checkedAgain);
    expect(await file.readAsBytes(), previous);
    expect(requests, [null, null, _tag1]);
    expect(encodings, everyElement(contains('gzip')));
    expect(sentBytes, [compressed.length, compressed.length, 0]);
  });

  test('new process serves disk during conditional check; 304 exact unchanged, next 200 replaces', () async {
    final dir = await _directory();
    final old = await _seed(dir);
    final previousBytes = await old.disk.readAsBytes();
    final arrived = Completer<void>();
    final release = Completer<void>();
    final next = _Run(dir, (request) async {
      _expectExport(request, _tag1);
      arrived.complete();
      await release.future;
      return _wire('', status: 304, tag: _tag1);
    });
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    final refreshing = next.service.refreshOnLaunch();
    await arrived.future.timeout(const Duration(seconds: 5));
    await _first(next.service).timeout(const Duration(seconds: 2));
    expect(identical(refreshing, next.service.refreshOnLaunch()), isTrue);
    release.complete();
    await refreshing;
    expect(next.adapter.requests, hasLength(1));
    expect(await next.disk.readAsBytes(), previousBytes);
    await _first(next.service);

    final replacement = _Run(dir, (request) {
      _expectExport(request, _tag1);
      return _wire(jsonEncode(_rows(updated: true)), tag: _tag2);
    });
    await _first(replacement.service);
    await replacement.service.refreshOnLaunch();
    await _first(replacement.service, updated: true);
    expect(replacement.adapter.requests, hasLength(1));
    expect(await replacement.disk.readAsBytes(), isNot(previousBytes));

    final third = _Run(dir, (request) {
      _expectExport(request, _tag2);
      return _wire('', status: 304, tag: _tag2);
    });
    await third.service.refreshOnLaunch();
    await _first(third.service, updated: true);
    expect(third.adapter.requests, hasLength(1));
  });

  test('denial/offline/malformed/truncated/ambiguous-invalid/oversize keep old snapshot and exact ETag', () async {
    final dir = await _directory();
    final old = await _seed(dir);
    final oldBytes = await old.disk.readAsBytes();
    final valid = jsonEncode(_rows(updated: true));
    final attempts = <({String name, ResponseBody Function() body, int max})>[
      (
        name: '503',
        body: () => _wire('Unavailable', status: 503),
        max: 24 * 1024 * 1024,
      ),
      (
        name: 'bad-json',
        body: () => _wire('[{"mal_id":', tag: _tag2),
        max: 24 * 1024 * 1024,
      ),
      (
        name: 'shape',
        body: () => _wire('{"rows":[]}', tag: _tag2),
        max: 24 * 1024 * 1024,
      ),
      (
        name: 'partial',
        body: () => _wire(jsonEncode([_rows(updated: true).first]), tag: _tag2),
        max: 24 * 1024 * 1024,
      ),
      (
        name: 'duplicate-mal',
        body: () => _wire(jsonEncode([..._rows(), _rows().first]), tag: _tag2),
        max: 24 * 1024 * 1024,
      ),
      (
        name: 'invalid-type',
        body: () => _wire(
          jsonEncode([
            ..._rows(),
            {
              'mal_id': _mal + 20,
              'tmdb_id': [
                {'id': 123, 'type': 'unknown'},
              ],
            },
          ]),
          tag: _tag2,
        ),
        max: 24 * 1024 * 1024,
      ),
      (
        name: 'bad-alias',
        body: () => _wire(
          jsonEncode([
            ..._rows(),
            {
              'mal_id': _mal + 21,
              'anilist_id': ['12'],
            },
          ]),
          tag: _tag2,
        ),
        max: 24 * 1024 * 1024,
      ),
      (
        name: 'bad-tmdb-id',
        body: () => _wire(
          jsonEncode([
            ..._rows(),
            {
              'mal_id': _mal + 22,
              'tmdb_id': [
                {'id': 0, 'type': 'tv'},
              ],
            },
          ]),
          tag: _tag2,
        ),
        max: 24 * 1024 * 1024,
      ),
      (
        name: 'bad-imdb-id',
        body: () => _wire(
          jsonEncode([
            ..._rows(),
            {
              'mal_id': _mal + 23,
              'imdb_id': ['tt4294967296'],
            },
          ]),
          tag: _tag2,
        ),
        max: 24 * 1024 * 1024,
      ),
      (
        name: 'declared-truncation',
        body: () => _wire(
          valid,
          tag: _tag2,
          length: '${utf8.encode(valid).length + 1}',
        ),
        max: 24 * 1024 * 1024,
      ),
      (
        name: 'declared-oversize',
        body: () => _wire(valid, tag: _tag2, length: '10000'),
        max: 128,
      ),
      (
        name: 'decoded-oversize',
        body: () => _wire(valid, tag: _tag2, length: '12', encoding: 'gzip'),
        max: 128,
      ),
      (
        name: 'empty-body',
        body: () => _wire('', tag: _tag2),
        max: 24 * 1024 * 1024,
      ),
      (
        name: 'nonempty-304',
        body: () => _wire('unexpected body', status: 304, tag: _tag2),
        max: 24 * 1024 * 1024,
      ),
    ];
    for (final attempt in attempts) {
      final run = _Run(dir, (request) {
        _expectExport(request, _tag1);
        return attempt.body();
      }, maximumBodyBytes: attempt.max);
      await run.service.refreshOnLaunch();
      expect(run.adapter.requests, hasLength(1), reason: attempt.name);
      // The service catches real transport exceptions; assert the recorded
      // request outside that catch as well.
      _expectExport(run.adapter.requests.single, _tag1);
      expect(await run.disk.readAsBytes(), oldBytes, reason: attempt.name);
      await _first(run.service);
      await run.service.refreshOnLaunch();
      expect(run.adapter.requests, hasLength(1), reason: attempt.name);
    }
    final offline = _Run(dir, (request) {
      _expectExport(request, _tag1);
      throw DioException(
        requestOptions: request,
        type: DioExceptionType.connectionError,
      );
    });
    await offline.service.refreshOnLaunch();
    await _first(offline.service);
    expect(await offline.disk.readAsBytes(), oldBytes);
    expect(offline.adapter.requests, hasLength(1));
    _expectExport(offline.adapter.requests.single, _tag1);
  });

  test('corrupt snapshot is never trusted or replayed as an ETag; fresh export recovers', () async {
    final dir = await _directory();
    final seed = await _seed(dir);
    final corrupt = Uint8List.fromList(await seed.disk.readAsBytes());
    corrupt[corrupt.length - 1] ^= 0x01;
    await seed.disk.writeAsBytes(corrupt, flush: true);
    final next = _Run(dir, (request) {
      _expectExport(request, null);
      return _wire(jsonEncode(_rows(updated: true)), tag: _tag2);
    });
    expect(await next.service.lookup(malId: _mal + 1), isNull);
    await next.service.refreshOnLaunch();
    await _first(next.service, updated: true);
    expect(await next.disk.readAsBytes(), isNot(corrupt));
    expect(next.adapter.requests, hasLength(1));
    final reopened = _Run(dir, (request) {
      _expectExport(request, _tag2);
      return _wire('', status: 304);
    });
    await _first(reopened.service, updated: true);
    await reopened.service.refreshOnLaunch();
    expect(reopened.adapter.requests, hasLength(1));
  });

  test('process reset before first lookup latches queued launch and deletes only owned files', () async {
    final dir = await _directory();
    final seed = await _seed(dir);
    final oldTemp = File('${seed.disk.path}.tmp.123.456');
    await oldTemp.writeAsString('Crash leftover');
    await oldTemp.setLastModified(
      DateTime.now().subtract(const Duration(days: 2)),
    );
    final recentTemp = File('${seed.disk.path}.tmp.123.457');
    await recentTemp.writeAsString('Recent temp');
    final unrelated = File('${seed.disk.path}.tmp.not-owned');
    await unrelated.writeAsString('Unrelated file');
    final run = _Run(
      dir,
      (_) =>
          throw StateError('A local restore must not start a network request'),
    );
    await _first(run.service);
    expect(await oldTemp.exists(), isFalse);
    expect(await recentTemp.exists(), isTrue);
    expect(await unrelated.exists(), isTrue);
    expect(run.adapter.requests, isEmpty);

    final pendingRun = _Run(
      dir,
      (_) => throw StateError(
        'Deferred cold launch must not recreate reset metadata',
      ),
    );
    var created = 0;
    final process = AniMapProcess(() {
      created++;
      return pendingRun.service;
    });
    final resetting = process.clearForReset(dir);
    expect(created, 1); // Latch synchronously, before any await.
    final deferred = process.service.refreshOnLaunch();
    expect(created, 1);
    await deferred;
    await resetting;
    expect(await seed.disk.exists(), isFalse);
    expect(await recentTemp.exists(), isFalse);
    expect(await unrelated.exists(), isTrue);
    expect(await process.service.lookup(malId: _mal + 1), isNull);
    expect(pendingRun.adapter.requests, isEmpty);
  });

  test(
    'factory reset cancels held refresh and cannot recreate the public file',
    () async {
      final dir = await _directory();
      await _seed(dir);
      final arrived = Completer<void>();
      final release = Completer<void>();
      final next = _Run(dir, (request) async {
        _expectExport(request, _tag1);
        arrived.complete();
        await release.future;
        return _wire(jsonEncode(_rows(updated: true)), tag: _tag2);
      });
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      final launch = next.service.refreshOnLaunch();
      await arrived.future.timeout(const Duration(seconds: 5));
      await _first(next.service);
      final resetting = next.service.clearForReset(dir);
      release.complete();
      await resetting;
      await launch;
      expect(await next.disk.exists(), isFalse);
      expect(await next.service.lookup(malId: _mal + 1), isNull);
      await next.service.refreshOnLaunch();
      expect(next.adapter.requests, hasLength(1));
    },
  );

  test('actual skip ID resolvers prefer exact local MAL/AniList matches, retain legacy fallback and media type', () async {
    final dir = await _directory();
    final seeded = await _seed(dir);
    final fallbackCalls = <Map<String, String>>[];
    final adapter = FirestoreWireAdapter((request) {
      expect(request.uri.host, 'api.ani.zip');
      expect(request.uri.path, '/mappings');
      expect(request.method, 'GET');
      expect(_header(request, 'Authorization'), isNull);
      final query = request.uri.queryParameters;
      fallbackCalls.add(query);
      final mal = int.tryParse(query['mal_id'] ?? '');
      final ani = int.tryParse(query['anilist_id'] ?? '');
      if (mal == _mal + 6) return _wire('Unavailable', status: 503);
      if (ani == _ani + 3 || ani == _ani + 6) {
        return _wire(
          jsonEncode({
            'mappings': {
              'mal_id': _mal + 3,
              'themoviedb_id': 990003,
              'thetvdb_id': 995003,
              'anilist_id': ani,
            },
          }),
        );
      }
      expect(mal, anyOf(_mal + 1, _mal + 2, _mal + 3, _mal + 5));
      final id = mal!;
      return _wire(
        jsonEncode({
          'mappings': {
            'mal_id': id,
            'imdb_id': 'tt123456',
            'themoviedb_id': 990000 + (id - _mal),
            'thetvdb_id': 995000 + (id - _mal),
          },
        }),
      );
    });
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final mappings = AnimeIdMappings(dio, null, seeded.service);
    final resolver = MalIdResolver(dio, null, seeded.service);

    final tv = (await mappings.byMalId(
      _mal + 1,
      aniListId: _ani + 1,
      isMovie: false,
    ))!;
    expect(tv.tmdbId, _tmdb + 1);
    expect(tv.tmdbType, AniMapMediaType.tv);
    expect(tv.tvdbId, _tvdb + 1);
    expect(tv.aniListId, _ani + 1);
    expect(tv.imdbId, isNull);
    expect(AnimeIds.fromJson(tv.toJson())?.tmdbType, AniMapMediaType.tv);

    final movie = (await mappings.byAniListId(_ani + 22, isMovie: true))!;
    expect(movie.tmdbId, _tmdb + 2);
    expect(movie.tmdbType, AniMapMediaType.movie);
    expect(await resolver.resolveExternalIds(aniListId: _ani + 2), _mal + 2);
    expect(
      await resolver.resolveForItem(
        syncData: {'malId': '${_mal + 9}', 'anilistId': '${_ani + 1}'},
      ),
      _mal + 9,
    ); // Existing explicit MAL identity wins.
    expect(fallbackCalls, isEmpty);

    // Wrong requested media kind, shared TV work, ambiguous TMDB targets,
    // and conflicting supplied AniList IDs all retain the existing fallback.
    expect((await mappings.byMalId(_mal + 2, isMovie: false))?.tmdbId, 990002);
    expect((await mappings.byMalId(_mal + 3, isMovie: false))?.tmdbId, 990003);
    expect((await mappings.byMalId(_mal + 5, isMovie: false))?.tmdbId, 990005);
    expect(
      (await mappings.byMalId(_mal + 1, aniListId: _ani + 2))?.tmdbId,
      990001,
    );
    final tvdbOnly = (await mappings.byMalId(_mal + 6, isMovie: false))!;
    expect(tvdbOnly.tvdbId, _tvdb + 6);
    expect(tvdbOnly.tmdbId, isNull);
    expect((await mappings.byAniListId(_ani + 6))?.tmdbId, 990003);
    // Direct reverse lookup also must not pick one of two local MAL rows.
    expect((await mappings.byAniListId(_ani + 3))?.tmdbId, 990003);
    expect(await resolver.resolveExternalIds(aniListId: _ani + 3), _mal + 3);
    expect(fallbackCalls, [
      {'mal_id': '${_mal + 2}'},
      {'mal_id': '${_mal + 3}'},
      {'mal_id': '${_mal + 5}'},
      {'mal_id': '${_mal + 1}'},
      {'mal_id': '${_mal + 6}'},
      {'anilist_id': '${_ani + 6}'},
      {'anilist_id': '${_ani + 3}'},
      {'anilist_id': '${_ani + 3}'},
    ]);

    // A subsequently correct local match still wins over an earlier legacy
    // cached response, and none of these reads requested another export.
    expect(
      (await mappings.byMalId(
        _mal + 1,
        aniListId: _ani + 1,
        isMovie: false,
      ))?.tmdbId,
      _tmdb + 1,
    );
    expect(fallbackCalls, hasLength(8));
    // Existing per-ID persisted cache remains reachable when the local
    // catalogue has no match, without any new transport.
    final storage = MemoryStorageService();
    await storage.setString(
      'anime_id_mappings_json',
      jsonEncode({
        '${_mal + 88}': {'imdb': 'tt987654', 'tmdb': 988088, 'tvdb': 985088},
      }),
    );
    await storage.setString(
      'mal_id_by_title_json',
      jsonEncode({'anilist:${_ani + 88}': _mal + 88}),
    );
    final persisted = await AnimeIdMappings(
      dio,
      storage,
      seeded.service,
    ).byMalId(_mal + 88, isMovie: false);
    expect(persisted?.imdbId, 'tt987654');
    expect(persisted?.tmdbId, 988088);
    expect(persisted?.tvdbId, 985088);
    expect(persisted?.tmdbType, isNull); // Old untyped fallback unchanged.
    expect(
      await MalIdResolver(
        dio,
        storage,
        seeded.service,
      ).resolveExternalIds(aniListId: _ani + 88),
      _mal + 88,
    );
    expect(fallbackCalls, hasLength(8));
    expect(seeded.adapter.requests, hasLength(1));
  });
}
