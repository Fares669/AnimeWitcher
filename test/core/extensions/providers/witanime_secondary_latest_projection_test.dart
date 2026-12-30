import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/extensions/providers/witanime_transport.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_WITANIME_SECONDARY_LATEST_STOCK');
const _latest = 'أحدث الحلقات';
const _count = 20;
const _otherShelves = <(String, String, bool)>[
  ('الأكثر مشاهدة', 'popular', false),
  ('أحدث الأفلام', 'films', true),
  ('أكثر الأنميات مشاهدة', 'anime-watched', false),
  ('أكثر الأفلام مشاهدة', 'movies-watched', true),
  ('أشهر أنميات الموسم', 'season', false),
];

String _card(String href, String title, String poster, {bool hasPoster = true}) => '''<a href="$href"><h3>$title</h3>${hasPoster ? '<img src="https://fixture.invalid/$poster.webp">' : ''}<span><svg></svg>٨.٢</span></a>''';

String _workCards(String slug, int revision, {bool movie = false}) => [
  for (var i = 0; i < _count; i++)
    _card('/${movie ? 'movie' : 'anime'}/$slug-$i', '$slug $i revision $revision', '$slug-$i'),
].join();

String _page(int revision, {bool latest = true}) => '''<main>
<section aria-roledescription="carousel">${_workCards('hero', revision)}</section>
${[for (final (title, slug, movie) in _otherShelves.reversed) '<section><h2>$title</h2>${_workCards(slug, revision, movie: movie)}</section>'].join()}
<section><h2>$_latest</h2><p>No cards in this first heading.</p></section>
${latest ? '''<section><header><h3>$_latest</h3></header><div>
${_card('/watch/show/1', 'Posterless old duplicate', 'unused', hasPoster: false)}
${_card('https://foreign.invalid/watch/foreign/1', 'Foreign', 'foreign')}
${[for (var i = 1; i < _count; i++) _card('/watch/show/$i', 'Episode $i revision $revision', 'ep-$i')].join()}
${_card('/watch/show/1', 'Ignore later healthy duplicate', 'ignored')}
${_card('/watch/movie/latest-movie', 'Movie revision $revision', 'latest-movie')}
</div></section>
<section><h2>$_latest</h2>${_card('/watch/ignored-late/1', 'Ignore later heading', 'ignored-late')}</section>''' : ''}
</main>''';

List<MultimediaItem> _expectedWorks(String slug, int revision, {bool movie = false}) => [
  for (var i = 0; i < _count; i++)
    MultimediaItem(
      title: '$slug $i revision $revision',
      url: 'https://witanime.site/${movie ? 'movie' : 'anime'}/$slug-$i',
      posterUrl: 'https://fixture.invalid/$slug-$i.webp',
      contentType: movie ? MultimediaContentType.movie : MultimediaContentType.anime,
      provider: WitanimeProvider.id,
      score: 8.2,
    ),
];

List<MultimediaItem> _expectedLatest(int revision) => [
  for (var i = 1; i < _count; i++)
    MultimediaItem(
      title: 'Episode $i revision $revision',
      url: 'https://witanime.site/anime/show',
      posterUrl: 'https://fixture.invalid/ep-$i.webp',
      contentType: MultimediaContentType.anime,
      provider: WitanimeProvider.id,
      episodeBadge: 'الحلقة $i',
      syncData: {WitanimeProvider.watchUrlKey: 'https://witanime.site/watch/show/$i'},
    ),
  MultimediaItem(
    title: 'Movie revision $revision',
    url: 'https://witanime.site/movie/latest-movie',
    posterUrl: 'https://fixture.invalid/latest-movie.webp',
    provider: WitanimeProvider.id,
    contentType: MultimediaContentType.movie,
    syncData: {WitanimeProvider.watchUrlKey: 'https://witanime.site/watch/movie/latest-movie'},
  ),
];

Map<String, List<MultimediaItem>> _expectedHome(int revision) => {
  'Trending': _expectedWorks('hero', revision),
  _latest: _expectedLatest(revision),
  for (final (title, slug, movie) in _otherShelves) title: _expectedWorks(slug, revision, movie: movie),
};

List<Map<String, dynamic>> _json(Iterable<MultimediaItem> rows) => rows.map((row) => row.toJson()).toList();
Map<String, List<Map<String, dynamic>>> _homeJson(Map<String, List<MultimediaItem>> home) => {
  for (final row in home.entries) row.key: _json(row.value),
};

class _Fixture {
  _Fixture() {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = WitanimeProvider.withTransport(DioWitanimeTransport(dio: dio));
  }
  String body = _page(0);
  int status = 200;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final WitanimeProvider provider;

