import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/extensions/providers/witanime_transport.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_WITANIME_SECONDARY_SCAN_STOCK');
const _query = 'Fixture nested catalogue';
const _filters = ProviderSearchFilters();

String _card(String slug, String title, {bool poster = true, bool movie = false}) =>
    '<a href="/${movie ? 'movie' : 'anime'}/$slug"><h3>$title</h3>'
    '${poster ? '<img src="https://fixture.invalid/$slug.webp">' : ''}'
    '<span><svg></svg>٨.٢</span></a>';

MultimediaItem _item(String slug, String title, {bool movie = false}) => MultimediaItem(
  title: title,
  url: 'https://witanime.site/${movie ? 'movie' : 'anime'}/$slug',
  posterUrl: 'https://fixture.invalid/$slug.webp',
  provider: WitanimeProvider.id,
  contentType: movie ? MultimediaContentType.movie : MultimediaContentType.anime,
  score: 8.2,
);

String _largePage(int page) {
  final start = (page - 1) * 100;
  final next = switch (page) {
    1 => '/search?page=2&amp;ignored=x',
    2 => '/search/page/3?ignored=y',
    _ => null,
  };
  return '<main><section data-catalog-results>'
      '<h2>الأعلى تقييمًا</h2><div>'
      '${[for (var i = start; i < start + 100; i++) _card('show-$i', 'عنوان $i', movie: i == 210)].join()}'
      '</div></section>'
      '${next == null ? '' : '<a rel="next" href="$next">More</a>'}</main>';
}

String _edgePage(String revision, {bool excludeTail = false}) => '''
<main><nav data-catalog-results><h2>قد يعجبك أيضًا</h2><div>
  <h2>الأعلى تقييما</h2>
  ${_card('same', 'Posterless', poster: false)}
  ${_card('other', 'Other $revision')}
  ${_card('same', 'Replacement $revision')}
  ${_card('same', 'Later duplicate')}
  <section><h2>الأعلى تقييمًا</h2><div>${_card('hidden-rated', 'Hidden rated')}</div></section>
  <section><h2>  قد   يعجبك <span>أيضًا</span> </h2>${_card('hidden-similar', 'Hidden similar')}</section>
  <aside><div>${_card('hidden-aside', 'Hidden aside')}</div></aside>
  <nav><div>${_card('hidden-nav', 'Hidden nav')}</div></nav>
  <section><h3>الأعلى تقييمًا</h3>${_card('h3', 'H3 $revision')}</section>
  <section><header><h2>قد يعجبك أيضًا</h2></header>${_card('nested-h2', 'Nested $revision', movie: true)}</section>
  <section><h2>${excludeTail ? 'قد يعجبك أيضًا' : 'قد يعجبك أيضا'}</h2>${_card('tail', 'Tail $revision')}</section>
  <a href="https://foreign.invalid/anime/foreign"><h3>Foreign</h3></a>
  <a href="/watch/show/1"><h3>Watch</h3></a>
  <a href="/anime/no-title"><img></a>
</div></nav></main>''';

Map<String, Object?> _json(ProviderMediaPage page) => {
  'items': page.items.map((item) => item.toJson()).toList(),
  'nextOffset': page.nextOffset,
  'hasMore': page.hasMore,
};

Map<String, Object?> _expected(List<MultimediaItem> items, int next, bool more) => {
  'items': items.map((item) => item.toJson()).toList(),
  'nextOffset': next,
  'hasMore': more,
};

class _Fixture {
  _Fixture() {
    final wire = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = wire;
    provider = WitanimeProvider.withTransport(DioWitanimeTransport(dio: dio));
  }
  final requests = <String>[];
  String? bodyOverride;
  int responseStatus = 200;
  late final Dio dio;
  late final WitanimeProvider provider;

  ResponseBody _respond(RequestOptions request) {
    final uri = request.uri;
    final pathPage = uri.path.startsWith('/search/page/');
    final page = pathPage ? int.parse(uri.pathSegments.last) : int.parse(uri.queryParameters['page'] ?? '1');
    expect(uri.host, 'witanime.site');
    expect(uri.path, pathPage ? '/search/page/$page' : '/search');
    expect(request.method, 'GET');
    expect(request.headers['Accept'], startsWith('text/html'));
    expect(request.followRedirects, isFalse);
    expect(uri.queryParameters, {'q': _query, if (!pathPage && page > 1) 'page': '$page'});
    requests.add('${uri.path}|$page');
    return ResponseBody.fromString(bodyOverride ?? _largePage(page), responseStatus,
      headers: {Headers.contentTypeHeader: ['text/html; charset=utf-8']});
  }
}

void main() {
  test('nested catalogue prefix scans shared sibling grid once per page, not once per anchor', () async {
    final fixture = _Fixture();
    addTearDown(fixture.dio.close);
    final provider = fixture.provider;
    final page = await provider.searchPage(_query, _filters, offset: 200, limit: 30);
    final expected = _expected([
      for (var i = 200; i < 230; i++) _item('show-$i', 'عنوان $i', movie: i == 210),
    ], 230, true);
    expect(_json(page), expected);
    expect(fixture.requests, ['/search|1', '/search|2', '/search/page/3|3']);
    expect(provider.debugCatalogMaterializations, 30);
    final visits = provider.debugSecondaryCatalogChildVisits;
    expect(visits, _stock ? 30000 : 300);
    final digest = sha256.convert(utf8.encode(jsonEncode(_json(page))));
    debugPrintSynchronously('WITANIME_SECONDARY_SCAN_FIXTURE stock=$_stock child_predicate_visits=$visits catalogue_models=${provider.debugCatalogMaterializations} requests=${fixture.requests.length} json_sha=$digest');
  });

  test('exact heading and ancestor rules, duplicate replacement, and fresh retry remain unchanged', () async {
    final fixture = _Fixture()..bodyOverride = _edgePage('v1');
    addTearDown(fixture.dio.close);
    final provider = fixture.provider;
    List<MultimediaItem> expected(String revision, {bool excludeTail = false}) => [
      _item('same', 'Replacement $revision'),
      _item('other', 'Other $revision'),
      _item('h3', 'H3 $revision'),
      _item('nested-h2', 'Nested $revision', movie: true),
      if (!excludeTail) _item('tail', 'Tail $revision'),
    ];
    final first = await provider.searchPage(_query, _filters);
    expect(_json(first), _expected(expected('v1'), 5, false));
    final firstHash = sha256.convert(utf8.encode(jsonEncode(_json(first))));
    final visits = provider.debugSecondaryCatalogChildVisits;
    fixture.responseStatus = 429;
    await expectLater(provider.searchPage(_query, _filters), throwsA(isA<FormatException>().having((e) => e.message, 'message', 'Witanime rate limit reached')));
    expect(provider.debugSecondaryCatalogChildVisits, visits);
    fixture.responseStatus = 200;
    fixture.bodyOverride = _edgePage('v2', excludeTail: true);
    final second = await provider.searchPage(_query, _filters);
    expect(_json(second), _expected(expected('v2', excludeTail: true), 4, false));
    expect(_json(first), _expected(expected('v1'), 5, false));
    expect(fixture.requests, ['/search|1', '/search|1', '/search|1']);
    final secondHash = sha256.convert(utf8.encode(jsonEncode(_json(second))));
    debugPrintSynchronously('WITANIME_SECONDARY_SCAN_EDGE stock=$_stock first_sha=$firstHash retry_sha=$secondHash requests=${fixture.requests.length}');
  });
}
