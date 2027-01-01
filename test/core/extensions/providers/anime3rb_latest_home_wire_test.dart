import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_provider.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_transport.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'firestore_wire_fixture.dart';

const _latestKey = 'أحدث الحلقات';
const _pinnedKey = 'الأنميات المثبتة';
const _recentKey = 'آخر الأنميات المضافة';
const _topKey = 'الأعلى تقييماً';
const _moviesKey = 'أفلام الأنمي';

String _episode(String href, String title, String episode, {bool image = true}) => '''
<a class="video-card" href="$href">
  ${image ? '<img src="https://fixture.invalid/$episode.jpg" alt="$title">' : ''}
  <h3 class="title-name">$title</h3><p class="number">الحلقة $episode</p>
</a>''';

String _card(String slug, String title) => '''
<div class="title-card" data-title="$slug">
  <a href="https://anime3rb.com/titles/$slug"><img src="https://fixture.invalid/$slug.jpg" alt="$title"></a>
  <a class="details" href="https://anime3rb.com/titles/$slug"><h2 class="title-name">$title</h2><div class="genres"><span>أكشن</span></div><p><span class="badge">التقييم 9.1</span><span class="badge">خريف 1999</span></p><p class="synopsis">Fixture catalogue story.</p></a>
</div>''';

class _LegacyProvider extends Anime3rbProvider {
  // Subclasses retain the original virtual full-Home selection.
  _LegacyProvider(Anime3rbTransport transport) : super(
    (uri, {headers = const {}, cancelToken}) => transport.fetchHtml(uri, headers: headers, cancelToken: cancelToken),
    transport: transport,
  );
}

class _Fixture {
  _Fixture({this.latest = true, this.pinned = true, this.recent = true, this.sideCards = true, this.sideStatus = 200, this.homeStatus = 200, this.holdHome = false}) {
    final adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    transport = DioAnime3rbTransport(dio: dio);
    provider = Anime3rbProvider.withTransport(transport);
  }
  bool latest, pinned, recent, sideCards;
  int sideStatus, homeStatus;
  final bool holdHome;
  String revision = 'v1';
  final allStarted = Completer<void>();
  final releaseHome = Completer<void>();
  final paths = <String>[];
  int bytes = 0;
  late final Dio dio;
  late final Anime3rbTransport transport;
  late final Anime3rbProvider provider;

  Future<ResponseBody> _respond(RequestOptions request) async {
    expect(request.method, 'GET');
    expect(request.uri.host, 'anime3rb.com');
    expect(request.headers['Accept'], startsWith('text/html'));
    final uri = request.uri;
    final path = uri.path.isEmpty ? '/' : uri.path;
    paths.add(path);
    if (paths.length == 3 && !allStarted.isCompleted) allStarted.complete();
    String body;
    int status;
    switch (path) {
      case '/':
        expect(uri.query, isEmpty);
        if (holdHome) await releaseHome.future;
        status = homeStatus;
        body = '''<html><body>
          ${latest ? '''<section><h3>$_latestKey</h3><div id="videos">
            ${_episode('/episode/show/12', 'Old without poster', '12', image: false)}
            ${_episode('/episode/show/13', 'Second $revision', '13')}
            ${_episode('/episode/show/12', 'First $revision', '12')}
            ${_episode('https://unrelated.invalid/episode/show/99', 'Foreign', '99')}
          </div></section>''' : ''}
          ${pinned ? '<section><h2>$_pinnedKey</h2>${_episode('/episode/pinned/1', 'Pinned', '1')}</section>' : ''}
          ${recent ? '<section><h3>$_recentKey</h3>${_card('recent', 'Recently added')}</section>' : ''}
        </body></html>''';
      case '/titles/list':
        expect(uri.queryParameters, {'sort_by': 'rate', 'sort_dir': 'desc'});
        status = sideStatus;
        body = '<html><body><div class="titles-list">${sideCards ? List<String>.generate(20, (i) => _card('rank-$i', 'Rank $i')).join() : ''}</div></body></html>';
      case '/titles/list/movie':
        expect(uri.query, isEmpty);
        status = sideStatus;
        body = '<html><body><div class="titles-list">${sideCards ? List<String>.generate(20, (i) => _card('movie-$i', 'Movie $i')).join() : ''}</div></body></html>';
      default:
        throw StateError('Unexpected fixture path $path');
    }
    if (status != 200) body = '<html><body>Fixture HTTP $status</body></html>';
    bytes += utf8.encode(body).length;
    return ResponseBody.fromString(body, status, headers: {Headers.contentTypeHeader: ['text/html; charset=utf-8']});
  }
}

class _CustomHome extends Anime3rbProvider {
  _CustomHome() : super((uri, {headers = const {}, cancelToken}) async => throw StateError('custom getHome must supply the rail'));
  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => {
    'New episodes custom': [MultimediaItem(title: 'Custom', url: 'https://fixture.invalid/custom', posterUrl: '')],
  };
}

