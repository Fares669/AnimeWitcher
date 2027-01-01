import 'dart:async';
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

const _stock = bool.fromEnvironment('AW_EPISODE_ORDER_STOCK');
const _base =
    'projects/animewitcher-1c66d/databases/(default)/documents/anime_list/';
const _token = 'second + / % page';
const _mask = <String>[
  'doc_id', 'id', 'episode_id', 'name', 'episode_name', 'episodeName',
  'episode_number', 'episodeNumber', 'episode', 'ep', 'number',
  'sortOrder', 'sort_order', 'sort', 'title_translated', 'titleTranslated',
  'title_ar', 'titleAr', 'arabic_title', 'arabicTitle', 'title_en', 'titleEn',
  'title_english', 'titleEnglish', 'english_title', 'englishTitle',
  'episode_title', 'episodeTitle', 'title', 'thumb_uri', 'image',
  'image_url', 'poster', 'filler', 'is_filler', 'isFiller', 'intro',
];

typedef _Work = ({
  int sorts,
  int sortRows,
  int comparisons,
  int strictChecks,
});

// Paired CI temporarily reconnects actual source probes; regular regression
// has no production instrumentation.
_Work? _counts(AnimeWitcherNativeProvider provider) => null;

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

String _url(String anime) => 'https://animewitcher.com/watch/$anime';
String _watch(String anime, String id) =>
    '${Uri.encodeComponent(anime)}|${Uri.encodeComponent(id)}';

List<Map<String, dynamic>> _json(Iterable<Episode> values) =>
    values.map((value) => value.toJson()).toList();

class _Row {
  const _Row(
    this.id,
    this.number,
    this.order, {
    this.orderFields = const {},
    this.label,
    this.dub = DubStatus.none,
    this.introStart,
    this.filler = false,
  });

  final String id;
  final int number;
  // Explicit oracle value, not derived from the production parser.
  final int order;
  final Map<String, dynamic> orderFields;
  final String? label;
  final DubStatus dub;
  final int? introStart;
  final bool filler;

  String get title => 'Journey $id / $number';
  String get serverName => label ?? 'Server $id / $number';
  String get poster => 'https://fixture.invalid/$id-$number.webp';

  Map<String, dynamic> get fields => {
    'doc_id': id,
    'episode_number': number,
    ...orderFields,
    'name': serverName,
    'title_en': title,
    'thumb_uri': poster,
    'filler': filler,
    if (introStart != null)
      'intro': {
        '1_start': introStart,
        '2_end': introStart! + 50,
        'keep_raw': 'kept',
      },
  };

  Map<String, dynamic> document(String anime) => {
    'name': '$_base$anime/episodes/$id',
    'fields': FirestoreValueCodec.encodeFields(fields),
  };

  Episode expected(String anime) => Episode(
    name: title,
    url: _watch(anime, id),
    season: 1,
    episode: number,
    posterUrl: poster,
    serverName: serverName,
    serverNumber: '$number',
    isFiller: filler,
    dubStatus: dub,
  );
}

List<_Row> _strict() => [
  for (var n = 1; n <= 100; n++)
    _Row(
      'strict-$n',
      n,
      n,
      orderFields: n % 7 == 0 ? {} : {'sort_order': n},
      introStart: n == 1 || n == 100 ? 12 : null,
      filler: n % 17 == 0,
    ),
  // First identity wins, even when a discarded raw duplicate regresses.
  const _Row('strict-1', 999, 1,
      orderFields: {'sortOrder': 1}, introStart: 99, filler: true),
];

List<_Row> _tied() => [
  for (var n = 1; n <= 84; n++)
    _Row(
      'tie-$n',
      n,
      (n + 1) ~/ 2,
      orderFields: {'sort_order': (n + 1) ~/ 2},
      filler: n % 5 == 0,
    ),
  const _Row('tie-2', 999, 1, orderFields: {'sort': 1}),
];

