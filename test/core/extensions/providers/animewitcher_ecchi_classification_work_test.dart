import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart' show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_ECCHI_CLASSIFICATION_STOCK');
const _highlightStock =
    _stock || bool.fromEnvironment('AW_SIMILAR_HIGHLIGHT_STOCK');
const _source = 'https://animewitcher.com/watch/source-work';
const _common = ['أكشن', 'Drama', 'خيال', 'ecchi manga', 'أكشن،ايتشي'];
final _longLabel = List<String>.filled(300, 'ط').join();

// Temporary CI-only measurement replaces this line. Production has no
// new classifier counter, parser injection, or global memo.
int? _count(AnimeWitcherNativeProvider provider) => null;
int? _work(AnimeWitcherNativeProvider provider, int? before) => before == null ? null : _count(provider)! - before;
void _checkWork(AnimeWitcherNativeProvider provider, int? before, int stock, int candidate) {
  if (before != null) expect(_work(provider, before), _stock ? stock : candidate);
}

Map<String, dynamic> _hit(String id, List<String> tags, {String? title, bool adult = false, bool story = false}) => {
  'objectID': id, 'name': title ?? 'Anime $id',
  'tags': tags, if (adult) 'isAdult': true, 'type': 'مسلسل',
  'poster_uri': 'https://fixture.invalid/$id-small.webp',
  'poster': {'large': 'https://fixture.invalid/$id-large.webp'},
  if (story) 'story': 'Ecchi mentioned in synopsis, not an explicit tag',
};
Map<String, dynamic> _commonHit(int i) => _hit('show-$i', [..._common, if (i % 10 == 0) 'إيتشي']);
List<Map<String, dynamic>> _json(Iterable<MultimediaItem> rows) => rows.map((row) => row.toJson()).toList();
String _digest(Iterable<MultimediaItem> rows) => sha256.convert(utf8.encode(jsonEncode(_json(rows)))).toString();
List<String> _ids(Iterable<MultimediaItem> rows) => rows.map((row) => Uri.parse(row.url).pathSegments.last).toList();

class _Fixture {
  _Fixture() {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(dio, SettingsRepository(MemoryStorageService()), isEcchiHidden: () => hidden);
  }
  bool hidden = false;
  bool? flipAtPageFive;
  int? denyPage;
  List<Map<String, dynamic>>? overrideHits;
  final similarPages = <int>[];
  final searchPages = <int>[];
  int constantsReads = 0;
  int detailReads = 0;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;

  ResponseBody _wire(Object body, {int status = 200}) => ResponseBody.fromString(jsonEncode(body), status,
    headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});

  ResponseBody _respond(RequestOptions request) {
    expect(request.headers['Authorization'], isNull);
    if (request.uri.path.endsWith('/Settings/constants')) {
      constantsReads++;
      expect(request.method, 'GET');
      expect(request.uri.host, 'firestore.googleapis.com');
      return _wire({'fields': FirestoreValueCodec.encodeFields({'search_settings': {'app_id': 'SYNTHAPP1', 'api_key': 'SYNTHKEY1', 'is_search_active': true}})});
    }
    expect(request.uri.host, 'synthapp1-dsn.algolia.net');
    expect(request.headers['X-Algolia-Application-Id'], 'SYNTHAPP1');
    expect(request.headers['X-Algolia-API-Key'], 'SYNTHKEY1');
    if (request.uri.path.endsWith('/indexes/series/source-work')) {
      detailReads++;
      expect(request.method, 'GET');
      return _wire(_hit('source-work', ['Fixture genre']));
    }
    expect(request.method, 'POST');
    final params = Uri.splitQueryString((request.data as Map<String, dynamic>)['params'] as String);
    final page = int.parse(params['page']!);
    expect(params['filters'], isNull);
    if (request.uri.path.endsWith('/indexes/series/query')) {
      searchPages.add(page);
      expect(params['query'], 'sample');
      expect(params['hitsPerPage'], '50');
      expect(params['attributesToHighlight'], '[]');
      expect(jsonDecode(params['attributesToRetrieve']!), containsAll(['objectID', 'name', 'tags']));
      expect(page, 0);
      return _wire({'hits': [for (var i = 0; i < 50; i++) _commonHit(i)], 'nbPages': 1});
    }
    expect(request.uri.path, endsWith('/indexes/series_similar/query'));
    expect(params['query'], 'Fixture genre');
    expect(params['hitsPerPage'], '100');
    expect(params['attributesToHighlight'], _highlightStock ? isNull : '[]');
    expect(jsonDecode(params['attributesToRetrieve']!), ['objectID', 'name', 'poster_uri', 'order', 'path', 'type', 'poster', 'tags']);
    similarPages.add(page);
    if (page == 5 && flipAtPageFive != null) hidden = flipAtPageFive!;
    if (page == denyPage) return _wire({'message': 'Synthetic denial'}, status: 403);
    final override = overrideHits;
    final total = override?.length ?? 1000;
    final pageCount = (total + 99) ~/ 100;
    expect(page, inInclusiveRange(0, pageCount - 1));
    final start = page * 100;
    final end = (start + 100).clamp(0, total);
    final hits = override == null ? [for (var i = start; i < end; i++) _commonHit(i)] : override.sublist(start, end);
    return _wire({'hits': hits, 'nbPages': pageCount});
  }

  Future<SimilarAnimePage> readSimilar({required bool hide, bool? flip, int? deny}) {
    hidden = hide;
    flipAtPageFive = flip;
    denyPage = deny;
    return provider.getRecommendationsPage(_source, includeAll: true);
  }
}

