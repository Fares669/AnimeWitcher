import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart'
    show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/domain/entity/native_upcoming_airing.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_AIRING_TIMESTAMP_STOCK');
const _native = 'com.fares669.animewitcher.native';
const _prefix =
    'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/';
const _count = 600;
const _day = 'السبت';
const _timeFields = <String>[
  'nextEpTimeInSec', 'next_ep_time_in_sec', 'nextEpisodeTime',
  'next_episode_time', 'nextAiringAt', 'airingAt',
];
final _upcomingMask = <String>[
  ..._timeFields,
  for (final field in _timeFields) 'details.$field',
  'state', 'status', 'details.state', 'details.status', 'tags',
];
const _broadcastAttributes = <String>[
  'objectID', 'anime_id', 'name', 'english_title', 'poster_uri', 'order',
  'path', 'type', 'details', 'tags', 'mal_id', 'malId', 'imdb_rate',
  'imdbRate', 'imdb_score', 'imdbScore', 'rating', 'dubbed', 'poster',
  'cover_uri', 'show_time', ..._timeFields,
];

typedef _Work = ({
  int normalizations,
  int numericTexts,
  int stringTexts,
  int otherTexts,
  int directStringTrims,
  int trims,
});

// Paired CI temporarily attaches actual source probes. Default regression
// has no permanent production instrumentation.
_Work? _counts(AnimeWitcherNativeProvider provider) => null;

