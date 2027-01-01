import 'dart:async';
import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_provider.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_transport.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;

import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_ANIME3RB_EPISODE_DOM_STOCK');
const _slug = 'episode-fixture';
const _workUrl = 'https://anime3rb.com/titles/$_slug';
const _episodeCount = 1000;

typedef _Work = ({int selectors, int elements, int ancestors});

// Temporary paired jobs expose the actual CSS probes and actual candidate
// node visits. Production retains no new counters or runtime test switch.
_Work? _work() => null;

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

String _watch(String number) => Uri(
  scheme: 'https',
  host: 'anime3rb.com',
  pathSegments: ['episode', _slug, number],
).toString();

String _label(int n) =>
    'الحلقة $n${n == _episodeCount ? ' والأخيرة' : ''}';

String _episodeCard(int n, int revision) =>
    '''<a href="/episode/$_slug/$n"><div class="video-card">
<div class="poster"><img src="https://fixture.invalid/episode-$n.webp"></div>
<div class="video-data"><span>${_label(n)}</span><p>Episode $n r$revision</p></div>
<div class="unneeded"><span>Ignored trailing label</span><p>Ignored trailing text</p><img src="/ignored-later.webp"></div>
</div></a>''';

String _related(String slug, String title) =>
    '''<div class="title-card"><a href="/titles/$slug"><img src="https://fixture.invalid/$slug.webp"></a>
<h2 class="title-name">$title</h2><div class="genres"><span>دراما</span></div>
<p class="synopsis">Related &amp; tale</p><p><span class="badge">التقييم ٨.٧</span></p></div>''';

String _mixedCards() =>
    '''
<a id="special" href="/episode/$_slug/special"><div class="video-data"><span>الحلقة الخاصة والأخيرة</span><p> </p></div></a>
<section class="other video-data">
  <a id="external" href="/episode/$_slug/10"><span>Outside label</span><p>Outside title</p><img src="/outside.webp"></a>
</section>
<a id="own-class" class="video-data" href="/episode/$_slug/11"><span>Anchor label</span><p>Anchor title</p><img src="/anchor.webp"></a>
<a id="empty-first" href="/episode/$_slug/12">
  <span>Unrelated span</span>
  <div class="video-data"><span> </span><span>Later label والأخيرة</span><p> </p><p>Later title</p></div>
  <img data-src="http://fixture.invalid/insecure.webp" src="javascript:ignored">
  <img src="/later-valid.webp">
</a>
<a id="self-class" href="/episode/$_slug/13">
  <span class="video-data">Self ignored <span>Inner &amp; label</span></span>
  <p class="video-data">Own class is not own ancestor</p>
  <div class="video-data"><p>Actual title</p></div>
  <img data-src="http://fixture.invalid/insecure.webp" src="/image-fallback.webp">
</a>
<a id="order" href="/episode/$_slug/14">
  <div class="video-data"><p>First title <span>nested label</span> tail</p><span>Later label</span></div>
  <img src="/first.webp"><img src="/ignored-second.webp">
</a>
<a id="missing" href="/episode/$_slug/15">
  <img src=""><div class="Video-Data"><span>Wrong case label</span><p>Wrong case title</p></div>
</a>
<a id="fraction" href="/episode/$_slug/١٦.٥">
  <div class="video-data"><span>الحلقة ١٦.٥ والأخيرة</span><p>Arabic fraction</p></div><img src="/fraction.webp">
</a>
<a href="https://www.anime3rb.com/episode/$_slug/10?ignored=1#ignored">
  <div class="video-data"><span>Wrong later duplicate</span><p>Wrong later title</p></div><img src="/wrong-duplicate.webp">
</a>
<a href="/episode/other/7"><div class="video-data"><span>Wrong other work</span><p>Ignored</p></div></a>
<a href="http://anime3rb.com/episode/$_slug/17">Insecure</a>
<a href="https://fixture.invalid/episode/$_slug/17">Foreign host</a>
<a href="/episode/$_slug/17/extra">Invalid route shape</a>
''';

String _episodeSection(String mode, int revision) => switch (mode) {
  'mixed' => _mixedCards(), // no .video-list: original document fallback
  'empty' => '<div class="video-list"></div>${_episodeCard(1, revision)}',
  _ => '''<div class="video-list">
${[for (var n = 1; n <= _episodeCount; n++) _episodeCard(n, revision)].join()}
<a href="https://www.anime3rb.com/episode/$_slug/3?duplicate=1#ignored"><div class="video-data"><span>Later duplicate</span><p>Wrong duplicate</p></div><img src="/wrong.webp"></a>
<a href="/episode/other/1"><div class="video-data"><span>Other work</span></div></a>
<a href="http://anime3rb.com/episode/$_slug/1002">Insecure scheme</a>
<a href="https://fixture.invalid/episode/$_slug/1002">Foreign host</a>
<a href="/episode/$_slug/1002/extra">Invalid path</a>
</div>
${_episodeCard(_episodeCount + 1, revision)}
''',
};

