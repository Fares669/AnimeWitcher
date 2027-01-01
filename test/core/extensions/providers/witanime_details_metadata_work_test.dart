import 'dart:convert';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

const _stock = bool.fromEnvironment('AW_WITANIME_DETAILS_SCAN_STOCK');
const _count = 600;
const _url = 'https://witanime.site/anime/work';
const _episodePrefix = 'https://witanime.site/watch/work/';
const _trailer = 'https://www.youtube.com/watch?v=fixture';
const _completedLabel = '<div><span><b>منتهي</b></span></div>';
const _upcomingLabel = '<div><span><b> لم  يعرض  بعد </b></span></div>';

// Only temporary paired CI jobs replace this function with real counters.
// Normal regression has no debug production seam.
({int scans, int statusReads, int siblings, int entries})? _counts(
  WitanimeProvider provider,
) => null;

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

String _episodeName(int i) =>
    'الحلقة $i${i == _count ? ' والأخيرة' : ''} جودة $i';

String _card(String href, String name) =>
    '<a href="$href"><img src="/posters/card.jpg"><h3>$name</h3></a>';

const _fields = '''
  <div><span><b>المدة</b></span><p>999 blocked nested key</p></div>
  <div><span>المدة</span></div>
  <div><span> المدة </span><p>٢٤ دقيقة</p></div>
  <div><span>المدة</span><p>٩٩ دقيقة</p></div>
  <dl><dt>السنة</dt><dd><p>٢٠٢٦</p></dd></dl>
  <div><span>التصنيف العمري</span><p>   </p></div>
  <div><span>التصنيف العمري</span><p>PG-13</p></div>
  <div><span>المصدر</span><p>مانجا</p></div>
  <div><span>الاستديو</span><p>Studio primary</p></div>
  <div><span>الاستوديو</span><p>Studio alternate</p></div>
  <div><span> البلد </span><p>اليابان</p></div>
  <div><p>قادم</p></div><dl><dt>مكتمل</dt></dl>
''';

String _html({String head = '', String tail = ''}) {
  return '''
    <script type="application/ld+json">
      {"@type":"TVSeries","name":"JSON title",
       "alternateName":"Alternate","description":"Fixture story",
       "genre":[" Action ","Drama","Action"],"aggregateRating":{"ratingValue":8.5}}
    </script>
    <main>
      <h1>Fixture work</h1>
      <img src="/posters/sample.jpg"><img src="/banners/sample.jpg">
      $head
      $_fields
      <a href="$_trailer">Trailer</a>
      <div data-episode-list>
        ${[
          for (var i = 1; i <= _count; i++)
            '<a href="/watch/work/$i">'
                '<span>الحلقة $i${i == _count ? ' والأخيرة' : ''}</span> '
                '<span>جودة $i</span></a>',
        ].join()}
        <a href="/watch/work/1?ref=ignored">Duplicate</a>
        <a href="https://outside.test/watch/work/601">Other host</a>
        <a href="/watch/other/1">Unrelated</a>
      </div>
      $tail
      <section><h2>ذات صلة</h2>${_card('/movie/related', 'Related film')}</section>
      <section><h2>قد يعجبك أيضًا</h2>${_card('/anime/other', 'Suggested')}</section>
    </main>
  ''';
}

void _expectComplete(MultimediaItem item, ShowStatus status) {
  expect(item.title, 'Fixture work');
  expect(item.url, _url);
  expect(item.provider, WitanimeProvider.id);
  expect(item.contentType, MultimediaContentType.anime);
  expect(item.catalogType, 'TVSeries');
  expect(item.posterUrl, 'https://witanime.site/posters/sample.jpg');
  expect(item.bannerUrl, 'https://witanime.site/banners/sample.jpg');
  expect(item.description, 'Fixture story');
  expect(item.status, status);
  expect(item.year, 2026);
  expect(item.duration, 24);
  expect(item.contentRating, 'PG-13');
  expect(item.source, 'مانجا');
  expect(item.syncData, {
    'awStudio': 'Studio primary',
    'awCountry': 'اليابان',
    'awEnglishTitle': 'Alternate',
  });
  expect(item.score, 8.5);
  expect(item.tags, ['Action', 'Drama']);
  expect(item.trailers!.map((t) => t.url), [_trailer]);
  expect(item.related!.single.title, 'Related film');
  expect(item.related!.single.url, 'https://witanime.site/movie/related');
  expect(item.related!.single.contentType, MultimediaContentType.movie);
  expect(item.recommendations!.single.title, 'Suggested');
  expect(item.recommendations!.single.url, 'https://witanime.site/anime/other');
  expect(item.recommendations!.single.contentType, MultimediaContentType.anime);
  expect(
    item.episodes!.map((e) => e.toJson()).toList(),
    [
      for (var i = 1; i <= _count; i++)
        Episode(
          name: _episodeName(i),
          url: '$_episodePrefix$i',
          episode: i,
          serverName: _episodeName(i),
          serverNumber: '$i',
          isFinal: i == _count,
        ).toJson(),
    ],
  );
}

