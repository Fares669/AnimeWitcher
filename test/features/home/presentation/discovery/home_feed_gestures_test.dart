import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/view_all_screen.dart';
import 'package:animewitcher/features/home/presentation/widgets/latest_manga_chapters_section.dart';
import 'package:animewitcher/features/home/presentation/widgets/media_horizontal_list.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_card.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_section.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:animewitcher/shared/widgets/paged_rail.dart';
// Same Material facade as the application.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'phone_render.dart';

NewsItem _article(
  int index, {
  String prefix = 'a',
  String? id,
  String? title,
  String? anime = 'series1',
  DateTime? published,
}) => NewsItem(
  id: id ?? '$prefix$index',
  title: title ?? 'خبر $index',
  imageUrl: '',
  newsUrl: 'https://example.invalid/$prefix/$index',
  animeId: anime,
  publishedAt: published,
);

MultimediaItem _work(int index, {String source = 'mock', bool manga = false}) =>
    MultimediaItem(
      title: 'العنوان $index',
      url: '/works/$index',
      posterUrl: '',
      provider: source,
      contentType: manga
          ? MultimediaContentType.manga
          : MultimediaContentType.anime,
    );

MangaLatestChapter _latest(int index, {String source = 'mock'}) =>
    MangaLatestChapter(
      manga: _work(index, source: source, manga: true),
      chapter: MangaChapter(
        id: '$index',
        mangaId: 'work-$index',
        url: '/works/$index/chapter/$index',
        name: 'الفصل $index',
        number: index.toDouble(),
      ),
    );

Widget _stories(
  List<NewsItem> entries, {
  void Function(NewsItem)? open,
  void Function(NewsItem)? link,
}) => NewsSection(
  title: 'أخبار الأنمي',
  items: entries,
  onOpen: open,
  onAnimeTap: link,
);

Widget _anime(
  int count, {
  String source = 'mock',
  void Function(MultimediaItem)? open,
}) => MediaHorizontalList(
  title: 'أعمال الموسم',
  mediaList: [for (var i = 1; i <= count; i++) _work(i, source: source)],
  onTap: open ?? (_) {},
  category: ViewAllCategory.providerContent,
  forcePortrait: true,
  showViewAll: false,
);

Widget _shelf(
  int count, {
  String source = 'mock',
  void Function(MangaLatestChapter)? open,
}) => LatestMangaChaptersSection(
  title: 'فصول جديدة',
  items: [for (var i = 1; i <= count; i++) _latest(i, source: source)],
  onTap: open ?? (_) {},
);

