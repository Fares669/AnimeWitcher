import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

const _query = 'Fixture catalogue';
const _filters = ProviderSearchFilters();
const _homeShelf = 'أحدث الأفلام';

class _Feed {
  _Feed({this.pageCount = 3, this.lastCount = 35, this.duplicates = false});
  final int pageCount, lastCount;
  final bool duplicates;
  final calls = <Uri>[];
  final tokens = <CancelToken?>[];
  bool changePrefix = false;
  bool breakNext = false;
  int? failingPage;
  int? cancelledPage;

  String card(int index, {String? label, bool poster = true}) {
    final kind = index == 68 ? 'movie' : 'anime';
    return '<a href="/$kind/show-$index"><h3>${label ?? 'عنوان $index'}</h3>'
        '${poster ? '<img src="/posters/cover-$index.webp">' : ''}'
        '<span><svg></svg>٨.٢</span></a>';
  }

  String markup(int page) {
    final start = (page - 1) * 30;
    final count = page == pageCount ? lastCount : 30;
    final rows = <String>[
      if (duplicates && page > 1) card(start - 3, label: 'Retired metadata'),
      if (changePrefix && page == 1) card(607),
      for (var i = start; i < start + count; i++) ...[
        if (duplicates && (i == 2 || i == 35)) card(i, label: 'Missing poster', poster: false),
        card(i),
      ],
      if (duplicates) ...[
        '<nav><h2>الأعلى تقييمًا</h2>${card(999)}</nav>',
        '<section><h2>قد يعجبك أيضًا</h2>${card(998)}</section>',
        '<a href="/anime/missing-title"><img></a>',
        '<a href="/watch/show-99/1"><h3>Not a work</h3></a>',
        '<a href="https://unrelated.invalid/anime/spam"><h3>Invalid</h3></a>',
      ],
    ].join();
    final next = page == pageCount ? null : breakNext && page == 1
        ? '/search/page/5' : page.isOdd ? '/search?page=${page + 1}&bad=ignored'
        : '/search/page/${page + 1}?bad=ignored';
    return '<main><section><h2>$_homeShelf</h2><div data-catalog-results>$rows</div></section>'
      '${next == null ? '' : '<a rel="next" href="$next">More</a>'}</main>';
  }

  WitanimeProvider provider() => WitanimeProvider((uri, {cancelToken}) async {
    calls.add(uri);
    tokens.add(cancelToken);
    final inPath = uri.path.startsWith('/search/page/');
    final page = inPath ? int.parse(uri.pathSegments.last) : int.parse(uri.queryParameters['page'] ?? '1');
    expect(uri.host, 'witanime.site');
    expect(uri.queryParameters, {'q': _query, if (!inPath && page > 1) 'page': '$page'});
    if (page == failingPage) throw const FormatException('Unavailable body');
    if (page == cancelledPage) {
      cancelToken!.cancel('Fixture cancellation');
      throw cancelToken.cancelError!;
    }
    return markup(page);
  });
}

List<Map<String, dynamic>> _cards(Iterable<MultimediaItem> items) => items.map((item) => item.toJson()).toList();

