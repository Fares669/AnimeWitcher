import 'dart:convert';
import 'dart:typed_data';

import 'package:animewitcher/core/account/animewitcher_sync_ids.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/domain/entity/native_upcoming_airing.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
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

String _repeat(String value, int length) => List<String>.filled(length, value).join();

String _digest(Object? value) => sha256.convert(utf8.encode(jsonEncode(value))).toString();

MultimediaItem _boundaryItem(String id, {
  String? rawUrl,
  String? provider = _native,
  MultimediaContentType type = MultimediaContentType.anime,
}) => MultimediaItem(
  title: 'Boundary fixture',
  url: rawUrl ?? 'https://animewitcher.com/watch/${Uri.encodeComponent(id)}',
  posterUrl: '',
  contentType: type,
  provider: provider,
);

// The pinned pre-optimization gate, including the provider and media-type
// read ordering. The real controller is exercised by its public methods.
String? _oldUpcomingId(MultimediaItem item) {
  if (item.provider != _native && item.provider != 'AnimeWitcher') return null;
  if (item.contentType != MultimediaContentType.anime &&
      item.contentType != MultimediaContentType.series) return null;
  final id = AnimeWitcherSyncIds.nativePreviewAnimeId(item);
  return id != null && utf8.encode(id).length <= 1500 ? id : null;
}

Object _outcome(Object? Function() call) {
  try {
    return ['value', call()];
  } catch (error) {
    return ['error', error.runtimeType.toString()];
  }
}

class _VirtualAiringItem extends MultimediaItem {
  _VirtualAiringItem(this.failUrl) : super(
    title: 'Virtual anime',
    url: 'https://animewitcher.com/watch/virtual',
    posterUrl: '',
    contentType: MultimediaContentType.anime,
    provider: _native,
  );

  final bool failUrl;
  final reads = <String>[];

  @override
  String? get provider {
    reads.add('provider');
    return super.provider;
  }

  @override
  MultimediaContentType get contentType {
    reads.add('type');
    return super.contentType;
  }

  @override
  String get url {
    reads.add('url');
    if (failUrl) throw StateError('fixture virtual URL');
    return super.url;
  }
}

