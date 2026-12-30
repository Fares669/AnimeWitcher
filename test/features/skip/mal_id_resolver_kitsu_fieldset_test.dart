import 'dart:convert';
import 'dart:typed_data';

import 'package:animewitcher/features/skip/data/mal_id_resolver.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

const _endpoint = 'https://kitsu.io/api/edge/anime';
const _fieldset = 'canonicalTitle,titles,abbreviatedTitles';

class _Transport implements HttpClientAdapter {
  _Transport(this.title, this.mode);
  final String title;
  final String mode;
  final requests = <String>[];
  final searchQueries = <Map<String, String>>[];
  final searchResponseBytes = <int>[];
  int failures = 0;
  int failureStatus = 500;

  String? get expectedKitsuId => switch (mode) {
    'none' => null, 'prefix' => 'k2', _ => 'k8',
  };
  int get expectedMalId => expectedKitsuId == 'k2' ? 88002 : 88008;

  List<Map<String, dynamic>> _hits() => List<Map<String, dynamic>>.generate(10, (i) {
    if (i == 0) return {'type': 'anime', 'id': 'k0'};
    final attributes = <String, dynamic>{
      'canonicalTitle': 'Unrelated anime $i',
      'titles': {'en': 'Unrelated English $i'},
      'abbreviatedTitles': <String>[],
      // Kitsu collection normally returns much more than identity fields.
      // Real schema field families here; all lengths/content are synthetic.
      'synopsis': List<String>.filled(60, 'Fixture narrative sentence. ').join(),
      'posterImage': {'original': 'https://fixture.invalid/poster-$i.webp', 'large': 'https://fixture.invalid/large-$i.webp'},
      'coverImage': {'original': 'https://fixture.invalid/cover-$i.webp'},
      'ratingFrequencies': {'2': '1', '8': '4', '20': '100'},
      'averageRating': '80.2', 'episodeCount': 24, 'status': 'finished',
    };
    if (i == 2 && mode != 'none') attributes['canonicalTitle'] = '$title Extended Cut';
    if (i == 8) {
      switch (mode) {
        case 'canonical':
          attributes['canonicalTitle'] = title;
        case 'localized':
          attributes['titles'] = {'en': 'Unrelated English', 'en_jp': title};
        case 'abbreviated':
          attributes['abbreviatedTitles'] = [title];
      }
    }
    return {
      'type': 'anime', 'id': 'k$i', 'attributes': attributes,
      'relationships': {'mappings': {'links': {'related': '$_endpoint/k$i/mappings'}}},
    };
  });

  Map<String, dynamic> _project(Map<String, dynamic> row, Set<String>? selected) {
    if (selected == null) return row;
    final fields = row['attributes'];
    return {
      'type': row['type'], 'id': row['id'],
      if (fields is Map<String, dynamic>)
        'attributes': <String, dynamic>{for (final entry in fields.entries) if (selected.contains(entry.key)) entry.key: entry.value},
    };
  }