Future<void> _mount(
  WidgetTester t,
  Widget body, {
  double width = 390,
  double scale = 1,
  double height = 844,
}) async {
  t.view.physicalSize = Size(width, height);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await useDiscoveryFonts(t);
  await t.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: AppTheme.createDarkTheme(null)
          .copyWith(platform: TargetPlatform.iOS),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          child: RepaintBoundary(
            key: phoneRegion,
            child: ColoredBox(color: Colors.black, child: body),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

ScrollPosition _position(WidgetTester t) => t
    .state<ScrollableState>(
      find.descendant(
        of: find.byType(PagedRail),
        matching: find.byType(Scrollable),
      ),
    )
    .position;
void _jump(WidgetTester t, int index) =>
    _position(t)
        .jumpTo(index * t.widget<PagedRail>(find.byType(PagedRail)).itemExtent);
int _mounted(Type type) =>
    find.byType(type, skipOffstage: false).evaluate().length;
Finder _workCard(int index) => find
    .byWidgetPredicate(
      (w) => w is MultimediaCard && w.title == 'العنوان $index',
    )
    .hitTestable();
Finder get _link => find.byIcon(Icons.link_rounded).hitTestable();
Finder get _comment =>
    find.byIcon(Icons.chat_bubble_outline_rounded).hitTestable();

Future<void> _replace(
  WidgetTester t,
  ValueNotifier<Widget> screen,
  Finder target,
  Widget replacement,
) async {
  final press = await t.startGesture(t.getCenter(target));
  await t.pump(const Duration(milliseconds: 40));
  screen.value = replacement;
  await t.pump();
  await press.up();
  await t.pumpAndSettle();
}

Future<ValueNotifier<Widget>> _dynamic(WidgetTester t, Widget initial) async {
  final screen = ValueNotifier(initial);
  addTearDown(screen.dispose);
  await _mount(
    t,
    ValueListenableBuilder<Widget>(
      valueListenable: screen,
      builder: (_, body, _) => body,
    ),
  );
  return screen;
}

void main() {
  testWidgets(
    'Shelf interaction: A retargeted news story cannot inherit a press for the old URL',
    (t) async {
      final opened = <NewsItem>[];
      final current = _article(1);
      final replacement = _article(2, id: current.id);
      final feed = await _dynamic(t, _stories([current], open: opened.add));
      await _replace(
        t,
        feed,
        find.text(current.title),
        _stories([replacement], open: opened.add),
      );
      expect(opened, isEmpty);
      await t.tap(find.text(replacement.title).hitTestable());
      expect(opened.single.newsUrl, replacement.newsUrl);
    },
  );
  testWidgets(
    'Shelf interaction: An anime link retargeted during a press requires a new tap',
    (t) async {
      final opened = <NewsItem>[];
      final feed = await _dynamic(t, _stories([_article(1)], link: opened.add));
      await _replace(
        t,
        feed,
        _link,
        _stories([_article(1, anime: 'series2')], link: opened.add),
      );
      expect(opened, isEmpty);
      await t.tap(_link);
      expect(opened.single.animeId, 'series2');
    },
  );
  testWidgets(
    'Shelf interaction: An edited headline with an unchanged destination preserves the intent',
    (t) async {
      final opened = <NewsItem>[];
      final feed = await _dynamic(t, _stories([_article(1)], open: opened.add));
      await _replace(
        t,
        feed,
        find.text('خبر 1'),
        _stories([_article(1, title: 'عنوان محدث')], open: opened.add),
      );
      expect(opened.single.title, 'عنوان محدث');
    },
  );
  testWidgets(
    'Shelf interaction: Different articles with the same provider ID remain independently reachable',
    (t) async {
      final opened = <NewsItem>[];
      await _mount(
        t,
        _stories([_article(1, id: ''), _article(2, id: '')], open: opened.add),
        width: 480,
      );
      expect(t.takeException(), isNull);
      await t.tap(find.text('خبر 2').hitTestable());
      expect(opened.single.newsUrl, _article(2).newsUrl);
    },
  );
  testWidgets(
    'Shelf interaction: Empty headlines leave a recognisable and operable news tile',
    (t) async {
      final opened = <NewsItem>[];
      await _mount(
        t,
        _stories(
          [_article(2, title: '  ')],
          open: opened.add,
          link: (_) {},
        ),
      );
      final fallback = find.text('خبر بلا عنوان').hitTestable();
      expect(fallback, findsOneWidget);
      expect(
        t.getSemantics(_link).getSemanticsData().label,
        contains('خبر بلا عنوان'),
      );
      await t.tap(fallback);
      expect(opened.single.id, 'a2');
    },
  );
  testWidgets(
    'Shelf interaction: A future publication date is not reported as breaking news',
    (t) async {
      final future = DateTime.now().add(const Duration(days: 7));
      await _mount(t, _stories([_article(1, published: future)]));
      expect(find.text('الآن'), findsNothing);
      final local = MaterialLocalizations.of(t.element(find.byType(NewsCard)));
      expect(
        find.text(local.formatShortDate(future.toLocal())),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'Shelf interaction: An actual just-published story still displays its relative time',
    (t) async {
      await _mount(
        t,
        _stories([
          _article(
            4,
            published: DateTime.now().subtract(const Duration(seconds: 10)),
          ),
        ]),
      );
      expect(find.text('الآن'), findsOneWidget);
    },
  );
  testWidgets(
    'Shelf interaction: A news headline has an actionable link role independently of its two shortcuts',
    (t) async {
      final opened = <NewsItem>[];
      final linked = <NewsItem>[];
      await _mount(
        t,
        _stories([_article(1)], open: opened.add, link: linked.add),
      );
      final node = t.getSemantics(find.text('خبر 1'));
      final data = node.getSemanticsData();
      expect(data.flagsCollection.isLink, isTrue);
      expect(data.label, contains('خبر 1'));
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      expect(node.id, isNot(t.getSemantics(_link).id));
      expect(node.id, isNot(t.getSemantics(_comment).id));
      node.owner!.performAction(node.id, SemanticsAction.tap);
      await t.pumpAndSettle();
      expect(opened.single.id, 'a1');
      expect(linked, isEmpty);
    },
  );
  testWidgets(
    'Shelf interaction: A news article without an external action keeps its anime shortcut usable',
    (t) async {
      final linked = <NewsItem>[];
      await _mount(t, _stories([_article(1)], link: linked.add));
      final data = t.getSemantics(find.text('خبر 1')).getSemanticsData();
      expect(data.flagsCollection.isLink, isFalse);
      expect(data.hasAction(SemanticsAction.tap), isFalse);
      await t.tap(_link);
      expect(linked.single.animeId, 'series1');
    },
  );
  testWidgets(
    'Shelf interaction: The compact news shortcuts keep a 48 dp target on touch screens',
    (t) async {
      final articles = <NewsItem>[];
      final linked = <NewsItem>[];
      await _mount(
        t,
        _stories([_article(2)], open: articles.add, link: linked.add),
        width: 320,
      );
      final icon = find.ancestor(of: _link, matching: find.byType(IconButton));
      final bounds = t.getRect(icon);
      debugPrint('news shortcut target=${bounds.size}');
      expect(bounds.width, greaterThanOrEqualTo(48));
      expect(bounds.height, greaterThanOrEqualTo(48));
      await t.tapAt(bounds.topRight + const Offset(-3, 3));
      await t.pumpAndSettle();
      expect(linked.single.id, 'a2');
      expect(articles, isEmpty);
    },
  );
  testWidgets(
    'Shelf interaction: Phone rails construct a bounded lookahead and still accept long jumps',
    (t) async {
      final opened = <NewsItem>[];
      final linked = <MultimediaItem>[];
      final manga = <MangaLatestChapter>[];
      final screen = await _dynamic(
        t,
        _stories([
          for (int i = 1; i <= 200; i++) _article(i),
        ], open: opened.add),
      );
      final articles = _mounted(NewsCard);
      _jump(t, 131);
      await t.pumpAndSettle();
      await t.tap(find.text('خبر 132').hitTestable());
      expect(opened.single.id, 'a132');
      screen.value = _anime(200, open: linked.add);
      await t.pumpAndSettle();
      final shows = _mounted(MultimediaCard);
      _jump(t, 158);
      await t.pumpAndSettle();
      await t.tap(_workCard(159));
      expect(linked.single.url, '/works/159');
      screen.value = _shelf(200, open: manga.add);
      await t.pumpAndSettle();
      final chapters = _mounted(LatestMangaChapterCard);
      _jump(t, 120);
      await t.pumpAndSettle();
      await t.tap(_workCard(121));
      expect(manga.single.chapter.id, '121');
      final counts = [articles, shows, chapters];
      debugPrint('initial 390dp mounted: $counts');
      expect(articles, lessThanOrEqualTo(5));
      expect(shows, lessThanOrEqualTo(8));
      expect(chapters, lessThanOrEqualTo(8));
    },
  );
  testWidgets(
    'Shelf interaction: Final RTL cards end on the same margin where their shelves start',
    (t) async {
      final screen = await _dynamic(t, _anime(11));
      final deltas = <double>[];
      for (final (shelf, type) in [
        (_anime(11), MultimediaCard),
        (_shelf(11), LatestMangaChapterCard),
        (_stories([for (var i = 1; i <= 11; i++) _article(i)]), NewsCard),
      ]) {
        screen.value = shelf;
        await t.pumpAndSettle();
        final viewport = t.getRect(find.byType(PagedRail));
        final cards = find.byType(type);
        final start = viewport.right - t.getRect(cards.first).right;
        _position(t).jumpTo(_position(t).maxScrollExtent);
        await t.pumpAndSettle();
        final end = t.getRect(cards.last).left - viewport.left;
        deltas.add(end - start);
        expect(end, greaterThanOrEqualTo(12));
      }
      debugPrint('terminal gutter deltas: $deltas');
      expect(deltas, everyElement(closeTo(0, 0.01)));
    },
  );
  testWidgets(
    'Shelf interaction: The last news card stays fully visible even when the snap falls before the edge',
    (t) async {
      final opened = <NewsItem>[];
      await _mount(
        t,
        _stories([for (var i = 1; i <= 10; i++) _article(i)], open: opened.add),
        width: 406,
      );
      final position = _position(t);
      _jump(t, 7);
      await t.pumpAndSettle();
      await t.timedDragFrom(
        t.getCenter(find.byType(PagedRail)),
        const Offset(298, 0),
        const Duration(milliseconds: 620),
      );
      await t.pumpAndSettle();
      final last = find.text('خبر 10').hitTestable();
      expect(last, findsOneWidget);
      final card = find.ancestor(of: last, matching: find.byType(NewsCard));
      debugPrint(
        'news end offset=${position.pixels}, max=${position.maxScrollExtent}, left=${t.getRect(card).left}',
      );
      expect(t.getRect(card).left, greaterThanOrEqualTo(15.99));
      await t.tap(last);
      expect(opened.single.id, 'a10');
    },
  );
  testWidgets(
    'Shelf interaction: Switching catalogues does not retain an unrelated poster position',
    (t) async {
      final opened = <MultimediaItem>[];
      final screen = await _dynamic(t, _anime(40));
      _jump(t, 13);
      await t.pumpAndSettle();
      expect(_workCard(14), findsOneWidget);
      screen.value = _anime(40, source: 'new', open: opened.add);
      await t.pumpAndSettle();
      expect(_position(t).pixels, 0);
      await t.tap(_workCard(1));
      expect(opened.single.provider, 'new');
    },
  );
  testWidgets(
    'Shelf interaction: A reordered manga shelf keeps the same visible chapter anchored',
    (t) async {
      final chapters = [for (var i = 1; i <= 20; i++) _latest(i)];
      final opened = <MangaLatestChapter>[];
      Widget make(List<MangaLatestChapter> items) => LatestMangaChaptersSection(
        title: 'فصول جديدة',
        items: items,
        onTap: opened.add,
      );
      final screen = await _dynamic(t, make(chapters));
      _jump(t, 8);
      await t.pumpAndSettle();
      final anchor = _workCard(9);
      expect(anchor, findsOneWidget);
      final x = t.getCenter(anchor).dx;
      screen.value = make([_latest(24), _latest(26), ...chapters]);
      await t.pumpAndSettle();
      expect(anchor, findsOneWidget);
      expect(t.getCenter(anchor).dx, closeTo(x, 0.01));
      await t.tap(anchor);
      expect(opened.single.chapter.id, '9');
    },
  );
  testWidgets(
    'Shelf interaction: The head of the news feed follows newly published entries',
    (t) async {
      final entries = [for (var i = 1; i <= 20; i++) _article(i)];
      final screen = await _dynamic(t, _stories(entries));
      screen.value = _stories([_article(30), ...entries]);
      await t.pumpAndSettle();
      expect(find.text('خبر 30').hitTestable(), findsOneWidget);
      expect(_position(t).pixels, 0);
    },
  );
  testWidgets(
    'Shelf interaction: A refresh preserves the offset within a partially visible anime card',
    (t) async {
      final entries = [for (var i = 1; i <= 20; i++) _work(i)];
      Widget make(List<MultimediaItem> items) => MediaHorizontalList(
        title: 'أعمال الموسم',
        mediaList: items,
        onTap: (_) {},
        category: ViewAllCategory.providerContent,
        forcePortrait: true,
        showViewAll: false,
      );
      final screen = await _dynamic(t, make(entries));
      _jump(t, 5);
      _position(t).jumpTo(_position(t).pixels + 28);
      await t.pumpAndSettle();
      final anchor = _workCard(6);
      final x = t.getCenter(anchor).dx;
      screen.value = make(entries.skip(1).toList());
      await t.pumpAndSettle();
      expect(anchor, findsOneWidget);
      expect(t.getCenter(anchor).dx, closeTo(x, 0.01));
    },
  );
  testWidgets(
    'Shelf interaction: Changing a news headline does not displace the current article',
    (t) async {
      final entries = [for (var i = 1; i <= 20; i++) _article(i)];
      final screen = await _dynamic(t, _stories(entries));
      _jump(t, 6);
      await t.pumpAndSettle();
      final x = t.getCenter(find.text('خبر 7').hitTestable()).dx;
      final next = [...entries];
      next[6] = _article(7, title: 'خبر محدث');
      screen.value = _stories(next);
      await t.pumpAndSettle();
      expect(
        t.getCenter(find.text('خبر محدث').hitTestable()).dx,
        closeTo(x, 0.01),
      );
    },
  );
  testWidgets(
    'Shelf interaction: Removing the current article advances to a surviving neighbour',
    (t) async {
      final entries = [for (var i = 1; i <= 20; i++) _article(i)];
      final screen = await _dynamic(t, _stories(entries));
      _jump(t, 7);
      await t.pumpAndSettle();
      expect(find.text('خبر 8').hitTestable(), findsOneWidget);
      screen.value = _stories(entries.skip(8).toList());
      await t.pumpAndSettle();
      expect(find.text('خبر 9').hitTestable(), findsOneWidget);
      expect(_position(t).pixels, 0);
    },
  );
  testWidgets(
    'Shelf interaction: A truncated replacement restores the relevant item after layout clamps a deep offset',
    (t) async {
      final entries = [for (int i = 1; i <= 70; i++) _article(i)];
      final opened = <NewsItem>[];
      final screen = await _dynamic(t, _stories(entries, open: opened.add));
      _jump(t, 51);
      await t.pumpAndSettle();
      expect(find.text('خبر 52').hitTestable(), findsOneWidget);
      screen.value = _stories(
        entries.skip(50).take(7).toList(),
        open: opened.add,
      );
      await t.pumpAndSettle();
      debugPrint('shortened news offset=${_position(t).pixels}');
      final headline = find.text('خبر 52').hitTestable();
      expect(headline, findsOneWidget);
      await t.tap(headline);
      expect(opened.single.id, 'a52');
    },
  );
  testWidgets(
    'Shelf interaction: Rotating a phone preserves the leading title instead of a pixel offset',
    (t) async {
      final opened = <MultimediaItem>[];
      await _mount(t, _anime(45, open: opened.add));
      _jump(t, 19);
      await t.pumpAndSettle();
      expect(_workCard(20), findsOneWidget);
      final oldStride = t.widget<PagedRail>(find.byType(PagedRail)).itemExtent;
      t.view.physicalSize = const Size(844, 390);
      await t.pumpAndSettle();
      final stride = t.widget<PagedRail>(find.byType(PagedRail)).itemExtent;
      expect(stride, isNot(closeTo(oldStride, .5)));
      debugPrint(
        'rotation: stride $oldStride → $stride, offset ${_position(t).pixels}',
      );
      expect(_position(t).pixels / stride, closeTo(19, .01));
      await t.tap(_workCard(20));
      expect(opened.single.url, '/works/20');
    },
  );
  testWidgets(
    'Shelf interaction: A refresh never yanks the rail out from under an active drag',
    (t) async {
      final screen = await _dynamic(t, _anime(40));
      _jump(t, 9);
      await t.pumpAndSettle();
      final gesture = await t.startGesture(t.getCenter(find.byType(PagedRail)));
      await gesture.moveBy(const Offset(52, 0));
      await t.pump();
      await gesture.moveBy(const Offset(31, 0));
      await t.pump();
      final active = _position(t).pixels;
      expect(_position(t).isScrollingNotifier.value, isTrue);
      screen.value = _anime(40, source: 'new');
      await t.pump();
      await t.pump();
      expect(_position(t).pixels, active);
      await gesture.moveBy(const Offset(41, 0));
      await t.pump();
      expect(_position(t).pixels, greaterThan(active));
      await gesture.up();
      await t.pumpAndSettle();
    },
  );
}