void main() {
  test('C73 upcoming timing byte boundary and exact native validation', () {
    final clock = DateTime.utc(2026, 12, 29, 8);
    final timing = _saved(clock, clock.add(const Duration(hours: 2)));
    final dio = Dio();
    addTearDown(() => dio.close(force: true));
    final source = AnimeWitcherNativeProvider(dio, SettingsRepository(MemoryStorageService()));
    final short = <(String, String, bool)>[
      ('short', 'short-anime', true),
      ('ascii500', _repeat('a', 500), true),
      ('cjk500', _repeat('界', 500), true),
      ('latin500', _repeat('é', 500), true),
      ('emoji250', _repeat('😀', 250), true),
    ];
    final long = <(String, String, bool)>[
      ('ascii1500', _repeat('a', 1500), true),
      ('ascii1501', _repeat('a', 1501), false),
      ('cjk501', _repeat('界', 501), false),
      ('mixed1500', '${_repeat('界', 499)}abc', true),
      ('mixed1501', '${_repeat('界', 499)}abcd', false),
      ('latin750', _repeat('é', 750), true),
      ('latin751', _repeat('é', 751), false),
      ('emoji375', _repeat('😀', 375), true),
      ('emoji376', _repeat('😀', 376), false),
      ('ascii501', _repeat('a', 501), true),
    ];
    // Seed accepted and rejected IDs alike, so an invalid oversized ID
    // cannot accidentally pass merely because it has no saved timing.
    source.prepareUpcomingAiringScope('bounds', {
      for (final (_, id, _) in [...short, ...long]) id: timing,
    });
    final wire = <Object?>[];
    void check(List<(String, String, bool)> cases) {
      for (final (label, id, accepted) in cases) {
        final item = _boundaryItem(id);
        final expected = accepted ? id : null;
        expect(_oldUpcomingId(item), expected, reason: label);
        final snapshot = source.upcomingAiringSnapshot('bounds', [item])!;
        expect(snapshot, {if (accepted) id: timing}, reason: label);
        wire.add([label, id.length, utf8.encode(id).length,
          snapshot.keys.map((key) => key.codeUnits).toList()]);
      }
    }
    // C73_SHORT_WORK_BEGIN
    check(short);
    // C73_SHORT_WORK_END
    // C73_LONG_WORK_BEGIN
    check(long);
    // C73_LONG_WORK_END

    final unpaired = String.fromCharCodes([0xd800, 0x61, 0xdc00]);
    expect(utf8.encode(unpaired), [0xef, 0xbf, 0xbd, 0x61, 0xef, 0xbf, 0xbd]);
    final edge = [
      _boundaryItem(' trim '),
      _boundaryItem('عنوان الأنمي'),
      _boundaryItem('series', type: MultimediaContentType.series),
      _boundaryItem('legacy', provider: 'AnimeWitcher'),
      _boundaryItem('movie', type: MultimediaContentType.movie),
      _boundaryItem('manga', type: MultimediaContentType.manga),
      _boundaryItem('foreign', provider: 'Other'),
      _boundaryItem('untagged', provider: null),
      _boundaryItem('local', provider: 'Local'),
      _boundaryItem('a/b'),
      _boundaryItem(r'a\b'),
      _boundaryItem('a\u0000b'),
      _boundaryItem('a\u007fb'),
      _boundaryItem('.'),
      _boundaryItem('..'),
      for (final raw in [
        'http://www.animewitcher.com/watch/legacy?x=1#part',
        'https://animewitcher.com:8443/watch/port',
        'https://animewitcher.com/WATCH/uppercase',
        'https://animewitcher.com/watch/bad%zz',
        'https://name@animewitcher.com/watch/userinfo',
        'https://example.invalid/watch/foreign',
        'https://animewitcher.com/watch/one/two',
        'https://animewitcher.com/watch/$unpaired',
        'https://animewitcher.com/watch/%ED%A0%80',
        'https://animewitcher.com/watch/%FF',
        'https://animewitcher.com/watch/%E2%82',
      ]) _boundaryItem('', rawUrl: raw),
    ];
    for (final (index, item) in edge.indexed) {
      final owner = 'edge-$index';
      source.prepareUpcomingAiringScope(owner, const {});
      String? expected;
      final original = _outcome(() {
        expected = _oldUpcomingId(item);
        return expected == null;
      });
      expect(_outcome(() => source.hasCompleteUpcomingAiring([item], now: clock)),
          original, reason: owner);
      if (expected case final id?) {
        source.prepareUpcomingAiringScope(owner, {id: timing});
      }
      final actual = _outcome(() => source.upcomingAiringSnapshot(owner, [item])!
          .keys.map((key) => key.codeUnits).toList());
      expect(actual, _outcome(() => [
        if (_oldUpcomingId(item) case final id?) id.codeUnits,
      ]), reason: owner);
      wire.add([index, item.url.codeUnits, original, actual]);
    }
    for (final fail in [false, true]) {
      final original = _VirtualAiringItem(fail);
      final actual = _VirtualAiringItem(fail);
      final owner = 'virtual-$fail';
      source.prepareUpcomingAiringScope(owner, {'virtual': timing});
      final before = _outcome(() => [
        if (_oldUpcomingId(original) case final id?) id.codeUnits,
      ]);
      final after = _outcome(() => source.upcomingAiringSnapshot(owner, [actual])!
          .keys.map((key) => key.codeUnits).toList());
      expect(after, before);
      expect(actual.reads, original.reads);
      expect(actual.reads, isNot(isEmpty));
      wire.add([fail, after, actual.reads]);
    }
    debugPrintSynchronously('C73_AIRING_BOUNDARY_WIRE ${wire.length} ${_digest(wire)}');
  });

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
    final initialWire = <Object?>[];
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
      initialWire.add([options.method, options.uri.path, options.responseType.name, names, mask]);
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
    // C73_BATCH_WORK_BEGIN
    await source.refreshUpcomingAiring(items, now: now);
    expect(requests.map((batch) => batch.length), [30, 3]);
    expect(source.hasCompleteUpcomingAiring(items, now: clock), isTrue);
    final upcoming = source.cachedUpcomingAiring(items, now: clock);
    expect(upcoming.single.title, 'id31');
    expect(upcoming.single.nextAiring!.episode, 0);
    hidden = false;
    final visible = source.cachedUpcomingAiring(items, now: clock);
    expect(visible.map((item) => item.title), [
      'hidden', 'id31',
    ]);
    // C73_BATCH_WORK_END
    debugPrintSynchronously('C73_AIRING_BATCH_WIRE ${requests.length} '
        '${_digest([initialWire, upcoming.map((item) => item.toJson()).toList(),
          visible.map((item) => item.toJson()).toList()])}');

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