  ResponseBody _wire(Object body, {int status = 200, bool isSearch = false}) {
    final json = jsonEncode(body);
    if (isSearch) searchResponseBytes.add(utf8.encode(json).length);
    return ResponseBody.fromString(json, status,
      headers: {Headers.contentTypeHeader: ['application/vnd.api+json']});
  }

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final uri = options.uri;
    expect(options.headers['Authorization'], isNull);
    if (uri.host == 'graphql.anilist.co') {
      expect(options.method, 'POST');
      expect((options.data as Map<String, dynamic>)['variables'], {'search': title});
      requests.add('AniList');
      return _wire({'data': {'Media': null}});
    }
    expect(uri.host, 'kitsu.io');
    expect(options.method, 'GET');
    expect(options.headers['Accept'], 'application/vnd.api+json');
    if (uri.path == '/api/edge/anime') {
      requests.add('Search');
      final query = uri.queryParameters;
      searchQueries.add(query);
      expect(query['filter[text]'], title);
      expect(query['page[limit]'], '10');
      if (failures > 0) {
        failures--;
        return _wire({'errors': [{'status': '$failureStatus'}]}, status: failureStatus);
      }
      final selected = query['fields[anime]']?.split(',').toSet();
      return _wire({'data': _hits().map((row) => _project(row, selected)).toList(), 'meta': {'count': 10}}, isSearch: true);
    }
    expect(uri.path, '/api/edge/anime/$expectedKitsuId/mappings');
    expect(uri.query, isEmpty);
    requests.add('Mappings:$expectedKitsuId');
    return _wire({'data': [
      {'attributes': {'externalSite': 'anidb/anime', 'externalId': '9999'}},
      {'attributes': {'externalSite': 'myanimelist/anime', 'externalId': '$expectedMalId'}},
    ]});
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  for (final mode in ['canonical', 'localized', 'abbreviated', 'prefix', 'none']) {
    test('Kitsu sparse title identity preserves full-response lookup ($mode)', () async {
      final title = 'Fixture Kitsu Sparse $mode';
      final adapter = _Transport(title, mode);
      final dio = Dio()..httpClientAdapter = adapter;
      addTearDown(dio.close);
      // Run the exact original GET through the same byte adapter.
      final baseline = await dio.get<Map<String, dynamic>>(_endpoint,
        queryParameters: {'filter[text]': title, 'page[limit]': 10},
        options: Options(headers: {'Accept': 'application/vnd.api+json'}));
      expect(MalIdParsers.kitsuMatchingId(baseline.data, title), adapter.expectedKitsuId);
      final resolver = MalIdResolver(dio);
      expect(await resolver.resolve(title), mode == 'none' ? null : adapter.expectedMalId);
      expect(adapter.requests, ['Search', 'AniList', 'Search', if (mode != 'none') 'Mappings:${adapter.expectedKitsuId}']);
      expect(adapter.searchQueries, [
        {'filter[text]': title, 'page[limit]': '10'},
        {'filter[text]': title, 'page[limit]': '10', 'fields[anime]': _fieldset},
      ]);
      expect(adapter.searchResponseBytes, hasLength(2));
      final full = adapter.searchResponseBytes.first;
      final sparse = adapter.searchResponseBytes.last;
      debugPrint('Kitsu 10-hit synthetic wire ($mode): $full -> $sparse UTF-8 bytes');
      expect(sparse + utf8.encode(_fieldset).length, lessThan(full));
      final count = adapter.requests.length;
      expect(await resolver.resolve(title), mode == 'none' ? null : adapter.expectedMalId);
      expect(adapter.requests, hasLength(count));
    });
  }

  test('Kitsu narrow query keeps two transient attempts and fresh recovery', () async {
    const title = 'Fixture Kitsu Sparse Recovery';
    final adapter = _Transport(title, 'canonical')..failures = 2;
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final resolver = MalIdResolver(dio);
    expect(await resolver.resolve(title), isNull);
    expect(adapter.requests, ['AniList', 'Search', 'Search']);
    expect(await resolver.resolve(title), adapter.expectedMalId);
    expect(adapter.requests, ['AniList', 'Search', 'Search', 'AniList', 'Search', 'Mappings:k8']);
    expect(adapter.searchQueries, hasLength(3));
    expect(adapter.searchQueries, everyElement({'filter[text]': title, 'page[limit]': '10', 'fields[anime]': _fieldset}));
  });

  // Cooldown is global per provider, so leave this explicit denial last.
  test('Kitsu denial does not retry by broadening fields or bypass cooldown', () async {
    const title = 'Fixture Kitsu Sparse Denied';
    final adapter = _Transport(title, 'canonical')
      ..failures = 1
      ..failureStatus = 403;
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final resolver = MalIdResolver(dio);
    expect(await resolver.resolve(title), isNull);
    expect(adapter.requests, ['AniList', 'Search']);
    expect(adapter.searchQueries.single['fields[anime]'], _fieldset);
    expect(await resolver.resolve(title), isNull);
    expect(adapter.requests, ['AniList', 'Search', 'AniList']);
  });
}