String _document(String mode, int revision) =>
    '''<html><head>
<script type="application/ld+json">{"@type":"TVSeries","name":"LD title","datePublished":"2024-04-01","aggregateRating":{"ratingValue":"7.25"},"contentRating":"TV-14","duration":"PT22M"}</script>
<meta property="og:image" content="https://fixture.invalid/cover.webp">
</head><body>
<h1><span dir="ltr">Fixture episodes r$revision</span><span class="font-light">( مسلسل )</span></h1>
<h2 class="lg:text-meta">Arabic title</h2>
<div x-data="{summary: false}"><div x-show="! summary"><p>Episode synopsis &amp; context.</p><p>Next paragraph.</p></div></div>
<a href="/genre/drama">دراما</a>
<a href="https://myanimelist.net/anime/34567">MAL</a>
<a href="https://anidb.net/anime/12345">AniDB</a>
<a href="https://anime3rb.com/c/studio/fixture">Fixture Studio</a>
<table><tr><td>الحالة:</td><td>مكتمل</td></tr></table>
<div>التقييم <span>٨.٤</span></div><div>التصنيف العمري <span>PG-13</span></div><div>المدة <span>٢٤ دقيقة</span></div>
<iframe data-src="https://www.youtube.com/embed/fictional-fixture"></iframe>
${_episodeSection(mode, revision)}
<section><h3>أعمال ذات صلة</h3>${_related('related-fixture', 'Related work')}</section>
<section><h3>أنميات مشابهة مقترحة</h3>${_related('similar-fixture', 'Similar work')}</section>
</body></html>''';

class _Fixture {
  _Fixture(this.mode, {this.holdFirst = false}) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = Anime3rbProvider.withTransport(DioAnime3rbTransport(dio: dio));
  }

  final String mode;
  final bool holdFirst;
  final arrived = Completer<void>();
  final release = Completer<void>();
  int revision = 0;
  bool rejectNext = false;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final Anime3rbProvider provider;
  final responseShas = <String>[];

  String get page => _document(mode, revision);

  Future<ResponseBody> _respond(RequestOptions request) async {
    expect(request.uri.toString(), _workUrl);
    expect(request.method, 'GET');
    expect(request.headers['Accept'], contains('text/html'));
    expect(request.headers['Cookie'], isNull);
    expect(request.headers['Authorization'], isNull);
    if (holdFirst && !arrived.isCompleted) {
      arrived.complete();
      await release.future;
    }
    final status = rejectNext ? 429 : 200;
    rejectNext = false;
    final body = status == 200 ? page : 'Synthetic rate limit';
    responseShas.add(sha256.convert(utf8.encode(body)).toString());
    return ResponseBody.fromString(
      body, status,
      headers: {Headers.contentTypeHeader: ['text/html; charset=utf-8']},
    );
  }

  String requestSha(int start) => _digest([
    for (final request in adapter.requests.skip(start))
      {
        'method': request.method,
        'url': request.uri.toString(),
        'accept': request.headers['Accept'],
        'ua': request.headers['User-Agent'],
        'cookie': request.headers['Cookie'],
        'authorization': request.headers['Authorization'],
        'body': request.data,
      },
  ]);
}

List<Map<String, dynamic>> _episodeJson(Iterable<Episode> episodes) =>
    [for (final episode in episodes) episode.toJson()];

Episode _expected(
  String routeNumber,
  int number,
  String serverNumber,
  String label,
  String name,
  String? poster, {
  bool finalEpisode = false,
}) => Episode(
  name: name,
  url: _watch(routeNumber),
  episode: number,
  serverNumber: serverNumber,
  serverName: label,
  posterUrl: poster,
  isFinal: finalEpisode,
);

List<Episode> _regular(int revision) => [
  for (var n = 1; n <= _episodeCount; n++)
    _expected(
      '$n', n, '$n', _label(n), 'Episode $n r$revision',
      'https://fixture.invalid/episode-$n.webp',
      finalEpisode: n == _episodeCount,
    ),
];

