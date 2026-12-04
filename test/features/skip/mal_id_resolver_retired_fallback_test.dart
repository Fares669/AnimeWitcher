import 'dart:convert';
import 'dart:typed_data';

import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/skip/data/mal_id_resolver.dart';
import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

/// The same fixture can measure the parent revision without contacting any
/// provider: flutter test --dart-define=AW_JIKAN_STOCK=true <this file>.
const _stock = bool.fromEnvironment('AW_JIKAN_STOCK');
const _retiredDelay = Duration(milliseconds: 110);

class _Storage extends StorageService {
  final values = <String, String>{};

  @override
  String? getString(String key) => values[key];

  @override
  Future<void> setString(String key, String? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

class _Transport implements HttpClientAdapter {
  final requests = <String>[];
  final listIds = <String, int>{};
  final kitsuIds = <String, String>{};
  final mappings = <String, List<Map<String, Object>>>{};
  final aniZipIds = <String, int>{};
  final kitsuFailures = <String, int>{};
  final listFailures = <String, int>{};

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final parts = options.uri.pathSegments;
    switch ((options.method, options.uri.host)) {
      case ('POST', 'graphql.anilist.co'):
        final search = (options.data as Map)['variables']['search'] as String;
        requests.add('AniList:$search');
        final fail = listFailures[search];
        if (fail != null) return _body(const {'error': 'synthetic'}, fail);
        final id = listIds[search];
        return _body({
          'data': {
            'Media': id == null ? null : {'idMal': id},
          },
        });
      case ('GET', 'kitsu.io'):
        if (parts.last == 'mappings') {
          final id = parts[parts.length - 2];
          requests.add('KitsuMap:$id');
          return _body({
            'data': [
              for (final m in mappings[id] ?? []) {'attributes': m},
            ],
          });
        }
        final search = options.queryParameters['filter[text]'] as String;
        requests.add('Kitsu:$search');
        final fail = kitsuFailures[search];
        if (fail != null) return _body(const {'error': 'synthetic'}, fail);
        final id = kitsuIds[search];
        return _body({
          'data': [
            // Kitsu may rank a different title ahead of the actual match.
            {
              'id': 'unrelated',
              'attributes': {'canonicalTitle': 'Deliberately Unrelated'},
            },
            if (id != null)
              {
                'id': id,
                'attributes': {'canonicalTitle': search},
              },
          ],
        });
      case ('GET', 'api.ani.zip'):
        final id = options.queryParameters.entries.single;
        final key = '${id.key}:${id.value}';
        requests.add('AniZip:$key');
        final value = aniZipIds[key];
        return _body({
          'mappings': {if (value != null) 'mal_id': value},
        });
      case ('GET', 'api.jikan.moe'):
        requests.add('Retired:${options.queryParameters['q']}');
        await Future<void>.delayed(_retiredDelay);
        // Fixture-only failure and delay, not observed live network behavior.
        return _body(const {'error': 'retired fixture'}, 404);
      default:
        requests.add('UNEXPECTED:${options.method}:${options.uri}');
        return _body(const {'error': 'unexpected fixture request'}, 500);
    }
  }

  ResponseBody _body(Map<String, Object?> body, [int status = 200]) =>
      ResponseBody.fromString(
        jsonEncode(body),
        status,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );

  @override
  void close({bool force = false}) {}
}

/// Runs exactly one real resolver call on this deterministic scheduler.
/// Dio dispatches through zero-duration timers; only the retired endpoint
/// advances fixture time.
T _finish<T>(FakeAsync clock, Future<T> future, [int delayMs = 0]) {
  final done = <T>[];
  Object? error;
  future.then(done.add, onError: (Object e, StackTrace _) => error = e);
  clock.elapse(Duration.zero);
  if (delayMs > 0) {
    expect(done, isEmpty, reason: 'response must wait on the fixture');
    clock.elapse(Duration(milliseconds: delayMs - 1));
    expect(done, isEmpty, reason: 'delay must be on the measured path');
    clock.elapse(const Duration(milliseconds: 1));
    clock.flushMicrotasks();
  }
  expect(error, isNull);
  return done.single;
}

void main() {
  test('an unresolved title does not wait on a retired API', () {
    fakeAsync((clock) {
      const title = 'Fixture Falcon: Painted Horizon';
      const shorter = 'Fixture Falcon';
      final transport = _Transport();
      final dio = Dio()..httpClientAdapter = transport;
      final resolver = MalIdResolver(dio);
      final started = clock.elapsed;
      final result = _finish(
        clock,
        resolver.resolveForItem(
          title: title,
          alternativeTitles: const ['fixture falcon: painted horizon'],
        ),
        _stock ? 220 : 0,
      );
      expect(result, isNull);
      final elapsed = (clock.elapsed - started).inMilliseconds;
      final expected = [
        'AniList:$title',
        'Kitsu:$title',
        if (_stock) 'Retired:$title',
        'AniList:$shorter',
        'Kitsu:$shorter',
        if (_stock) 'Retired:$shorter',
      ];
      expect(transport.requests, expected);
      expect(elapsed, _stock ? 220 : 0);
      final retired = transport.requests.where((r) => r.startsWith('Retired:'));
      // Parsed by the paired evidence gate, not a wall-clock benchmark.
      print(
        'JIKAN_FIXTURE unresolved requests=${transport.requests.length} '
        'retired=${retired.length} simulated_ms=$elapsed',
      );
      // When all supported sources answer cleanly, the candidate can remember
      // the miss. Stock's synthetic retired-source failure made it incomplete.
      transport.requests.clear();
      expect(_finish(clock, resolver.resolve(title), _stock ? 220 : 0), isNull);
      expect(transport.requests, _stock ? expected : isEmpty);
      dio.close();
    });
  });

  test(
    'direct IDs, disk IDs and positive session IDs avoid remote requests',
    () {
      fakeAsync((clock) {
        final transport = _Transport()..listIds['Fixture Fresh Coral'] = 92013;
        final storage = _Storage()
          ..values['mal_id_by_title_json'] = '{"fixture disk coral":92012}';
        final dio = Dio()..httpClientAdapter = transport;
        final resolver = MalIdResolver(dio, storage);
        expect(
          _finish(
            clock,
            resolver.resolveForItem(
              syncData: {'awMalId': ' 92011 ', 'anidb_id': '631'},
              title: 'Fixture direct ignore',
            ),
          ),
          92011,
        );
        expect(_finish(clock, resolver.resolve('Fixture Disk Coral')), 92012);
        expect(transport.requests, isEmpty);
        expect(_finish(clock, resolver.resolve('Fixture Fresh Coral')), 92013);
        expect(transport.requests, ['AniList:Fixture Fresh Coral']);
        expect(jsonDecode(storage.values['mal_id_by_title_json']!), {
          'fixture disk coral': 92012,
          'fixture fresh coral': 92013,
        });
        expect(
          _finish(clock, MalIdResolver(dio).resolve(' FIXTURE fresh coral ')),
          92013,
        );
        expect(transport.requests, ['AniList:Fixture Fresh Coral']);
        dio.close();
      });
    },
  );

  test(
    'direct external, Kitsu MAL and Kitsu to ani.zip routes stay ordered',
    () {
      fakeAsync((clock) {
        final transport = _Transport()
          ..aniZipIds.addAll({
            'anidb_id:47741': 91340,
            'anilist_id:47742': 91341,
          })
          ..kitsuIds.addAll({
            'Fixture Direct Kitsu': 'ki1',
            'Fixture Mapped Kitsu': 'ki2',
          })
          ..mappings.addAll({
            'ki1': [
              {'externalSite': 'anidb/anime', 'externalId': '20000'},
              {'externalSite': 'myanimelist/anime', 'externalId': '91342'},
            ],
            'ki2': [
              {'externalSite': 'anilist/anime', 'externalId': '47742'},
            ],
          });
        final dio = Dio()..httpClientAdapter = transport;
        final resolver = MalIdResolver(dio);
        expect(
          _finish(
            clock,
            resolver.resolveForItem(
              syncData: {'anidbId': '47741'},
              title: 'Fixture do not search',
            ),
          ),
          91340,
        );
        expect(_finish(clock, resolver.resolve('Fixture Direct Kitsu')), 91342);
        expect(_finish(clock, resolver.resolve('Fixture Mapped Kitsu')), 91341);
        expect(transport.requests, [
          'AniZip:anidb_id:47741',
          'AniList:Fixture Direct Kitsu',
          'Kitsu:Fixture Direct Kitsu',
          'KitsuMap:ki1',
          'AniList:Fixture Mapped Kitsu',
          'Kitsu:Fixture Mapped Kitsu',
          'KitsuMap:ki2',
          'AniZip:anilist_id:47742',
        ]);
        dio.close();
      });
    },
  );

  test('a temporary Kitsu failure can recover without a cached miss', () {
    fakeAsync((clock) {
      const title = 'Fixture Recover Quartz';
      final transport = _Transport()..kitsuFailures[title] = 500;
      final dio = Dio()..httpClientAdapter = transport;
      final resolver = MalIdResolver(dio);
      expect(_finish(clock, resolver.resolve(title), _stock ? 110 : 0), isNull);
      expect(transport.requests, [
        'AniList:$title',
        'Kitsu:$title',
        'Kitsu:$title',
        if (_stock) 'Retired:$title',
      ]);
      transport.requests.clear();
      transport.kitsuFailures.remove(title);
      transport.kitsuIds[title] = 'recovered';
      transport.mappings['recovered'] = [
        {'externalSite': 'myanimelist/anime', 'externalId': '91343'},
      ];
      expect(_finish(clock, resolver.resolve(title)), 91343);
      expect(transport.requests, [
        'AniList:$title',
        'Kitsu:$title',
        'KitsuMap:recovered',
      ]);
      dio.close();
    });
  });

  // Keep this test last: the resolver deliberately shares cooldowns globally.
  test('do not pin a null result if a supported provider was cooling down', () {
    fakeAsync((clock) {
      const seed = 'Fixture Trigger Cooldown';
      const title = 'Fixture Recover While Cooling';
      final transport = _Transport()..listFailures[seed] = 429;
      final dio = Dio()..httpClientAdapter = transport;
      final resolver = MalIdResolver(dio);
      expect(_finish(clock, resolver.resolve(seed), _stock ? 110 : 0), isNull);
      expect(transport.requests, [
        'AniList:$seed',
        'Kitsu:$seed',
        if (_stock) 'Retired:$seed',
      ]);
      transport.requests.clear();

      expect(_finish(clock, resolver.resolve(title), _stock ? 110 : 0), isNull);
      expect(transport.requests, [
        'Kitsu:$title',
        if (_stock) 'Retired:$title',
      ]);
      transport.requests.clear();

      transport.kitsuIds[title] = 'newhit';
      transport.mappings['newhit'] = [
        {'externalSite': 'myanimelist/anime', 'externalId': '91344'},
      ];
      expect(_finish(clock, resolver.resolve(title)), 91344);
      expect(transport.requests, ['Kitsu:$title', 'KitsuMap:newhit']);
      dio.close();
    });
  });
}
