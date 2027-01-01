import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_provider.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_transport.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_ANIME3RB_HEADING_PAIR_STOCK');
const _count = 600;
const _origin = 'https://anime3rb.com';
const _latest = 'أحدث الحلقات';
const _pinned = 'الأنميات المثبتة';
const _recent = 'آخر الأنميات المضافة';
const _top = 'الأعلى تقييماً';
const _movies = 'أفلام الأنمي';
const _related = 'أعمال ذات صلة';
const _similar = 'أنميات مشابهة مقترحة';
const _detailUrl = '$_origin/titles/work';

// Temporary paired jobs use actual source instrumentation. Uninstrumented
// normal regression needs no production counter.
({int queries, int reads, int probes})? _counts(Anime3rbProvider provider) =>
    null;

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

String _art(String image) => 'https://fixture.invalid/$image.jpg';
String _watch(String slug, String n) => '$_origin/episode/$slug/$n';
String _workUrl(String slug) => '$_origin/titles/$slug';

String _video(
  String slug,
  String n,
  String title,
  String image, {
  bool poster = true,
  bool heading = true,
}) => '''
<a class="video-card" href="/episode/$slug/$n">
  ${poster ? '<img src="${_art(image)}" alt="$title">' : ''}
  ${heading ? '<h3 class="title-name">$title</h3>' : ''}
  <p class="number">الحلقة $n</p>
</a>
''';

String _card(String slug, String title) => '''
<div class="title-card"><a href="/titles/$slug"><img src="${_art(slug)}" alt="$title"></a>
<h2 class="title-name">$title</h2><div class="genres"><span>دراما</span></div>
<p class="synopsis">Card story $title</p></div>
''';

String _clone(String contents) =>
    '<div class="glide__slide--clone">$contents</div>';

String _orphan(String label) => '<section><h2>$label</h2></section>';
String _section(String label, String contents) =>
    '<section><div><h2>Extra $label text</h2></div><div>$contents</div></section>';

String _latestVideos() => '<div id="videos">${[
  for (var i = 1; i <= _count; i++)
    _video('latest', '$i', 'Latest $i', 'latest-$i'),
].join()}</div>';

String _homePage(String mode) {
  if (mode == 'combined') {
    const label = '$_pinned $_recent';
    final cards = _video('combined', '2', 'Combined video', 'combined-video') +
        _card('combined-title', 'Combined title');
    return '<html><body>${_orphan(label)}${_section(label, cards)}'
        '${_section(_pinned, _video('later', '9', 'Decoy', 'decoy'))}'
        '</body></html>';
  }
  if (mode == 'empty-first') {
    // Eligibility is about the presence of a card class, not whether the
    // card parser will accept a row. Never search a later matching heading.
    return '<html><body>'
        '${_section(_pinned, _clone(_video('clone-only', '1', 'Clone only', 'clone-only')))}'
        '${_section(_recent, '<div class="title-card"><h2>Malformed</h2></div>')}'
        '${_section(_pinned, _video('later', '2', 'Later pinned', 'later'))}'
        '${_section(_recent, _card('later-title', 'Later title'))}'
        '</body></html>';
  }
  if (mode == 'missing') {
    // Orphan is a direct child of body, with no eligible ancestor before
    // body. Other unrelated cards do not make it an eligible section.
    return '<html><body>${_orphan(_pinned)}${_latestVideos()}</body></html>';
  }
  final pinnedCards =
      _video('pinned', '1', 'Pinned old', 'unused', poster: false) +
      _video('pinned', '1', 'Pinned correct', 'pinned', heading: false) +
      _clone(_video('clone-video', '3', 'Clone video', 'clone-video'));
  final recentCards = _card('recent', 'Recent correct') +
      _clone(_card('clone-title', 'Clone title'));
  return '<html><body>'
      '${_orphan(_pinned)}${_orphan(_recent)}'
      '${_latestVideos()}'
      '${_section(_pinned, pinnedCards)}'
      '${_section(_recent, recentCards)}'
      '${_section(_pinned, _video('late-pinned', '4', 'Later pinned', 'late-pinned'))}'
      '${_section(_recent, _card('late-title', 'Later title'))}'
      '</body></html>';
}

String _episodeLabel(int i) =>
    'الحلقة $i${i == _count ? ' والأخيرة' : ''}';

