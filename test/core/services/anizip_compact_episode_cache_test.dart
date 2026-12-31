import 'dart:collection';
import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/anizip_service.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../extensions/providers/firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_ANIZIP_COMPACT_STOCK');
const _probe = bool.fromEnvironment('AW_ANIZIP_COMPACT_PROBE');

typedef _Counts = ({int objects, List<(int, int, int)> payloads});

_Counts? _counts(AniZipService service) {
  if (!_probe) return null;
  final dynamic target = service;
  return (
    objects: target.debugC47AniZipEpisodeObjects as int,
    payloads: List<(int, int, int)>.of(
      target.debugC47AniZipPayloadLengths as List<(int, int, int)>,
    ),
  );
}

String _sha(Object? value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

Map<String, dynamic> _episodeJson(Episode episode) => {
  ...episode.toJson(),
  'aniZipEnglishTitle': episode.aniZipEnglishTitle,
  'isResumeHint': episode.isResumeHint,
};

List<Map<String, dynamic>> _jsonRows(Iterable<Episode> rows) =>
    rows.map(_episodeJson).toList();

Map<String, dynamic> _wireRow(
  int episode,
  int absolute,
  Object? image, {
  Object? keyFallback,
}) => {
  'episodeNumber': episode,
  'absoluteEpisodeNumber': absolute,
  if (keyFallback != null) 'episode': keyFallback,
  if (image != null) 'image': image,
  'seasonNumber': 2,
  'title': {'en': 'Synthetic episode title', 'x-jat': 'Synthetic local title'},
};

String _poster(int number) => 'https://fixture.invalid/still-$number.jpg';

Episode _source(int number, {int season = 1, String? poster}) => Episode(
  name: 'Creative $number',
  url: 'fixture:$number|sub',
  season: season,
  episode: number,
  posterUrl: poster ?? 'original-$number',
  aniZipEnglishTitle: 'Verified English $number',
  description: 'Original description $number',
  serverName: 'حلقة $number',
  serverNumber: '$number',
  isFiller: number % 11 == 0,
  isFinal: number % 13 == 0,
  dubStatus: DubStatus.subbed,
  isResumeHint: number % 17 == 0,
  runtime: 24,
  rating: 8.1,
  airDate: '2026-01-01',
  headers: const {'X-Fixture': 'retained'},
);

MultimediaItem _item(Map<String, String> sync) => MultimediaItem(
  title: 'Fixture show',
  url: 'fixture:series',
  posterUrl: '',
  syncData: sync,
);

class _WireFixture {
  _WireFixture() {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio(BaseOptions(baseUrl: 'https://api.ani.zip'))
      ..httpClientAdapter = adapter;
    service = AniZipService(dio: dio);
  }

  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AniZipService service;
  final _responses = <String, List<({Object body, int status})>>{};

  void enqueue(String type, String id, Object body, {int status = 200}) {
    _responses.putIfAbsent('$type:$id', () => []).add(
      (body: body, status: status),
    );
  }

  ResponseBody _respond(RequestOptions request) {
    expect(request.method, 'GET');
    expect(request.uri.scheme, 'https');
    expect(request.uri.host, 'api.ani.zip');
    expect(request.uri.path, '/mappings');
    expect(request.headers['Authorization'], isNull);
    expect(request.uri.queryParameters, hasLength(1));
    final parameter = request.uri.queryParameters.entries.single;
    final queue = _responses['${parameter.key}:${parameter.value}'];
    expect(queue, isNotNull, reason: 'Unexpected fixture request ${request.uri}');
    expect(queue, isNotEmpty, reason: 'Unexpected repeated request ${request.uri}');
    final response = queue!.removeAt(0);
    return ResponseBody.fromString(
      jsonEncode(response.body),
      response.status,
      headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
    );
  }

  List<String> get trace => [
    for (final request in adapter.requests)
      '${request.method} ${request.uri}',
  ];
}

class _ObservedRow extends MapBase<String, dynamic> {
  _ObservedRow(this._values);
  final Map<String, dynamic> _values;
  final reads = <String>[];

  @override
  dynamic operator [](Object? key) {
    reads.add('$key');
    return _values[key];
  }

  @override
  void operator []=(String key, dynamic value) => _values[key] = value;

  @override
  Iterable<String> get keys => _values.keys;

  @override
  dynamic remove(Object? key) => _values.remove(key);

  @override
  void clear() => _values.clear();
}

void main() {
  test('canonical long Details artwork payload retains only winning images',
      () async {
    const size = 3000;
    final f = _WireFixture();
    addTearDown(f.dio.close);
    final service = f.service;
    f.enqueue('mal_id', '424242', {
      'episodes': {
        for (var number = 1; number <= size; number++)
          '$number': _wireRow(number, number, '  ${_poster(number)}  '),
      },
      'mappings': {'mal_id': 424242},
    });
    final original = [
      for (var n = 1; n <= size; n++)
        _source(
          n,
          season: n % 5 == 0 ? 2 : 1,
          poster: n % 3 == 0 ? _poster(n) : null,
        ),
    ];
    final before = _jsonRows(original);
    final item = _item({'mal_id': '424242'});
    final actual = (await service.enrichEpisodes(item, original))!;
    expect(actual, hasLength(size));
    expect(actual, isNot(same(original)));
    for (var i = 0; i < size; i++) {
      final number = i + 1;
      final expected = original[i].copyWith(season: 1, posterUrl: _poster(number));
      expect(_episodeJson(actual[i]), _episodeJson(expected));
      if (original[i].season == 1 && original[i].posterUrl == _poster(number)) {
        expect(actual[i], same(original[i]));
      } else {
        expect(actual[i], isNot(same(original[i])));
      }
    }
    expect(_jsonRows(original), before);
    expect(f.trace, ['GET https://api.ani.zip/mappings?mal_id=424242']);

    final coldCounts = _counts(service);
    if (coldCounts != null) {
      expect(coldCounts.objects, _stock ? size : 0);
      expect(coldCounts.payloads, [
        _stock ? (size, size, size) : (size, 0, 0),
      ]);
    }

    // The generic Details follow-up really reuses the completed projection.
    // It must still produce identical DTOs and retain unchanged row identity.
    expect(await service.enrichEpisodes(item, actual), same(actual));
    final warmCounts = _counts(service);
    if (coldCounts != null && warmCounts != null) {
      expect(warmCounts.objects, coldCounts.objects);
      expect(warmCounts.payloads, coldCounts.payloads);
    }
    expect(f.trace, ['GET https://api.ani.zip/mappings?mal_id=424242']);
    final retained = coldCounts?.payloads.single;
    final entries = retained == null
        ? null
        : retained.$1 + retained.$2 + retained.$3;
    debugPrintSynchronously(
      'ANIZIP_COMPACT_CACHE stock=$_stock records=${coldCounts?.objects} '
      'indexes=$retained entries=$entries requests=${f.trace.length} '
      'dto_sha=${_sha(_jsonRows(actual))} request_sha=${_sha(f.trace)}',
    );
  });

  test('map/list aliases retain first artless winner and rank independent of row order',
      () async {
    final f = _WireFixture();
    addTearDown(f.dio.close);
    f.enqueue('mal_id', '434343', {
      'episodes': {
        '20': _wireRow(1, 100, 'first'),
        '001': _wireRow(3, 100, null),
        '0001': _wireRow(4, 100, 'later duplicate direct'),
        'non-numeric-key': _wireRow(5, 3, 'fallback-key', keyFallback: '7'),
        '8': _wireRow(100, 9, 'episode100'),
        '3': _wireRow(11, 8, 'exact3'),
        '2': _wireRow(2, 2, '   '),
        '11': _wireRow(6, 50, null),
        '12': _wireRow(6, 50, 'later6'),
        '13': _wireRow(0, 6, 'absolute6'),
        'source-number': _wireRow(0, 0, 'fallback15', keyFallback: 15),
        'invalid row': 999,
        'no-valid': _wireRow(-1, 0, 'unindexed'),
        '22': _wireRow(0, 0, 73),
      },
    });
    final numbers = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 12, 13, 15, 20, 22, 50, 100, 999];
    final originals = [for (final n in numbers) _source(n, season: n == 50 ? 2 : 1)];
    final item = _item({'mal_id': '434343'});
    final mapResult = (await f.service.enrichEpisodes(item, originals))!;
    expect(mapResult.map((row) => row.posterUrl), [
      'original-0',
      'original-1', // first normalized direct key is artless
      'original-2', // direct whitespace still wins
      'exact3', // direct added after an artless episode alias
      'later duplicate direct', // its separate episode alias remains valid
      'fallback-key',
      'original-6', // first ordinary alias, even though blank
      'fallback-key', // nonnumeric map key falls back to episode field
      'episode100',
      'episode100', // absolute alias
      'original-11', // later direct artless row beats earlier episode alias
      'later6',
      'absolute6',
      'fallback15',
      'first',
      '73',
      'original-50', // first absolute alias artless
      'episode100', // later episode alias beats earlier absolute
      'original-999',
    ]);
    expect(mapResult.every((row) => row.season == 1), isTrue);
    for (var i = 0; i < numbers.length; i++) {
      expect(_episodeJson(mapResult[i]), _episodeJson(
        originals[i].copyWith(season: 1, posterUrl: mapResult[i].posterUrl),
      ));
    }
    expect(mapResult[1], same(originals[1]));
    expect(mapResult[6], same(originals[6]));
    expect(mapResult[16], isNot(same(originals[16])));

    final mapCounts = _counts(f.service);
    if (mapCounts != null) {
      expect(mapCounts.objects, _stock ? 13 : 0);
      expect(mapCounts.payloads, [
        _stock ? (11, 8, 7) : (11, 4, 2),
      ]);
    }
    expect(await f.service.enrichEpisodes(item, mapResult), same(mapResult));

    f.enqueue('mal_id', '444444', {
      'episodes': [
        _wireRow(1, 10, 'list first', keyFallback: '2'),
        _wireRow(10, 1, null, keyFallback: 'bad'),
        _wireRow(11, 10, 'list later', keyFallback: '02'),
        _wireRow(7, 11, 'list direct one', keyFallback: '1'),
        false,
      ],
    });
    final listOriginals = [for (final n in [0, 1, 2, 7, 10, 11, 99]) _source(n)];
    final listItem = _item({'mal_id': '444444'});
    final listResult = (await f.service.enrichEpisodes(listItem, listOriginals))!;
    expect(listResult.map((row) => row.posterUrl), [
      'original-0', 'list direct one', 'list first', 'list direct one',
      'original-10', 'list later', 'original-99',
    ]);
    for (var i = 0; i < listOriginals.length; i++) {
      expect(_episodeJson(listResult[i]), _episodeJson(
        listOriginals[i].copyWith(posterUrl: listResult[i].posterUrl),
      ));
    }
    final afterList = _counts(f.service);
    if (afterList != null) {
      expect(afterList.objects, _stock ? 17 : 0);
      expect(afterList.payloads, [
        _stock ? (11, 8, 7) : (11, 4, 2),
        _stock ? (2, 4, 3) : (2, 3, 0),
      ]);
    }
    expect(await f.service.enrichEpisodes(listItem, listResult), same(listResult));
    expect(f.trace, [
      'GET https://api.ani.zip/mappings?mal_id=434343',
      'GET https://api.ani.zip/mappings?mal_id=444444',
    ]);
    debugPrintSynchronously(
      'ANIZIP_COMPACT_ALIASES stock=$_stock records=${afterList?.objects} '
      'indexes=${afterList?.payloads} requests=${f.trace.length} '
      'dto_sha=${_sha([_jsonRows(mapResult), _jsonRows(listResult)])} '
      'request_sha=${_sha(f.trace)}',
    );
  });

  test('malformed or denied mappings retry; empty mappings, fallback and instance scope stay unchanged',
      () async {
    final f = _WireFixture();
    addTearDown(f.dio.close);
    f.enqueue('mal_id', '555555', {
      'episodes': {
        '1': _wireRow(1, 1, 'must not publish partial artwork'),
        // Even a completely shadowed/malformed row invalidates the payload.
        '01': {'episodeNumber': 'not numeric', 'absoluteEpisodeNumber': 1},
      },
    });
    f.enqueue('anidb_id', '7777', {
      'episodes': {'1': _wireRow(1, 1, 'fallback artwork')},
    });
    f.enqueue('mal_id', '555555', {
      'episodes': {'1': _wireRow(1, 1, 'retry artwork')},
    });
    final source = [_source(1, season: 2)];
    final retryItem = _item({'mal_id': '555555', 'anidb_id': '7777'});
    final first = (await f.service.enrichEpisodes(retryItem, source))!;
    expect(first.single.posterUrl, 'fallback artwork');
    expect(first.single.season, 1);
    final second = (await f.service.enrichEpisodes(retryItem, first))!;
    expect(second.single.posterUrl, 'retry artwork');
    expect(await f.service.enrichEpisodes(retryItem, second), same(second));

    f.enqueue('mal_id', '666666', {'error': 'synthetic unavailable'}, status: 503);
    f.enqueue('mal_id', '666666', {
      'episodes': {'1': _wireRow(1, 1, 'after denial')},
    });
    final deniedItem = _item({'mal_id': '666666'});
    final denied = (await f.service.enrichEpisodes(deniedItem, source))!;
    expect(denied.single.season, 1);
    expect(denied.single.posterUrl, source.single.posterUrl);
    final afterDenied = (await f.service.enrichEpisodes(deniedItem, denied))!;
    expect(afterDenied.single.posterUrl, 'after denial');

    f.enqueue('mal_id', '777777', {
      'episodes': {'bad': _wireRow(0, -1, 'no usable index')},
    });
    f.enqueue('anidb_id', '8888', {
      'episodes': {'1': _wireRow(1, 1, 'empty mapping fallback')},
    });
    final emptyItem = _item({'mal_id': '777777', 'anidb_id': '8888'});
    final emptyFallback = (await f.service.enrichEpisodes(emptyItem, source))!;
    expect(emptyFallback.single.posterUrl, 'empty mapping fallback');
    expect(await f.service.enrichEpisodes(emptyItem, emptyFallback), same(emptyFallback));

    // Injected-Dio instances still have independent caches. No broad/global
    // completed sharing is introduced by compacting their parsed data.
    f.enqueue('mal_id', '555555', {
      'episodes': {'1': _wireRow(1, 1, 'separate cache artwork')},
    });
    final independent = AniZipService(dio: f.dio);
    final other = (await independent.enrichEpisodes(retryItem, source))!;
    expect(other.single.posterUrl, 'separate cache artwork');
    expect(await f.service.enrichEpisodes(retryItem, second), same(second));
    expect(await independent.enrichEpisodes(retryItem, other), same(other));
    expect(await independent.enrichEpisodes(retryItem, const <Episode>[]), isNull);

    expect(f.trace, [
      'GET https://api.ani.zip/mappings?mal_id=555555',
      'GET https://api.ani.zip/mappings?anidb_id=7777',
      'GET https://api.ani.zip/mappings?mal_id=555555',
      'GET https://api.ani.zip/mappings?mal_id=666666',
      'GET https://api.ani.zip/mappings?mal_id=666666',
      'GET https://api.ani.zip/mappings?mal_id=777777',
      'GET https://api.ani.zip/mappings?anidb_id=8888',
      'GET https://api.ani.zip/mappings?mal_id=555555',
    ]);
    debugPrintSynchronously(
      'ANIZIP_COMPACT_RETRY stock=$_stock requests=${f.trace.length} '
      'dto_sha=${_sha([
        _jsonRows(first), _jsonRows(second), _jsonRows(denied),
        _jsonRows(afterDenied), _jsonRows(emptyFallback), _jsonRows(other),
      ])} request_sha=${_sha(f.trace)}',
    );
  });

  test('all-artless positive aliases remain cache hits and suppress fallback',
      () async {
    final f = _WireFixture();
    addTearDown(f.dio.close);
    f.enqueue('mal_id', '123456', {
      'episodes': {
        '1': _wireRow(1, 1, null),
        '2': _wireRow(2, 2, '  '),
      },
    });
    final source = [_source(1), _source(2)];
    final item = _item({'mal_id': '123456', 'anidb_id': '7777'});
    expect(await f.service.enrichEpisodes(item, source), same(source));
    expect(await f.service.enrichEpisodes(item, source), same(source));
    expect(f.trace, ['GET https://api.ani.zip/mappings?mal_id=123456']);
    debugPrintSynchronously(
      'ANIZIP_COMPACT_ARTLESS stock=$_stock requests=${f.trace.length} '
      'dto_sha=${_sha(_jsonRows(source))} request_sha=${_sha(f.trace)}',
    );
  });

  test('custom decoded rows preserve numeric, image, fallback-key access and error order',
      () async {
    final malformedEpisode = _ObservedRow({
      'episodeNumber': 'bad',
      'absoluteEpisodeNumber': 1,
      'image': 'not read',
      'episode': '1',
    });
    final malformedAbsolute = _ObservedRow({
      'episodeNumber': 1,
      'absoluteEpisodeNumber': 'bad',
      'image': 'not read',
      'episode': '1',
    });
    final valid = _ObservedRow({
      'episodeNumber': 1,
      'absoluteEpisodeNumber': 1,
      'image': '  custom artwork  ',
      'episode': '1',
    });
    final rows = [malformedEpisode, malformedAbsolute, valid];
    final dio = Dio();
    addTearDown(dio.close);
    var requests = 0;
    dio.interceptors.add(InterceptorsWrapper(
      onRequest: (request, handler) {
        expect(request.path, '/mappings');
        expect(request.queryParameters['mal_id'], '999999');
        final row = rows[requests++];
        handler.resolve(Response<Map<String, dynamic>>(
          requestOptions: request,
          statusCode: 200,
          data: {'episodes': [row]},
        ));
      },
    ));
    final service = AniZipService(dio: dio);
    final item = _item({'mal_id': '999999'});
    final source = [_source(1)];
    expect(await service.enrichEpisodes(item, source), same(source));
    expect(malformedEpisode.reads, ['episodeNumber']);
    expect(await service.enrichEpisodes(item, source), same(source));
    expect(malformedAbsolute.reads, ['episodeNumber', 'absoluteEpisodeNumber']);
    final result = (await service.enrichEpisodes(item, source))!;
    expect(result.single.posterUrl, 'custom artwork');
    expect(valid.reads, [
      'episodeNumber', 'absoluteEpisodeNumber', 'image', 'episode',
    ]);
    expect(await service.enrichEpisodes(item, result), same(result));
    expect(requests, 3);
    expect(valid.reads, [
      'episodeNumber', 'absoluteEpisodeNumber', 'image', 'episode',
    ]);
    debugPrintSynchronously(
      'ANIZIP_COMPACT_ACCESS stock=$_stock requests=$requests '
      'dto_sha=${_sha(_jsonRows(result))} '
      'reads_sha=${_sha(rows.map((row) => row.reads).toList())}',
    );
  });
}