  ResponseBody _respond(RequestOptions request) {
    expect(request.method, 'GET');
    expect(request.uri.host, 'witanime.site');
    expect(['', '/'], contains(request.uri.path));
    expect(request.uri.query, isEmpty);
    expect(request.headers['Accept'], startsWith('text/html'));
    expect(request.followRedirects, isFalse);
    expect(request.headers['Authorization'], isNull);
    return ResponseBody.fromString(body, status,
      headers: {Headers.contentTypeHeader: ['text/html; charset=utf-8']});
  }
}

class _VirtualHome extends WitanimeProvider {
  _VirtualHome() : super((uri, {cancelToken}) async => throw StateError('Virtual Home must not fetch source HTML'));
  int homeCalls = 0;
  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async {
    homeCalls++;
    // Base contract selects the first matching translated key, even empty.
    return {'Ignored': _expectedWorks('other', 0), 'Latest Episodes': const <MultimediaItem>[], _latest: _expectedLatest(0)};
  }
}

Matcher _error(String message) => isA<FormatException>().having((e) => e.message, 'message', message);

void main() {
  test('secondary latest materializes only the requested Witanime shelf from the same Home GET', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final latest = await f.provider.getLatestHomeEpisodes();
    expect(latest?.key, _latest);
    final actual = _json(latest!.value);
    expect(actual, _json(_expectedLatest(0)));
    expect(f.adapter.requests, hasLength(1));
    // Six unrelated shelves of 20 (including hero), plus 20 latest cards
    // and one posterless row actually constructed before replacement.
    final fullWork = _count * 7 + 1;
    final latestWork = _count + 1;
    final materialized = f.provider.debugShelfCardMaterializations;
    expect(materialized, _stock ? fullWork : latestWork);
    final full = await f.provider.getHome();
    expect(full.keys, _expectedHome(0).keys);
    final fullJson = _homeJson(full);
    expect(fullJson, _homeJson(_expectedHome(0)));
    expect(actual, fullJson[_latest]);
    expect(f.provider.debugShelfCardMaterializations - materialized, fullWork);
    expect(f.adapter.requests, hasLength(2));
    debugPrintSynchronously('WITANIME_SECONDARY_LATEST stock=$_stock cards=${latest.value.length} models=$materialized full_models=$fullWork latest_sha=${sha256.convert(utf8.encode(jsonEncode(actual)))} full_sha=${sha256.convert(utf8.encode(jsonEncode(fullJson)))}');
    f.body = _page(1);
    final refreshed = await f.provider.getLatestHomeEpisodes();
    expect(_json(refreshed!.value), _json(_expectedLatest(1)));
    expect(f.adapter.requests, hasLength(3));
    expect(f.provider.debugShelfCardMaterializations, 2 * materialized + fullWork);
    expect(actual, _json(_expectedLatest(0)));
  });

  test('missing latest validates the same already-fetched Home and retries failures', () async {
    final f = _Fixture()..body = _page(0, latest: false);
    addTearDown(f.dio.close);
    expect(await f.provider.getLatestHomeEpisodes(), isNull);
    expect(f.adapter.requests, hasLength(1));
    expect(f.provider.debugShelfCardMaterializations, _count * 6);
    f.body = '<main><section><h2>$_latest</h2><p>Empty</p></section></main>';
    await expectLater(f.provider.getLatestHomeEpisodes(), throwsA(_error('Witanime home sections missing')));
    f.body = '<html><body>no main</body></html>';
    await expectLater(f.provider.getLatestHomeEpisodes(), throwsA(_error('Witanime main content missing')));
    f.status = 429;
    await expectLater(f.provider.getLatestHomeEpisodes(), throwsA(_error('Witanime rate limit reached')));
    expect(f.adapter.requests, hasLength(4));
    expect(f.provider.debugShelfCardMaterializations, _count * 6);
    f.status = 200;
    f.body = _page(1);
    final latest = await f.provider.getLatestHomeEpisodes();
    expect(_json(latest!.value), _json(_expectedLatest(1)));
    expect(f.adapter.requests, hasLength(5));
  });

  test('secondary latest preserves virtual Home subclasses and translated empty first shelf', () async {
    final provider = _VirtualHome();
    final latest = await provider.getLatestHomeEpisodes();
    expect(latest?.key, 'Latest Episodes');
    expect(latest?.value, isEmpty);
    expect(provider.homeCalls, 1);
    expect(provider.debugShelfCardMaterializations, 0);
  });
}
