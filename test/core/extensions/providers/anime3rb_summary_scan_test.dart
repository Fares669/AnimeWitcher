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

const _stock = bool.fromEnvironment('AW_ANIME3RB_SUMMARY_STOCK');
const _url = 'https://anime3rb.com/titles/summary-fixture';
const _episodeCount = 240;

String _related(String slug, String title) => '''
<div class="title-card"><a href="/titles/$slug"><img src="https://fixture.invalid/$slug.webp"></a>
<h2 class="title-name">$title</h2><div class="genres"><span>دراما</span></div>
<p class="synopsis">Related &amp; tale</p><p><span class="badge">التقييم ٨.٧</span></p></div>
''';

String _page(String mode, int revision) {
  final table = switch (mode) {
    'table' => '<tr><td>المدة:</td><td>0 دقيقة</td></tr><tr><td>مدة الحلقة:</td><td>50 دقيقة</td></tr>',
    'empty-table' => '<tr><td>المدة:</td><td>   </td></tr><tr><td>مدة الحلقة:</td><td></td></tr>',
    _ => '',
  };
  final labels = mode == 'missing' ? '' : '''
<div>التقييم</div><section>التقييم ${List.filled(90, 'س').join()}</section>
<section id="chosen-score">التقييم <span>${mode == 'malformed' ? 'غير متاح' : '٨.٤'}</span></section>
<div>التقييم 9.9</div>
${mode == 'malformed' ? '' : '<div>التصنيف العمري</div><div id="chosen-age">التصنيف العمري <span>PG-13</span></div><div>التصنيف العمري R</div>'}
<div id="chosen-duration">المدة <span>${mode == 'malformed' ? 'غير معلومة' : '٢٤ دقيقة'}</span></div>
<div>المدة 99 دقيقة</div>
''';
  return '''<html><head>
<script type="application/ld+json">{"@type":"TVSeries","name":"LD title","datePublished":"2024-04-01","aggregateRating":{"ratingValue":"7.25"},"contentRating":"TV-14","duration":"PT22M"}</script>
<meta property="og:image" content="https://fixture.invalid/cover.webp">
</head><body>
<h1><span dir="ltr">Fixture revision $revision</span><span class="font-light">( مسلسل )</span></h1>
<h2 class="lg:text-meta">Arabic title</h2>
<div x-data="{summary: false}"><div x-show="! summary"><p>A &amp; B</p><p>Second paragraph.</p></div></div>
<a href="/genre/drama">دراما</a><a href="https://myanimelist.net/anime/34567">MAL</a>
<a href="https://anidb.net/anime/12345">AniDB</a><a href="https://anime3rb.com/c/studio/fixture">Fixture Studio</a>
<table><tr><td>الحالة:</td><td>مكتمل</td></tr>$table</table>
<iframe data-src="https://www.youtube.com/embed/fixture"></iframe>
<div class="video-list">
${List.generate(_episodeCount, (index) {
  final i = index + 1;
  return '''<a href="/episode/summary-fixture/$i"><div class="video-card"><div class="poster"><img src="https://fixture.invalid/ep-$i.webp"></div><div class="video-data"><span>الحلقة $i</span><p>Episode $i</p></div></div></a>''';
}).join()}
</div>
$labels
<section><h3>أعمال ذات صلة</h3>${_related('related-fixture', 'Related')}</section>
<section><h3>أنميات مشابهة مقترحة</h3>${_related('similar-fixture', 'Similar')}</section>
</body></html>''';
}

class _Fixture {
  _Fixture(this.mode) {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = Anime3rbProvider.withTransport(DioAnime3rbTransport(dio: dio));
  }
  final String mode;
  int revision = 0;
  bool rejectNext = false;
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final Anime3rbProvider provider;
  String get page => _page(mode, revision);

  ResponseBody _respond(RequestOptions request) {
    expect(request.uri.toString(), _url);
    expect(request.method, 'GET');
    expect(request.headers['Accept'], contains('text/html'));
    expect(request.headers['Cookie'], isNull);
    expect(request.headers['Authorization'], isNull);
    final status = rejectNext ? 429 : 200;
    rejectNext = false;
    return ResponseBody.fromString(status == 200 ? page : 'Rate limited', status,
      headers: {Headers.contentTypeHeader: ['text/html; charset=utf-8']});
  }
}

