import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/view_all_screen.dart';
import 'package:animewitcher/features/home/presentation/widgets/latest_manga_chapters_section.dart';
import 'package:animewitcher/features/home/presentation/widgets/media_horizontal_list.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_section.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'phone_render.dart';

const _recent = 'أحدث فصول المانجا';
const _stories = 'أخبار الأنمي';
const _anime = 'أنميات جديدة';
const _view = 'عرض الكل';

MultimediaItem _item(String id, {bool manga = false, String? provider}) =>
    MultimediaItem(
      title: 'العنوان $id',
      url: '/title/$id',
      posterUrl: '',
      provider: provider,
      contentType: manga
          ? MultimediaContentType.manga
          : MultimediaContentType.anime,
    );

MangaLatestChapter _chapter(
  String chapter, {
  String name = 'الفصل',
  double? number,
  Duration? age,
  String manga = '1',
}) => MangaLatestChapter(
  manga: _item(manga, manga: true),
  chapter: MangaChapter(
    id: chapter,
    mangaId: manga,
    url: '/manga/$manga/$chapter',
    name: name,
    number: number,
    publishedAt: age == null ? null : DateTime.now().toUtc().subtract(age),
  ),
);

LatestMangaChaptersSection _shelf(
  List<MangaLatestChapter> chapters, {
  String title = _recent,
  VoidCallback? all,
  ValueChanged<MangaLatestChapter>? open,
}) => LatestMangaChaptersSection(
  title: title,
  items: chapters,
  onViewAll: all,
  onTap: open ?? (_) {},
);

MediaHorizontalList _shows(
  List<MultimediaItem> items,
  ValueChanged<MultimediaItem> tap,
) => MediaHorizontalList(
  title: _anime,
  mediaList: items,
  category: ViewAllCategory.providerContent,
  onTap: tap,
  heroTagPrefix: 'main',
  forcePortrait: true,
);

