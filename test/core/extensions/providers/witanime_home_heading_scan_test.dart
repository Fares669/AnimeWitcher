import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/extensions/providers/witanime_transport.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;

import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_WITANIME_HOME_HEADINGS_STOCK');
const _latest = 'أحدث الحلقات';
const _popular = 'الأكثر مشاهدة';
const _movies = 'أحدث الأفلام';
const _animeWatched = 'أكثر الأنميات مشاهدة';
const _moviesWatched = 'أكثر الأفلام مشاهدة';
const _season = 'أشهر أنميات الموسم';
const _shelves = [_latest, _popular, _movies, _animeWatched, _moviesWatched, _season];

String _card(String href, String name, String image, {bool poster = true}) => '<a href="$href"><h3>$name</h3>${poster ? '<img src="https://fixture.invalid/$image.webp">' : ''}<span><svg></svg>٨.٢</span></a>';
String _chosen(String title, String cards, {bool nested = false}) => nested
    ? '<section><header><h3 data-fixture-chosen="$title"> $title </h3></header><div>$cards</div></section>'
    : '<section><h2 data-fixture-chosen="$title"> $title </h2>$cards</section>';

String _home(String revision) => '''<main>
  <section aria-roledescription="carousel">${_card('/anime/hero', 'Hero $revision', 'hero')}</section>
  ${List<String>.generate(180, (i) => '<div><h3>Unrelated heading $i</h3><span>Noise</span></div>').join()}
  <section><h2>$_popular اليوم</h2>${_card('/anime/wrong-title', 'Wrong title', 'wrong')}</section>
  <section><h2>$_latest</h2></section>
  <section><h2>$_movies</h2><h2>Ambiguous section</h2>${_card('/movie/wrong-block', 'Wrong block', 'wrong')}</section>
  ${_chosen(_season, _card('/anime/season', 'Season $revision', 'season'), nested: true)}
  ${_chosen(_moviesWatched, _card('/movie/most-movies', 'Most movies $revision', 'most-movies'))}
  ${_chosen(_animeWatched, _card('/anime/most-anime', 'Most anime $revision', 'most-anime'))}
  ${_chosen(_movies, _card('/movie/new-film', 'New movie $revision', 'new-film'))}
  ${_chosen(_popular, _card('/anime/popular', 'Popular $revision', 'popular'))}
  ${_chosen(_latest,
    '${_card('/watch/show/7', 'Posterless duplicate', 'seven', poster: false)}'
    '${_card('/watch/show/8', 'Episode eight $revision', 'eight')}'
    '${_card('/watch/show/7', 'Episode seven $revision', 'seven')}'
    '${_card('/watch/movie/movie-new', 'Movie release $revision', 'movie-new')}'
    '${_card('https://foreign.invalid/anime/nope', 'Invalid external', 'bad')}')}
  <section><h2>$_latest</h2>${_card('/watch/ignored/99', 'Later duplicate shelf', 'bad')}</section>
</main>''';

const _malformed = '<main><h3>Noise</h3><section><h2>Different shelf</h2><a href="/anime/not-a-shelf"><h3>Unexpected</h3></a></section></main>';
String _schedule() => '<main><section><h2>Noise</h2></section><section><h2>السبت</h2></section>'
    '${_chosen('السبت', '${_card('/anime/sat-one', 'Saturday one', 'sat-one')}${_card('/anime/sat-two', 'Saturday two', 'sat-two')}', nested: true)}'
    '<section><h2>الأحد</h2>${_card('/anime/sunday', 'Sunday', 'sunday')}</section></main>';

