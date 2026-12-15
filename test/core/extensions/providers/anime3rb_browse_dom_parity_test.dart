import 'dart:convert';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_provider.dart';
import 'package:animewitcher/features/home/presentation/view_all_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/test_fonts.dart';

String _ordinary(String slug, {String poster = '', String? label}) =>
    '''
<div class="title-card">
  <a href="/titles/$slug"><img src="$poster"></a>
  <h2 class="title-name">${label ?? slug}</h2>
</div>''';

String _firstPage(bool useGrid) =>
    '''
<html><body class="genres">
<div class="${useGrid ? 'titles-list' : 'without-grid'}">
  <div class="title-card"><h2>لا يوجد رابط</h2></div>
  <div class="title-card">
    <a href="http://example.invalid/titles/blocked">unsuitable first match</a>
    <a href="/titles/fallback">لا تستخدم هذا الرابط</a><h2>لا تظهر</h2>
  </div>
  <div class="title-card">
    <a href="/titles/no-label">لا يظهر</a><h3>   </h3><h2>لا تستخدم هذا العنوان</h2>
  </div>
  <div class="title-card">
    <a href="/titles/category-first"><img data-src="/a.webp" src="/ignored.jpg" alt="لا تستخدم النص البديل"></a>
    <h3>العنوان الأول</h3><h2 class="title-name">لا تقدم عنوان الدرجة الثانية</h2>
    <div class="genres"><span>أكشن <span>داخلي</span></span><div class="genres"><span>مغامرة</span></div></div>
    <p><span class="badge">التقييم ٨.٣</span><span class="badge">۱۲ حلقة</span></p>
    <p class="synopsis"> الوصف  الأول </p><p class="synopsis">لا تستخدم الثاني</p>
    <div><span class="badge">خريف ٢٠٢٦</span><span class="badge">التقييم ١</span><span class="not-badge">1980</span></div>
  </div>
  ${_ordinary('duplicate', label: 'النسخة بلا بوستر')}
  <div class="title-card">
    <a href="/titles/outer">رابط خارجي للبطاقة</a>
    <div class="title-card">
      <a href="/titles/inner"><img src="/inner.webp" alt="اسم الصورة"></a>
      <h3>   </h3><h2>لا تقدم هذا العنوان</h2>
      <div class="genres"><span>داخلي</span></div>
    </div>
  </div>
  ${_ordinary('duplicate', poster: '/duplicate.webp', label: 'النسخة مع بوستر')}
  ${_ordinary('duplicate', poster: '/later.webp', label: 'لا تقدم النسخة المتأخرة')}
  ${[for (var index = 0; index < 16; index++) _ordinary('extra-$index')].join()}
</div>
<nav aria-label="Pagination Navigation"><a rel="next" href="?page=2">التالي</a></nav>
</body></html>''';

const _filters = ProviderSearchFilters(years: {'2026'});