List<_Row> _mixed() => [
  const _Row('m1', 50, 1,
      orderFields: {'sortOrder': 1, 'sort_order': 99, 'sort': 999},
      introStart: 12),
  const _Row('m2', 1, 2,
      orderFields: {'sortOrder': 0, 'sort_order': 0, 'sort': 'رتبة ٢'}),
  // No valid sort alias: exact positive fallbackNumber (= raw position).
  const _Row('movie-sub', 0, 3, label: 'مترجم', dub: DubStatus.subbed),
  // Legacy _positiveInt reads digits from the negative order alias.
  const _Row('movie-dub', 0, 2,
      orderFields: {'sortOrder': -2, 'sort_order': 444},
      label: 'مدبلج', dub: DubStatus.dubbed),
  const _Row('m5', -5, 5,
      orderFields: {'sortOrder': null, 'sort_order': 'bad', 'sort': false}),
  const _Row('m6', 6, 6,
      orderFields: {'sort_order': '٦'}),
  for (var n = 7; n <= 90; n++)
    _Row(
      'm$n',
      n,
      (n * 17) % 23 + 1,
      orderFields: {
        (n % 3 == 0 ? 'sortOrder' : n % 3 == 1 ? 'sort_order' : 'sort'):
            (n * 17) % 23 + 1,
      },
      filler: n % 13 == 0,
    ),
  const _Row('m1', 999, 1,
      orderFields: {'sortOrder': 1}, introStart: 99, filler: true),
];

({List<_Row> rows, int comparisons}) _oldOrder(List<_Row> raw) {
  final unique = <String, _Row>{};
  for (final row in raw) {
    unique.putIfAbsent(row.id, () => row);
  }
  var comparisons = 0;
  // Same actual pinned Dart List.sort on fixed input, including unstable
  // equal-order ties; the independent oracle effective keys are explicit.
  final sorted = unique.values.toList(growable: false)
    ..sort((a, b) {
      comparisons++;
      return a.order.compareTo(b.order);
    });
  return (rows: sorted, comparisons: comparisons);
}

ResponseBody _wire(Object body, {int status = 200}) => ResponseBody.fromString(
  jsonEncode(body), status,
  headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
);

class _Fixture {
  _Fixture(this.anime, this.rows, {this.splitAt, this.holdFirst}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(
      dio, SettingsRepository(MemoryStorageService()),
      algoliaSearchApiKey: '',
    );
  }

  final String anime;
  final List<_Row> rows;
  final int? splitAt;
  final Completer<void>? holdFirst;
  final entered = Completer<void>();
  String mode = 'collection';
  bool denySecond = false;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  final trace = <String>[];

  Future<ResponseBody> _respond(RequestOptions request) async {
    expect(request.method, 'GET');
    expect(request.uri.host, 'firestore.googleapis.com');
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    final path = request.uri.pathSegments;
    if (path.last == 'episodes') {
      expect(path[path.length - 2], anime);
      expect(request.uri.queryParametersAll['mask.fieldPaths'], _mask);
      expect(request.uri.queryParameters['pageSize'], '1000');
      final token = request.uri.queryParameters['pageToken'];
      trace.add(token == null ? 'collection:first' : 'collection:$token');
      if (token == null && !entered.isCompleted) {
        entered.complete();
        final gate = holdFirst;
        if (gate != null) await gate.future;
      }
      if (mode == 'denied') {
        return _wire({'error': {'code': 403}}, status: 403);
      }
      if (mode == 'summary') {
        expect(token, isNull);
        return _wire({'documents': <Object?>[]});
      }
      if (splitAt != null && token == null) {
        return _wire({
          'documents': [
            for (final row in rows.take(splitAt!)) row.document(anime),
          ],
          'nextPageToken': _token,
        });
      }
      if (splitAt != null) {
        expect(token, _token);
        if (denySecond) {
          return _wire({'error': {'code': 403}}, status: 403);
        }
      } else {
        expect(token, isNull);
      }
      return _wire({
        'documents': [
          for (final row in rows.skip(splitAt ?? 0)) row.document(anime),
        ],
      });
    }
    expect(path.last, 'summery');
    expect(path[path.length - 2], 'episodes_summery');
    expect(path[path.length - 3], anime);
    expect(request.uri.query, isEmpty);
    trace.add('summary');
    if (mode == 'denied') {
      return _wire({'error': {'code': 403}}, status: 403);
    }
    expect(mode == 'summary' || rows.isEmpty, isTrue);
    return _wire({
      'fields': FirestoreValueCodec.encodeFields({
        'episodes': [for (final row in rows) row.fields],
      }),
    });
  }