void main() {
  test('same three search pages allocate only selected window models', () async {
    final fullFeed = _Feed();
    final selectedFeed = _Feed();
    final full = fullFeed.provider();
    final selected = selectedFeed.provider();
    final baseline = await full.searchPage(_query, _filters, limit: 95);
    final window = await selected.searchPage(_query, _filters, offset: 60, limit: 30);
    expect(baseline.items, hasLength(95));
    expect(window.items, hasLength(30));
    expect(_cards(window.items), _cards(baseline.items.skip(60).take(30)));
    expect(window.nextOffset, 90);
    expect(window.hasMore, isTrue);
    expect(selectedFeed.calls, fullFeed.calls);
    expect(selectedFeed.calls, hasLength(3));
    expect(full.debugCatalogMaterializations, 95);
    expect(selected.debugCatalogMaterializations, 30);
    debugPrint('WITANIME_WINDOW same 3 prefix pages: ${full.debugCatalogMaterializations} -> ${selected.debugCatalogMaterializations} actual card constructions');
  });

  test('deep catalogue search preserves ten prefix requests but projects 30 of 300 cards', () async {
    final feed = _Feed(pageCount: 10, lastCount: 30);
    final oldProjection = <MultimediaItem>[];
    for (var page = 1; page <= 10; page++) {
      final body = feed.markup(page);
      final wholePage = WitanimeProvider((uri, {cancelToken}) async => body);
      final home = await wholePage.getHome();
      expect(home.keys, [_homeShelf]);
      expect(home[_homeShelf], hasLength(30));
      oldProjection.addAll(home[_homeShelf]!);
    }
    final provider = feed.provider();
    final selected = await provider.searchPage(_query, _filters, offset: 270, limit: 30);
    expect(oldProjection, hasLength(300));
    expect(provider.debugCatalogMaterializations, 30);
    expect(_cards(selected.items), _cards(oldProjection.skip(270)));
    expect(selected.nextOffset, 300);
    expect(selected.hasMore, isFalse);
    expect(feed.calls, hasLength(10));
    expect(feed.calls.map((uri) => uri.path.startsWith('/search/page/') ? int.parse(uri.pathSegments.last) : int.parse(uri.queryParameters['page'] ?? '1')), List<int>.generate(10, (i) => i + 1));
    debugPrint('WITANIME_WINDOW 10 prefix pages: ${oldProjection.length} old full-projection models -> ${provider.debugCatalogMaterializations} selected models, same required 10 pages');
  });

  test('catalogue window retains duplicates, identity, exact offsets, failure and cancellation', () async {
    final feed = _Feed(duplicates: true);
    final provider = feed.provider();
    final full = await provider.searchPage(_query, _filters, limit: 100);
    expect(full.items, hasLength(95));
    expect(full.items[2].title, 'عنوان 2');
    expect(full.items[2].posterUrl, contains('cover-2'));
    expect(full.items[27].title, 'عنوان 27');
    expect(full.items[35].posterUrl, contains('cover-35'));
    expect(full.items[68].contentType, MultimediaContentType.movie);
    expect(full.items.map((item) => item.score).toSet(), {8.2});
    expect(full.items.map((item) => item.status).toSet(), {ShowStatus.ongoing});
    expect(full.items.map((item) => item.title), isNot(contains('عنوان 999')));
    expect(full.items.map((item) => item.title), isNot(contains('عنوان 998')));
    for (final (offset, limit) in [(-5, 30), (0, 0), (25, 10), (30, 30), (60, 30), (90, 30), (300, 30)]) {
      final start = offset.clamp(0, full.items.length);
      final end = (start + limit.clamp(1, 100)).clamp(start, full.items.length);
      final window = await provider.searchPage(_query, _filters, offset: offset, limit: limit);
      expect(_cards(window.items), _cards(full.items.sublist(start, end)), reason: 'offset $offset, limit $limit');
      expect(window.nextOffset, offset > full.items.length ? offset : end);
      expect(window.hasMore, end < full.items.length);
    }
    final step = await provider.searchPage(_query, _filters, offset: 25, limit: 10);
    expect(step.items[2].title, 'عنوان 27');
    feed.changePrefix = true;
    final shifted = await provider.searchPage(_query, _filters, offset: 30, limit: 30);
    expect(shifted.items.first.title, 'عنوان 29');
    feed.changePrefix = false;
    feed.breakNext = true;
    final invalidNext = await provider.searchPage(_query, _filters, offset: 45, limit: 30);
    expect(invalidNext.items, isEmpty);
    expect(invalidNext.nextOffset, 45);
    expect(invalidNext.hasMore, isFalse);
    feed.breakNext = false;
    feed.failingPage = 2;
    await expectLater(provider.searchPage(_query, _filters, offset: 30, limit: 30), throwsFormatException);
    feed.failingPage = null;
    feed.cancelledPage = 2;
    final token = CancelToken();
    final before = feed.calls.length;
    await expectLater(provider.searchPage(_query, _filters, offset: 30, limit: 30, cancelToken: token), throwsA(isA<DioException>().having(CancelToken.isCancel, 'isCancel', isTrue)));
    expect(feed.calls.skip(before), hasLength(2));
    expect(feed.tokens.skip(before), everyElement(same(token)));
    feed.cancelledPage = null;
    final freshToken = CancelToken();
    final fresh = await provider.searchPage(_query, _filters, offset: 30, limit: 30, cancelToken: freshToken);
    expect(_cards(fresh.items), _cards(full.items.skip(30).take(30)));
    expect(feed.tokens.last, same(freshToken));
  });
}