// Marker positions define the exact first admissible card in each fixture.
// A missing marker means the original scan must inspect the entire document.
(int, int) _expectedCounts(String mode, String page) {
  final nodes = html.parse(page).querySelectorAll('div, section');
  int through(String id) {
    final index = nodes.indexWhere((node) => node.id == id);
    return index < 0 ? nodes.length : index + 1;
  }
  final counts = [through('chosen-score'), through('chosen-age'), if (mode != 'table') through('chosen-duration')];
  return (_stock ? counts.length : 1, _stock ? counts.reduce((a, b) => a + b) : counts.reduce((a, b) => a > b ? a : b));
}

void main() {
  for (final (mode, score, age, duration) in <(String, double, String, int?)>[
    ('late', 8.4, 'PG-13', 24),
    ('malformed', 7.25, 'TV-14', null),
    ('missing', 7.25, 'TV-14', 22),
    ('table', 8.4, 'PG-13', null),
    ('empty-table', 8.4, 'PG-13', 24),
  ]) {
    test('Anime3rb detail summary scan preserves first match and full detail ($mode)', () async {
      final f = _Fixture(mode);
      addTearDown(f.dio.close);
      final item = await f.provider.getDetails('https://anime3rb.com/episode/summary-fixture/12');
      expect(item.url, _url);
      expect(item.title, 'Fixture revision 0');
      expect(item.score, score);
      expect(item.contentRating, age);
      expect(item.duration, duration);
      expect(item.syncData?['awDuration'], duration?.toString());
      expect(item.description, 'A & B\n\nSecond paragraph.');
      expect(item.year, 2024);
      expect(item.status, ShowStatus.completed);
      expect(item.posterUrl, 'https://fixture.invalid/cover.webp');
      expect(item.syncData?['malId'], '34567');
      expect(item.syncData?['anidbId'], '12345');
      expect(item.syncData?['awStudio'], 'Fixture Studio');
      expect(item.tags, ['دراما']);
      expect(item.trailers?.single.url, 'https://www.youtube.com/embed/fixture');
      expect(item.related?.single.title, 'Related');
      expect(item.recommendations?.single.title, 'Similar');
      expect(item.episodes, hasLength(_episodeCount));
      expect(item.episodes!.first.name, 'Episode 1');
      expect(item.episodes!.last.url, 'https://anime3rb.com/episode/summary-fixture/$_episodeCount');
      final (queries, reads) = _expectedCounts(mode, f.page);
      expect(f.provider.debugSummaryCardQueries, queries);
      expect(f.provider.debugSummaryCardTextReads, reads);
      expect(reads, greaterThan(_episodeCount * 3));
      final digest = sha256.convert(utf8.encode(jsonEncode(item.toJson())));
      debugPrintSynchronously('ANIME3RB_SUMMARY stock=$_stock mode=$mode episodes=${item.episodes!.length} queries=$queries text_reads=$reads json_sha=$digest');
      expect(await f.provider.getDetails(_url), same(item));
      expect(f.adapter.requests, hasLength(1));
      expect(f.provider.debugSummaryCardQueries, queries);
      expect(f.provider.debugSummaryCardTextReads, reads);
      // Invalidate the same canonical route, then ensure a failed response
      // never reaches the parser or becomes a cached result.
      f.provider.invalidateDetailCaches(_url);
      f.rejectNext = true;
      await expectLater(f.provider.getDetails(_url), throwsA(isA<Anime3rbRateLimitException>()));
      expect(f.provider.debugSummaryCardQueries, queries);
      expect(f.provider.debugSummaryCardTextReads, reads);
      f.revision = 1;
      final refreshed = await f.provider.getDetails(_url);
      expect(refreshed.title, 'Fixture revision 1');
      expect(refreshed.score, score);
      expect(refreshed.contentRating, age);
      expect(refreshed.duration, duration);
      expect(f.adapter.requests, hasLength(3));
      expect(f.provider.debugSummaryCardQueries, queries * 2);
      expect(f.provider.debugSummaryCardTextReads, reads * 2);
    });
  }
}