void main() {
  test('browse preserves DOM ordering, fallback, malformed and nested cards', () async {
    final results = <Object>[];
    for (final useGrid in [true, false]) {
      final requests = <Uri>[];
      final token = CancelToken();
      final provider = Anime3rbProvider((
        uri, {
        headers = const {},
        cancelToken,
      }) async {
        expect(cancelToken, same(token));
        expect(headers, isEmpty);
        requests.add(uri);
        return _firstPage(useGrid);
      });
      final page = await provider.searchPage(
        '',
        _filters,
        limit: 3,
        cancelToken: token,
      );
      expect(requests.map((it) => it.path), ['/titles/list']);
      expect(
        requests.single.queryParameters,
        containsPair('year', '2026-2026'),
      );
      expect(page.items.map((it) => it.url), [
        'https://anime3rb.com/titles/category-first',
        'https://anime3rb.com/titles/duplicate',
        'https://anime3rb.com/titles/outer',
      ]);
      final [first, duplicate, nested] = page.items;
      expect(first.title, 'العنوان الأول');
      expect(first.posterUrl, 'https://anime3rb.com/a.webp');
      expect(first.description, 'الوصف الأول');
      expect(first.score, 8.3);
      expect(first.year, 2026);
      expect(first.episodeBadge, '12 حلقة');
      expect(first.tags, [
        'أكشن داخلي',
        'داخلي',
        'مغامرة',
        'التقييم ٨.٣',
        '۱۲ حلقة',
        'خريف ٢٠٢٦',
        'التقييم ١',
        '1980',
      ]);
      expect(duplicate.title, 'النسخة مع بوستر');
      expect(duplicate.posterUrl, 'https://anime3rb.com/duplicate.webp');
      expect(nested.title, 'اسم الصورة');
      expect(nested.posterUrl, 'https://anime3rb.com/inner.webp');
      expect(nested.tags, ['داخلي']);
      expect(page.nextOffset, 3);
      expect(page.hasMore, isTrue);
      results.add([
        requests.map((it) => it.toString()).toList(),
        page.nextOffset,
        page.hasMore,
        [for (final item in page.items) item.toJson()],
      ]);
    }
    expect(results.first, results.last);
    print(
      'ANIME3RB_BROWSE_PARITY dom=${sha256.convert(utf8.encode(jsonEncode(results)))}',
    );
  });

  test('browse preserves absolute request offsets, dedup and pagination', () async {
    final requests = <int>[];
    final provider = Anime3rbProvider((
      uri, {
      headers = const {},
      cancelToken,
    }) async {
      final page = int.parse(uri.queryParameters['page'] ?? '1');
      requests.add(page);
      return switch (page) {
        1 => _firstPage(true),
        2 =>
          '<body>${_ordinary('extra-15')}${_ordinary('new-2')}'
              '<nav aria-label="Pagination Navigation"><a href="?year=2026-2026&page=3">التالي</a></nav></body>',
        3 =>
          '<body>${_ordinary('new-2')}${_ordinary('new-3')}'
              '<nav aria-label="Pagination Navigation"><a rel="next" href="?page=4">التالي</a></nav></body>',
        _ => '<body>${_ordinary('unexpected')}</body>',
      };
    });
    final page = await provider.searchPage('', _filters, offset: 19, limit: 20);
    expect(requests, [1, 2, 3]);
    expect(page.items.map((it) => it.title), ['extra-15', 'new-2', 'new-3']);
    expect(page.nextOffset, 22);
    expect(page.hasMore, isTrue);
    print(
      'ANIME3RB_BROWSE_PARITY pagination=${sha256.convert(utf8.encode(jsonEncode([
        requests,
        page.nextOffset,
        page.hasMore,
        [for (final item in page.items) item.toJson()],
      ])))}',
    );
  });

  test('empty and canceled browse retain request and error behavior', () async {
    final fixtureToken = CancelToken();
    final canceled = CancelToken()..cancel('offline fixture');
    final requests = <Uri>[];
    final provider = Anime3rbProvider((
      uri, {
      headers = const {},
      cancelToken,
    }) async {
      requests.add(uri);
      if (cancelToken?.isCancelled ?? false) throw cancelToken!.cancelError!;
      expect(cancelToken, same(fixtureToken));
      return '<body><div class="titles-list"><div>No cards</div></div>'
          '<nav aria-label="Pagination Navigation"><a rel="next" href="?page=2">التالي</a></nav></body>';
    });
    final page = await provider.searchPage(
      '',
      _filters,
      offset: 0,
      limit: 20,
      cancelToken: fixtureToken,
    );
    expect(page.items, isEmpty);
    expect(page.nextOffset, 0);
    expect(page.hasMore, isFalse);
    expect(requests, hasLength(1));
    await expectLater(
      provider.searchPage('', _filters, offset: 20, cancelToken: canceled),
      throwsA(
        isA<DioException>().having(
          (e) => e.type,
          'type',
          DioExceptionType.cancel,
        ),
      ),
    );
    expect(requests, hasLength(2));
    expect(requests.last.queryParameters, containsPair('page', '2'));
    print('ANIME3RB_BROWSE_PARITY empty=1 canceled=1');
  });

  for (final width in [390.0, 1260.0]) {
    testWidgets('Arabic View All uses live provider result at width $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(TestFonts.loadWalkthroughFonts);
      final requestPaths = <Uri>[];
      final opened = <MultimediaItem>[];
      final loaded = <int>[];
      const title = 'آخر الأنميات المضافة';
      const pageKey = ValueKey<String>('anime3rb-view-all-fixture');
      final provider = Anime3rbProvider((
        uri, {
        headers = const {},
        cancelToken,
      }) async {
        requestPaths.add(uri);
        return '<body><div class="titles-list">'
            '${_ordinary('route-one', label: 'العمل الأول')}'
            '${_ordinary('route-two', label: 'العمل الثاني')}'
            '${_ordinary('route-three', label: 'العمل الثالث')}'
            '</div></body>';
      });
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ar'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: ThemeData(fontFamily: 'NotoSansArabic'),
          home: RepaintBoundary(
            key: pageKey,
            child: ViewAllScreen(
              title: title,
              initialMediaList: const [],
              category: ViewAllCategory.providerContent,
              forcePortrait: true,
              onTap: opened.add,
              loadPage: (offset) {
                loaded.add(offset);
                return provider.getHomeSectionPage(title, offset: offset);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(loaded, [0]);
      expect(requestPaths.single.path, '/titles/list');
      expect(requestPaths.single.queryParameters, {
        'sort_by': 'addition_date',
        'sort_dir': 'desc',
      });
      final cards = tester
          .widgetList<MultimediaCard>(find.byType(MultimediaCard))
          .toList();
      expect(cards.map((item) => item.title), [
        'العمل الأول',
        'العمل الثاني',
        'العمل الثالث',
      ]);
      // View All's keys namespace source identity for deduplication; navigation
      // still needs to receive the original provider item and URL.
      final keys = cards.map((item) => item.key);
      expect(keys, everyElement(isNotNull));
      expect(keys.toSet(), hasLength(cards.length));
      expect(
        Directionality.of(tester.element(find.byKey(pageKey))),
        TextDirection.rtl,
      );
      for (var index = 1; index < cards.length; index++) {
        final previous = tester.getCenter(find.byWidget(cards[index - 1]));
        final current = tester.getCenter(find.byWidget(cards[index]));
        expect(current.dy, previous.dy);
        expect(current.dx, lessThan(previous.dx));
      }
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(pageKey),
      );
      final digest = await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          return sha256.convert(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          );
        } finally {
          image.dispose();
        }
      });
      expect(digest, isNotNull);
      for (final card in cards) {
        final target = find.byWidget(card).hitTestable();
        expect(target, findsOneWidget);
        await tester.tap(target);
      }
      expect(opened.map((item) => item.url), [
        'https://anime3rb.com/titles/route-one',
        'https://anime3rb.com/titles/route-two',
        'https://anime3rb.com/titles/route-three',
      ]);
      expect(opened.map((item) => item.provider), everyElement('anime3rb'));
      expect(
        opened.map((item) => item.contentType),
        everyElement(MultimediaContentType.anime),
      );
      print('ANIME3RB_BROWSE_PARITY rtl=${width.toInt()} raster=$digest');
    });
  }
}