Iterable<Map<String, dynamic>> _json(Iterable<MultimediaItem> items) => items.map((item) => item.toJson());

void main() {
  test('secondary Anime3rb latest shelf needs one raw Home request instead of three', () async {
    final full = _Fixture();
    final selected = _Fixture(sideStatus: 503);
    addTearDown(full.dio.close);
    addTearDown(selected.dio.close);
    final baseline = await _LegacyProvider(full.transport).getLatestHomeEpisodes();
    final latest = await selected.provider.getLatestHomeEpisodes();
    expect(baseline?.key, _latestKey);
    expect(latest?.key, baseline?.key);
    expect(_json(latest!.value), _json(baseline!.value));
    expect(latest.value.map((item) => item.title), ['First v1', 'Second v1']);
    expect(latest.value.map((item) => item.url), everyElement('https://anime3rb.com/titles/show'));
    expect(latest.value.map((item) => item.syncData?[Anime3rbProvider.watchUrlKey]), ['https://anime3rb.com/episode/show/12', 'https://anime3rb.com/episode/show/13']);
    expect(latest.value.map((item) => item.episodeBadge), ['الحلقة 12', 'الحلقة 13']);
    expect(latest.value.first.posterUrl, 'https://fixture.invalid/12.jpg');
    expect(full.paths, unorderedEquals(['/', '/titles/list', '/titles/list/movie']));
    expect(selected.paths, ['/']);
    debugPrint('Anime3rb secondary synthetic wire: ${full.paths.length} -> ${selected.paths.length} GETs; ${full.bytes} -> ${selected.bytes} UTF-8 bytes');
    expect(selected.bytes, lessThan(full.bytes));
    selected.revision = 'v2';
    expect((await selected.provider.getLatestHomeEpisodes())?.value.first.title, 'First v2');
    expect(selected.paths, ['/', '/']);
  });

  test('full Anime3rb Home still starts all three independent requests', () async {
    final fixture = _Fixture(holdHome: true);
    addTearDown(fixture.dio.close);
    final pending = fixture.provider.getHome();
    try {
      await fixture.allStarted.future.timeout(const Duration(seconds: 5));
      expect(fixture.paths, unorderedEquals(['/', '/titles/list', '/titles/list/movie']));
    } finally {
      fixture.releaseHome.complete();
    }
    final home = await pending;
    expect(home.keys, [_latestKey, _pinnedKey, _recentKey, _topKey, _moviesKey]);
    expect(home[_latestKey]!.map((item) => item.title), ['First v1', 'Second v1']);
    expect(home[_pinnedKey]!.single.title, 'Pinned');
    expect(home[_recentKey]!.single.title, 'Recently added');
    expect(home[_topKey], hasLength(20));
    expect(home[_moviesKey], hasLength(20));
  });

  for (final (mode, pinned, sides, status, broken) in <(String, bool, bool, int, bool)>[
    ('other home card', true, false, 500, false),
    ('side cards', false, true, 200, false),
    ('all empty', false, false, 200, true),
    ('side failure', false, false, 500, true),
  ]) {
    test('missing latest preserves original Home validation ($mode)', () async {
      final baseline = _Fixture(latest: false, pinned: pinned, recent: false, sideCards: sides, sideStatus: status);
      final selected = _Fixture(latest: false, pinned: pinned, recent: false, sideCards: sides, sideStatus: status);
      addTearDown(baseline.dio.close);
      addTearDown(selected.dio.close);
      final legacy = _LegacyProvider(baseline.transport);
      if (broken) {
        final missing = isA<FormatException>().having((error) => error.message, 'message', 'Anime3rb home sections missing');
        await expectLater(legacy.getLatestHomeEpisodes(), throwsA(missing));
        await expectLater(selected.provider.getLatestHomeEpisodes(), throwsA(missing));
      } else {
        expect(await legacy.getLatestHomeEpisodes(), isNull);
        expect(await selected.provider.getLatestHomeEpisodes(), isNull);
      }
      expect(baseline.paths, unorderedEquals(['/', '/titles/list', '/titles/list/movie']));
      expect(selected.paths, unorderedEquals(['/', '/titles/list', '/titles/list/movie']));
      expect(selected.bytes, baseline.bytes);
    });
  }

  test('homepage rate limit remains a rate limit, not an empty rail', () async {
    final fixture = _Fixture(homeStatus: 429);
    addTearDown(fixture.dio.close);
    await expectLater(fixture.provider.getLatestHomeEpisodes(), throwsA(isA<Anime3rbRateLimitException>()));
    expect(fixture.paths, ['/']);
    fixture.homeStatus = 200;
    expect((await fixture.provider.getLatestHomeEpisodes())?.value.first.title, 'First v1');
    expect(fixture.paths, ['/', '/']);
  });

  test('subclass override retains virtual Home latest-section selection', () async {
    final latest = await _CustomHome().getLatestHomeEpisodes();
    expect(latest?.key, 'New episodes custom');
    expect(latest?.value.single.title, 'Custom');
  });
}