Future<SimilarAnimePage> _similar(_Fixture f, {required bool hide, bool? flip, int? deny, required List<int> pages, required int stockWork, required int candidateWork}) async {
  final before = _count(f.provider);
  final requestStart = f.similarPages.length;
  final result = await f.readSimilar(hide: hide, flip: flip, deny: deny);
  expect(f.similarPages.skip(requestStart), pages);
  expect(result.hasMore, isFalse);
  _checkWork(f.provider, before, stockWork, candidateWork);
  debugPrintSynchronously('ECCHI_CLASSIFICATION_FIXTURE stock=$_stock hide=$hide flip=$flip deny=$deny predicate_calls=${_work(f.provider, before)} rows=${result.items.length} requests=${pages.length} json_sha=${_digest(result.items)}');
  return result;
}

void main() {
  test('ten similar pages reuse exact raw-tag classifications within each original preference pass', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final pages = List<int>.generate(10, (i) => i);
    final all = await _similar(f, hide: false, pages: pages, stockWork: 0, candidateWork: 0);
    expect(_ids(all.items), [for (var i = 0; i < 1000; i++) 'show-$i']);
    final expectedHidden = [for (var i = 0; i < 1000; i++) if (i % 10 != 0) all.items[i]];
    expect(expectedHidden, hasLength(900));
    final hidden = await _similar(f, hide: true, pages: pages, stockWork: 9600, candidateWork: 11);
    expect(_json(hidden.items), _json(expectedHidden));
    final disabledDuringLoad = await _similar(f, hide: true, flip: false, pages: pages, stockWork: 5100, candidateWork: 6);
    // Initial preference was sampled before the page loop. Disabling midway
    // does not recover rows already excluded by that original first pass.
    expect(f.hidden, isFalse);
    expect(_json(disabledDuringLoad.items), _json(expectedHidden));
    final enabledDuringLoad = await _similar(f, hide: false, flip: true, pages: pages, stockWork: 5100, candidateWork: 6);
    // The final pass still samples the live setting after all page reads.
    expect(f.hidden, isTrue);
    expect(_json(enabledDuringLoad.items), _json(expectedHidden));
    final partial = await _similar(f, hide: true, deny: 2, pages: [0, 1, 2], stockWork: 1920, candidateWork: 11);
    expect(_json(partial.items), _json(expectedHidden.take(180)));
    final retry = await _similar(f, hide: true, pages: pages, stockWork: 9600, candidateWork: 11);
    expect(_json(retry.items), _json(expectedHidden));
    expect(f.constantsReads, 1);
    expect(f.detailReads, 1);
    expect(f.similarPages, hasLength(53));
    expect(f.adapter.requests, hasLength(55));
  });

  test('overflow and long labels stay on the original parser without a persistent classification cache', () async {
    final f = _Fixture()..overrideHits = [
      for (var i = 0; i < 280; i++) _hit('overflow-$i', ['rare-${i % 140}', 'same', _longLabel]),
    ];
    addTearDown(f.dio.close);
    final all = await _similar(f, hide: false, pages: [0, 1, 2], stockWork: 0, candidateWork: 0);
    // Per pass: 127 retained unique labels + 13 overflow labels (each twice)
    // + shared label + 280 long-label calls = 434. Two independent passes.
    final filtered = await _similar(f, hide: true, pages: [0, 1, 2], stockWork: 1680, candidateWork: 868);
    expect(_ids(filtered.items), [for (var i = 0; i < 280; i++) 'overflow-$i']);
    expect(_json(filtered.items), _json(all.items));
    expect(f.constantsReads, 1);
    expect(f.detailReads, 1);
  });

  test('exact Arabic/English labels, compound separators, adult and case-insensitive first-hit semantics stay unchanged', () async {
    final f = _Fixture()..overrideHits = [
      _hit('hidden-en', [' E C C H I ']),
      _hit('hidden-ar', ['أَيْتِشِي']),
      _hit('hidden-joined', ['Action / إيتشي | Drama']),
      _hit('hidden-repeat', ['Action / إيتشي | Drama']),
      _hit('keep-arabic-comma', ['أكشن،ايتشي']),
      _hit('keep-near-miss', ['ecchi manga']),
      _hit('keep-adult', ['Drama'], title: 'Ecchi title but not tag', adult: true, story: true),
      _hit('duplicate', ['Ecchi']),
      _hit('duplicate', ['Action'], title: 'Must not bypass first hidden row'),
      _hit('Case-Dup', ['Drama']),
      _hit('case-dup', ['Ecchi'], title: 'Must not replace first visible row'),
      _hit('keep-dash', ['ecchi-x']),
      _hit('source-work', ['Ecchi']),
      _hit('', ['Ecchi']),
    ];
    addTearDown(f.dio.close);
    final all = await _similar(f, hide: false, pages: [0], stockWork: 0, candidateWork: 0);
    expect(_ids(all.items), ['hidden-en', 'hidden-ar', 'hidden-joined', 'hidden-repeat', 'keep-arabic-comma', 'keep-near-miss', 'keep-adult', 'duplicate', 'Case-Dup', 'keep-dash']);
    final hidden = await _similar(f, hide: true, pages: [0], stockWork: 17, candidateWork: 13);
    const ids = ['keep-arabic-comma', 'keep-near-miss', 'keep-adult', 'Case-Dup', 'keep-dash'];
    expect(_ids(hidden.items), ids);
    expect(_json(hidden.items), _json(all.items.where((row) => ids.contains(Uri.parse(row.url).pathSegments.last))));
  });

  test('ordinary search reuses classification only during its own original discovery pass', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    const filters = ProviderSearchFilters();
    f.hidden = false;
    final unfilteredBefore = _count(f.provider);
    final all = await f.provider.searchPage('sample', filters, limit: 50);
    _checkWork(f.provider, unfilteredBefore, 0, 0);
    expect(_ids(all.items), [for (var i = 0; i < 50; i++) 'show-$i']);
    f.hidden = true;
    final before = _count(f.provider);
    final filtered = await f.provider.searchPage('sample', filters, limit: 50);
    expect(_ids(filtered.items), [for (var i = 0; i < 50; i++) if (i % 10 != 0) 'show-$i']);
    expect(_json(filtered.items), _json([for (var i = 0; i < 50; i++) if (i % 10 != 0) all.items[i]]));
    expect(filtered.nextOffset, 50);
    expect(filtered.hasMore, isFalse);
    _checkWork(f.provider, before, 255, 6);
    f.hidden = false;
    final afterward = _count(f.provider);
    final visible = await f.provider.searchPage('sample', filters, limit: 50);
    expect(_json(visible.items), _json(all.items));
    _checkWork(f.provider, afterward, 0, 0);
    expect(f.searchPages, [0, 0, 0]);
    expect(f.constantsReads, 1);
    expect(f.detailReads, 0);
    debugPrintSynchronously('ECCHI_SEARCH_CLASSIFICATION_FIXTURE stock=$_stock predicate_calls=${before == null ? null : afterward! - before} rows=${filtered.items.length} requests=${f.searchPages.length} json_sha=${_digest(filtered.items)}');
  });
}