String _detailPage(int revision) => '''
<html><head>
<script type="application/ld+json">{"@type":"TVSeries","name":"JSON title",
  "datePublished":"2024-04-01","aggregateRating":{"ratingValue":"7.25"},
  "contentRating":"TV-14","duration":"PT22M"}</script>
<meta property="og:image" content="${_art('cover')}">
</head><body>
<h1><span dir="ltr">Fixture revision $revision</span><span class="font-light">( مسلسل )</span></h1>
<div x-data="{summary: false}"><div x-show="! summary"><p>A &amp; B</p><p>Second paragraph.</p></div></div>
<a href="/genre/drama">دراما</a><a href="https://myanimelist.net/anime/34567">MAL</a>
<a href="https://anidb.net/anime/12345">AniDB</a>
<a href="https://anime3rb.com/c/studio/fixture">Fixture Studio</a>
<table><tr><td>الحالة:</td><td>مكتمل</td></tr></table>
<iframe data-src="https://www.youtube.com/embed/fixture"></iframe>
${_orphan(_related)}${_orphan(_similar)}
<div class="video-list">
${[
  for (var i = 1; i <= _count; i++)
    '<a href="/episode/work/$i"><div class="video-card">'
        '<img src="${_art('episode-$i')}"><h3>Heading $i</h3>'
        '<div class="video-data"><span>${_episodeLabel(i)}</span>'
        '<p>Episode $i</p></div></div></a>',
].join()}
<a href="/episode/work/1?ref=duplicate"><span>Duplicate</span></a>
<a href="https://outside.invalid/episode/work/601">Foreign</a>
</div>
${_section(_related,
  _card('related', 'Related correct') + _clone(_card('related-clone', 'Related clone')))}
${_section(_similar,
  _card('similar', 'Similar correct') + _clone(_card('similar-clone', 'Similar clone')))}
${_section(_related, _card('later-related', 'Later related'))}
${_section(_similar, _card('later-similar', 'Later similar'))}
</body></html>
''';

MultimediaItem _expectedVideo(
  String slug,
  String n,
  String title,
  String image,
) => MultimediaItem(
  title: title,
  url: _workUrl(slug),
  posterUrl: _art(image),
  provider: Anime3rbProvider.id,
  contentType: MultimediaContentType.anime,
  syncData: {Anime3rbProvider.watchUrlKey: _watch(slug, n)},
  episodeBadge: 'الحلقة $n',
);

MultimediaItem _expectedCard(String slug, String title) => MultimediaItem(
  title: title,
  url: _workUrl(slug),
  posterUrl: _art(slug),
  provider: Anime3rbProvider.id,
  contentType: MultimediaContentType.anime,
  tags: const ['دراما'],
  description: 'Card story $title',
);

List<Map<String, dynamic>> _cardsJson(Iterable<MultimediaItem> items) =>
    items.map((item) => item.toJson()).toList();

Map<String, Object> _homeJson(Map<String, List<MultimediaItem>> home) => {
  for (final entry in home.entries) entry.key: _cardsJson(entry.value),
};

class _Fixture {
  _Fixture(this.mode) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = Anime3rbProvider.withTransport(DioAnime3rbTransport(dio: dio));
  }
  final String mode;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final Anime3rbProvider provider;
  int revision = 0;
  bool rejectDetail = false;

  String get requestDigest {
    final rows = [
      for (final request in adapter.requests)
        {
          'method': request.method,
          'url': request.uri.toString(),
          'accept': request.headers['Accept'],
          'cookie': request.headers['Cookie'],
          'authorization': request.headers['Authorization'],
        },
    ]..sort((a, b) => (a['url'] as String).compareTo(b['url'] as String));
    return _digest(rows);
  }

  ResponseBody _respond(RequestOptions request) {
    expect(request.method, 'GET');
    expect(request.uri.host, 'anime3rb.com');
    expect(request.headers['Accept'], startsWith('text/html'));
    expect(request.headers['Authorization'], isNull);
    expect(request.headers['Cookie'], isNull);
    final uri = request.uri;
    var status = 200;
    late final String body;
    switch (uri.path.isEmpty ? '/' : uri.path) {
      case '/':
        expect(mode, isNot('details'));
        expect(uri.query, isEmpty);
        body = _homePage(mode);
      case '/titles/list':
        expect(uri.queryParameters, {'sort_by': 'rate', 'sort_dir': 'desc'});
        status = mode == 'missing' ? 429 : 200;
        body = '<html><body><div class="titles-list">${_card('rank', 'Top rated')}</div></body></html>';
      case '/titles/list/movie':
        expect(uri.query, isEmpty);
        status = mode == 'missing' ? 429 : 200;
        body = '<html><body><div class="titles-list">${_card('movie', 'Movie')}</div></body></html>';
      case '/titles/work':
        expect(mode, 'details');
        expect(uri.query, isEmpty);
        status = rejectDetail ? 429 : 200;
        rejectDetail = false;
        body = _detailPage(revision);
      default:
        throw StateError('Unexpected path ${uri.path}');
    }
    return ResponseBody.fromString(status == 200 ? body : 'Rate limited', status,
      headers: {Headers.contentTypeHeader: ['text/html; charset=utf-8']},
    );
  }
}

