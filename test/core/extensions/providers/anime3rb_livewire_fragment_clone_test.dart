import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_provider.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_transport.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;

import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_LIVEWIRE_CLONE_STOCK');
const _count = 64;
const _update = '/livewire-fixture/update';
const _filters = ProviderSearchFilters();

String _simple(int i, String revision, {bool poster = true, String? title, String? href}) => '''
<a class="simple-title-card" href="${href ?? (i == 1 ? 'https://www.anime3rb.com/titles/simple-$i?x=1#anchor' : '/titles/simple-$i')}">
  <div class="poster">${poster ? '<img data-src="https://fixture.invalid/simple-$i.webp" src="https://fixture.invalid/placeholder.webp">' : ''}<div><span><i></i></span></div></div>
  <h4>${title ?? 'Simple $i $revision'}</h4><h5>${i == 0 ? 'Simple $i $revision' : 'English $i'}</h5>
  <div class="metadata"><span class="badge">٨.٢</span><span class="badge">١٢ حلقة</span><span class="badge">٢٠٢٥</span></div>
  <div class="decoration"><span><svg><g><path></path></g></svg></span><span></span></div>
</a>''';

String _regular(int i, String revision, {bool poster = true, String? title}) => '''
<div class="title-card">
  <a href="/titles/regular-$i">${poster ? '<img src="https://fixture.invalid/regular-$i.webp">' : ''}</a>
  <a class="details" href="/titles/regular-$i">
    <h2 class="title-name">${title ?? 'Regular $i $revision'}</h2>
    <div class="genres"><span>أكشن</span><span>مغامرة</span></div>
    <p><span class="badge">التقييم ٩.١</span><span class="badge">١٢ حلقة</span><span class="badge">خريف ٢٠٢٤</span></p>
    <p class="synopsis">Fixture story &amp; tale $i</p><div><span><i></i></span></div>
  </a>
</div>''';

MultimediaItem _simpleExpected(int i, String revision) => MultimediaItem(
  title: 'Simple $i $revision', url: 'https://anime3rb.com/titles/simple-$i',
  posterUrl: 'https://fixture.invalid/simple-$i.webp', provider: Anime3rbProvider.id,
  contentType: MultimediaContentType.anime, year: 2025, score: 8.2, episodeBadge: '12 حلقة',
  syncData: i == 0 ? null : {'awEnglishTitle': 'English $i'},
);
MultimediaItem _regularExpected(int i, String revision) => MultimediaItem(
  title: 'Regular $i $revision', url: 'https://anime3rb.com/titles/regular-$i',
  posterUrl: 'https://fixture.invalid/regular-$i.webp', description: 'Fixture story & tale $i',
  provider: Anime3rbProvider.id, contentType: MultimediaContentType.anime,
  year: 2024, score: 9.1, episodeBadge: '12 حلقة', tags: ['أكشن', 'مغامرة'],
);
List<Map<String, dynamic>> _json(Iterable<MultimediaItem> items) => items.map((item) => item.toJson()).toList();

class _Fixture {
  _Fixture(this.mode) {
    final wire = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = wire;
    provider = Anime3rbProvider.withTransport(DioAnime3rbTransport(dio: dio));
  }
  final String mode;
  String revision = 'v1';
  bool expireNext = false;
  bool emptyNext = false;
  bool malformedNext = false;
  bool limitNext = false;
  int boots = 0, posts = 0;
  String expectedSnapshot = '';
  final routes = <String>[];
  final queries = <String>[];
  late final Dio dio;
  late final Anime3rbProvider provider;

  String get fragment {
    final regularOnly = mode == 'regular';
    final rows = <String>[
      if (regularOnly) _regular(0, revision, poster: false, title: 'Old regular')
      else _simple(0, revision, poster: false, title: 'Old simple'),
      '<!-- between roots --> visible non-card text',
      _simple(999, revision, href: 'https://foreign.invalid/titles/foreign'),
      if (mode == 'mixed') _regular(999, revision),
      '<section class="search-results">',
      for (var i = 0; i < _count; i++) regularOnly ? _regular(i, revision) : _simple(i, revision),
      '</section>',
    ];
    return ' leading text <!-- head -->${rows.join()}<!-- tail --> trailing text ';
  }
  List<MultimediaItem> get expected => [for (var i = 0; i < _count; i++) mode == 'regular' ? _regularExpected(i, revision) : _simpleExpected(i, revision)];
  int get originalElementCount => html.parseFragment(fragment).children.fold<int>(0, (sum, root) => sum + 1 + root.querySelectorAll('*').length);

