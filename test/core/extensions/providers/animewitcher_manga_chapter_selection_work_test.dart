import 'dart:convert';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_manga_mapping.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

const _stock = bool.fromEnvironment('AW_MANGA_CHAPTER_LIST_STOCK');
const _archiveBase = 'https://manga-leko.net/tag/edge-series/';
const _legacyBase = 'https://mangalik.net/manga/edge/';
const _manga = 'edge';

typedef _Work = ({
  int arabicLists,
  int arabicEntries,
  int arabicMatches,
  int segmentLists,
  int segmentEntries,
});

// Only temporary paired CI instruments actual production operations.
_Work? _counts() => null;

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

List<Map<String, Object?>> _json(Iterable<MangaChapter> rows) => [
  for (final row in rows) row.toJson(),
];

MangaChapter _chapter(
  String base,
  String href,
  String id,
  String name,
  double? number, {
  DateTime? publishedAt,
}) => MangaChapter(
  id: id,
  mangaId: _manga,
  url: Uri.parse(base).resolve(href).toString(),
  name: name,
  number: number,
  publishedAt: publishedAt,
);

void _report(
  String phase,
  Object result,
  _Work? before, {
  required int arabicLists,
  required int arabicMatches,
  required int segmentLists,
  required int segmentEntries,
}) {
  final after = _counts();
  if (before != null && after != null) {
    final al = after.arabicLists - before.arabicLists;
    final ae = after.arabicEntries - before.arabicEntries;
    final am = after.arabicMatches - before.arabicMatches;
    final sl = after.segmentLists - before.segmentLists;
    final se = after.segmentEntries - before.segmentEntries;
    expect(al, _stock ? arabicLists : 0, reason: phase);
    expect(ae, _stock ? arabicMatches : 0, reason: phase);
    expect(am, arabicMatches, reason: phase);
    expect(sl, _stock ? segmentLists : 0, reason: phase);
    expect(se, _stock ? segmentEntries : 0, reason: phase);
    debugPrintSynchronously(
      'MANGA_CHAPTER_SELECTION_COUNT stock=$_stock phase=$phase '
      'arabic_lists=$al arabic_entries=$ae arabic_matches=$am '
      'segment_lists=$sl segment_entries=$se',
    );
  }
  debugPrintSynchronously(
    'MANGA_CHAPTER_SELECTION_RESULT stock=$_stock phase=$phase '
    'result_sha=${_digest(result)}',
  );
}