MultimediaItem _work(String slug, String name, String image, {bool movie = false}) => MultimediaItem(
  title: name, url: 'https://witanime.site/${movie ? 'movie' : 'anime'}/$slug',
  posterUrl: 'https://fixture.invalid/$image.webp', provider: WitanimeProvider.id,
  contentType: movie ? MultimediaContentType.movie : MultimediaContentType.anime, score: 8.2,
);
MultimediaItem _watch(String slug, String name, String image, {String? ep, bool movie = false}) => MultimediaItem(
  title: name, url: 'https://witanime.site/${movie ? 'movie' : 'anime'}/$slug',
  posterUrl: 'https://fixture.invalid/$image.webp', provider: WitanimeProvider.id,
  contentType: movie ? MultimediaContentType.movie : MultimediaContentType.anime,
  episodeBadge: movie ? null : 'الحلقة $ep',
  syncData: {WitanimeProvider.watchUrlKey: movie ? 'https://witanime.site/watch/movie/$slug' : 'https://witanime.site/watch/$slug/$ep'},
);
Map<String, List<MultimediaItem>> _expected(String revision) => {
  'Trending': [_work('hero', 'Hero $revision', 'hero')],
  _latest: [_watch('show', 'Episode seven $revision', 'seven', ep: '7'), _watch('show', 'Episode eight $revision', 'eight', ep: '8'), _watch('movie-new', 'Movie release $revision', 'movie-new', movie: true)],
  _popular: [_work('popular', 'Popular $revision', 'popular')],
  _movies: [_work('new-film', 'New movie $revision', 'new-film', movie: true)],
  _animeWatched: [_work('most-anime', 'Most anime $revision', 'most-anime')],
  _moviesWatched: [_work('most-movies', 'Most movies $revision', 'most-movies', movie: true)],
  _season: [_work('season', 'Season $revision', 'season')],
};
Map<String, List<Map<String, dynamic>>> _json(Map<String, List<MultimediaItem>> home) => {
  for (final row in home.entries) row.key: row.value.map((item) => item.toJson()).toList(),
};
(int all, int stockReads) _headingExpectations(String body, Iterable<String> titles) {
  final main = html.parse(body).querySelector('main')!;
  final headings = main.querySelectorAll('h2, h3');
  var reads = 0;
  for (final title in titles) {
    final i = headings.indexWhere((heading) => heading.attributes['data-fixture-chosen'] == title);
    reads += i < 0 ? headings.length : i + 1;
  }
  return (headings.length, reads);
}

class _Fixture {
  _Fixture() {
    final wire = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = wire;
    provider = WitanimeProvider.withTransport(DioWitanimeTransport(dio: dio));
  }
  String body = _home('v1');
  int status = 200;
  final requests = <String>[];
  late final Dio dio;
  late final WitanimeProvider provider;
  ResponseBody _respond(RequestOptions request) {
    final uri = request.uri;
    expect(request.method, 'GET');
    expect(uri.host, 'witanime.site');
    expect(uri.query, isEmpty);
    expect(request.headers['Accept'], startsWith('text/html'));
    expect(request.followRedirects, isFalse);
    final path = uri.path.isEmpty ? '/' : uri.path;
    expect(['/', '/schedule'], contains(path));
    requests.add(path);
    return ResponseBody.fromString(path == '/schedule' ? _schedule() : body, path == '/schedule' ? 200 : status,
      headers: {Headers.contentTypeHeader: ['text/html; charset=utf-8']});
  }
}

void _checkHome(_Fixture fixture, Map<String, List<MultimediaItem>> actual, String revision, int queries, int reads) {
  final expected = _expected(revision);
  expect(actual.keys, expected.keys);
  expect(_json(actual), _json(expected));
  final (all, stockReads) = _headingExpectations(fixture.body, _shelves);
  expect(queries, _stock ? 6 : 1);
  expect(reads, _stock ? stockReads : all);
  expect(stockReads, greaterThan(all));
  final digest = sha256.convert(utf8.encode(jsonEncode(_json(actual))));
  debugPrintSynchronously('WITANIME_HOME_HEADINGS_FIXTURE stock=$_stock revision=$revision heading_queries=$queries heading_reads=$reads total_headings=$all stock_reads=$stockReads json_sha=$digest');
}

