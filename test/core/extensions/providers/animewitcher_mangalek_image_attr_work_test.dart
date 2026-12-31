import 'dart:convert';

import 'package:animewitcher/core/extensions/providers/animewitcher_manga_mapping.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

const _stock = bool.fromEnvironment('AW_MANGALEK_ATTR_STOCK');
const _source = 'https://mangalek.fixture.invalid';
const _chapter = '$_source/manga/title/chapter-1/?edition=raw';
const _groups = 100;

// The temporary paired probe replaces this seam with the actual
// _attribute invocation counter, on both original and candidate source.
int? _attributeCalls() => null;

List<String> _mixedAttributes() => [
  for (var i = 0; i < _groups; i++) ...[
    'DATA-SRC=" /pages/first-$i.webp?x=1&amp;y=2 " '
        'data-lazy-src="/wrong-lazy-$i.jpg" src="/wrong-src-$i.jpg"',
    'data-lazy-src=" https://cdn.fixture.invalid/lazy-$i.jpg " '
        'src="/wrong-lazy-src-$i.jpg"',
    'src="/pages/normal-$i.png"',
    'data-src="data:image/png;base64,ABCD" '
        'data-lazy-src="/wrong-data-lazy-$i.jpg" src="/wrong-data-src-$i.jpg"',
    'data-src="/pages/first-$i.webp?x=1&amp;y=2" '
        'src="/wrong-duplicate-$i.jpg"',
    'data-lazy-src="/logo-rejected-$i.png" src="/wrong-logo-$i.jpg"',
    'alt="source-free-$i"',
    'data-src="/pages/asset-$i.SVG" src="/wrong-svg-$i.jpg"',
  ],
];

List<String> _mixedUrls() => [
  for (var i = 0; i < _groups; i++) ...[
    '$_source/pages/first-$i.webp?x=1&y=2',
    'https://cdn.fixture.invalid/lazy-$i.jpg',
    '$_source/pages/normal-$i.png',
  ],
];

String _html(String shape, List<String> attributes) {
  final result = StringBuffer(
    '<html><body><img data-src="/outside-reader.png">',
  );
  if (shape == 'madara') {
    result.write('<div class="reading-content">');
    for (final attrs in attributes) {
      // The original Madara parser consumes only the first image per
      // page-break, even when that first image has no usable source.
      result.write(
        '<div class="page-break"><img $attrs>'
        '<img data-src="/ignored-second-image.png"></div>',
      );
    }
    result.write('</div>');
  } else {
    result.write('<article><section class="entry-content">');
    for (final attrs in attributes) {
      result.write('<p><img $attrs></p>');
    }
    result.write(
      '</section><footer><img data-src="/ignored-footer.png">'
      '</footer></article>',
    );
  }
  result.write('<img data-src="/outside-reader-end.png"></body></html>');
  return result.toString();
}

void _check(
  String phase,
  String html,
  List<String> expectedUrls, {
  required int stockCalls,
  required int candidateCalls,
}) {
  final before = _attributeCalls();
  final pages = parseMangaLekPages(html: html, chapterUrl: _chapter);
  final after = _attributeCalls();
  final actual = [
    for (final page in pages)
      {
        'index': page.index,
        'imageUrl': page.imageUrl,
        'headers': page.headers,
      },
  ];
  expect(actual, [
    for (var i = 0; i < expectedUrls.length; i++)
      {
        'index': i,
        'imageUrl': expectedUrls[i],
        'headers': {'Referer': _chapter},
      },
  ]);
  expect(pages, hasLength(expectedUrls.length));
  // The parser still gives each page its own mutable header map.
  if (pages.length > 1) {
    expect(pages.first.headers, isNot(same(pages[1].headers)));
  }
  if (before != null && after != null) {
    final calls = after - before;
    expect(calls, _stock ? stockCalls : candidateCalls, reason: phase);
    final digest = sha256.convert(utf8.encode(jsonEncode(actual))).toString();
    final count = pages.length;
    debugPrintSynchronously(
      'MANGALEK_IMAGE_ATTR_WORK stock=$_stock phase=$phase '
      'probes=$calls pages=$count dto_sha=$digest',
    );
  }
}

void main() {
  for (final shape in ['madara', 'article']) {
    test('real $shape reader parser avoids unused alias scans', () {
      _check(
        shape,
        _html(shape, _mixedAttributes()),
        _mixedUrls(),
        stockCalls: 24 * _groups,
        candidateCalls: 14 * _groups,
      );
    });
  }

  test('keeps historical suffix matching, blank and rejected alias priority', () {
    const attrs = [
      'x-data-src="/pages/suffix.jpg" src="/must-not-win-1.jpg"',
      'DATA-LAZY-SRC="https://cdn.fixture.invalid/lazy.jpg" '
          'src="/must-not-win-2.jpg"',
      // The old "src" regex matches the suffix of data-src first.
      // Blank preferred aliases do not imply the later src tag wins.
      'data-src="" data-lazy-src=" " src="/must-not-win-3.jpg"',
      'data-src=" " data-lazy-src="/pages/afterblank.jpg" '
          'src="/must-not-win-4.jpg"',
      'data-src="data:image/png;base64,ABCD" src="/must-not-win-5.jpg"',
      'data-src="/avatar-image.png" src="/must-not-win-6.jpg"',
      'data-src="https://cdn.fixture.invalid/gravatar.jpg" '
          'src="/must-not-win-7.jpg"',
      'data-src="/pages/emoji-card.png" src="/must-not-win-8.jpg"',
      'src="/pages/plain.webp"',
      'data-src="/pages/suffix.jpg" src="/must-not-win-10.jpg"',
    ];
    _check(
      'edge',
      _html('article', attrs),
      const [
        '$_source/pages/suffix.jpg',
        'https://cdn.fixture.invalid/lazy.jpg',
        '$_source/pages/afterblank.jpg',
        '$_source/pages/plain.webp',
      ],
      stockCalls: 30,
      candidateCalls: 16,
    );
  });

  test('wholly rejected Madara candidates still fall through to the article', () {
    const html = '''
<html><body>
  <div class="page-break">
    <img data-src="data:image/png;base64,ABCD" src="/not-a-page.png">
  </div>
  <div class="page-break"><img src="/logo.png"></div>
  <article><div class="entry-content">
    <img data-lazy-src="/pages/recovered-lazy.png">
    <img src="/pages/recovered-src.png">
  </div>
  <footer><img src="/ignored-footer.png"></footer>
  </article>
</body></html>
''';
    _check(
      'fallback',
      html,
      const [
        '$_source/pages/recovered-lazy.png',
        '$_source/pages/recovered-src.png',
      ],
      stockCalls: 12,
      candidateCalls: 9,
    );
  });
}