void _work(
  _Fixture fixture,
  ({int queries, int reads, int probes})? before, {
  required String phase,
  required int stockReads,
  required int candidateReads,
  required int stockProbes,
  required int candidateProbes,
}) {
  final after = _counts(fixture.provider);
  if (before == null || after == null) return;
  final queries = after.queries - before.queries;
  final reads = after.reads - before.reads;
  final probes = after.probes - before.probes;
  expect(queries, _stock ? 2 : 1, reason: phase);
  expect(reads, _stock ? stockReads : candidateReads, reason: phase);
  expect(probes, _stock ? stockProbes : candidateProbes, reason: phase);
  debugPrintSynchronously(
    'ANIME3RB_HEADING_PAIR_COUNT stock=$_stock phase=$phase '
    'queries=$queries text_reads=$reads ancestor_probes=$probes',
  );
}

void _expectLatest(List<MultimediaItem> items) {
  expect(_cardsJson(items), _cardsJson([
    for (var i = 1; i <= _count; i++)
      _expectedVideo('latest', '$i', 'Latest $i', 'latest-$i'),
  ]));
}

void _expectDetail(MultimediaItem item, int revision) {
  expect(item.title, 'Fixture revision $revision');
  expect(item.url, _detailUrl);
  expect(item.posterUrl, _art('cover'));
  expect(item.provider, Anime3rbProvider.id);
  expect(item.contentType, MultimediaContentType.anime);
  expect(item.catalogType, 'مسلسل');
  expect(item.description, 'A & B\n\nSecond paragraph.');
  expect(item.year, 2024);
  expect(item.status, ShowStatus.completed);
  expect(item.duration, 22);
  expect(item.score, 7.25);
  expect(item.contentRating, 'TV-14');
  expect(item.tags, ['دراما']);
  expect(item.syncData?['malId'], '34567');
  expect(item.syncData?['anidbId'], '12345');
  expect(item.syncData?['awStudio'], 'Fixture Studio');
  expect(item.syncData?['awDuration'], '22');
  expect(item.trailers?.single.url, 'https://www.youtube.com/embed/fixture');
  expect(_cardsJson(item.related!), _cardsJson([_expectedCard('related', 'Related correct')]));
  expect(_cardsJson(item.recommendations!), _cardsJson([_expectedCard('similar', 'Similar correct')]));
  expect(item.episodes!.map((e) => e.toJson()).toList(), [
    for (var i = 1; i <= _count; i++)
      Episode(
        name: 'Episode $i',
        url: _watch('work', '$i'),
        episode: i,
        serverNumber: '$i',
        serverName: _episodeLabel(i),
        posterUrl: _art('episode-$i'),
        isFinal: i == _count,
      ).toJson(),
  ]);
}

