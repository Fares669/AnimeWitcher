import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:animewitcher/core/services/external_clear_logo_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../extensions/providers/firestore_wire_fixture.dart';

const _tmdbKey = '1234567890abcdef1234567890abcdef';
const _tmdbKey2 = 'abcdef1234567890abcdef1234567890';
const _readToken = 'fixture.Read.AccessToken';
const _tvdbKey = 'fixture-project-key';
const _tvdbPin = '12345';

ResponseBody _json(Object? value, {int status = 200, int? retryAfter}) =>
    ResponseBody.fromString(
      jsonEncode(value),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
        if (retryAfter != null) 'retry-after': [retryAfter.toString()],
      },
    );

Map<String, Object?> _tmdbLogo(
  String path,
  String? language, {
  num vote = 1,
  int width = 500,
}) => {
  'file_path': path,
  'iso_639_1': language,
  'width': width,
  'vote_average': vote,
};

Map<String, Object?> _tvdbArt(
  String path,
  String language,
  int type, {
  int score = 1,
}) => {'image': path, 'language': language, 'type': type, 'score': score};

Map<String, Object?> _tvdb(Object? data) => {'status': 'success', 'data': data};

const _types = [
  {'id': 5, 'name': 'ClearLogo', 'slug': 'clearlogo', 'recordType': 'series'},
  {'id': 23, 'name': 'ClearLogo', 'slug': 'clearlogo', 'recordType': 'movie'},
  {'id': 9, 'name': 'ClearArt', 'slug': 'clearart', 'recordType': 'series'},
  {'id': 14, 'name': 'Poster', 'slug': 'poster', 'recordType': 'movie'},
];

void _expectApiHost(RequestOptions request, String provider) {
  expect(request.uri.scheme, 'https');
  expect(request.followRedirects, isFalse);
  expect(request.maxRedirects, 0);
  expect(
    request.uri.host,
    provider == 'tmdb' ? 'api.themoviedb.org' : 'api4.thetvdb.com',
  );
}

String? _authorization(RequestOptions request) {
  for (final entry in request.headers.entries) {
    if (entry.key.toLowerCase() == 'authorization') {
      return entry.value as String?;
    }
  }
  return null;
}

/// Simulates an adapter that keeps a request pending even after Dio receives
/// the cancellation signal. No real network or credential is involved.
final class _HeldLogoAdapter implements HttpClientAdapter {
  final reached = Completer<void>();
  final cancelled = Completer<void>();
  final held = Completer<ResponseBody>();
  int calls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    _expectApiHost(options, 'tmdb');
    calls++;
    if (calls == 1) {
      expect(cancelFuture, isNotNull);
      unawaited(
        cancelFuture!.then((_) {
          cancelled.complete();
        }),
      );
      reached.complete();
      return held.future;
    }
    return _json({
      'id': 42,
      'logos': [_tmdbLogo('/fresh.png', 'en')],
    });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test(
    'unconfigured or malformed provider credentials do not use network',
    () async {
      final wire = FirestoreWireAdapter(
        (_) => throw StateError('unexpected I/O'),
      );
      final service = ExternalClearLogoService(
        dio: Dio()..httpClientAdapter = wire,
      );
      addTearDown(service.dispose);
      expect(
        await service.tmdbLogos(id: 1, isMovie: false, credential: ''),
        isEmpty,
      );
      expect(
        await service.tmdbLogos(
          id: 1,
          isMovie: false,
          credential: 'bad\r\nkey',
        ),
        isEmpty,
      );
      expect(
        await service.tvdbLogos(id: 1, isMovie: false, apiKey: ''),
        isEmpty,
      );
      expect(
        await service.tvdbLogos(
          id: 1,
          isMovie: false,
          apiKey: _tvdbKey,
          pin: 'bad pin',
        ),
        isEmpty,
      );
      expect(wire.requests, isEmpty);
    },
  );