void main() {
  test('archive last Arabic match, fallback precedence, decoded IDs and ordering stay exact', () {
    final before = _counts();
    final actual = parseMangaLekArchiveChapters(
      documentUrl: _archiveBase,
      mangaId: _manga,
      html: '''
<main>
<a href="/edge-series-first/scene%2Fpart//?token=a&amp;b=2#part">Story الفصل 3 الفصل 13,5 ثم 99 مترجم</a>
<a href="/edge-series-priority/">Story الفصل 12 ثم 999 مترجم</a>
<a href="/edge-series-translated/">Story 11,25 translated</a>
<a href="/edge-series-number-99/">Story 10</a>
<a href="/edge-series-8-75">No numeric label</a>
<a href="/edge-series-space/%20///">Story الفصل 7</a>
<a href="/edge-series-duplicate/">Story الفصل 1 الفصل 7 مترجم</a>
<a href="/edge-series-6_5">عنوان الفصل ٦٫٥</a>
<a href="/edge-series-empty-tail//">Story الفصل 5</a>
<a href="/edge-series-zero/">Story الفصل 0</a>
<a href="/edge-series-padded/">Story الفصل 0002,05</a>
<a href="/edge-series-none/">Special without number</a>
<a href="/edge-series-77/">URL-only trailing separator</a>
<a href="/edge-series-empty/"><b></b></a>
<a href="https://foreign.fixture.invalid/edge-series-999/">Story الفصل 999</a>
<a href="/other-series-999/">Story الفصل 999</a>
<a href="">Story الفصل 999</a>
</main>''',
    );
    expect(_json(actual), _json([
      _chapter(_archiveBase, '/edge-series-first/scene%2Fpart//?token=a&b=2#part',
          'scene/part', 'Story الفصل 3 الفصل 13,5 ثم 99 مترجم', 13.5),
      _chapter(_archiveBase, '/edge-series-priority/',
          'edge-series-priority', 'Story الفصل 12 ثم 999 مترجم', 12),
      _chapter(_archiveBase, '/edge-series-translated/',
          'edge-series-translated', 'Story 11,25 translated', 11.25),
      _chapter(_archiveBase, '/edge-series-number-99/',
          'edge-series-number-99', 'Story 10', 10),
      _chapter(_archiveBase, '/edge-series-8-75',
          'edge-series-8-75', 'No numeric label', 8.75),
      _chapter(_archiveBase, '/edge-series-space/%20///',
          ' ', 'Story الفصل 7', 7),
      _chapter(_archiveBase, '/edge-series-6_5',
          'edge-series-6_5', 'عنوان الفصل ٦٫٥', 6.5),
      _chapter(_archiveBase, '/edge-series-empty-tail//',
          'edge-series-empty-tail', 'Story الفصل 5', 5),
      _chapter(_archiveBase, '/edge-series-padded/',
          'edge-series-padded', 'Story الفصل 0002,05', 2.05),
      _chapter(_archiveBase, '/edge-series-zero/',
          'edge-series-zero', 'Story الفصل 0', 0),
    ]));
    expect(actual, hasLength(10));
    expect(actual[0].id, 'scene/part');
    expect(actual[5].id, ' ');
    expect(actual.last.number, 0);
    // 13 eligible nonempty labels, including one duplicate and two
    // URL-only failures. Nine actual Arabic matches; ten chapter IDs,
    // two having two nonempty decoded segments rather than one.
    _report('archive_mixed', _json(actual), before,
        arabicLists: 13, arabicMatches: 9,
        segmentLists: 10, segmentEntries: 12);
  });

  test('Madara IDs keep decoded slash/percent/space and empty-path name fallback', () {
    final before = _counts();
    final actual = parseMangaLekChapters(
      documentUrl: _legacyBase,
      mangaId: _manga,
      html: '''
<ul class="version-chap">
<li class="wp-manga-chapter"><a href="/manga/edge/chapter-21.5///">الفصل 21,5</a><span class="chapter-release-date">2026-09-20</span></li>
<li class="wp-manga-chapter"><a href="/%2F//">Decoded slash 20</a></li>
<li class="wp-manga-chapter"><a href="/manga/edge/%20//">Space segment 19</a></li>
<li class="wp-manga-chapter"><a href="/?view=1">Root &amp; اسم 18</a></li>
<li class="wp-manga-chapter"><a href="/%252F/">Literal percent 17</a></li>
<li class="wp-manga-chapter"><a href="/manga/edge/special-a/">Special A</a></li>
<li class="wp-manga-chapter"><a href="/manga/edge/chapter-21.5///">Later duplicate 200</a></li>
<li class="wp-manga-chapter"><a href="/empty-label/"><b></b></a></li>
<li class="wp-manga-chapter"><a href="/empty-label/">Later duplicate after empty 400</a></li>
<li class="wp-manga-chapter"><a href="">No href 500</a></li>
<li class="navigation"><a href="/unrelated/">Unrelated 600</a></li>
</ul>''',
    );
    expect(_json(actual), _json([
      _chapter(_legacyBase, '/manga/edge/chapter-21.5///',
          'chapter-21.5', 'الفصل 21,5', 21.5,
          publishedAt: DateTime(2026, 9, 20)),
      _chapter(_legacyBase, '/%2F//', '/', 'Decoded slash 20', 20),
      _chapter(_legacyBase, '/manga/edge/%20//', ' ', 'Space segment 19', 19),
      _chapter(_legacyBase, '/?view=1',
          Uri.encodeComponent('Root & اسم 18'), 'Root & اسم 18', 18),
      _chapter(_legacyBase, '/%252F/', '%2F', 'Literal percent 17', 17),
      _chapter(_legacyBase, '/manga/edge/special-a/', 'special-a', 'Special A', null),
    ]));
    expect(actual, hasLength(6));
    _report('madara_mixed', _json(actual), before,
        arabicLists: 0, arabicMatches: 0,
        segmentLists: 6, segmentEntries: 11);
  });

  test('malformed archive href still throws at its original point, fresh parse recovers', () {
    final before = _counts();
    expect(
      () => parseMangaLekArchiveChapters(
        documentUrl: _archiveBase,
        mangaId: _manga,
        html: '''
<a href="/edge-series-before/">Story الفصل 3</a>
<a href="http://[">Malformed</a>
<a href="/edge-series-after/">Story الفصل 9</a>
''',
      ),
      throwsFormatException,
    );
    _report('archive_bad_href', 'FormatException', before,
        arabicLists: 1, arabicMatches: 1,
        segmentLists: 1, segmentEntries: 1);

    final retryBefore = _counts();
    final retry = parseMangaLekArchiveChapters(
      documentUrl: _archiveBase,
      mangaId: _manga,
      html: '<a href="/edge-series-recovered/">Recovered 4 translated</a>',
    );
    expect(_json(retry), _json([
      _chapter(_archiveBase, '/edge-series-recovered/',
          'edge-series-recovered', 'Recovered 4 translated', 4),
    ]));
    _report('archive_retry', _json(retry), retryBefore,
        arabicLists: 1, arabicMatches: 0,
        segmentLists: 1, segmentEntries: 1);
  });

  test('eager URI path decoding keeps earlier invalid UTF-8 error; fresh valid path works', () {
    final before = _counts();
    expect(
      () => parseMangaLekChapters(
        documentUrl: _legacyBase,
        mangaId: _manga,
        html: '''
<li class="wp-manga-chapter"><a href="/first/">Chapter 1</a></li>
<li class="wp-manga-chapter"><a href="/%FF/usable/">Chapter 2</a></li>
<li class="wp-manga-chapter"><a href="/later/">Chapter 3</a></li>
''',
      ),
      throwsFormatException,
    );
    // The failing row's pathSegments getter decodes the whole path and
    // throws before the original filtered list can be materialized.
    _report('madara_bad_path', 'FormatException', before,
        arabicLists: 0, arabicMatches: 0,
        segmentLists: 1, segmentEntries: 1);

    final retryBefore = _counts();
    final retry = parseMangaLekChapters(
      documentUrl: _legacyBase,
      mangaId: _manga,
      html: '<li class="wp-manga-chapter"><a href="/%41/last//">Chapter 4</a></li>',
    );
    expect(_json(retry), _json([
      _chapter(_legacyBase, '/%41/last//', 'last', 'Chapter 4', 4),
    ]));
    _report('madara_retry', _json(retry), retryBefore,
        arabicLists: 0, arabicMatches: 0,
        segmentLists: 1, segmentEntries: 2);
  });

  test('invalid base exits before selecting a chapter', () {
    final before = _counts();
    final archive = parseMangaLekArchiveChapters(
      documentUrl: 'http://[',
      mangaId: _manga,
      html: '<a href="/edge-series-9/">الفصل 9</a>',
    );
    final legacy = parseMangaLekChapters(
      documentUrl: 'http://[',
      mangaId: _manga,
      html: '<li class="wp-manga-chapter"><a href="/chapter-9">الفصل 9</a></li>',
    );
    expect(archive, isEmpty);
    expect(legacy, isEmpty);
    _report('invalid_base', [_json(archive), _json(legacy)], before,
        arabicLists: 0, arabicMatches: 0,
        segmentLists: 0, segmentEntries: 0);
  });
}
