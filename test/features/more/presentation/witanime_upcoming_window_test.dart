import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/features/more/presentation/coming_soon_screen.dart';
import 'package:animewitcher/features/more/presentation/more_catalog_card.dart';
import 'package:animewitcher/shared/widgets/catalog_page.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Feed {
  _Feed({this.artwork = true});
  final bool artwork;
  final calls = <Uri>[];
  int? failingPage;
  bool breakNext = false;
  bool changePrefix = false;

  String card(
    int index, {
    String? label,
    bool poster = true,
    bool movie = false,
  }) {
    final name = label ?? 'عنوان $index';
    final type = movie ? 'movie' : 'anime';
    return '<a href="/$type/show-$index"><h3>$name</h3>'
        '${artwork && poster ? '<img src="https://fixture.invalid/cover-$index.webp">' : ''}'
        '<span><svg></svg>٨.٢</span></a>';
  }

  String markup(int page) {
    final start = 30 * (page - 1);
    final stop = page < 3 ? start + 30 : start + 35;
    final rows = <String>[
      if (page > 1) card(start - 3, label: 'Retired metadata'),
      if (page == 1 && changePrefix) card(607),
      for (var index = start; index < stop; index++) ...[
        if (index == 2 || index == 35) card(index, poster: false),
        card(index, movie: index == 68),
      ],
      '<nav><h2>الأعلى تقييمًا</h2>${card(999)}</nav>',
      '<a href="/anime/missing-title"><img></a>',
      '<a href="/watch/show-99/1"><h3>ليس عملًا</h3></a>',
      '<a href="http://fixture.invalid/anime/spam"><h3>Invalid</h3></a>',
    ].join();
    final next = switch (page) {
      1 => breakNext ? '/browse/page/5' : '/browse/page/2?bad=ignored',
      2 => '/browse?page=3&bad=ignored',
      _ => null,
    };
    return '<main><div data-catalog-results>$rows</div>'
        '${next == null ? '' : '<a rel="next" href="$next">More</a>'}</main>';
  }

  WitanimeProvider provider() => WitanimeProvider((uri, {cancelToken}) async {
    calls.add(uri);
    final page = uri.path.startsWith('/browse/page/')
        ? int.parse(uri.pathSegments.last)
        : int.parse(uri.queryParameters['page'] ?? '1');
    if (page == failingPage) throw const FormatException('Unavailable body');
    // Later provider requests run inside a widget pump after awaiting
    // earlier pages. Keep these assertions synchronous in that callback.
    expectSync(uri.host, 'witanime.site');
    expectSync(uri.queryParameters, {
      'status': 'upcoming',
      if (page == 3) 'page': '3',
    });
    return markup(page);
  });
}

class _OverrideSearchProjection extends WitanimeProvider {
  _OverrideSearchProjection()
    : super((uri, {cancelToken}) async => throw StateError('Unexpected $uri'));

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async => ProviderMediaPage(
    items: [
      MultimediaItem(title: 'Override $offset', url: 'work', posterUrl: ''),
    ],
    nextOffset: offset + 1,
    hasMore: false,
  );
}

Future<ProviderMediaPage> _original(
  WitanimeProvider provider,
  int offset,
) async {
  final page = await provider.searchPage(
    '',
    const ProviderSearchFilters(statuses: {'upcoming'}),
    offset: offset,
  );
  return ProviderMediaPage(
    items: page.items
        .map((item) => item.copyWith(status: ShowStatus.upcoming))
        .toList(),
    nextOffset: page.nextOffset,
    hasMore: page.hasMore,
  );
}

List<Object?> _projection(ProviderMediaPage page) => [
  page.nextOffset,
  page.hasMore,
  for (final item in page.items) item.toJson(),
];

const _boundaryKey = ValueKey('upcoming-window-raster');