  ResponseBody _wire(String body, {int status = 200, String content = 'text/html; charset=utf-8'}) => ResponseBody.fromString(body, status, headers: {Headers.contentTypeHeader: [content]});
  ResponseBody _respond(RequestOptions request) {
    final uri = request.uri;
    expect(uri.host, 'anime3rb.com');
    final path = uri.path.isEmpty ? '/' : uri.path;
    routes.add('${request.method} $path');
    if (request.method == 'GET' && path == '/') {
      expect(uri.query, isEmpty);
      boots++;
      expectedSnapshot = jsonEncode({'data': {'boot': boots}});
      return _wire('<html><body><script data-csrf="fixture-csrf-$boots" data-update-uri="$_update"></script><div wire:name="search" wire:snapshot=\'$expectedSnapshot\'></div></body></html>');
    }
    if (request.method == 'GET' && path == '/search') {
      expect(uri.queryParameters, {'q': queries.last, 'sort_by': 'relevance'});
      return _wire('<html><body><div class="titles-list">${_regular(42, revision)}</div></body></html>');
    }
    expect(request.method, 'POST');
    expect(path, _update);
    expect(uri.query, isEmpty);
    expect(request.headers['X-Livewire'], '1');
    expect(request.headers['X-CSRF-TOKEN'], 'fixture-csrf-$boots');
    expect(request.headers['Origin'], 'https://anime3rb.com');
    expect(request.headers['Referer'], 'https://anime3rb.com/');
    final payload = jsonDecode(request.data as String) as Map<String, dynamic>;
    expect(payload['_token'], 'fixture-csrf-$boots');
    final component = (payload['components'] as List<dynamic>).single as Map<String, dynamic>;
    expect(component['snapshot'], expectedSnapshot);
    expect(component['calls'], isEmpty);
    final updates = component['updates'] as Map<String, dynamic>;
    expect(updates['ready'], isTrue);
    queries.add(updates['query'] as String);
    posts++;
    if (expireNext) {
      expireNext = false;
      return _wire('{"error":"fixture expired"}', status: 419, content: 'application/json');
    }
    if (limitNext) {
      limitNext = false;
      return _wire('{"error":"fixture rate limit"}', status: 429, content: 'application/json');
    }
    if (malformedNext) {
      malformedNext = false;
      return _wire('{broken JSON', content: 'application/json');
    }
    final content = emptyNext ? '' : fragment;
    emptyNext = false;
    expectedSnapshot = jsonEncode({'data': {'query': queries.last, 'post': posts}});
    return _wire(jsonEncode({'components': [{'snapshot': expectedSnapshot, 'effects': {'html': content}}]}), content: 'application/json');
  }
}

void _check(_Fixture fixture, ProviderMediaPage page, int clones, String label) {
  expect(_json(page.items), _json(fixture.expected));
  expect(page.nextOffset, _count);
  expect(page.hasMore, isFalse);
  expect(clones, _stock ? fixture.originalElementCount : 0);
  final digest = sha256.convert(utf8.encode(jsonEncode(_json(page.items))));
  debugPrintSynchronously('LIVEWIRE_CLONE_FIXTURE stock=$_stock mode=$label source_elements=${fixture.originalElementCount} cloned_elements=$clones json_sha=$digest');
}

void main() {
  for (final mode in ['simple', 'regular', 'mixed']) {
    test('Livewire search transfers one parsed fragment without changing $mode output', () async {
      final fixture = _Fixture(mode);
      addTearDown(fixture.dio.close);
      final before = fixture.provider.debugLivewireClonedElements;
      final first = await fixture.provider.searchPage('Fixture $mode first', _filters, limit: 100);
      _check(fixture, first, fixture.provider.debugLivewireClonedElements - before, '$mode-first');
      expect(fixture.routes, ['GET /', 'POST $_update']);
      fixture.revision = 'v2';
      final prior = fixture.provider.debugLivewireClonedElements;
      final second = await fixture.provider.searchPage('Fixture $mode next', _filters, limit: 100);
      _check(fixture, second, fixture.provider.debugLivewireClonedElements - prior, '$mode-next');
      expect(fixture.routes, ['GET /', 'POST $_update', 'POST $_update']);
      expect(fixture.queries, ['Fixture $mode first', 'Fixture $mode next']);
      expect(fixture.boots, 1);
    });
  }

  test('expired Livewire snapshot retries once; empty, malformed and rate-limit retain original routes', () async {
    final fixture = _Fixture('simple')..expireNext = true;
    addTearDown(fixture.dio.close);
    final before = fixture.provider.debugLivewireClonedElements;
    final recovered = await fixture.provider.searchPage('Fixture expired', _filters, limit: 100);
    _check(fixture, recovered, fixture.provider.debugLivewireClonedElements - before, '419-retry');
    expect(fixture.routes, ['GET /', 'POST $_update', 'GET /', 'POST $_update']);
    expect(fixture.queries, ['Fixture expired', 'Fixture expired']);
    final afterRecovered = fixture.provider.debugLivewireClonedElements;
    fixture.emptyNext = true;
    final empty = await fixture.provider.searchPage('Fixture empty', _filters);
    expect(empty.items, isEmpty);
    expect(empty.nextOffset, 0);
    expect(empty.hasMore, isFalse);
    expect(fixture.routes.last, 'POST $_update');
    expect(fixture.routes, hasLength(5));
    fixture.malformedNext = true;
    final fallback = await fixture.provider.searchPage('Fixture malformed', _filters);
    expect(_json(fallback.items), _json([_regularExpected(42, fixture.revision)]));
    expect(fixture.routes.skip(5), ['POST $_update', 'GET /search']);
    fixture.limitNext = true;
    await expectLater(fixture.provider.searchPage('Fixture rate limit', _filters), throwsA(isA<Anime3rbRateLimitException>()));
    expect(fixture.routes.skip(7), ['POST $_update']);
    expect(fixture.provider.debugLivewireClonedElements, afterRecovered);
  });
}