void main() {
  test('full Home independently finds both sections after 600 latest headings', () async {
    final f = _Fixture('home');
    addTearDown(f.dio.close);
    final before = _counts(f.provider);
    final home = await f.provider.getHome();
    expect(home.keys.toList(), [_latest, _pinned, _recent, _top, _movies]);
    _expectLatest(home[_latest]!);
    expect(_cardsJson(home[_pinned]!), _cardsJson([
      _expectedVideo('pinned', '1', 'Pinned correct', 'pinned'),
    ]));
    expect(_cardsJson(home[_recent]!), _cardsJson([_expectedCard('recent', 'Recent correct')]));
    expect(_cardsJson(home[_top]!), _cardsJson([_expectedCard('rank', 'Top rated')]));
    expect(_cardsJson(home[_movies]!), _cardsJson([_expectedCard('movie', 'Movie')]));
    expect((home as ProviderHomeFeed).failedRows, isEmpty);
    expect(f.adapter.requests, hasLength(3));
    _work(f, before, phase: 'home',
      stockReads: 1209, candidateReads: 606, stockProbes: 6, candidateProbes: 6,
    );
    debugPrintSynchronously(
      'ANIME3RB_HEADING_PAIR_HOME stock=$_stock requests=3 '
      'json_sha=${_digest(_homeJson(home))} request_sha=${f.requestDigest}',
    );
  });

  test('details independently find related/similar after 600 episodes, preserving cache and retry', () async {
    final f = _Fixture('details');
    addTearDown(f.dio.close);
    var before = _counts(f.provider);
    final item = await f.provider.getDetails('$_origin/episode/work/12');
    _expectDetail(item, 0);
    _work(f, before, phase: 'details',
      stockReads: 1209, candidateReads: 606, stockProbes: 6, candidateProbes: 6,
    );
    expect(f.adapter.requests, hasLength(1));
    expect(await f.provider.getDetails(_detailUrl), same(item));
    expect(f.adapter.requests, hasLength(1));
    _work(f, before, phase: 'details_warm',
      stockReads: 1209, candidateReads: 606, stockProbes: 6, candidateProbes: 6,
    );

    f.provider.invalidateDetailCaches(_detailUrl);
    before = _counts(f.provider);
    f.rejectDetail = true;
    await expectLater(
      f.provider.getDetails(_detailUrl),
      throwsA(isA<Anime3rbRateLimitException>()),
    );
    expect(_counts(f.provider), before);
    expect(f.adapter.requests, hasLength(2));
    f.revision = 1;
    final fresh = await f.provider.getDetails(_detailUrl);
    _expectDetail(fresh, 1);
    expect(identical(fresh, item), isFalse);
    expect(f.adapter.requests, hasLength(3));
    _work(f, before, phase: 'details_retry',
      stockReads: 1209, candidateReads: 606, stockProbes: 6, candidateProbes: 6,
    );
    debugPrintSynchronously(
      'ANIME3RB_HEADING_PAIR_DETAILS stock=$_stock requests=3 '
      'json_sha=${_digest([item.toJson(), fresh.toJson()])} request_sha=${f.requestDigest}',
    );
  });

  test('one heading can qualify for both labels after an orphan; absent latest fallback stays exact', () async {
    final f = _Fixture('combined');
    addTearDown(f.dio.close);
    var before = _counts(f.provider);
    final home = await f.provider.getHome();
    expect(home.keys.toList(), [_pinned, _recent, _top, _movies]);
    expect(_cardsJson(home[_pinned]!), _cardsJson([
      _expectedVideo('combined', '2', 'Combined video', 'combined-video'),
    ]));
    expect(_cardsJson(home[_recent]!), _cardsJson([_expectedCard('combined-title', 'Combined title')]));
    expect(_cardsJson(home[_top]!), _cardsJson([_expectedCard('rank', 'Top rated')]));
    expect(_cardsJson(home[_movies]!), _cardsJson([_expectedCard('movie', 'Movie')]));
    expect(f.adapter.requests, hasLength(3));
    _work(f, before, phase: 'both',
      stockReads: 4, candidateReads: 2, stockProbes: 6, candidateProbes: 3,
    );
    before = _counts(f.provider);
    // Existing latest fallback reuses the already fetched home doc in one
    // complete load, and remains null when the latest rail is absent.
    expect(await f.provider.getLatestHomeEpisodes(), isNull);
    expect(f.adapter.requests, hasLength(6));
    _work(f, before, phase: 'latest_fallback',
      stockReads: 4, candidateReads: 2, stockProbes: 6, candidateProbes: 3,
    );
    debugPrintSynchronously(
      'ANIME3RB_HEADING_PAIR_COMBINED stock=$_stock requests=6 '
      'json_sha=${_digest([_homeJson(home), null])} request_sha=${f.requestDigest}',
    );
  });

  test('orphan and missing heading do not select body or change side-request failures', () async {
    final f = _Fixture('missing');
    addTearDown(f.dio.close);
    final before = _counts(f.provider);
    final home = await f.provider.getHome();
    expect(home.keys.toList(), [_latest]);
    _expectLatest(home[_latest]!);
    final feed = home as ProviderHomeFeed;
    expect(feed.failedRows, {_top, _movies});
    expect(f.adapter.requests, hasLength(3));
    _work(f, before, phase: 'missing',
      stockReads: 1202, candidateReads: 601, stockProbes: 1, candidateProbes: 1,
    );
    debugPrintSynchronously(
      'ANIME3RB_HEADING_PAIR_MISSING stock=$_stock requests=3 '
      'json_sha=${_digest([_homeJson(home), feed.failedRows.toList()])} request_sha=${f.requestDigest}',
    );
  });

  test('first eligible heading remains selected even when every card is unusable', () async {
    final f = _Fixture('empty-first');
    addTearDown(f.dio.close);
    final before = _counts(f.provider);
    final home = await f.provider.getHome();
    expect(home.keys.toList(), [_top, _movies]);
    expect(_cardsJson(home[_top]!), _cardsJson([_expectedCard('rank', 'Top rated')]));
    expect(_cardsJson(home[_movies]!), _cardsJson([_expectedCard('movie', 'Movie')]));
    expect((home as ProviderHomeFeed).failedRows, isEmpty);
    expect(f.adapter.requests, hasLength(3));
    _work(f, before, phase: 'empty_first',
      stockReads: 4, candidateReads: 3, stockProbes: 4, candidateProbes: 4,
    );
    debugPrintSynchronously(
      'ANIME3RB_HEADING_PAIR_EMPTY_FIRST stock=$_stock requests=3 '
      'json_sha=${_digest(_homeJson(home))} request_sha=${f.requestDigest}',
    );
  });
}
