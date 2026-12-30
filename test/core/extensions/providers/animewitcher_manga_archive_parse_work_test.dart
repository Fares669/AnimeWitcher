import 'dart:convert';

import 'package:animewitcher/core/account/firestore_rest_client.dart' show FirestoreValueCodec;
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

import 'firestore_wire_fixture.dart';

const _stock = bool.fromEnvironment('AW_MANGA_ARCHIVE_PARSE_STOCK');
const _url = 'https://animewitcher.com/manga/m1';
const _source = 'https://mangalik.net/manga/manga-one/';
const _sourcePath = '/manga/manga-one/';
const _archive = '/tag/manga-one/';
const _page2 = '${_archive}page/2/';
const _page3 = '${_archive}page/3/';
const _mirrors = ['mangalik.net', 'manga-leko.net', 'lekmanga.online', 'like-manga.net', 'lekmanga.site', 'manga-leko.site'];

String _link(int n, {String suffix = '', bool duplicate = false}) => '<article><h2><a href="/manga-one-$n$suffix/">${duplicate ? 'Later duplicate' : 'Manga One'} الفصل $n مترجم</a></h2></article>';
String _body(int page) => switch (page) {
  1 => '''<main>
${[for (var n = 100; n >= 61; n--) _link(n)].join()}
${_link(100, suffix: '-late', duplicate: true)}
<a href="https://mangalik.net/manga-one-900/">Wrong host 900 مترجم</a>
<a href="/other-story-999/">Other title 999 مترجم</a>
<a class="next page-numbers" href="$_page2">Next</a></main>''',
  2 => '''<main>
${_link(61, suffix: '-reissued', duplicate: true)}
<a href="/manga-one-60-5/">Manga One الفصل 60,5 مترجم</a>
${[for (var n = 60; n >= 21; n--) _link(n)].join()}
<a rel="next" href="$_page3">Next</a></main>''',
  3 => '''<main>
${_link(21, suffix: '-reissued', duplicate: true)}
${[for (var n = 20; n >= 1; n--) _link(n)].join()}
<a rel="next" href="$_archive">Already visited</a></main>''',
  _ => throw StateError('Unknown fixture page'),
};

MangaChapter _expected(int n) => MangaChapter(id: 'manga-one-$n', mangaId: 'm1',
  url: 'https://manga-leko.net/manga-one-$n/', name: 'Manga One الفصل $n مترجم', number: n.toDouble());
List<MangaChapter> _expectedAll() => [
  for (var n = 100; n >= 61; n--) _expected(n),
  const MangaChapter(id: 'manga-one-60-5', mangaId: 'm1', url: 'https://manga-leko.net/manga-one-60-5/', name: 'Manga One الفصل 60,5 مترجم', number: 60.5),
  for (var n = 60; n >= 1; n--) _expected(n),
];
List<Map<String, Object?>> _json(Iterable<MangaChapter> rows) => rows.map((chapter) => chapter.toJson()).toList();

class _Fixture {
  _Fixture() {
    adapter = FirestoreWireAdapter(_respond);
    dio = Dio()..httpClientAdapter = adapter;
    provider = AnimeWitcherNativeProvider(dio, SettingsRepository(StorageService()));
  }
  late final FirestoreWireAdapter adapter;
  late final Dio dio;
  late final AnimeWitcherNativeProvider provider;
  final trace = <String>[];

  ResponseBody _jsonWire(Object data) => ResponseBody.fromString(jsonEncode(data), 200,
    headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});
  ResponseBody _htmlWire(String data, {int status = 200}) => ResponseBody.fromString(data, status,
    headers: {Headers.contentTypeHeader: ['text/html; charset=utf-8']});

  ResponseBody _respond(RequestOptions request) {
    final uri = request.uri;
    expect(request.headers['Authorization'], isNull);
    if (uri.host == 'firestore.googleapis.com') {
      if (uri.path.endsWith('/documents/manga_list/m1/chapters_summery/summery')) {
        expect(request.method, 'GET');
        trace.add('summary');
        return _jsonWire({'fields': <String, dynamic>{}});
      }
      if (uri.path.endsWith('/documents/manga_list/m1:runQuery')) {
        expect(request.method, 'POST');
        expect(request.data, {'structuredQuery': {'from': [{'collectionId': 'chapters'}]}});
        trace.add('query');
        return _jsonWire(<Object?>[]);
      }
      expect(uri.path, endsWith('/documents/manga_list/m1'));
      expect(request.method, 'GET');
      trace.add('details');
      return _jsonWire({'fields': FirestoreValueCodec.encodeFields({'name': 'Manga One', 'mangalek_page_url': _source})});
    }
    expect(_mirrors, contains(uri.host));
    expect(request.method, 'GET');
    expect(request.responseType, ResponseType.plain);
    expect(request.headers['Accept'], 'text/html,application/xhtml+xml');
    expect(request.headers['Referer'], 'https://${uri.host}/');
    expect(uri.query, isEmpty);
    trace.add('${uri.host}${uri.path}');
    if (uri.path == _sourcePath) return _htmlWire('<html><main>Archive has moved</main></html>');
    if (uri.path == _archive) {
      if (uri.host == 'manga-leko.net') return _htmlWire('<main><a href="/other-story-999/">Other story 999</a></main>');
      expect(uri.host, 'mangalik.net');
      return _htmlWire(_body(1));
    }
    if (uri.path == _page2) {
      if (uri.host == 'manga-leko.net') return _htmlWire('Not found', status: 404);
      expect(uri.host, 'mangalik.net');
      return _htmlWire(_body(2));
    }
    expect(uri.path, _page3);
    expect(uri.host, 'manga-leko.net');
    return _htmlWire(_body(3));
  }
}

void main() {
  test('manga archive reuses the accepted parse without changing mirror requests or chapter order', () async {
    final f = _Fixture();
    addTearDown(f.dio.close);
    final chapters = await f.provider.getMangaChapters(_url);
    final actual = _json(chapters);
    expect(actual, _json(_expectedAll()));
    expect(chapters, hasLength(101));
    expect(chapters.map((c) => c.number).toSet(), hasLength(101));
    expect(chapters.first.id, 'manga-one-100');
    expect(chapters.last.id, 'manga-one-1');
    expect(chapters.map((c) => Uri.parse(c.url).host), everyElement('manga-leko.net'));
    expect(f.trace, ['summary', 'query', 'details',
      for (final host in _mirrors) '$host$_sourcePath',
      'manga-leko.net$_archive', 'mangalik.net$_archive',
      'manga-leko.net$_page2', 'mangalik.net$_page2',
      'manga-leko.net$_page3',
    ]);
    expect(f.adapter.requests, hasLength(14));
    final parses = f.provider.debugMangaArchiveChapterParses;
    expect(parses, _stock ? 7 : 4);
    expect(() => chapters.add(_expected(999)), throwsUnsupportedError);
    expect(_json(await f.provider.getMangaChapters(_url)), actual);
    expect(f.adapter.requests, hasLength(14));
    expect(f.provider.debugMangaArchiveChapterParses, parses);
    debugPrintSynchronously('MANGA_ARCHIVE_PARSE stock=$_stock chapters=${chapters.length} parses=$parses requests=${f.adapter.requests.length} json_sha=${sha256.convert(utf8.encode(jsonEncode(actual)))}');
  });
}