List<Episode> _mixedExpected() => [
  _expected(
    'special', 0, 'special',
    'الحلقة الخاصة والأخيرة', 'الحلقة الخاصة والأخيرة', null,
    finalEpisode: true,
  ),
  _expected('10', 10, '10', 'Outside label', 'Outside title',
    'https://anime3rb.com/outside.webp'),
  _expected('11', 11, '11', 'Anchor label', 'Anchor title',
    'https://anime3rb.com/anchor.webp'),
  _expected('12', 12, '12', 'الحلقة 12', 'الحلقة 12', null),
  _expected('13', 13, '13', 'Inner & label', 'Actual title',
    'https://anime3rb.com/image-fallback.webp'),
  _expected('14', 14, '14', 'nested label', 'First title nested label tail',
    'https://anime3rb.com/first.webp'),
  _expected('15', 15, '15', 'الحلقة 15', 'الحلقة 15', null),
  _expected('١٦.٥', 16, '16.5', 'الحلقة ١٦.٥ والأخيرة', 'Arabic fraction',
    'https://anime3rb.com/fraction.webp', finalEpisode: true),
];

void _expectDetails(MultimediaItem item, int revision) {
  expect(item.url, _workUrl);
  expect(item.title, 'Fixture episodes r$revision');
  expect(item.provider, Anime3rbProvider.id);
  expect(item.contentType, MultimediaContentType.anime);
  expect(item.catalogType, 'مسلسل');
  expect(item.status, ShowStatus.completed);
  expect(item.description, 'Episode synopsis & context.\n\nNext paragraph.');
  expect(item.year, 2024);
  expect(item.duration, 24);
  expect(item.score, 8.4);
  expect(item.contentRating, 'PG-13');
  expect(item.posterUrl, 'https://fixture.invalid/cover.webp');
  expect(item.tags, ['دراما']);
  expect(item.syncData?['malId'], '34567');
  expect(item.syncData?['anidbId'], '12345');
  expect(item.syncData?['awStudio'], 'Fixture Studio');
  expect(item.syncData?['awDuration'], '24');
  expect(item.trailers?.single.url,
    'https://www.youtube.com/embed/fictional-fixture');
  expect(item.related?.single.title, 'Related work');
  expect(item.recommendations?.single.title, 'Similar work');
}

_Work? _delta(_Work? before) {
  final now = _work();
  if (before == null || now == null) return null;
  return (
    selectors: now.selectors - before.selectors,
    elements: now.elements - before.elements,
    ancestors: now.ancestors - before.ancestors,
  );
}

void _checkWork(
  _Work? before, {
  required int episodes,
  required int elements,
  required int ancestors,
}) {
  final actual = _delta(before);
  if (actual == null) return;
  expect(actual.selectors, _stock ? episodes * 3 : 0);
  expect(actual.elements, _stock ? 0 : elements);
  expect(actual.ancestors, _stock ? 0 : ancestors);
}

void _report(
  _Fixture f,
  String phase,
  MultimediaItem item, {
  required int start,
  required _Work? before,
  required int episodes,
  required int elements,
  required int ancestors,
}) {
  _checkWork(before, episodes: episodes, elements: elements, ancestors: ancestors);
  final counts = _delta(before);
  debugPrintSynchronously(
    'ANIME3RB_EPISODE_DOM_WORK stock=$_stock phase=$phase '
    'episodes=${item.episodes?.length} requests=${f.adapter.requests.length - start} '
    'selectors=${counts?.selectors} elements=${counts?.elements} '
    'ancestors=${counts?.ancestors} '
    'dto_sha=${_digest(item.toJson())} '
    'episodes_sha=${_digest(_episodeJson(item.episodes ?? const []))} '
    'request_sha=${f.requestSha(start)} '
    'response_sha=${_digest(f.responseShas.skip(start).toList())}',
  );
}