  test('TMDB v3 exact namespace and ranked credential-free logos', () async {
    final wire = FirestoreWireAdapter((request) {
      _expectApiHost(request, 'tmdb');
      expect(request.method, 'GET');
      if (request.uri.path == '/3/tv/1429/images') {
        expect(request.uri.queryParameters, {'api_key': _tmdbKey});
        expect(_authorization(request), isNull);
      } else {
        expect(request.uri.path, '/3/movie/1429/images');
        expect(request.uri.queryParameters, isEmpty);
        expect(_authorization(request), 'Bearer $_readToken');
      }
      return _json({
        'id': 1429,
        'logos': [
          _tmdbLogo('/ja.png', 'ja', vote: 10),
          _tmdbLogo('/ar-low.png', 'ar', vote: 1),
          _tmdbLogo('/en.svg', 'en', vote: 4),
          _tmdbLogo('/ar.png', 'ar', vote: 5),
          _tmdbLogo('/not-a-logo.jpg', 'ar', vote: 10),
          _tmdbLogo('/with-token.png?api_key=bad', 'ar', vote: 10),
          _tmdbLogo('//third-party.test/invalid.png', 'ar', vote: 10),
          _tmdbLogo('/ar.png', 'ar', vote: 2),
        ],
      });
    });
    final service = ExternalClearLogoService(
      dio: Dio()..httpClientAdapter = wire,
    );
    addTearDown(service.dispose);
    final first = service.tmdbLogos(
      id: 1429,
      isMovie: false,
      credential: _tmdbKey,
    );
    final duplicate = service.tmdbLogos(
      id: 1429,
      isMovie: false,
      credential: _tmdbKey,
    );
    expect(identical(first, duplicate), isTrue);
    const expected = [
      'https://image.tmdb.org/t/p/w500/ar.png',
      'https://image.tmdb.org/t/p/w500/ar-low.png',
      'https://image.tmdb.org/t/p/w500/en.png',
    ];
    expect(await first, expected);
    expect(await duplicate, expected);
    expect(
      await service.tmdbLogos(id: 1429, isMovie: false, credential: _tmdbKey),
      expected,
    );
    expect(wire.requests, hasLength(1));
    expect(
      await service.tmdbLogos(
        id: 1429,
        isMovie: true,
        credential: 'Bearer $_readToken',
      ),
      expected,
    );
    expect(wire.requests, hasLength(2));
  });

  test(
    'old credential queries cannot return or cache after replacement',
    () async {
      final hold = Completer<ResponseBody>();
      final reached = Completer<void>();
      final wire = FirestoreWireAdapter((request) {
        _expectApiHost(request, 'tmdb');
        if (request.uri.queryParameters['api_key'] == _tmdbKey) {
          reached.complete();
          return hold.future;
        }
        expect(request.uri.queryParameters['api_key'], _tmdbKey2);
        return _json({
          'id': 7,
          'logos': [_tmdbLogo('/new.png', 'ja')],
        });
      });
      final service = ExternalClearLogoService(
        dio: Dio()..httpClientAdapter = wire,
      );
      addTearDown(service.dispose);
      final old = service.tmdbLogos(
        id: 7,
        isMovie: false,
        credential: _tmdbKey,
      );
      await reached.future;
      const updated = ['https://image.tmdb.org/t/p/w500/new.png'];
      expect(
        await service.tmdbLogos(id: 7, isMovie: false, credential: _tmdbKey2),
        updated,
      );
      hold.complete(
        _json({
          'id': 7,
          'logos': [_tmdbLogo('/old.png', 'ar')],
        }),
      );
      expect(await old, isEmpty);
      expect(
        await service.tmdbLogos(id: 7, isMovie: false, credential: _tmdbKey2),
        updated,
      );
      expect(wire.requests, hasLength(2));
      service.clearCredentials();
      expect(
        await service.tmdbLogos(id: 7, isMovie: false, credential: _tmdbKey2),
        updated,
      );
      expect(wire.requests, hasLength(3));
    },
  );

