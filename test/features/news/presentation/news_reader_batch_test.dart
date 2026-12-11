import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_card.dart';
import 'package:animewitcher/features/news/presentation/news_list_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/test_fonts.dart';

const _boundary = ValueKey<String>('discovery-news-fixture');
const _articleTitle =
    'الكشف عن الملصق الرسمي للموسم القادم من مسلسل المغامرات العائلي';
final _item = NewsItem(
  id: 'release-1',
  title: _articleTitle,
  imageUrl: '',
  newsUrl: 'https://example.test/news/release-1',
  publishedAt: DateTime.now().subtract(const Duration(hours: 2, minutes: 25)),
);

Future<void> _mount(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  EdgeInsets insets = EdgeInsets.zero,
  List<NewsItem>? initial,
  int offset = 0,
  bool hasMore = false,
  double scale = 1,
  ValueNotifier<double>? dynamicScale,
  Future<ProviderNewsPage> Function(int, int)? load,
  ValueChanged<NewsItem>? onOpen,
  ValueChanged<NewsItem>? onAnimeTap,
}) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.viewPadding = FakeViewPadding(
    left: insets.left,
    right: insets.right,
    top: insets.top,
    bottom: insets.bottom,
  );
  tester.view.padding = tester.view.viewPadding;
  addTearDown(() {
    tester.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  await tester.runAsync(() async {
    await TestFonts.loadFamily('Readex Pro', [
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold'])
        'assets/fonts/readex_pro/ReadexPro-$weight.ttf',
    ]);
    await TestFonts.loadFamily('MaterialIcons', [
      TestFonts.materialFont('MaterialIcons-Regular.otf'),
    ]);
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.createLightTheme(null),
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      debugShowCheckedModeBanner: false,
      builder: (context, navigator) {
        Widget scaled(double scale) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: navigator!,
        );
        return dynamicScale == null
            ? scaled(scale)
            : ValueListenableBuilder<double>(
                valueListenable: dynamicScale,
                builder: (_, next, _) => scaled(next),
              );
      },
      home: RepaintBoundary(
        key: _boundary,
        child: NewsListScreen(
          initialItems: initial ?? [_item],
          initialNextOffset: offset,
          initialHasMore: hasMore,
          loadPage:
              load ??
              (_, _) async => const ProviderNewsPage(
                items: [],
                nextOffset: 0,
                hasMore: false,
              ),
          onOpen: onOpen,
          onAnimeTap: onAnimeTap,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _shot(WidgetTester tester, String name) async {
  final dir = Platform.environment['ANIMEWITCHER_DISCOVERY_SHOTS'];
  if (dir == null || dir.isEmpty) return;
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_boundary),
    );
    final image = await boundary.toImage();
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await Directory(dir).create(recursive: true);
      await File('$dir/$name.png').writeAsBytes(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  });
}

void main() {
  testWidgets(
    '249 News retains the whole toolbar title above its feed at 300% text',
    (t) async {
      await _mount(
        t,
        size: const Size(600, 270),
        scale: 3,
        insets: const EdgeInsets.only(top: 24),
      );
      final bar = t.getRect(find.byType(AppPageAppBar));
      final title = t.renderObject<RenderParagraph>(find.text('الأخبار'));
      final glyphs = title.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: 'الأخبار'.length),
      );
      expect(glyphs, isNotEmpty);
      final glyphBottom = glyphs
          .map((b) => title.localToGlobal(Offset(0, b.bottom)).dy)
          .reduce((a, b) => a > b ? a : b);
      final articleTop = t.getTopLeft(find.byType(NewsCard)).dy;
      debugPrint(
        'DISC249 titleGlyphBottom=$glyphBottom toolbarBottom=${bar.bottom} articleTop=$articleTop',
      );
      await _shot(t, 'news-adaptive-toolbar');
      expect(glyphBottom, lessThanOrEqualTo(bar.bottom));
      expect(articleTop - bar.bottom, closeTo(12, 0.1));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '250 live accessibility resizing changes News chrome without restarting its feed',
    (t) async {
      final scale = ValueNotifier<double>(1);
      addTearDown(scale.dispose);
      final offsets = <int>[];
      await _mount(
        t,
        size: const Size(650, 310),
        dynamicScale: scale,
        insets: const EdgeInsets.only(top: 24),
        initial: [],
        hasMore: true,
        load: (offset, limit) async {
          offsets.add(offset);
          return ProviderNewsPage(
            items: [_item],
            nextOffset: 1,
            hasMore: false,
          );
        },
      );
      final feed = t.state(find.byType(NewsListScreen));
      final initialBar = t.getRect(find.byType(AppPageAppBar));
      scale.value = 3;
      await t.pumpAndSettle();
      final grownBar = t.getRect(find.byType(AppPageAppBar));
      final articleTop = t.getTopLeft(find.byType(NewsCard)).dy;
      debugPrint(
        'DISC250 barFrom=${initialBar.height} barTo=${grownBar.height} offsets=$offsets',
      );
      expect(identical(t.state(find.byType(NewsListScreen)), feed), isTrue);
      expect(offsets, [0]);
      expect(grownBar.height, greaterThan(initialBar.height));
      expect(articleTop - grownBar.bottom, closeTo(12, 0.1));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('217 news paint stays inside iPhone side cutouts in landscape', (
    t,
  ) async {
    await _mount(
      t,
      size: const Size(844, 390),
      insets: const EdgeInsets.fromLTRB(47, 0, 47, 21),
      initial: [
        _item,
        const NewsItem(
          id: 'release-2',
          title: 'صورة جديدة للموسم الثاني',
          imageUrl: '',
        ),
      ],
    );
    final rects = find
        .byType(NewsCard)
        .evaluate()
        .map(
          (e) =>
              (e.renderObject! as RenderBox).localToGlobal(Offset.zero) &
              (e.renderObject! as RenderBox).size,
        )
        .toList();
    debugPrint('DISC217 safeAreaL=47 safeAreaR=797 articleRects=$rects');
    await _shot(t, 'news-landscape-cutouts');
    expect(rects, hasLength(2));
    expect(rects.every((rect) => rect.left >= 47 && rect.right <= 797), isTrue);
  });

  testWidgets(
    '218 high accessibility text keeps the landscape title and date inside the article',
    (t) async {
      final article = NewsItem(
        id: _item.id,
        title: _articleTitle * 4,
        imageUrl: '',
        publishedAt: _item.publishedAt,
      );
      await _mount(t, size: const Size(600, 270), scale: 3, initial: [article]);
      final frame = t.getRect(find.byType(NewsCard));
      final date = t.getRect(find.text('منذ ساعتين'));
      final ex = t.takeException();
      debugPrint(
        'DISC218 error=${ex.runtimeType} cardBottom=${frame.bottom} dateBottom=${date.bottom}',
      );
      await _shot(t, 'news-landscape-large-text');
      expect(ex, isNull);
      expect(date.bottom, lessThanOrEqualTo(frame.bottom));
    },
  );

  testWidgets(
    '219 a short seeded news feed exposes next page without requiring overflow',
    (t) async {
      final offsets = <int>[];
      await _mount(
        t,
        offset: 19,
        hasMore: true,
        load: (offset, limit) async {
          offsets.add(offset);
          return const ProviderNewsPage(
            items: [
              NewsItem(id: 'second', title: 'الخبر التالي', imageUrl: ''),
            ],
            nextOffset: 20,
            hasMore: false,
          );
        },
      );
      final load = find.widgetWithText(TextButton, 'تحميل المزيد');
      debugPrint('DISC219 continuationActions=${load.evaluate().length}');
      expect(load.hitTestable(), findsOneWidget);
      await t.tap(load);
      await t.pumpAndSettle();
      expect(offsets, [19]);
      expect(find.text('الخبر التالي'), findsOneWidget);
      expect(load, findsNothing);
    },
  );

  testWidgets(
    '220 a source returning the same cursor cannot expose endless empty pages',
    (t) async {
      final offsets = <int>[];
      await _mount(
        t,
        initial: [],
        hasMore: true,
        load: (offset, limit) async {
          offsets.add(offset);
          if (offsets.length == 1) {
            return ProviderNewsPage(
              items: [],
              nextOffset: offset,
              hasMore: true,
            );
          }
          return ProviderNewsPage(
            items: [_item],
            nextOffset: 1,
            hasMore: false,
          );
        },
      );
      final loader = find.text('تحميل المزيد');
      debugPrint(
        'DISC220 offsets=$offsets repeatedCursorAction=${loader.evaluate().length}',
      );
      expect(find.text('تعذّر تحميل الأخبار'), findsOneWidget);
      expect(loader, findsNothing);
      expect(offsets, [0]);
      await t.tap(
        find.widgetWithText(FilledButton, 'إعادة المحاولة').hitTestable(),
      );
      await t.pumpAndSettle();
      expect(offsets, [0, 0]);
      expect(find.text(_articleTitle), findsOneWidget);
    },
  );

  testWidgets(
    '221 an empty but progressing news page still offers the next cursor',
    (t) async {
      final offsets = <int>[];
      await _mount(
        t,
        initial: [],
        hasMore: true,
        load: (offset, limit) async {
          offsets.add(offset);
          return offset == 0
              ? const ProviderNewsPage(items: [], nextOffset: 37, hasMore: true)
              : ProviderNewsPage(
                  items: [_item],
                  nextOffset: 38,
                  hasMore: false,
                );
        },
      );
      await t.tap(
        find.widgetWithText(FilledButton, 'تحميل المزيد').hitTestable(),
      );
      await t.pumpAndSettle();
      expect(offsets, [0, 37]);
      expect(find.text(_articleTitle), findsOneWidget);
    },
  );

  testWidgets(
    '222 a URL-less news title does not advertise an action that goes nowhere',
    (t) async {
      await _mount(
        t,
        initial: const [
          NewsItem(id: 'no-url', title: 'عنوان بدون رابط', imageUrl: ''),
        ],
      );
      final card = find.byType(NewsCard);
      final ink = find
          .descendant(of: card, matching: find.byType(InkWell))
          .first;
      final target = t.widget<InkWell>(ink);
      debugPrint('DISC222 nullUrlHasTap=${target.onTap != null}');
      expect(target.onTap, isNull);
      expect(find.byTooltip('تعليقات الخبر'), findsOneWidget);
    },
  );

  testWidgets(
    '223 an explicit in-app article callback remains usable independently of a URL',
    (t) async {
      const article = NewsItem(id: 'internal', title: 'خبر محلي', imageUrl: '');
      final opened = <NewsItem>[];
      await _mount(t, initial: [article], onOpen: opened.add);
      await t.tap(find.text(article.title).hitTestable());
      expect(opened, [article]);
    },
  );

  testWidgets(
    '224 tapping anime link on a news card does not also open the article',
    (t) async {
      const article = NewsItem(
        id: 'anime',
        title: 'خبر الأنمي',
        animeId: 'anime-123',
        imageUrl: '',
      );
      final anime = <NewsItem>[];
      final opened = <NewsItem>[];
      await _mount(
        t,
        initial: [article],
        onOpen: opened.add,
        onAnimeTap: anime.add,
      );
      await t.tap(find.byTooltip('فتح الأنمي'));
      expect(anime, [article]);
      expect(opened, isEmpty);
    },
  );
}