Future<void> _mount(WidgetTester t, Widget page, {double width = 390}) async {
  t.view.physicalSize = Size(width, 915);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await useDiscoveryFonts(t);
  await t.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.createDarkTheme(null)
          .copyWith(platform: TargetPlatform.iOS),
      home: Scaffold(
        body: RepaintBoundary(
          key: phoneRegion,
          child: SingleChildScrollView(child: page),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  testWidgets('the three View All actions say which shelf each will open', (
    t,
  ) async {
    final opened = <String>[];
    await _mount(
      t,
      Column(
        children: [
          _shelf([_chapter('1')], all: () => opened.add(_recent)),
          NewsSection(
            title: _stories,
            items: const [NewsItem(id: 'post1', title: 'الصيف', imageUrl: '')],
            onViewAll: () => opened.add(_stories),
          ),
          _shows([_item('3')], (_) {}),
        ],
      ),
    );
    expect(find.text(_view), findsNWidgets(3));
    for (final shelf in [_recent, _stories, _anime]) {
      final semantics = find.bySemanticsLabel(RegExp('$_view.*$shelf'));
      expect(semantics, findsOneWidget);
      expect(
        t.getSemantics(semantics),
        isSemantics(hasTapAction: true, isButton: true),
      );
      if (shelf != _anime) await t.tap(semantics);
    }
    expect(opened, [_recent, _stories]);
  });
  testWidgets(
    'a narrow home section retains a distinguishing suffix next to View All',
    (t) async {
      const title = 'أحدث فصول المانجا المترجمة هذا الأسبوع';
      await _mount(
        t,
        _shelf([_chapter('222')], title: title, all: () {}),
        width: 335,
      );
      await captureDiscovery(t, 'chapters-heading');
      final rich = t.renderObject<RenderParagraph>(find.text(title));
      expect(rich.didExceedMaxLines, isFalse);
      expect(find.text(_view).hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    'release ages use the singular, dual and few forms on actual Arabic manga cards',
    (t) async {
      await _mount(
        t,
        _shelf([
          _chapter('1', age: const Duration(minutes: 1, seconds: 10)),
          _chapter('2', age: const Duration(hours: 2, minutes: 3)),
          _chapter('3', age: const Duration(days: 6, hours: 7)),
        ]),
      );
      expect(
        t
            .widgetList<MultimediaCard>(find.byType(MultimediaCard))
            .map((c) => c.subtitle),
        ['منذ دقيقة', 'منذ ساعتين', 'منذ 6 أيام'],
      );
    },
  );
  testWidgets(
    'older chapters use natural month and year forms without losing release age',
    (t) async {
      await _mount(
        t,
        _shelf([
          _chapter('1', age: const Duration(days: 36)),
          _chapter('2', age: const Duration(days: 61)),
          _chapter('3', age: const Duration(days: 1115)),
        ]),
      );
      expect(
        t
            .widgetList<MultimediaCard>(find.byType(MultimediaCard))
            .map((c) => c.subtitle),
        ['منذ شهر', 'منذ شهرين', 'منذ 3 سنوات'],
      );
    },
  );
  testWidgets(
    'a chapter without a publication timestamp shows no fabricated release age',
    (t) async {
      await _mount(t, _shelf([_chapter('9')]));
      expect(
        t.widget<MultimediaCard>(find.byType(MultimediaCard)).subtitle,
        isEmpty,
      );
      expect(find.textContaining('منذ'), findsNothing);
    },
  );
  testWidgets(
    'a descriptive chapter title still identifies its exact decimal chapter',
    (t) async {
      final opened = <MangaLatestChapter>[];
      final entry = _chapter('side', name: 'ليلة في البحر', number: 12.5);
      await _mount(t, _shelf([entry], open: opened.add));
      final card = t.widget<MultimediaCard>(find.byType(MultimediaCard));
      expect(card.episodeBadge, startsWith('الفصل 12.5'));
      expect(card.episodeBadge, contains('ليلة في البحر'));
      await t.tap(find.byType(MultimediaCard));
      expect(opened.single, same(entry));
    },
  );
  testWidgets(
    'a supplied chapter badge with Arabic digits never receives a competing chapter prefix',
    (t) async {
      const label = 'الفصل ١٢٫٥: هدية الربيع';
      await _mount(t, _shelf([_chapter('side', name: label, number: 12.5)]));
      expect(
        t.widget<MultimediaCard>(find.byType(MultimediaCard)).episodeBadge,
        label,
      );
    },
  );
  testWidgets(
    'a refresh between press and release cannot open a different manga chapter',
    (t) async {
      final state = ValueNotifier(_chapter('first', name: 'الفصل 1'));
      addTearDown(state.dispose);
      final opened = <MangaLatestChapter>[];
      await _mount(
        t,
        ValueListenableBuilder(
          valueListenable: state,
          builder: (_, entry, _) => _shelf([entry], open: opened.add),
        ),
      );
      final press = await t.startGesture(
        t.getCenter(find.byType(MultimediaCard)),
      );
      await t.pump(const Duration(milliseconds: 40));
      state.value = _chapter('second', name: 'الفصل 2');
      await t.pump();
      await press.up();
      await t.pumpAndSettle();
      expect(opened, isEmpty);
      await t.tap(find.byType(MultimediaCard));
      expect(opened.single.chapter.id, 'second');
    },
  );
  testWidgets(
    'a refreshed provider cannot inherit a press for an identical relative title URL',
    (t) async {
      final state = ValueNotifier(_item('1', provider: 'catalog1'));
      addTearDown(state.dispose);
      final opened = <MultimediaItem>[];
      await _mount(
        t,
        ValueListenableBuilder(
          valueListenable: state,
          builder: (_, entry, _) => _shows([entry], opened.add),
        ),
      );
      final press = await t.startGesture(
        t.getCenter(find.byType(MultimediaCard)),
      );
      await t.pump(const Duration(milliseconds: 40));
      state.value = _item('1', provider: 'catalog2');
      await t.pump();
      await press.up();
      await t.pumpAndSettle();
      expect(opened, isEmpty);
      await t.tap(find.byType(MultimediaCard));
      expect(opened.single.provider, 'catalog2');
    },
  );
  testWidgets(
    'metadata-only refresh keeps the pressed title and supplies the updated instance',
    (t) async {
      final state = ValueNotifier(_item('1', provider: 'catalog1'));
      addTearDown(state.dispose);
      final opened = <MultimediaItem>[];
      await _mount(
        t,
        ValueListenableBuilder(
          valueListenable: state,
          builder: (_, entry, _) => _shows([entry], opened.add),
        ),
      );
      final press = await t.startGesture(
        t.getCenter(find.byType(MultimediaCard)),
      );
      await t.pump(const Duration(milliseconds: 40));
      final refreshed = MultimediaItem(
        title: 'الاسم المحدث',
        url: '/title/1',
        posterUrl: '',
        provider: 'catalog1',
        contentType: MultimediaContentType.anime,
      );
      state.value = refreshed;
      await t.pump();
      expect(find.text('الاسم المحدث'), findsWidgets);
      await press.up();
      await t.pumpAndSettle();
      expect(opened.single, same(refreshed));
    },
  );
}