String _sha(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

String _id(int n) => 'watch-${n.toString().padLeft(4, '0')}';
String _url(String id) => 'https://animewitcher.com/watch/$id';

List<Map<String, dynamic>> _json(Iterable<MultimediaItem> values) =>
    values.map((value) => value.toJson()).toList();

String _trace(FirestoreWireAdapter adapter) => _sha([
  for (final request in adapter.requests)
    {
      'method': request.method,
      'url': request.uri.toString(),
      'accept': request.headers['Accept'],
      'authorization': request.headers['Authorization'],
      'app': request.headers['X-Algolia-Application-Id'],
      'key': request.headers['X-Algolia-API-Key'],
      'body': request.data,
    },
]);

void _assertWork(
  AnimeWitcherNativeProvider provider,
  _Work? before,
  String phase, {
  required int normalizations,
  required int numeric,
  required int strings,
  required int directStrings,
  int other = 0,
  int failedCoercions = 0,
}) {
  final after = _counts(provider);
  if (before == null || after == null) return;
  final actual = (
    normalizations: after.normalizations - before.normalizations,
    numericTexts: after.numericTexts - before.numericTexts,
    stringTexts: after.stringTexts - before.stringTexts,
    otherTexts: after.otherTexts - before.otherTexts,
    directStringTrims: after.directStringTrims - before.directStringTrims,
    trims: after.trims - before.trims,
  );
  expect(actual, (
    normalizations: normalizations,
    numericTexts: _stock ? numeric : 0,
    stringTexts: _stock ? strings : 0,
    otherTexts: other,
    directStringTrims: _stock ? 0 : directStrings,
    trims: (_stock ? numeric + strings : directStrings) + other - failedCoercions,
  ), reason: phase);
  debugPrintSynchronously(
    'AIRING_TIMESTAMP_COUNT stock=$_stock phase=$phase '
    'normalizations=${actual.normalizations} numeric_texts=${actual.numericTexts} '
    'string_texts=${actual.stringTexts} other_texts=${actual.otherTexts} '
    'direct_string_trims=${actual.directStringTrims} trims=${actual.trims}',
  );
}

ResponseBody _wire(Object data, {int status = 200}) => ResponseBody.fromString(
  jsonEncode(data), status,
  headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
);

class _Storage extends MemoryStorageService {
  @override
  bool isHighQualityPostersEnabled() => false;
}

MultimediaItem _watching(int n) => MultimediaItem(
  title: 'Title $n',
  url: _url(_id(n)),
  posterUrl: 'https://fixture.invalid/poster-$n.jpg',
  provider: _native,
  contentType: MultimediaContentType.anime,
  status: ShowStatus.ongoing,
  syncData: const {'existing': 'kept'},
);

class _UpcomingFixture {
  _UpcomingFixture() {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(
      dio, SettingsRepository(_Storage()), algoliaSearchApiKey: '',
      isEcchiHidden: () => hide,
    );
  }

  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  final clock = DateTime.utc(2027, 2, 2, 8);
  bool hide = false;
  bool deny = false;
  final batches = <List<String>>[];

  DateTime deadline(int n) => clock.add(Duration(hours: 2, seconds: n));
  int unix(int n) => deadline(n).millisecondsSinceEpoch ~/ 1000;

  Map<String, dynamic> _document(String name, int n) {
    final time = unix(n);
    final fields = <String, dynamic>{
      'state': 'مستمر',
      'tags': ['Drama', if (n % 100 == 0) 'Ecchi'],
      ...(switch (n % 4) {
        0 => {'nextEpTimeInSec': time},
        1 => {'nextEpisodeTime': time * 1000},
        2 => {'details': {'next_episode_time': ' \t$time  '}},
        _ => {'details': {'nextAiringAt': ' ${deadline(n).toIso8601String()} '}},
      }),
    };
    return {
      'name': name,
      'fields': FirestoreValueCodec.encodeFields(fields),
    };
  }

  ResponseBody _respond(RequestOptions request) {
    expect(request.method, 'POST');
    expect(request.uri.host, 'firestore.googleapis.com');
    expect(request.uri.path, endsWith('/documents:batchGet'));
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    expect(request.responseType, ResponseType.plain);
    final body = request.data as Map<String, dynamic>;
    final names = (body['documents'] as List<dynamic>).cast<String>();
    final ids = [
      for (final name in names) name.substring(_prefix.length),
    ];
    expect(names, [for (final id in ids) '$_prefix$id']);
    expect(ids.length, inInclusiveRange(1, 30));
    expect(body, {'documents': names, 'mask': {'fieldPaths': _upcomingMask}});
    batches.add(ids);
    if (deny) {
      return firestoreNdjson([
        {'error': {'code': 403, 'status': 'PERMISSION_DENIED'}},
      ], status: 403);
    }
    return firestoreNdjson([
      for (final (i, id) in ids.indexed.toList().reversed)
        {
          'found': _document(names[i], int.parse(id.substring(6))),
        },
      {'readTime': '2027-02-02T08:00:00Z'},
    ]);
  }
}

class _Observed {
  _Observed(this.values);
  final List<Object> values;
  int reads = 0;

  @override
  String toString() {
    final value = values[reads++];
    if (value is String) return value;
    throw value;
  }
}

class _BroadcastFixture {
  _BroadcastFixture() {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    dio.interceptors.add(InterceptorsWrapper(onResponse: (response, handler) {
      final path = response.requestOptions.uri.path;
      if (path == '/1/indexes/series/query' && response.statusCode == 200) {
        final params = Uri.splitQueryString(
          response.requestOptions.data['params'] as String,
        );
        final page = int.parse(params['page']!);
        final body = response.data as Map<String, dynamic>;
        final hits = (body['hits'] as List<dynamic>).cast<Map<String, dynamic>>();
        if (page == 1) {
          hits[0]['nextEpTimeInSec'] = double.nan;
          hits[1]['nextEpTimeInSec'] = double.infinity;
          hits[2]['nextEpTimeInSec'] = double.negativeInfinity;
        }
        if (page == 2) {
          for (var i = 0; i < observers.length - 1; i++) {
            hits[i]['nextEpTimeInSec'] = observers[i];
          }
          (hits[8]['details'] as Map<String, dynamic>)['nextAiringAt'] =
              observers.last;
        }
        if (page == 3) hits.single['nextEpTimeInSec'] = errorValue;
      }
      handler.next(response);
    }));
    provider = AnimeWitcherNativeProvider(
      dio, SettingsRepository(_Storage()), algoliaSearchApiKey: '',
    );
  }

  final date = DateTime.utc(2027, 2, 2, 8);
  int get unix => date.millisecondsSinceEpoch ~/ 1000;
  final detailDate = DateTime.utc(2099, 2, 2, 8);
  int get detailUnix => detailDate.millisecondsSinceEpoch ~/ 1000;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  final pages = <int>[];
  final failure = StateError('Fixture custom third coercion failed');
  late final observers = [
    _Observed(['nonempty', '$unix']),
    _Observed(['nonempty', 'bad', date.toIso8601String()]),
    _Observed(['  ', 'must not read']),
    _Observed(['nonempty', ' ', date.toIso8601String()]),
    _Observed(['nonempty', 'bad', 'bad date']),
    _Observed(['must not read']),
  ];
  late _Observed errorValue = _Observed(['nonempty', 'bad', failure]);

  Map<String, dynamic> _hit(String id, Map<String, dynamic> fields) => {
    'objectID': id,
    'name': id,
    'type': 'مسلسل',
    'poster_uri': 'https://fixture.invalid/$id.jpg',
    ...fields,
  };

  List<Map<String, dynamic>> _hits(int page) => switch (page) {
    0 => [
      _hit('seconds', {'nextEpTimeInSec': unix}),
      _hit('millis', {'nextEpisodeTime': unix * 1000}),
      _hit('fraction', {'nextEpTimeInSec': unix + 0.75}),
      _hit('fraction-millis', {'nextEpTimeInSec': unix * 1000 + 999.9}),
      _hit('numeric-string', {'nextEpTimeInSec': '  $unix  '}),
      _hit('iso-string', {'nextAiringAt': ' \t${date.toIso8601String()} \n'}),
      _hit('empty-fallback', {'nextEpTimeInSec': ' ', 'next_ep_time_in_sec': unix}),
      _hit('invalid-fallback', {'nextEpTimeInSec': 'bad', 'next_episode_time': unix}),
      _hit('zero', {'nextEpTimeInSec': 0}),
      _hit('negative', {'nextEpTimeInSec': -1}),
      _hit('negative-zero', {'nextEpTimeInSec': -0.0}),
      _hit('completed', {'nextEpTimeInSec': unix, 'details': {'state': 'مكتمل'}}),
    ],
    1 => [
      _hit('nan', {'nextEpTimeInSec': 'injected'}),
      _hit('positive-inf', {'nextEpTimeInSec': 'injected'}),
      _hit('negative-inf', {'nextEpTimeInSec': 'injected'}),
      _hit('threshold-equal', {'nextEpTimeInSec': 100000000000}),
      _hit('threshold-above', {'nextEpTimeInSec': 100000000001}),
      _hit('last-limit', {'nextEpTimeInSec': 253402300799999}),
      _hit('over-limit', {'nextEpTimeInSec': 253402300800000}),
      _hit('min-positive-frac', {'nextEpTimeInSec': 0.75}),
      _hit('negative-text', {'nextEpTimeInSec': '-2'}),
      _hit('infinity-text', {'nextEpTimeInSec': 'Infinity'}),
      _hit('offset-iso', {'nextAiringAt': '2027-02-02T10:00:00+02:00'}),
      _hit('nested-fallback', {'nextEpTimeInSec': '', 'details': {'nextAiringAt': '  $unix  '}}),
    ],
    2 => [
      _hit('custom-number', {'nextEpTimeInSec': 'injected'}),
      _hit('custom-date', {'nextEpTimeInSec': 'injected'}),
      _hit('custom-empty', {'nextEpTimeInSec': 'injected', 'details': {'nextAiringAt': unix}}),
      _hit('custom-blank-second', {'nextEpTimeInSec': 'injected'}),
      _hit('custom-invalid', {'nextEpTimeInSec': 'injected', 'nextEpisodeTime': ' $unix '}),
      _hit('bool-fallback', {'nextEpTimeInSec': true, 'details': {'nextAiringAt': unix}}),
      _hit('map-fallback', {'nextEpTimeInSec': {'unexpected': true}, 'nextAiringAt': date.toIso8601String()}),
      _hit('null-alias', {'nextEpTimeInSec': null, 'nextEpisodeTime': unix}),
      _hit('source-before-details', {'nextEpTimeInSec': unix, 'details': {'nextAiringAt': 'injected'}}),
      _hit('source-invalid-details', {'nextEpTimeInSec': 'Infinity', 'details': {'nextAiringAt': unix * 1000}}),
      _hit('empty-no-fallback', {'nextEpTimeInSec': ''}),
      _hit('other-array', {'nextEpTimeInSec': [1]}),
    ],
    3 => [_hit('custom-error', {'nextEpTimeInSec': 'injected'})],
    _ => throw StateError('Unexpected page'),
  };

  ResponseBody _respond(RequestOptions request) {
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    final path = request.uri.path;
    if (request.uri.host == 'firestore.googleapis.com') {
      expect(request.method, 'GET');
      expect(path, endsWith('/Settings/constants'));
      return _wire({
        'fields': FirestoreValueCodec.encodeFields({
          'search_settings': {
            'app_id_v3': 'SYNTHAPP1',
            'api_key': 'SYNTHKEY1',
            'is_search_active': true,
          },
        }),
      });
    }
    expect(request.uri.host, 'synthapp1-dsn.algolia.net');
    expect(request.headers['X-Algolia-Application-Id'], 'SYNTHAPP1');
    expect(request.headers['X-Algolia-API-Key'], 'SYNTHKEY1');
    if (path == '/1/indexes/series/query') {
      expect(request.method, 'POST');
      final body = request.data as Map<String, dynamic>;
      final params = Uri.splitQueryString(body['params'] as String);
      final page = int.parse(params['page']!);
      expect(params, {
        'query': '', 'hitsPerPage': '12', 'page': '$page',
        'filters': 'show_time:"$_day"',
        'attributesToRetrieve': jsonEncode(_broadcastAttributes),
      });
      pages.add(page);
      return _wire({'hits': _hits(page), 'nbPages': 4});
    }
    expect(request.method, 'GET');
    final id = request.uri.pathSegments.last;
    expect(path, '/1/indexes/series/$id');
    return _wire(switch (id) {
      // Details uses the first non-null alias, not the broadcast
      // "first usable" alias loop. Nonempty invalid first must still win.
      'detail-invalid' => _hit(id, {
        'nextEpTimeInSec': 'bad', 'nextEpisodeTime': detailUnix,
      }),
      'detail-ready' => _hit(id, {
        'nextEpTimeInSec': null, 'nextEpisodeTime': detailUnix * 1000,
        'episode_id': 5,
      }),
      'detail-nested-only' => _hit(id, {
        'details': {'nextAiringAt': detailDate.toIso8601String()},
      }),
      _ => throw StateError('Unexpected Details fixture route'),
    });
  }
}

void _report(
  FirestoreWireAdapter adapter,
  String phase,
  Object output,
) {
  debugPrintSynchronously(
    'AIRING_TIMESTAMP_RESULT stock=$_stock phase=$phase '
    'requests=${adapter.requests.length} json_sha=${_sha(output)} '
    'request_sha=${_trace(adapter)}',
  );
}

void main() {
  test('600 actual Watching wire dates, account snapshot and warm lifecycle', () async {
    final f = _UpcomingFixture();
    addTearDown(f.dio.close);
    final p = f.provider;
    final cards = [for (var n = 0; n < _count; n++) _watching(n)];
    final clock = f.clock;
    p.prepareUpcomingAiringScope('fixture-account-a', const {});
    var updates = 0;
    final before = _counts(p);
    await p.refreshUpcomingAiring(
      cards, now: () => clock, onBatchUpdated: () => updates++,
    );
    expect(f.batches, [
      for (var start = 0; start < _count; start += 30)
        [for (var n = start; n < start + 30; n++) _id(n)],
    ]);
    expect(updates, 20);
    expect(f.adapter.requests, hasLength(20));
    _assertWork(p, before, 'watching_cold',
        normalizations: 600, numeric: 300, strings: 750, directStrings: 300);

    final actual = p.cachedUpcomingAiring(cards, now: clock);
    expect(actual, hasLength(_count));
    expect(_json(actual), _json([
      for (var n = 0; n < _count; n++)
        cards[n].copyWith(
          status: ShowStatus.ongoing,
          nextAiring: NextAiring(episode: 0, unixTime: f.unix(n)),
        ),
    ]));
    final saved = p.upcomingAiringSnapshot('fixture-account-a', cards)!;
    final expected = {
      for (var n = 0; n < _count; n++)
        _id(n): (
          unixTime: f.unix(n),
          ecchi: n % 100 == 0,
          denied: false,
          observedAtMs: clock.millisecondsSinceEpoch,
          expiresAtMs: clock.add(const Duration(minutes: 20)).millisecondsSinceEpoch,
        ),
    };
    expect(saved, expected);
    expect(p.upcomingAiringSnapshot('fixture-other-account', cards), isNull);
    expect(p.hasCompleteUpcomingAiring(cards, now: clock), isTrue);
    final warmBefore = _counts(p);
    final warm = clock.add(const Duration(minutes: 5));
    await p.refreshUpcomingAiring(
      cards, now: () => warm, onBatchUpdated: () => updates++,
    );
    expect(f.adapter.requests, hasLength(20));
    expect(updates, 20);
    expect(_json(p.cachedUpcomingAiring(cards, now: warm)), _json(actual));
    expect(p.upcomingAiringSnapshot('fixture-account-a', cards), saved);
    f.hide = true;
    final visible = p.cachedUpcomingAiring(cards, now: warm);
    expect(_json(visible), _json([
      for (var n = 0; n < _count; n++) if (n % 100 != 0) actual[n],
    ]));
    expect(visible, hasLength(594));
    expect(p.upcomingAiringSnapshot('fixture-account-a', cards), saved);
    f.hide = false;
    _assertWork(p, warmBefore, 'watching_warm',
        normalizations: 0, numeric: 0, strings: 0, directStrings: 0);

    // Exact owner separation, denial and explicit retry on another scope.
    p.prepareUpcomingAiringScope('fixture-account-b', const {});
    expect(p.upcomingAiringSnapshot('fixture-account-a', cards), isNull);
    expect(p.cachedUpcomingAiring(cards, now: warm), isEmpty);
    final pair = [cards.first, cards[2]];
    f.deny = true;
    final deniedBefore = _counts(p);
    await p.refreshUpcomingAiring(pair, now: () => warm);
    expect(f.adapter.requests, hasLength(21));
    expect(p.cachedUpcomingAiring(pair, now: warm), isEmpty);
    expect(p.hasCompleteUpcomingAiring(pair, now: warm), isFalse);
    final denied = p.upcomingAiringSnapshot('fixture-account-b', pair)!;
    expect(denied, {
      for (final n in [0, 2])
        _id(n): (
          unixTime: null, denied: true, ecchi: false,
          observedAtMs: warm.millisecondsSinceEpoch,
          expiresAtMs: warm.add(const Duration(minutes: 1)).millisecondsSinceEpoch,
        ),
    });
    await p.refreshUpcomingAiring(pair, now: () => warm);
    expect(f.adapter.requests, hasLength(21));
    _assertWork(p, deniedBefore, 'watching_denied_cooldown',
        normalizations: 0, numeric: 0, strings: 0, directStrings: 0);
    f.deny = false;
    final retryBefore = _counts(p);
    await p.refreshUpcomingAiring(pair, now: () => warm, retry: true);
    expect(f.adapter.requests, hasLength(22));
    expect(f.batches.skip(20), [
      [_id(0), _id(2)], [_id(0), _id(2)],
    ]);
    expect(p.hasCompleteUpcomingAiring(pair, now: warm), isTrue);
    expect(_json(p.cachedUpcomingAiring(pair, now: warm)), _json([actual[0], actual[2]]));
    final retried = p.upcomingAiringSnapshot('fixture-account-b', pair)!;
    expect(retried, {
      for (final n in [0, 2])
        _id(n): (
          unixTime: f.unix(n), denied: false, ecchi: n == 0,
          observedAtMs: warm.millisecondsSinceEpoch,
          expiresAtMs: warm.add(const Duration(minutes: 20)).millisecondsSinceEpoch,
        ),
    });
    _assertWork(p, retryBefore, 'watching_retry',
        normalizations: 2, numeric: 1, strings: 2, directStrings: 1);
    _report(f.adapter, 'watching', [
      _json(actual), _json(visible),
      saved.map((key, value) => MapEntry(key, encodeNativeUpcomingAiring(value))),
      denied.map((key, value) => MapEntry(key, encodeNativeUpcomingAiring(value))),
      retried.map((key, value) => MapEntry(key, encodeNativeUpcomingAiring(value))),
    ]);
  });

  test('actual broadcast raw numeric/string/custom alias and timestamp boundaries', () async {
    final f = _BroadcastFixture();
    addTearDown(f.dio.close);
    final p = f.provider;
    final results = <Object?>[];
    for (var page = 0; page <= 2; page++) {
      final before = _counts(p);
      final result = await p.getBroadcastSchedulePage(_day, offset: page * 12);
      expect(result.nextOffset, (page + 1) * 12);
      expect(result.hasMore, isTrue);
      expect(result.items, hasLength(12));
      final ids = f._hits(page).map((hit) => hit['objectID']);
      expect(result.items.map((item) => item.title), ids);
      expect(result.items.map((item) => item.url), ids.map((id) => _url(id as String)));
      final expected = switch (page) {
        0 => <int?>[
          for (var i = 0; i < 8; i++) f.unix, null, null, null, null,
        ],
        1 => <int?>[
          null, null, null, 100000000000, 100000000, 253402300799, null,
          null, null, null, f.unix, f.unix,
        ],
        _ => <int?>[
          for (var i = 0; i < 10; i++) f.unix, null, null,
        ],
      };
      expect(result.items.map((item) => item.nextAiring?.unixTime), expected);
      expect(
        result.items.where((item) => item.nextAiring != null)
            .map((item) => item.nextAiring!.episode),
        everyElement(0),
      );
      switch (page) {
        case 0:
          _assertWork(p, before, 'broadcast0',
              normalizations: 13, numeric: 9, strings: 9, directStrings: 4);
        case 1:
          _assertWork(p, before, 'broadcast1',
              normalizations: 13, numeric: 8, strings: 10, directStrings: 5);
        case 2:
          expect(f.observers.map((o) => o.reads), [2, 3, 1, 3, 3, 0]);
          _assertWork(p, before, 'broadcast2',
              normalizations: 17, numeric: 5, strings: 8, directStrings: 4, other: 21);
      }
      results.add([_json(result.items), result.nextOffset, result.hasMore]);
    }
    expect(f.pages, [0, 1, 2]);
    expect(f.adapter.requests, hasLength(4)); // constants + three pages

    // A custom third coercion may throw; do not swallow it, memoize it,
    // substitute an earlier value, or change the subsequent fresh request.
    final failureBefore = _counts(p);
    await expectLater(
      p.getBroadcastSchedulePage(_day, offset: 36),
      throwsA(same(f.failure)),
    );
    expect(f.errorValue.reads, 3);
    _assertWork(p, failureBefore, 'broadcast_custom_failure',
        normalizations: 1, numeric: 0, strings: 0, directStrings: 0,
        other: 3, failedCoercions: 1);
    expect(f.pages, [0, 1, 2, 3]);
    expect(f.adapter.requests, hasLength(5));
    f.errorValue = _Observed(['nonempty', '${f.unix}']);
    final retryBefore = _counts(p);
    final retry = await p.getBroadcastSchedulePage(_day, offset: 36);
    expect(retry.items.single.nextAiring?.unixTime, f.unix);
    expect(retry.items.single.title, 'custom-error');
    expect(retry.nextOffset, 48);
    expect(retry.hasMore, isFalse);
    expect(f.errorValue.reads, 2);
    expect(f.pages, [0, 1, 2, 3, 3]);
    expect(f.adapter.requests, hasLength(6));
    _assertWork(p, retryBefore, 'broadcast_custom_retry',
        normalizations: 1, numeric: 0, strings: 0, directStrings: 0, other: 2);
    results.add([_json(retry.items), retry.nextOffset, retry.hasMore,
      f.observers.map((o) => o.reads).toList(), f.errorValue.reads]);
    _report(f.adapter, 'broadcast', results);

    // Independent authoritative detail alias contract (not broadcast loop).
    final detailsBefore = _counts(p);
    expect(await p.getNextAiring(_url('detail-invalid')), isNull);
    final detail = await p.getNextAiring(_url('detail-ready'));
    expect(detail?.unixTime, f.detailUnix);
    expect(detail?.episode, 6);
    expect(await p.getNextAiring(_url('detail-nested-only')), isNull);
    expect(f.adapter.requests, hasLength(9));
    _assertWork(p, detailsBefore, 'details_aliases',
        normalizations: 3, numeric: 1, strings: 3, directStrings: 1);
    _report(f.adapter, 'details_aliases', [null, detail?.toJson(), null]);
  });
}