  String get requestDigest => _digest([
    for (final request in adapter.requests)
      {
        'method': request.method,
        'url': request.uri.toString(),
        'accept': request.headers['Accept'],
        'authorization': request.headers['Authorization'],
        'body': request.data,
      },
  ]);
}

void _assertWork(
  _Fixture fixture,
  _Work? before,
  String phase, {
  int unique = 0,
  int comparatorCalls = 0,
  int strictChecks = 0,
  bool fallbackSort = false,
  bool normalized = true,
}) {
  final after = _counts(fixture.provider);
  if (before == null || after == null) return;
  final sorts = after.sorts - before.sorts;
  final sortRows = after.sortRows - before.sortRows;
  final comparisons = after.comparisons - before.comparisons;
  final checks = after.strictChecks - before.strictChecks;
  final didSort = normalized && (_stock || fallbackSort);
  expect(sorts, didSort ? 1 : 0, reason: phase);
  expect(sortRows, didSort ? unique : 0, reason: phase);
  expect(comparisons, didSort ? comparatorCalls : 0, reason: phase);
  expect(checks, _stock ? 0 : strictChecks, reason: phase);
  debugPrintSynchronously(
    'EPISODE_ORDER_COUNT stock=$_stock phase=$phase sorts=$sorts '
    'sort_rows=$sortRows comparisons=$comparisons strict_checks=$checks',
  );
}

void _report(_Fixture fixture, String phase, Object result) {
  debugPrintSynchronously(
    'EPISODE_ORDER_RESULT stock=$_stock phase=$phase '
    'requests=${fixture.trace.length} json_sha=${_digest(result)} '
    'request_sha=${fixture.requestDigest}',
  );
}