void main() {
  test('1000 real detail episodes use exact first nodes and retain canonical/inflight/cache/retry', () async {
    final f = _Fixture('regular', holdFirst: true);
    addTearDown(f.dio.close);
    final p = f.provider;
    final before = _work();
    final first = p.getDetails(_watch('7'));
    final joined = p.getDetails(_workUrl);
    try {
      await f.arrived.future.timeout(const Duration(seconds: 5));
      expect(f.adapter.requests, hasLength(1));
      expect(identical(first, joined), isTrue);
    } finally {
      if (!f.release.isCompleted) f.release.complete();
    }
    final item = await first;
    expect(await joined, same(item));
    _expectDetails(item, 0);
    expect(item.episodes, hasLength(_episodeCount));
    expect(_episodeJson(item.episodes!), _episodeJson(_regular(0)));
    // 1000 actual accepted rows; duplicate, foreign/invalid links, and a
    // valid outside-container anchor never invoke episode-node projection.
    // Candidate visits 6 elements per accepted anchor, stops at the first
    // p after image/span, and scans anchor + video-list + body + html context.
    _report(f, 'regular_cold', item, start: 0, before: before,
      episodes: 1000, elements: 6000, ancestors: 4000);

    final warmBefore = _work();
    expect(await p.getDetails('https://www.anime3rb.com/titles/$_slug?x=1#x'),
      same(item));
    expect(f.adapter.requests, hasLength(1));
    _report(f, 'regular_warm', item, start: 1, before: warmBefore,
      episodes: 0, elements: 0, ancestors: 0);

    p.invalidateDetailCaches(_watch('8'));
    f.rejectNext = true;
    final deniedBefore = _work();
    await expectLater(
      p.getDetails(_workUrl),
      throwsA(isA<Anime3rbRateLimitException>()),
    );
    expect(f.adapter.requests, hasLength(2));
    _checkWork(deniedBefore, episodes: 0, elements: 0, ancestors: 0);
    debugPrintSynchronously(
      'ANIME3RB_EPISODE_DOM_DENIAL stock=$_stock requests=1 '
      'request_sha=${f.requestSha(1)} response_sha=${_digest([f.responseShas[1]])}',
    );
    f.revision = 1;
    final recoveryBefore = _work();
    final refreshed = await p.getDetails(_workUrl);
    _expectDetails(refreshed, 1);
    expect(refreshed, isNot(same(item)));
    expect(_episodeJson(refreshed.episodes!), _episodeJson(_regular(1)));
    expect(f.adapter.requests, hasLength(3));
    _report(f, 'regular_retry', refreshed, start: 2, before: recoveryBefore,
      episodes: 1000, elements: 6000, ancestors: 4000);
  });

  test('pinned CSS semantics: legacy scope, external ancestor, empty first, nested order', () async {
    final f = _Fixture('mixed');
    addTearDown(f.dio.close);
    // Explicit oracle against actual pinned html package, separate from
    // the measured provider parser. Both stock and candidate must agree.
    final doc = html.parse(f.page);
    expect(doc.querySelector('.video-list'), isNull);
    final external = doc.getElementById('external')!;
    expect(external.querySelector('.video-data span')?.text, 'Outside label');
    expect(external.querySelector('.video-data p')?.text, 'Outside title');
    final ownClass = doc.getElementById('own-class')!;
    expect(ownClass.querySelector('.video-data span')?.text, 'Anchor label');
    expect(ownClass.querySelector('.video-data p')?.text, 'Anchor title');
    final empty = doc.getElementById('empty-first')!;
    expect(empty.querySelector('.video-data span')?.text.trim(), '');
    expect(empty.querySelector('.video-data p')?.text.trim(), '');
    expect(empty.querySelector('img')?.attributes['src'], 'javascript:ignored');
    final self = doc.getElementById('self-class')!;
    expect(self.querySelector('.video-data span')?.text, 'Inner & label');
    expect(self.querySelector('.video-data p')?.text, 'Actual title');
    final order = doc.getElementById('order')!;
    expect(order.querySelector('.video-data span')?.text, 'nested label');
    expect(order.querySelector('.video-data p')?.text, 'First title nested label tail');
    expect(order.querySelector('img')?.attributes['src'], '/first.webp');
    final missing = doc.getElementById('missing')!;
    expect(missing.querySelector('.video-data span'), isNull);
    expect(missing.querySelector('.video-data p'), isNull);

    final before = _work();
    final item = await f.provider.getDetails(_workUrl);
    _expectDetails(item, 0);
    expect(item.episodes, hasLength(8));
    expect(_episodeJson(item.episodes!), _episodeJson(_mixedExpected()));
    expect(f.adapter.requests, hasLength(1));
    // Actual accepted element visits per anchor:
    // special 3, external 3, own 3, empty-first 7, self 6, nested order 5,
    // missing 4, fraction 4 =35. Ancestor context visits:
    // 3+2+1+3+3+3+3+3 =21. Later duplicate/invalid rows never project.
    _report(f, 'mixed_legacy', item, start: 0, before: before,
      episodes: 8, elements: 35, ancestors: 21);
    final warmBefore = _work();
    expect(await f.provider.getDetails(_watch('12')), same(item));
    expect(f.adapter.requests, hasLength(1));
    _report(f, 'mixed_warm', item, start: 1, before: warmBefore,
      episodes: 0, elements: 0, ancestors: 0);
  });

  test('first empty video-list never falls back to otherwise valid document anchors', () async {
    final f = _Fixture('empty');
    addTearDown(f.dio.close);
    final before = _work();
    final item = await f.provider.getDetails(_workUrl);
    _expectDetails(item, 0);
    expect(item.episodes, isEmpty);
    expect(f.adapter.requests, hasLength(1));
    _report(f, 'empty_scope', item, start: 0, before: before,
      episodes: 0, elements: 0, ancestors: 0);
  });
}