Future<String> _raster(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_boundaryKey),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final pixels = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return sha256
          .convert(
            pixels.buffer.asUint8List(
              pixels.offsetInBytes,
              pixels.lengthInBytes,
            ),
          )
          .toString();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  test('Witanime upcoming materialization preserves complete offset rows', () async {
    final stockFeed = _Feed();
    final candidateFeed = _Feed();
    final stock = stockFeed.provider();
    final candidate = candidateFeed.provider();

    Future<ProviderMediaPage> matched(int offset) async {
      final a = await _original(stock, offset);
      final b = await candidate.getUpcomingPage(offset: offset);
      expect(_projection(b), _projection(a), reason: 'offset $offset');
      expect(candidateFeed.calls, stockFeed.calls);
      return b;
    }

    final first = await matched(0);
    expect(first.nextOffset, 30);
    expect(first.items[2].posterUrl, contains('cover-2'));
    expect(first.items.map((i) => i.title), isNot(contains('عنوان 999')));
    expect(first.items.map((i) => i.score).toSet(), {8.2});
    final second = await matched(30);
    expect(second.items.length, 30);
    expect(second.items[5].posterUrl, contains('cover-35'));
    expect(second.items.first.title, 'عنوان 30');
    final thirdRequestStart = stockFeed.calls.length;
    final third = await matched(60);
    expect(third.items.length, 30);
    expect(third.items[8].contentType, MultimediaContentType.movie);
    expect(third.hasMore, true);
    expect(
      candidateFeed.calls
          .skip(thirdRequestStart)
          .map((uri) => '${uri.path}?${uri.query}'),
      [
        '/browse?status=upcoming',
        '/browse/page/2?status=upcoming',
        '/browse?status=upcoming&page=3',
      ],
    );
    final short = await matched(90);
    expect(short.nextOffset, 95);
    expect(short.hasMore, false);
    expect(short.items.length, 5);
    final beyond = await matched(300);
    expect(beyond.nextOffset, 300);
    expect(beyond.items, isEmpty);
    await matched(-5);
    await matched(34);

    stockFeed.changePrefix = candidateFeed.changePrefix = true;
    final shifted = await matched(30);
    expect(shifted.items.first.title, 'عنوان 29');
    stockFeed.breakNext = candidateFeed.breakNext = true;
    final badNext = await matched(45);
    expect(badNext.items, isEmpty);
    expect(badNext.hasMore, false);
    stockFeed.breakNext = candidateFeed.breakNext = false;
    stockFeed.failingPage = candidateFeed.failingPage = 2;
    await expectLater(_original(stock, 30), throwsFormatException);
    await expectLater(
      candidate.getUpcomingPage(offset: 30),
      throwsFormatException,
    );
    expect(candidateFeed.calls, stockFeed.calls);
    stockFeed.failingPage = candidateFeed.failingPage = null;
    await matched(30);
    final override = await _OverrideSearchProjection().getUpcomingPage(
      offset: 30,
    );
    expect(override.items.single.title, 'Override 30');
    expect(override.items.single.status, ShowStatus.upcoming);
    expect(override.nextOffset, 31);
    debugPrint(
      'WITANIME_UPCOMING_WINDOW offset_rows=95 parity_requests=${candidateFeed.calls.length}',
    );
  });

  for (final width in [390.0, 1260.0]) {
    testWidgets('Arabic Coming Soon keeps paging and retry at width $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final feed = _Feed(artwork: false);
      final provider = feed.provider();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [activeProviderProvider.overrideWithValue(provider)],
          child: const RepaintBoundary(
            key: _boundaryKey,
            child: MaterialApp(
              home: Directionality(
                textDirection: TextDirection.rtl,
                child: ComingSoonScreen(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('القادم قريبًا'), findsOneWidget);
      expect(find.text('عنوان 0'), findsWidgets);
      expect(feed.calls, hasLength(1));
      CatalogBody body() =>
          tester.widget<CatalogBody>(find.byType(CatalogBody));
      expect(body().itemCount, 30);
      final firstPixels = await _raster(tester);
      final grids = find.byType(GridView);
      expect(grids, findsOneWidget);
      final position = tester
          .state<ScrollableState>(
            find.descendant(of: grids, matching: find.byType(Scrollable)).first,
          )
          .position;
      int page(Uri uri) => uri.path.endsWith('/2')
          ? 2
          : (uri.queryParameters['page'] == '3' ? 3 : 1);

      feed.failingPage = 2;
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(feed.calls.map(page), [1, 1, 2]);
      // The failed append adds a footer cell. Follow it to the new bottom,
      // just like the visible route; the old scroll extent leaves it clipped.
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      final retry = find
          .byWidgetPredicate(
            (widget) =>
                widget is IconButton && widget.tooltip == 'إعادة المحاولة',
          )
          .hitTestable();
      expect(retry, findsOneWidget);
      feed.failingPage = null;
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(feed.calls.map(page), [1, 1, 2, 1, 2]);
      expect(position.pixels, greaterThan(0));
      expect(body().itemCount, 60);
      expect(body().footer, CatalogFooter.continuation);
      final secondPixels = await _raster(tester);

      // Scroll through the loaded append, stopping outside the next-request
      // threshold. A deep provider request is guarded separately above.
      final beforeScroll = position.pixels;
      position.jumpTo(position.maxScrollExtent - 600);
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(beforeScroll));
      expect(feed.calls.map(page), [1, 1, 2, 1, 2]);
      final visible = tester.widgetList<MoreCatalogCard>(
        find.byType(MoreCatalogCard).hitTestable(),
      );
      expect(visible, isNotEmpty);
      expect(visible.any((card) => card.index >= 30), isTrue);
      final indices = visible.map((card) => card.index).toList();
      expect(indices, [...indices]..sort());
      for (final card in visible) {
        expect(card.item.title, 'عنوان ${card.index}');
      }
      expect(
        visible.every((card) => card.item.status == ShowStatus.upcoming),
        isTrue,
      );
      expect(tester.takeException(), isNull);
      final thirdPixels = await _raster(tester);

      // Moving into the threshold loads each remaining window without
      // skipping an offset. Only the short final window removes the footer.
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(feed.calls.map(page), [1, 1, 2, 1, 2, 1, 2, 3]);
      expect(body().itemCount, 90);
      expect(body().footer, CatalogFooter.continuation);

      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(feed.calls.map(page), [1, 1, 2, 1, 2, 1, 2, 3, 1, 2, 3]);
      expect(body().itemCount, 95);
      expect(body().footer, CatalogFooter.none);
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(feed.calls, hasLength(11));
      expect(tester.takeException(), isNull);
      debugPrint(
        'WITANIME_UPCOMING_ROUTE width=${width.toInt()} '
        'requests=${feed.calls.map(page).join(',')} '
        'rgba=$firstPixels,$secondPixels,$thirdPixels',
      );
    });
  }
}