void _assertWork(
  WitanimeProvider provider,
  ({int scans, int statusReads, int siblings, int entries})? before, {
  required String phase,
  required int stockScans,
  required int stockStatusReads,
  required int stockSiblings,
}) {
  final after = _counts(provider);
  if (before == null || after == null) return;
  final scans = after.scans - before.scans;
  final statusReads = after.statusReads - before.statusReads;
  final siblings = after.siblings - before.siblings;
  final entries = after.entries - before.entries;
  expect(scans, _stock ? stockScans : 0, reason: phase);
  expect(statusReads, _stock ? stockStatusReads : 0, reason: phase);
  expect(siblings, _stock ? stockSiblings : 9, reason: phase);
  expect(entries, _stock ? 607 : 7, reason: phase);
  debugPrintSynchronously(
    'WITANIME_DETAILS_METADATA_COUNT stock=$_stock phase=$phase '
    'status_scans=$scans status_text_reads=$statusReads '
    'sibling_reads=$siblings field_entries=$entries',
  );
}

void main() {
  const scenarios = [
    (
      phase: 'absent',
      head: '',
      tail: '',
      status: ShowStatus.ongoing,
      scans: 2,
      statusReads: 2420,
      siblings: 1221,
    ),
    (
      phase: 'unknown_both',
      head: '<div><span data-status="unknown">Unrecognized</span></div>'
          '<div><span data-status="completed">Ignored later token</span></div>',
      tail: _completedLabel + _upcomingLabel,
      status: ShowStatus.upcoming,
      scans: 1,
      statusReads: 1214,
      siblings: 1223,
    ),
    (
      phase: 'completed_fallback',
      head: '',
      tail: _completedLabel,
      status: ShowStatus.completed,
      scans: 2,
      statusReads: 2422,
      siblings: 1221,
    ),
    (
      phase: 'explicit_ongoing',
      head: '<div><span data-status="ongoing">مكتمل</span></div>',
      tail: _completedLabel + _upcomingLabel,
      status: ShowStatus.ongoing,
      scans: 0,
      statusReads: 0,
      siblings: 1222,
    ),
    (
      phase: 'explicit_upcoming',
      head: '<div><span data-status="upcoming">مكتمل</span></div>',
      tail: _completedLabel,
      status: ShowStatus.upcoming,
      scans: 0,
      statusReads: 0,
      siblings: 1222,
    ),
    (
      phase: 'explicit_completed',
      head: '<div><span data-status="completed">قادم</span></div>',
      tail: _completedLabel + _upcomingLabel,
      status: ShowStatus.completed,
      scans: 0,
      statusReads: 0,
      siblings: 1222,
    ),
  ];

  for (final scenario in scenarios) {
    test('600 episode details: ${scenario.phase}', () async {
      final requests = <String>[];
      final html = _html(head: scenario.head, tail: scenario.tail);
      final provider = WitanimeProvider((uri, {cancelToken}) async {
        expect(cancelToken, isNull);
        requests.add(uri.toString());
        expect(uri.toString(), _url);
        return html;
      });
      final before = _counts(provider);
      final item = await provider.getDetails('/watch/work/1');
      _expectComplete(item, scenario.status);
      expect(requests, [_url]);
      _assertWork(
        provider,
        before,
        phase: scenario.phase,
        stockScans: scenario.scans,
        stockStatusReads: scenario.statusReads,
        stockSiblings: scenario.siblings,
      );
      debugPrintSynchronously(
        'WITANIME_DETAILS_METADATA_FIXTURE stock=$_stock phase=${scenario.phase} '
        'episodes=${item.episodes!.length} requests=${requests.length} '
        'json_sha=${_digest(item.toJson())} request_sha=${_digest(requests)}',
      );
    });
  }

  test('invalid details and transport failure preserve errors and fresh retry', () async {
    var phase = 0;
    final requests = <String>[];
    final provider = WitanimeProvider((uri, {cancelToken}) async {
      expect(cancelToken, isNull);
      requests.add(uri.toString());
      expect(uri.toString(), _url);
      switch (phase) {
        case 0:
          return '<html><body>Missing main</body></html>';
        case 1:
          return '<main><h2>Missing title</h2></main>';
        case 2:
          throw StateError('fixture transport failure');
        default:
          return _html();
      }
    });
    final before = _counts(provider);
    await expectLater(
      provider.getDetails('https://outside.test/anime/work'),
      throwsFormatException,
    );
    expect(requests, isEmpty);

    await expectLater(
      provider.getDetails('/anime/work'),
      throwsA(isA<FormatException>().having(
        (e) => e.message, 'message', 'Witanime main content missing',
      )),
    );
    phase = 1;
    await expectLater(
      provider.getDetails('/anime/work'),
      throwsA(isA<FormatException>().having(
        (e) => e.message, 'message', 'Witanime work title missing',
      )),
    );
    phase = 2;
    await expectLater(
      provider.getDetails('/anime/work'),
      throwsA(isA<StateError>().having(
        (e) => e.message, 'message', 'fixture transport failure',
      )),
    );
    expect(requests, [_url, _url, _url]);
    expect(_counts(provider), before);

    phase = 3;
    final item = await provider.getDetails('/anime/work');
    _expectComplete(item, ShowStatus.ongoing);
    expect(requests, [_url, _url, _url, _url]);
    _assertWork(
      provider,
      before,
      phase: 'retry',
      stockScans: 2,
      stockStatusReads: 2420,
      stockSiblings: 1221,
    );
    debugPrintSynchronously(
      'WITANIME_DETAILS_METADATA_RETRY stock=$_stock requests=${requests.length} '
      'json_sha=${_digest(item.toJson())} request_sha=${_digest(requests)}',
    );
  });
}
