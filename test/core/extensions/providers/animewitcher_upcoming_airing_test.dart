import 'dart:convert';
import 'dart:typed_data';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/domain/entity/native_upcoming_airing.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _native = 'com.fares669.animewitcher.native';

MultimediaItem _item(String id, {String provider = _native}) => MultimediaItem(
  title: id,
  url: 'https://animewitcher.com/watch/$id',
  posterUrl: '',
  contentType: MultimediaContentType.anime,
  provider: provider,
);

void main() {
  test('restored future dates paint immediately, obey filters and skip fresh network', () async {
    final clock = DateTime.utc(2026, 12, 29, 8);
    var hide = true;
    final adapter = _WireAdapter((_) => throw StateError('fresh cache must not fetch'));
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(() => dio.close(force: true));
    final source = AnimeWitcherNativeProvider(
      dio, SettingsRepository(MemoryStorageService()),
      isEcchiHidden: () => hide,
    );
    source.prepareUpcomingAiringScope('account-a', {
      'future': _saved(clock, clock.add(const Duration(hours: 2))),
      'hidden': _saved(clock, clock.add(const Duration(hours: 3)), ecchi: true),
      'expired': _saved(clock, clock.subtract(const Duration(seconds: 1))),
    });
    final items = [_item('future'), _item('hidden'), _item('expired')];
    expect(source.cachedUpcomingAiring(items, now: clock).single.title, 'future');
    hide = false;
    expect(source.cachedUpcomingAiring(items, now: clock).map((item) => item.title),
        ['future', 'hidden']);
    await source.refreshUpcomingAiring([items.first], now: () => clock);
    expect(adapter.requests, isEmpty);
    expect(source.upcomingAiringSnapshot('other', items), isNull);
    source.prepareUpcomingAiringScope('account-b', const {});
    expect(source.cachedUpcomingAiring(items, now: clock), isEmpty);
  });

  test('stale future cache survives transient failure but denial persists across restart', () async {
    final at = DateTime.utc(2026, 12, 29, 8);
    final clock = at.add(const Duration(minutes: 30));
    final deadline = clock.add(const Duration(hours: 2));
    var status = 503;
    final adapter = _WireAdapter((request) => request.uri.path.endsWith(':batchGet')
      ? _wire('{"error":{}}', status: status)
      : _wire('[{"readTime":"2026-12-29T08:30:00Z"}]'));
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(() => dio.close(force: true));
    final source = AnimeWitcherNativeProvider(dio, SettingsRepository(MemoryStorageService()));
    final items = [_item('future')];
    source.prepareUpcomingAiringScope('account-a', {'future': _saved(at, deadline)});
    expect(source.cachedUpcomingAiring(items, now: clock), hasLength(1));
    expect(source.hasCompleteUpcomingAiring(items, now: clock), isFalse);
    await source.refreshUpcomingAiring(items, now: () => clock);
    expect(source.cachedUpcomingAiring(items, now: clock), hasLength(1));
    status = 403;
    await source.refreshUpcomingAiring(items, now: () => clock, retry: true);
    expect(source.cachedUpcomingAiring(items, now: clock), isEmpty);
    final saved = source.upcomingAiringSnapshot('account-a', items)!;
    expect(saved['future']!.denied, isTrue);
    expect(saved['future']!.unixTime, isNull);
    final encoded = encodeNativeUpcomingAiring(saved['future']!);
    final restarted = AnimeWitcherNativeProvider(dio, SettingsRepository(MemoryStorageService()));
    restarted.prepareUpcomingAiringScope('account-a', {
      'future': decodeNativeUpcomingAiring(jsonDecode(jsonEncode(encoded)))!,
    });
    expect(restarted.cachedUpcomingAiring(items, now: clock), isEmpty);
    expect(restarted.hasCompleteUpcomingAiring(items, now: clock), isFalse);
    final readsBefore = adapter.requests.length;
    await restarted.refreshUpcomingAiring(items, now: () => clock);
    expect(adapter.requests, hasLength(readsBefore), reason: 'persisted denial cooldown');
  });

  test('reads only known native IDs in 30-card timing batches, caches and expires', () async {
    final dio = Dio();
    addTearDown(() => dio.close(force: true));
    var clock = DateTime.utc(2026, 12, 29, 8);
    final deadline = clock.add(const Duration(hours: 2));
    final requests = <List<String>>[];
    final fallbackRequests = <RequestOptions>[];
    var omitLast = false;
    var hidden = true;
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      if (options.uri.path.endsWith('/documents:runQuery')) {
        fallbackRequests.add(options);
        handler.resolve(Response<dynamic>(
          requestOptions: options,
          data: '[{"readTime":"2026-12-29T08:00:00Z"}]',
        ));
        return;
      }
      expect(options.uri.path, endsWith('/documents:batchGet'));
      final names = List<String>.from(options.data['documents'] as List);
      final ids = names.map((name) => name.split('/').last).toList();
      expect(ids.length, lessThanOrEqualTo(30));
      expect(names, everyElement(contains('/documents/anime_list/')));
      requests.add(ids);
      final mask = List<String>.from(options.data['mask']['fieldPaths'] as List);
      expect(mask, containsAll(['nextEpTimeInSec', 'details.nextEpTimeInSec', 'details.state']));
      expect(mask, isNot(contains(anyOf('episode', 'latest_episode', 'poster', 'name'))));
      handler.resolve(Response<dynamic>(
        requestOptions: options,
        data: [
          for (final (i, id) in ids.indexed.toList().reversed)
            if (!(id == 'unreturned' && omitLast))
              if (id == 'id31' || id == 'completed' || id == 'hidden')
              {
                'found': {
                  'name': names[i],
                  'fields': {
                    'details': {
                      'mapValue': {
                        'fields': {
                          'state': {'stringValue': id == 'completed' ? 'مكتمل' : 'مستمر'},
                          'nextEpTimeInSec': {
                            'integerValue': '${deadline.millisecondsSinceEpoch ~/ 1000}',
                          },
                        },
                      },
                    },
                    if (id == 'hidden') 'tags': {
                      'arrayValue': {
                        'values': [
                          {'stringValue': 'Ecchi'},
                        ],
                      },
                    },
                  },
                },
              }
            else
              {'missing': names[i]},
        ],
      ));
    }));
    final source = AnimeWitcherNativeProvider(
      dio,
      SettingsRepository(MemoryStorageService()),
      isEcchiHidden: () => hidden,
    );
    final items = [
      for (var i = 1; i <= 31; i++) _item('id$i'),
      _item('completed'),
      _item('hidden'),
      _item('id31'),
      _item('unrelated', provider: 'anime3rb'),
    ];
    DateTime now() => clock;
    await source.refreshUpcomingAiring(items, now: now);
    expect(requests.map((batch) => batch.length), [30, 3]);
    expect(source.hasCompleteUpcomingAiring(items, now: clock), isTrue);
    final upcoming = source.cachedUpcomingAiring(items, now: clock);
    expect(upcoming.single.title, 'id31');
    expect(upcoming.single.nextAiring!.episode, 0);
    hidden = false;
    expect(source.cachedUpcomingAiring(items, now: clock).map((item) => item.title), [
      'hidden', 'id31',
    ]);

    clock = clock.add(const Duration(minutes: 4));
    await source.refreshUpcomingAiring(items, now: now);
    expect(requests, hasLength(2));

    clock = clock.add(const Duration(minutes: 17));
    await source.refreshUpcomingAiring(items, now: now);
    expect(requests, hasLength(4));
    expect(source.cachedUpcomingAiring(items, now: deadline), isEmpty);

    omitLast = true;
    final partial = [_item('unreturned')];
    await source.refreshUpcomingAiring(partial, now: now);
    expect(source.hasCompleteUpcomingAiring(partial, now: clock), isFalse);
    await source.refreshUpcomingAiring(partial, now: now);
    expect(requests, hasLength(5), reason: 'Missing response body backs off');
    expect(fallbackRequests, hasLength(1));
    clock = clock.add(const Duration(minutes: 2));
    omitLast = false;
    await source.refreshUpcomingAiring(partial, now: now);
    expect(requests, hasLength(6));
    expect(source.hasCompleteUpcomingAiring(partial, now: clock), isTrue);
  });

  for (final newlineDelimited in [true, false]) {
    test('real Dio wire accepts ${newlineDelimited ? 'NDJSON' : 'JSON array'}', () async {
      final clock = DateTime.utc(2026, 12, 29, 8);
      final deadline = clock.add(const Duration(hours: 3));
      final adapter = _WireAdapter((request) {
        expect(request.uri.path, endsWith('/documents:batchGet'));
        expect(request.responseType, ResponseType.plain);
        final names = List<String>.from(request.data['documents'] as List);
        final rows = [
          {'missing': names.last},
          {'found': _document(names.first, deadline)},
        ];
        return _wire(newlineDelimited
          ? rows.map(jsonEncode).join('\n')
          : jsonEncode(rows));
      });
      final dio = Dio()..httpClientAdapter = adapter;
      addTearDown(() => dio.close(force: true));
      final source = AnimeWitcherNativeProvider(
        dio, SettingsRepository(MemoryStorageService()),
      );
      final items = [_item('known'), _item('missing')];
      await source.refreshUpcomingAiring(items, now: () => clock);
      expect(source.cachedUpcomingAiring(items, now: clock).single.title, 'known');
      expect(source.hasCompleteUpcomingAiring(items, now: clock), isTrue);
      expect(adapter.requests, hasLength(1));
    });
  }

  test('truncated batch retains good rows, queries only unresolved names', () async {
    final clock = DateTime.utc(2026, 12, 29, 8);
    final deadline = clock.add(const Duration(hours: 2));
    final adapter = _WireAdapter((request) {
      if (request.uri.path.endsWith(':batchGet')) {
        final names = List<String>.from(request.data['documents'] as List);
        return _wire('${jsonEncode({'found': _document(names.first, deadline)})}\n{"found":');
      }
      expect(request.uri.path, endsWith('/documents:runQuery'));
      final query = request.data['structuredQuery'] as Map;
      expect(query['limit'], 1);
      final filter = query['where']['fieldFilter'];
      expect(filter['field']['fieldPath'], '__name__');
      expect(filter['op'], 'IN');
      final refs = filter['value']['arrayValue']['values'] as List;
      expect(refs, hasLength(1));
      final name = refs.single['referenceValue'] as String;
      expect(name, endsWith('/anime_list/late'));
      final fields = (query['select']['fields'] as List)
          .map((field) => field['fieldPath']);
      expect(fields, contains('nextEpTimeInSec'));
      expect(fields, isNot(contains('poster')));
      return _wire(jsonEncode([
        {'document': _document(name, deadline.add(const Duration(hours: 2)))},
      ]));
    });
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(() => dio.close(force: true));
    final source = AnimeWitcherNativeProvider(
      dio, SettingsRepository(MemoryStorageService()),
    );
    final items = [_item('early'), _item('late')];
    await source.refreshUpcomingAiring(items, now: () => clock);
    expect(source.cachedUpcomingAiring(items, now: clock).map((item) => item.title),
        ['early', 'late']);
    expect(source.hasCompleteUpcomingAiring(items, now: clock), isTrue);
    expect(adapter.requests, hasLength(2));
  });

  test('unsupported batch uses the exact public schedule query, denied data does not', () async {
    final clock = DateTime.utc(2026, 12, 29, 8);
    final deadline = clock.add(const Duration(hours: 2));
    var firstStatus = 405;
    final adapter = _WireAdapter((request) {
      if (request.uri.path.endsWith(':batchGet')) {
        return _wire('{"error":{}}', status: firstStatus);
      }
      expect(request.uri.path, endsWith('/documents:runQuery'));
      final query = request.data['structuredQuery'] as Map;
      final refs = query['where']['fieldFilter']['value']['arrayValue']['values'] as List;
      final name = refs.single['referenceValue'] as String;
      expect(name, endsWith('/anime_list/available'));
      return _wire(jsonEncode([{'document': _document(name, deadline)}]));
    });
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(() => dio.close(force: true));
    final source = AnimeWitcherNativeProvider(
      dio, SettingsRepository(MemoryStorageService()),
    );
    final items = [_item('available')];
    await source.refreshUpcomingAiring(items, now: () => clock);
    expect(source.cachedUpcomingAiring(items, now: clock), hasLength(1));
    expect(adapter.requests, hasLength(2));

    firstStatus = 403;
    final denied = [_item('denied')];
    await source.refreshUpcomingAiring(denied, now: () => clock);
    expect(source.hasCompleteUpcomingAiring(denied, now: clock), isFalse);
    expect(source.cachedUpcomingAiring(denied, now: clock), isEmpty);
    expect(adapter.requests, hasLength(3));
    await source.refreshUpcomingAiring(denied, now: () => clock);
    expect(adapter.requests, hasLength(3), reason: 'retry cooldown');
    await source.refreshUpcomingAiring(denied, now: () => clock, retry: true);
    expect(adapter.requests, hasLength(4), reason: 'explicit retry');
  });


  test('scoped embedded stream denial invalidates denied ID without fallback', () async {
    final clock = DateTime.utc(2026, 12, 29, 8);
    final deadline = clock.add(const Duration(hours: 2));
    final adapter = _WireAdapter((request) {
      expect(request.uri.path, endsWith(':batchGet'));
      final names = List<String>.from(request.data['documents'] as List);
      return _wire([
        {'found': _document(names.first, deadline)},
        {'found': _document(names[1], deadline)},
        {
          'name': names[1],
          'error': {'code': 403, 'status': 'PERMISSION_DENIED'},
        },
        {'found': _document(names.last, deadline)},
      ].map(jsonEncode).join('\n'));
    });
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(() => dio.close(force: true));
    final source = AnimeWitcherNativeProvider(
      dio, SettingsRepository(MemoryStorageService()),
      algoliaSearchApiKey: 'fixture-key',
    );
    final items = [_item('a'), _item('denied'), _item('z')];
    await source.refreshUpcomingAiring(items, now: () => clock);
    expect(source.cachedUpcomingAiring(items, now: clock).map((item) => item.title),
        ['a', 'z']);
    expect(source.hasCompleteUpcomingAiring(items, now: clock), isFalse);
    expect(adapter.requests, hasLength(1));
  });

  test('unscoped embedded query denial discards query rows but preserves earlier batch rows', () async {
    final clock = DateTime.utc(2026, 12, 29, 8);
    final deadline = clock.add(const Duration(hours: 2));
    final adapter = _WireAdapter((request) {
      if (request.uri.path.endsWith(':batchGet')) {
        final names = List<String>.from(request.data['documents'] as List);
        return _wire(jsonEncode([{'found': _document(names.first, deadline)}]));
      }
      expect(request.uri.path, endsWith(':runQuery'));
      final query = request.data['structuredQuery'] as Map;
      final refs = query['where']['fieldFilter']['value']['arrayValue']['values'] as List;
      expect(refs, hasLength(2));
      return _wire([
        {'document': _document(refs.first['referenceValue'] as String, deadline)},
        {'error': {'code': 401, 'status': 'UNAUTHENTICATED'}},
      ].map(jsonEncode).join('\n'));
    });
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(() => dio.close(force: true));
    final source = AnimeWitcherNativeProvider(
      dio, SettingsRepository(MemoryStorageService()),
      algoliaSearchApiKey: 'fixture-key',
    );
    final items = [_item('a'), _item('denied'), _item('unreturned')];
    await source.refreshUpcomingAiring(items, now: () => clock);
    expect(source.cachedUpcomingAiring(items, now: clock).single.title, 'a');
    expect(source.hasCompleteUpcomingAiring(items, now: clock), isFalse);
    expect(adapter.requests, hasLength(2));
  });

  test('missing date can use the original series index, filtered to exact IDs', () async {
    final clock = DateTime.utc(2026, 12, 29, 8);
    final deadline = clock.add(const Duration(hours: 2));
    final adapter = _WireAdapter((request) {
      if (request.uri.path.endsWith(':batchGet')) {
        final names = List<String>.from(request.data['documents'] as List);
        return _wire(jsonEncode([
          {
            'found': {
              'name': names.single,
              'fields': {'state': {'stringValue': 'مستمر'}},
            },
          },
        ]));
      }
      if (request.uri.path.endsWith('/Settings/constants')) {
        return _wire(jsonEncode({
          'fields': {
            'search_settings': {
              'mapValue': {
                'fields': {
                  'app_id_v3': {'stringValue': 'SCHEDAPP'},
                  'api_key': {'stringValue': 'fixture-key'},
                },
              },
            },
          },
        }));
      }
      expect(request.uri.path, endsWith('/indexes/series/query'));
      final params = Uri.splitQueryString(request.data['params'] as String);
      expect(params['filters'], 'objectID:"indexed"');
      expect(params['hitsPerPage'], '1');
      expect(jsonDecode(params['attributesToRetrieve']!),
          contains('details.nextAiringAt'));
      return _wire(jsonEncode({
        'hits': [
          {'objectID': 'unrelated', 'nextEpTimeInSec': deadline.toIso8601String()},
          {
            'objectID': 'indexed',
            'details': {
              'state': 'مستمر',
              'nextAiringAt': deadline.toIso8601String(),
            },
          },
        ],
      }));
    });
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(() => dio.close(force: true));
    final source = AnimeWitcherNativeProvider(
      dio, SettingsRepository(MemoryStorageService()),
      algoliaSearchApiKey: 'fixture-key',
    );
    final items = [_item('indexed')];
    await source.refreshUpcomingAiring(items, now: () => clock);
    expect(source.cachedUpcomingAiring(items, now: clock).single.title, 'indexed');
    expect(source.hasCompleteUpcomingAiring(items, now: clock), isTrue);
    expect(adapter.requests, hasLength(3));
  });

}

class _WireAdapter implements HttpClientAdapter {
  _WireAdapter(this.respond);

  final ResponseBody Function(RequestOptions) respond;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _wire(String data, {int status = 200}) => ResponseBody.fromString(
  data,
  status,
  headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
);

Map<String, dynamic> _document(String name, DateTime date) => {
  'name': name,
  'fields': {
    'details': {
      'mapValue': {
        'fields': {'state': {'stringValue': 'مستمر'}},
      },
    },
    'nextEpTimeInSec': {'timestampValue': date.toIso8601String()},
  },
};

NativeUpcomingAiringRecord _saved(
  DateTime observed,
  DateTime deadline, {
  bool ecchi = false,
}) => (
  unixTime: deadline.millisecondsSinceEpoch ~/ 1000,
  ecchi: ecchi,
  denied: false,
  observedAtMs: observed.millisecondsSinceEpoch,
  expiresAtMs: observed.add(const Duration(minutes: 20)).millisecondsSinceEpoch,
);