  test(
    'rate limit cooldown is respected and cache is bounded by expiry',
    () async {
      var now = DateTime.utc(2027);
      var attempts = 0;
      final wire = FirestoreWireAdapter((request) {
        _expectApiHost(request, 'tmdb');
        attempts++;
        return switch (attempts) {
          1 => _json({}, status: 429, retryAfter: 6),
          _ => _json({'id': 1, 'logos': []}),
        };
      });
      final service = ExternalClearLogoService(
        dio: Dio()..httpClientAdapter = wire,
        now: () => now,
      );
      addTearDown(service.dispose);
      Future<List<String>> request() =>
          service.tmdbLogos(id: 1, isMovie: false, credential: _tmdbKey);
      expect(await request(), isEmpty);
      now = now.add(const Duration(seconds: 5));
      expect(await request(), isEmpty);
      expect(attempts, 1);
      now = now.add(const Duration(seconds: 2));
      expect(await request(), isEmpty);
      expect(await request(), isEmpty);
      expect(attempts, 2);
      now = now.add(const Duration(minutes: 21));
      expect(await request(), isEmpty);
      expect(attempts, 3);
    },
  );

  test('TVDB v4 logs in once, discovers type; verifies exact logo/CDN/language', () async {
    final wire = FirestoreWireAdapter((request) {
      _expectApiHost(request, 'tvdb');
      if (request.uri.path == '/v4/login') {
        expect(request.method, 'POST');
        expect(_authorization(request), isNull);
        expect(request.uri.queryParameters, isEmpty);
        expect(request.data, {'apikey': _tvdbKey, 'pin': _tvdbPin});
        return _json(_tvdb({'token': 'tvdb.fixture.Token'}));
      }
      expect(request.method, 'GET');
      expect(_authorization(request), 'Bearer tvdb.fixture.Token');
      if (request.uri.path == '/v4/artwork/types') return _json(_tvdb(_types));
      if (request.uri.path == '/v4/series/331753/artworks') {
        expect(request.uri.queryParameters, {'type': '5'});
        return _json(
          _tvdb({
            'id': 331753,
            'artworks': [
              _tvdbArt(
                'v4/series/331753/clearlogo/ja.png',
                'jpn',
                5,
                score: 90,
              ),
              _tvdbArt('/banners/v4/series/331753/clearlogo/en.png', 'eng', 5),
              _tvdbArt(
                'https://artworks.thetvdb.com/banners/v4/series/331753/clearlogo/ar.png',
                'ara',
                5,
              ),
              _tvdbArt('v4/series/331753/poster/art.png', 'ara', 9, score: 95),
              _tvdbArt('v4/series/331753/clearlogo/wrong-movie.png', 'ara', 23),
              _tvdbArt(
                'https://attacker.invalid/banners/foreign.png',
                'ara',
                5,
                score: 99,
              ),
              _tvdbArt(
                '/banners/path/to/leak.png?token=forbidden',
                'ara',
                5,
                score: 99,
              ),
              _tvdbArt('/banners/../outside.png', 'ara', 5, score: 99),
            ],
          }),
        );
      }
      expect(request.uri.path, '/v4/movies/331753/extended');
      expect(request.uri.queryParameters, isEmpty);
      return _json(
        _tvdb({
          'id': 331753,
          'artworks': [
            _tvdbArt('banners/v4/movies/331753/clearlogo/movie.png', 'eng', 23),
            _tvdbArt(
              'banners/v4/movies/331753/logo/wrong-series.png',
              'ara',
              5,
            ),
          ],
        }),
      );
    });
    final service = ExternalClearLogoService(
      dio: Dio()..httpClientAdapter = wire,
    );
    addTearDown(service.dispose);
    Future<List<String>> request({required bool movie}) => service.tvdbLogos(
      id: 331753,
      isMovie: movie,
      apiKey: _tvdbKey,
      pin: _tvdbPin,
    );
    final series = request(movie: false);
    final movie = request(movie: true);
    expect(await series, [
      'https://artworks.thetvdb.com/banners/v4/series/331753/clearlogo/ar.png',
      'https://artworks.thetvdb.com/banners/v4/series/331753/clearlogo/en.png',
      'https://artworks.thetvdb.com/banners/v4/series/331753/clearlogo/ja.png',
    ]);
    expect(await movie, [
      'https://artworks.thetvdb.com/banners/v4/movies/331753/clearlogo/movie.png',
    ]);
    expect(await request(movie: false), hasLength(3));
    final paths = wire.requests.map((request) => request.uri.path).toList();
    expect(paths.take(2), ['/v4/login', '/v4/artwork/types']);
    expect(
      paths.skip(2),
      unorderedEquals([
        '/v4/series/331753/artworks',
        '/v4/movies/331753/extended',
      ]),
    );
  });

