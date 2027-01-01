import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart' show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_EPISODE_TITLE_STOCK');
const _id = 'title-decode-show';
const _url = 'https://fixture.invalid/watch/$_id';
const _collection = '/anime_list/$_id/episodes';
const _summary = '/anime_list/$_id/episodes_summery/summery';
const _token = 'next + token';

String _label(int n, int last) => n == last ? 'الحلقة $n والأخيرة' : 'الحلقة $n';
Map<String, dynamic> _row(int n, int last, [Map<String, dynamic> titles = const {}]) => {
  'doc_id': 'episode-$n', 'episode_number': n, 'sort_order': n,
  'name': _label(n, last), 'thumb_uri': 'https://fixture.invalid/$n.webp',
  'filler': n % 11 == 0, ...titles,
};
Map<String, dynamic> _doc(int n, Map<String, dynamic> fields) => {
  'name': 'projects/fixture/databases/(default)/documents/anime_list/$_id/episodes/episode-$n',
  'fields': FirestoreValueCodec.encodeFields(fields),
};
Episode _expected(int n, int last, String title) => Episode(
  name: title, url: '$_id|episode-$n', season: 1, episode: n,
  posterUrl: 'https://fixture.invalid/$n.webp',
  isFiller: n % 11 == 0, isFinal: n == last,
  serverName: _label(n, last), serverNumber: '$n',
);
List<Map<String, dynamic>> _json(List<Episode> rows) => rows.map((row) => row.toJson()).toList();
void _parity(String mode, List<Episode> actual, List<Episode> expected, int decodes, int expectedCount) {
  expect(_json(actual), _json(expected));
  expect(decodes, expectedCount);
  final digest = sha256.convert(utf8.encode(jsonEncode(_json(actual))));
  debugPrintSynchronously('EPISODE_TITLE_FIXTURE stock=$_stock mode=$mode rows=${actual.length} html_decodes=$decodes json_sha=$digest');
}

class _Fixture {
  _Fixture({required this.docs, this.split = false, this.summaryRows}) {
    final wire = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = wire;
    provider = AnimeWitcherNativeProvider(dio, SettingsRepository(MemoryStorageService()));
  }
  final List<Map<String, dynamic>> docs;
  final bool split;
  final List<Object?>? summaryRows;
  final requests = <Uri>[];
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  ResponseBody _respond(RequestOptions request) {
    final uri = request.uri;
    requests.add(uri);
    expect(uri.host, 'firestore.googleapis.com');
    expect(request.method, 'GET');
    expect(request.headers['Accept'], 'application/json');
    expect(request.headers['Authorization'], isNull);
    final Map<String, dynamic> body;
    if (uri.path.endsWith(_collection)) {
      expect(uri.queryParameters['pageSize'], '1000');
      expect(uri.queryParametersAll['mask.fieldPaths'], containsAll(['title_translated', 'title_en', 'title', 'name', 'intro']));
      final token = uri.queryParameters['pageToken'];
      if (split && token == null) {
        body = {'documents': docs.take(300).toList(), 'nextPageToken': _token};
      } else if (split) {
        expect(token, _token);
        body = {'documents': docs.skip(300).toList()};
      } else {
        expect(token, isNull);
        body = {'documents': docs};
      }
    } else {
      expect(uri.path, endsWith(_summary));
      expect(uri.query, isEmpty);
      expect(summaryRows, isNotNull);
      body = {'fields': FirestoreValueCodec.encodeFields({'episodes': summaryRows})};
    }
    return ResponseBody.fromString(jsonEncode(body), 200,
      headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});
  }
}