void main() {
  test('strict retained ordering after duplicate suppression and held pages', () async {
    final gate = Completer<void>();
    final f = _Fixture('strict', _strict(), splitAt: 50, holdFirst: gate);
    addTearDown(f.dio.close);
    final p = f.provider;
    final oracle = _oldOrder(f.rows);
    final expected = _json(oracle.rows.map((r) => r.expected(f.anime)));
    final before = _counts(p);
    final first = p.getEpisodes(_url(f.anime));
    await f.entered.future;
    final second = p.getEpisodes(_url(f.anime));
    gate.complete();
    final results = await Future.wait([first, second]);
    final actual = _json(results.first);
    expect(actual, expected);
    expect(actual, hasLength(100));
    expect(_json(results.last), actual);
    expect(identical(results.first.first, results.last.first), isFalse);
    expect(() => results.first.add(results.first.first), throwsUnsupportedError);
    expect(f.trace, ['collection:first', 'collection:$_token']);
    _assertWork(f, before, 'strict_cold', unique: 100,
        comparatorCalls: oracle.comparisons, strictChecks: 99);

    final warmBefore = _counts(p);
    expect(_json(await p.getEpisodes(_url(f.anime))), actual);
    final intros = <Object?>[];
    for (final id in ['strict-1', 'strict-2', 'strict-100']) {
      final intro = await p.getEpisodeIntro(_watch(f.anime, id));
      expect(intro, id == 'strict-2' ? null : (start: 12, end: 62));
      intros.add(intro == null ? null : [intro.start, intro.end]);
    }
    expect(f.trace, hasLength(2));
    _assertWork(f, warmBefore, 'strict_warm', normalized: false);
    _report(f, 'strict', [actual, intros]);
  });

  test('nondecreasing ties retain exact original unstable sort permutation', () async {
    final f = _Fixture('tied', _tied(), splitAt: 42);
    addTearDown(f.dio.close);
    final oracle = _oldOrder(f.rows);
    final before = _counts(f.provider);
    final rows = await f.provider.getEpisodes(_url(f.anime));
    final actual = _json(rows);
    expect(actual, _json(oracle.rows.map((r) => r.expected(f.anime))));
    expect(actual, hasLength(84));
    expect(f.trace, ['collection:first', 'collection:$_token']);
    _assertWork(f, before, 'ties_cold', unique: 84,
        comparatorCalls: oracle.comparisons, strictChecks: 1, fallbackSort: true);
    final warmBefore = _counts(f.provider);
    expect(_json(await f.provider.getEpisodes(_url(f.anime))), actual);
    expect(f.trace, hasLength(2));
    _assertWork(f, warmBefore, 'ties_warm', normalized: false);
    _report(f, 'ties', actual);
  });

  test('mixed aliases, disorder, duplicate intro and movie variants stay exact', () async {
    final f = _Fixture('mixed', _mixed(), splitAt: 45);
    addTearDown(f.dio.close);
    final oracle = _oldOrder(f.rows);
    final before = _counts(f.provider);
    final rows = await f.provider.getEpisodes(_url(f.anime));
    final actual = _json(rows);
    // This is a raw actual provider test against independent explicit order
    // values and the same pinned old comparator, never sorted actual output.
    expect(actual, _json(oracle.rows.map((r) => r.expected(f.anime))));
    expect(actual, hasLength(90));
    expect(rows.where((r) => r.episode == 0).map((r) => r.dubStatus),
        [DubStatus.dubbed, DubStatus.subbed]);
    expect(rows.singleWhere((r) => r.url == _watch(f.anime, 'm1')).episode, 50);
    expect(f.trace, ['collection:first', 'collection:$_token']);
    _assertWork(f, before, 'mixed_cold', unique: 90,
        comparatorCalls: oracle.comparisons, strictChecks: 3, fallbackSort: true);
    final warmBefore = _counts(f.provider);
    final intro = await f.provider.getEpisodeIntro(_watch(f.anime, 'm1'));
    expect(intro, (start: 12, end: 62));
    expect(_json(await f.provider.getEpisodes(_url(f.anime))), actual);
    expect(f.trace, hasLength(2));
    _assertWork(f, warmBefore, 'mixed_warm', normalized: false);
    final verifiedIntro = intro!;
    _report(f, 'mixed', [actual, [verifiedIntro.start, verifiedIntro.end]]);
  });

  test('late ties and late disorder preserve the entire original sort', () async {
    for (final lastOrder in [99, 3]) {
      final f = _Fixture('late-$lastOrder', [
        ..._strict().take(99),
        _Row('late-last', 100, lastOrder, orderFields: {'sort_order': lastOrder}),
      ]);
      addTearDown(f.dio.close);
      final oracle = _oldOrder(f.rows);
      final before = _counts(f.provider);
      final actual = _json(await f.provider.getEpisodes(_url(f.anime)));
      expect(actual, _json(oracle.rows.map((r) => r.expected(f.anime))));
      expect(actual, hasLength(100));
      expect(f.trace, ['collection:first']);
      _assertWork(f, before, 'late_$lastOrder', unique: 100,
          comparatorCalls: oracle.comparisons, strictChecks: 99, fallbackSort: true);
      final warmBefore = _counts(f.provider);
      expect(_json(await f.provider.getEpisodes(_url(f.anime))), actual);
      expect(f.trace, hasLength(1));
      _assertWork(f, warmBefore, 'late_${lastOrder}_warm', normalized: false);
      _report(f, 'late_$lastOrder', actual);
    }
  });

  test('partial collection response remains authoritative and cached', () async {
    final f = _Fixture('partial', _strict(), splitAt: 50)..denySecond = true;
    addTearDown(f.dio.close);
    final oracle = _oldOrder(f.rows.take(50).toList());
    final before = _counts(f.provider);
    final rows = await f.provider.getEpisodes(_url(f.anime));
    final actual = _json(rows);
    expect(actual, _json(oracle.rows.map((r) => r.expected(f.anime))));
    expect(actual, hasLength(50));
    expect(f.trace, ['collection:first', 'collection:$_token']);
    _assertWork(f, before, 'partial_cold', unique: 50,
        comparatorCalls: oracle.comparisons, strictChecks: 49);
    final warmBefore = _counts(f.provider);
    f.denySecond = false;
    expect(_json(await f.provider.getEpisodes(_url(f.anime))), actual);
    expect(f.trace, hasLength(2));
    _assertWork(f, warmBefore, 'partial_warm', normalized: false);
    _report(f, 'partial', actual);
  });

  test('denied collection and summary retry, empty and singleton ordering', () async {
    final f = _Fixture('retry', const [
      _Row('only', 0, 1, label: 'مترجم', dub: DubStatus.subbed),
    ])..mode = 'denied';
    addTearDown(f.dio.close);
    final before = _counts(f.provider);
    await expectLater(
      f.provider.getEpisodes(_url(f.anime)),
      throwsA(isA<StateError>().having(
        (error) => error.message, 'message',
        'AnimeWitcher episode summary request failed.',
      )),
    );
    expect(f.trace, ['collection:first', 'summary']);
    _assertWork(f, before, 'denied', normalized: false);
    f.mode = 'collection';
    final retryBefore = _counts(f.provider);
    final actual = _json(await f.provider.getEpisodes(_url(f.anime)));
    expect(actual, _json([f.rows.single.expected(f.anime)]));
    expect(f.trace, ['collection:first', 'summary', 'collection:first']);
    _assertWork(f, retryBefore, 'singleton_retry', unique: 1);
    final warmBefore = _counts(f.provider);
    expect(_json(await f.provider.getEpisodes(_url(f.anime))), actual);
    expect(f.trace, hasLength(3));
    _assertWork(f, warmBefore, 'singleton_warm', normalized: false);
    _report(f, 'retry', actual);

    final empty = _Fixture('empty', const []);
    addTearDown(empty.dio.close);
    final emptyBefore = _counts(empty.provider);
    expect(await empty.provider.getEpisodes(_url(empty.anime)), isEmpty);
    expect(empty.trace, ['collection:first', 'summary']);
    _assertWork(empty, emptyBefore, 'empty_cold');
    final emptyWarmBefore = _counts(empty.provider);
    expect(await empty.provider.getEpisodes(_url(empty.anime)), isEmpty);
    expect(empty.trace, hasLength(2));
    _assertWork(empty, emptyWarmBefore, 'empty_warm', normalized: false);
    _report(empty, 'empty', <Object?>[]);
  });

  test('legacy summary with ties gets the same exact sort and cache', () async {
    final f = _Fixture('summary-tied', _tied())..mode = 'summary';
    addTearDown(f.dio.close);
    final oracle = _oldOrder(f.rows);
    final before = _counts(f.provider);
    final actual = _json(await f.provider.getEpisodes(_url(f.anime)));
    expect(actual, _json(oracle.rows.map((r) => r.expected(f.anime))));
    expect(actual, hasLength(84));
    expect(f.trace, ['collection:first', 'summary']);
    _assertWork(f, before, 'summary_ties', unique: 84,
        comparatorCalls: oracle.comparisons, strictChecks: 1, fallbackSort: true);
    final warmBefore = _counts(f.provider);
    expect(_json(await f.provider.getEpisodes(_url(f.anime))), actual);
    expect(f.trace, hasLength(2));
    _assertWork(f, warmBefore, 'summary_ties_warm', normalized: false);
    _report(f, 'summary_ties', actual);
  });
}