  test(
    'TVDB retries one denied bearer after login, omits absent optional PIN',
    () async {
      var logins = 0;
      var reads = 0;
      final wire = FirestoreWireAdapter((request) {
        _expectApiHost(request, 'tvdb');
        if (request.uri.path == '/v4/login') {
          logins++;
          expect(request.data, {'apikey': _tvdbKey});
          return _json(_tvdb({'token': 'fixture-token-$logins'}));
        }
        if (request.uri.path == '/v4/artwork/types')
          return _json(_tvdb(_types));
        expect(request.uri.path, '/v4/series/1/artworks');
        reads++;
        if (reads == 1) {
          expect(_authorization(request), 'Bearer fixture-token-1');
          return _json({'status': 'failure'}, status: 401);
        }
        expect(_authorization(request), 'Bearer fixture-token-2');
        return _json(
          _tvdb({
            'id': 1,
            'artworks': [
              _tvdbArt('v4/series/1/clearlogo/result.png', 'jpn', 5),
            ],
          }),
        );
      });
      final service = ExternalClearLogoService(
        dio: Dio()..httpClientAdapter = wire,
      );
      addTearDown(service.dispose);
      expect(await service.tvdbLogos(id: 1, isMovie: false, apiKey: _tvdbKey), [
        'https://artworks.thetvdb.com/banners/v4/series/1/clearlogo/result.png',
      ]);
      expect(logins, 2);
      expect(reads, 2);
    },
  );

  test(
    'TVDB project denied on login falls back without repeated attempts',
    () async {
      final wire = FirestoreWireAdapter((request) {
        _expectApiHost(request, 'tvdb');
        expect(request.uri.path, '/v4/login');
        return _json({'status': 'failure'}, status: 401);
      });
      final service = ExternalClearLogoService(
        dio: Dio()..httpClientAdapter = wire,
      );
      addTearDown(service.dispose);
      expect(
        await service.tvdbLogos(id: 1, isMovie: false, apiKey: _tvdbKey),
        isEmpty,
      );
      expect(
        await service.tvdbLogos(id: 2, isMovie: false, apiKey: _tvdbKey),
        isEmpty,
      );
      expect(wire.requests, hasLength(1));
      expect(
        await service.tvdbLogos(id: 2, isMovie: false, apiKey: 'replacement'),
        isEmpty,
      );
      expect(wire.requests, hasLength(2));
    },
  );

  testWidgets(
    'network deadline cancels Dio and does not cache a late response',
    (tester) async {
      final wire = _HeldLogoAdapter();
      final service = ExternalClearLogoService(
        dio: Dio()..httpClientAdapter = wire,
      );
      addTearDown(service.dispose);
      List<String>? arrived;
      final first = service.tmdbLogos(
        id: 42,
        isMovie: false,
        credential: _tmdbKey,
      );
      unawaited(
        first.then((value) {
          arrived = value;
        }),
      );
      await tester.pump();
      expect(wire.reached.isCompleted, isTrue);
      expect(arrived, isNull);
      await tester.pump(const Duration(seconds: 5));
      expect(arrived, isEmpty);
      expect(wire.cancelled.isCompleted, isTrue);
      wire.held.complete(
        _json({
          'id': 42,
          'logos': [_tmdbLogo('/discarded.png', 'ar')],
        }),
      );
      List<String>? retried;
      final retry = service.tmdbLogos(
        id: 42,
        isMovie: false,
        credential: _tmdbKey,
      );
      unawaited(
        retry.then((value) {
          retried = value;
        }),
      );
      await tester.pump();
      expect(retried, ['https://image.tmdb.org/t/p/w500/fresh.png']);
      expect(wire.calls, 2);
    },
  );
}