void main() {
  test('Witanime Home selects exact first usable shelf blocks with one heading scan', () async {
    final fixture = _Fixture();
    addTearDown(fixture.dio.close);
    final provider = fixture.provider;
    final beforeQueries = provider.debugShelfHeadingQueries;
    final beforeReads = provider.debugShelfHeadingReads;
    final first = await provider.getHome();
    _checkHome(fixture, first, 'v1', provider.debugShelfHeadingQueries - beforeQueries, provider.debugShelfHeadingReads - beforeReads);
    expect(fixture.requests, ['/']);
    final afterQueries = provider.debugShelfHeadingQueries;
    final afterReads = provider.debugShelfHeadingReads;
    fixture.body = _home('v2');
    final refreshed = await provider.getHome();
    _checkHome(fixture, refreshed, 'v2', provider.debugShelfHeadingQueries - afterQueries, provider.debugShelfHeadingReads - afterReads);
    expect(fixture.requests, ['/', '/']);
    expect(_json(first), _json(_expected('v1')));
  });

  test('weekly schedule retains first usable day heading, lazy early exit and page slicing', () async {
    final fixture = _Fixture();
    addTearDown(fixture.dio.close);
    final provider = fixture.provider;
    final (_, expectedReads) = _headingExpectations(_schedule(), ['السبت']);
    final first = await provider.getBroadcastSchedulePage('السبت', limit: 1);
    expect(first.items.map((item) => item.toJson()), [_work('sat-one', 'Saturday one', 'sat-one').toJson()]);
    expect(first.nextOffset, 1);
    expect(first.hasMore, isTrue);
    expect(provider.debugShelfHeadingQueries, 1);
    expect(provider.debugShelfHeadingReads, expectedReads);
    final second = await provider.getBroadcastSchedulePage('السبت', offset: first.nextOffset, limit: 1);
    expect(second.items.map((item) => item.toJson()), [_work('sat-two', 'Saturday two', 'sat-two').toJson()]);
    expect(second.nextOffset, 2);
    expect(second.hasMore, isFalse);
    expect(provider.debugShelfHeadingQueries, 2);
    expect(provider.debugShelfHeadingReads, expectedReads * 2);
    expect(fixture.requests, ['/schedule', '/schedule']);
  });

  test('missing or invalid Home remains an error, later source retry is fresh', () async {
    final fixture = _Fixture()..body = _malformed;
    addTearDown(fixture.dio.close);
    final provider = fixture.provider;
    await expectLater(provider.getHome(), throwsA(isA<FormatException>().having((e) => e.message, 'message', 'Witanime home sections missing')));
    final (all, stockReads) = _headingExpectations(_malformed, _shelves);
    expect(provider.debugShelfHeadingQueries, _stock ? 6 : 1);
    expect(provider.debugShelfHeadingReads, _stock ? stockReads : all);
    final queries = provider.debugShelfHeadingQueries;
    final reads = provider.debugShelfHeadingReads;
    fixture.body = '<html><body>no main</body></html>';
    await expectLater(provider.getHome(), throwsA(isA<FormatException>().having((e) => e.message, 'message', 'Witanime main content missing')));
    fixture.status = 429;
    await expectLater(provider.getHome(), throwsA(isA<FormatException>().having((e) => e.message, 'message', 'Witanime rate limit reached')));
    expect(provider.debugShelfHeadingQueries, queries);
    expect(provider.debugShelfHeadingReads, reads);
    fixture.status = 200;
    fixture.body = '<main><section aria-roledescription="carousel">${_card('/anime/hero', 'Hero only', 'hero')}</section></main>';
    final partial = await provider.getHome();
    expect(partial.keys, ['Trending']);
    expect(_json(partial), _json({'Trending': [_work('hero', 'Hero only', 'hero')]}));
    final beforeQueries = provider.debugShelfHeadingQueries;
    final beforeReads = provider.debugShelfHeadingReads;
    fixture.body = _home('retry');
    final recovered = await provider.getHome();
    _checkHome(fixture, recovered, 'retry', provider.debugShelfHeadingQueries - beforeQueries, provider.debugShelfHeadingReads - beforeReads);
    expect(fixture.requests, ['/', '/', '/', '/', '/']);
  });
}