void main() {
  test('titleless episode catalogue avoids all empty HTML decodes, retains exact records and cache', () async {
    const count = 600;
    final fixture = _Fixture(docs: [for (var n = 1; n <= count; n++) _doc(n, _row(n, count))], split: true);
    addTearDown(fixture.dio.close);
    final provider = fixture.provider;
    final before = provider.debugHtmlDecodeCalls;
    final actual = await provider.getEpisodes(_url);
    final decoded = provider.debugHtmlDecodeCalls - before;
    final expected = [for (var n = 1; n <= count; n++) _expected(n, count, '')];
    _parity('titleless', actual, expected, decoded, _stock ? 72000 : 0);
    expect(fixture.requests.map((uri) => uri.queryParameters['pageToken']), [null, _token]);
    expect(_json(await provider.getEpisodes(_url)), _json(expected));
    expect(fixture.requests, hasLength(2));
    expect(provider.debugHtmlDecodeCalls - before, decoded);
    provider.invalidateDetailCaches(_url);
    expect(_json(await provider.getEpisodes(_url)), _json(expected));
    expect(fixture.requests.map((uri) => uri.queryParameters['pageToken']), [null, _token, null, _token]);
    expect(provider.debugHtmlDecodeCalls - before, decoded * 2);
  });

  test('title alias and locale precedence including malformed/non-string values is unchanged', () async {
    final cases = <(Map<String, dynamic>, String)>[
      ({'title_translated': null, 'title_en': 'English &amp; title'}, 'English & title'),
      ({'titleTranslated': {'ar': null, 'ar-SA': ' ', 'ar_SA': null, 'arabic': '<b>عنوان</b>', 'en': 'Ignored'}}, 'عنوان'),
      ({'title_translated': 42, 'title_ar': false, 'title_en': 'Scalar fallback'}, 'Scalar fallback'),
      ({'title_translated': {'ar': 'الحلقة 5', 'en': 'Wrong inner alternative'}, 'title_en': 'Alternate title'}, 'Alternate title'),
      ({'title_ar': {'x-custom': null, 'ja': '未知の題名'}}, '未知の題名'),
      ({'title_ar': {'value': false}}, 'false'),
      ({'title_translated': '   ', 'title_en': '<b></b>', 'title': 'Last alias'}, 'Last alias'),
      ({'title_en': 'Episode 8', 'title': 'Real after placeholder'}, 'Real after placeholder'),
      ({'title_translated': {'ar': null, 'en': null}}, ''),
      ({'title_translated': <Object?>[], 'title_ar': {'custom-number': 17}, 'title': 'Final fallback'}, 'Final fallback'),
      ({'title_ar': {'ar': <String, dynamic>{}, 'en': 'Ignored'}}, '{}'),
      ({'title_ar': {'ar': ['alpha', 'beta']}}, '[alpha, beta]'),
      ({'title_translated': {'ar': '<b></b>', 'value': '  '}, 'title': 'Fallback'}, 'Fallback'),
      ({'title': '<em>Special</em>'}, 'Special'),
    ];
    final fixture = _Fixture(docs: [for (var i = 0; i < cases.length; i++) _doc(i + 1, _row(i + 1, cases.length, cases[i].$1))]);
    addTearDown(fixture.dio.close);
    final before = fixture.provider.debugHtmlDecodeCalls;
    final actual = await fixture.provider.getEpisodes(_url);
    final expected = [for (var i = 0; i < cases.length; i++) _expected(i + 1, cases.length, cases[i].$2)];
    _parity('mixed', actual, expected, fixture.provider.debugHtmlDecodeCalls - before, _stock ? 903 : 23);
    expect(fixture.requests, hasLength(1));
  });

  test('malformed legacy summary rows still use numeric and title fallbacks', () async {
    final fixture = _Fixture(docs: [], summaryRows: [
      null, false,
      jsonEncode({'doc_id': 'json-3', 'episode_number': 3, 'name': 'الحلقة 3', 'title_en': 'Decoded title'}),
      {'doc_id': 'raw-special', 'episode_number': 0, 'name': 'مدبلج', 'title_translated': {'ar': null, 'custom': '<b>Movie</b>'}},
    ]);
    addTearDown(fixture.dio.close);
    final before = fixture.provider.debugHtmlDecodeCalls;
    final actual = await fixture.provider.getEpisodes(_url);
    final expected = [
      Episode(name: '', url: '$_id|001', season: 1, episode: 1),
      Episode(name: '', url: '$_id|002', season: 1, episode: 2),
      Episode(name: 'Decoded title', url: '$_id|json-3', season: 1, episode: 3, serverName: 'الحلقة 3', serverNumber: '3'),
      Episode(name: 'Movie', url: '$_id|raw-special', season: 1, episode: 0, serverName: 'مدبلج', serverNumber: '0', dubStatus: DubStatus.dubbed),
    ];
    _parity('summary', actual, expected, fixture.provider.debugHtmlDecodeCalls - before, _stock ? 299 : 2);
    expect(fixture.requests.map((uri) => uri.path.endsWith(_collection)), [true, false]);
    expect(_json(await fixture.provider.getEpisodes(_url)), _json(expected));
    expect(fixture.requests, hasLength(2));
  });
}
