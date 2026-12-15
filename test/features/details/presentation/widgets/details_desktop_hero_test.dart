import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_desktop_hero.dart';
import 'package:animewitcher/features/details/presentation/widgets/premium_details_widgets.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_hero_actions.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_hero_library_actions.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/expandable_text.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final compact in [false, true]) {
    for (final entry in <String, TextDirection>{
      'مغامرات البطل في العالم الآخر': TextDirection.rtl,
      'The Long Adventure in Another World': TextDirection.ltr,
      '2026 مغامرات البطل في العالم الآخر': TextDirection.rtl,
      '86 The Long Adventure in Another World': TextDirection.ltr,
      'مغامرات Naruto في العالم الآخر': TextDirection.rtl,
      'Naruto and the Adventure in العالم': TextDirection.ltr,
    }.entries) {
      testWidgets(
        '${compact ? 'phone' : 'Windows'} title keeps natural direction: ${entry.key}',
        (tester) async {
          tester.view.physicalSize = compact
              ? const Size(390, 844)
              : const Size(1280, 900);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final item = MultimediaItem(
            title: entry.key,
            url: 'https://example.test/title-direction',
            posterUrl: '',
          );
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                home: Scaffold(
                  body: DetailsDesktopHero(
                    compact: compact,
                    showPoster: true,
                    displayItem: item,
                    details: item,
                    detailsState: AsyncValue<MultimediaItem?>.data(item),
                    isMovie: false,
                    itemUrl: item.url,
                    onRefresh: () async {},
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          final title = find.byWidgetPredicate(
            (widget) =>
                widget is Text &&
                widget.data == entry.key &&
                widget.style?.fontWeight == FontWeight.bold,
          );
          final text = tester.widget<Text>(title);
          expect(text.textDirection, entry.value);
          expect(text.textAlign, TextAlign.right);
          expect(text.overflow, TextOverflow.ellipsis);
          expect(text.data, entry.key);
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.windows),
      );
    }
  }

  for (final manga in [false, true]) {
    for (final ambientDirection in TextDirection.values) {
      testWidgets(
        'Windows ${manga ? 'manga' : 'anime'} poster stays right in $ambientDirection',
        (tester) async {
          tester.view.physicalSize = const Size(1280, 900);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final item = MultimediaItem(
            title: 'Windows poster alignment',
            url: 'https://example.test/windows-poster',
            posterUrl: '',
            year: 2026,
            status: ShowStatus.ongoing,
          );
          var opens = 0;
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                home: Directionality(
                  textDirection: ambientDirection,
                  child: Scaffold(
                    body: DetailsDesktopHero(
                      manga: manga,
                      showPoster: true,
                      displayItem: item,
                      details: item,
                      detailsState: AsyncValue<MultimediaItem?>.data(item),
                      isMovie: false,
                      itemUrl: item.url,
                      onRefresh: () async {},
                      onPosterTap: () => opens++,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          final poster = find.byKey(const ValueKey('details-hero-poster'));
          final info = find.byKey(const ValueKey('details-hero-info'));
          final title = find.byWidgetPredicate(
            (widget) =>
                widget is Text &&
                widget.data == item.title &&
                widget.style?.fontWeight == FontWeight.bold,
          );
          expect(tester.getRect(poster).right, closeTo(1220, 0.5));
          expect(
            tester.getRect(poster).left,
            greaterThan(tester.getRect(info).right),
          );
          expect(tester.widget<Text>(title).textDirection, TextDirection.ltr);
          expect(tester.widget<Text>(title).textAlign, TextAlign.right);
          expect(tester.widget<Text>(title).overflow, TextOverflow.ellipsis);
          expect(
            tester.getRect(find.text('2026')).left,
            greaterThan(tester.getRect(find.text('مستمر')).left),
          );
          await tester.tap(title);
          expect(opens, 0);
          await tester.tap(poster);
          expect(opens, 1);
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.windows),
      );
    }
  }

  for (final manga in [false, true]) {
    for (final size in [
      const Size(390, 844),
      const Size(844, 390),
      const Size(1280, 900),
    ]) {
      testWidgets(
        '${manga ? 'manga' : 'anime'} header preserves phone RTL and other desktop LTR at $size',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final item = MultimediaItem(
            title: 'Tsuihou sareta Cheat Fuyo Majutsushi',
            url: 'https://example.test/header',
            posterUrl: '',
            year: 2026,
            contentRating: '13+',
            status: ShowStatus.ongoing,
          );
          final compact = size.width < 1000;
          final direction = compact ? TextDirection.rtl : TextDirection.ltr;
          final showPoster = manga || compact;
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                home: Directionality(
                  textDirection: TextDirection.rtl,
                  child: Scaffold(
                    body: DetailsDesktopHero(
                      compact: compact,
                      manga: manga,
                      showPoster: showPoster,
                      displayItem: item,
                      details: item,
                      detailsState: AsyncValue<MultimediaItem?>.data(item),
                      isMovie: false,
                      itemUrl: item.url,
                      onRefresh: () async {},
                      heroActions: const Text('الإجراءات'),
                      story: const Text('القصة'),
                      child: const Text('الحلقات والفصول'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final poster = find.byKey(const ValueKey('details-hero-poster'));
          final title = find.byWidgetPredicate(
            (widget) =>
                widget is Text &&
                widget.data == item.title &&
                widget.style?.fontWeight == FontWeight.bold,
          );
          if (showPoster) {
            if (compact) {
              expect(
                tester.getRect(poster).left,
                greaterThan(tester.getRect(title).right),
              );
            } else {
              expect(
                tester.getRect(poster).right,
                lessThan(tester.getRect(title).left),
              );
            }
          } else {
            expect(poster, findsNothing);
            expect(tester.getRect(title).left, closeTo(60, 0.5));
          }
          expect(
            tester.renderObject<RenderParagraph>(title).textDirection,
            TextDirection.ltr,
          );
          expect(
            tester.widget<Text>(title).textAlign,
            compact ? TextAlign.right : TextAlign.start,
          );
          for (final text
              in find
                  .descendant(
                    of: find.byType(MetadataBar),
                    matching: find.byType(Text),
                  )
                  .evaluate()) {
            expect(
              (text.renderObject! as RenderParagraph).textDirection,
              direction,
            );
          }
          expect(
            tester.getRect(find.text('2026')).left,
            compact
                ? greaterThan(tester.getRect(find.text('مستمر')).left)
                : lessThan(tester.getRect(find.text('مستمر')).left),
          );
          for (final label in ['الإجراءات', 'القصة', 'الحلقات والفصول']) {
            expect(
              Directionality.of(tester.element(find.text(label))),
              TextDirection.rtl,
            );
          }
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.linux),
      );
    }
  }

  for (final manga in [false, true]) {
    for (final compact in [false, true]) {
      testWidgets(
        '${manga ? 'manga' : 'anime'} ${compact ? 'phone' : 'desktop'} opens artwork only from the poster',
        (tester) async {
          tester.view.physicalSize = compact
              ? const Size(390, 844)
              : const Size(1280, 900);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final item = MultimediaItem(
            title: 'Poster gesture test',
            url: 'https://example.test/poster-gesture',
            posterUrl: '',
          );
          var opens = 0;
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                home: Scaffold(
                  body: DetailsDesktopHero(
                    compact: compact,
                    manga: manga,
                    showPoster: true,
                    displayItem: item,
                    details: item,
                    detailsState: AsyncValue<MultimediaItem?>.data(item),
                    isMovie: false,
                    itemUrl: item.url,
                    onRefresh: () async {},
                    onPosterTap: () => opens++,
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          final title = find.byWidgetPredicate(
            (widget) =>
                widget is Text &&
                widget.data == item.title &&
                widget.style?.fontWeight == FontWeight.bold,
          );
          await tester.tap(title);
          await tester.pump();
          expect(opens, 0);
          await tester.tap(find.byKey(const ValueKey('details-hero-poster')));
          await tester.pump();
          expect(opens, 1);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'portrait phone hero keeps a wide banner below the top isolation and centers info on the larger poster',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final item = MultimediaItem(
        title: 'One Piece',
        url: 'https://example.test/one-piece',
        posterUrl: '',
        bannerUrl: '',
        catalogType: 'مسلسل',
        year: 1999,
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(390, 844),
                viewPadding: EdgeInsets.only(top: 44),
              ),
              child: Scaffold(
                body: DetailsDesktopHero(
                  compact: true,
                  showPoster: true,
                  displayItem: item,
                  details: item,
                  detailsState: AsyncValue<MultimediaItem?>.data(item),
                  isMovie: false,
                  itemUrl: item.url,
                  onRefresh: () async {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final isolation = find.byKey(
        const ValueKey<String>('details-hero-top-isolation'),
      );
      final banner = find.byKey(
        const ValueKey<String>('details-hero-portrait-banner'),
      );
      final poster = find.byKey(const ValueKey<String>('details-hero-poster'));
      final info = find.byKey(const ValueKey<String>('details-hero-info'));

      expect(isolation, findsOneWidget);
      expect(banner, findsOneWidget);
      expect(poster, findsOneWidget);
      expect(info, findsOneWidget);

      final isolationRect = tester.getRect(isolation);
      final bannerRect = tester.getRect(banner);
      final posterRect = tester.getRect(poster);
      final infoRect = tester.getRect(info);

      expect(isolationRect.top, closeTo(0, 0.5));
      expect(isolationRect.height, closeTo(44, 0.5));
      expect(bannerRect.top, closeTo(isolationRect.bottom, 0.5));
      expect(bannerRect.width, closeTo(390, 0.5));
      expect(bannerRect.height, closeTo(390 * 9 / 16, 1));
      expect(posterRect.width, greaterThanOrEqualTo(118));
      expect(
        (posterRect.center.dy - infoRect.center.dy).abs(),
        lessThanOrEqualTo(2),
      );
    },
  );

  testWidgets(
    'story animation retains the action row without freezing updates',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final saved = ValueNotifier(false);
      addTearDown(saved.dispose);
      final item = MultimediaItem(
        title: 'Story',
        url: 'https://example.test/story',
        posterUrl: '',
      );
      const story = 'Chapter one\nChapter two\nChapter three\nChapter four';
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: DetailsDesktopHero(
                compact: true,
                displayItem: item,
                details: item,
                detailsState: AsyncData<MultimediaItem?>(item),
                isMovie: false,
                itemUrl: item.url,
                onRefresh: () async {},
                heroActions: ValueListenableBuilder<bool>(
                  valueListenable: saved,
                  builder: (_, value, _) => DetailsHeroActionRow(
                    children: [
                      const Text('Library'),
                      DetailsHeroFavoriteButton(
                        favorite: value,
                        onPressed: () => saved.value = !value,
                      ),
                    ],
                  ),
                ),
                story: const ExpandableText(text: story, maxLines: 2),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final row = tester.renderObject(find.byType(DetailsHeroActionRow));
      final favorite = find.byType(DetailsHeroFavoriteButton);
      final before = tester.getRect(favorite);
      final paragraph = tester.renderObject(find.text(story));
      await tester.tap(find.text('Show more'));
      await tester.pump();
      final previous = debugOnProfilePaint;
      final paints = <RenderObject>{};
      try {
        debugOnProfilePaint = paints.add;
        await tester.pump(const Duration(milliseconds: 58));
      } finally {
        debugOnProfilePaint = previous;
      }
      expect(paints, contains(paragraph));
      expect(paints, isNot(contains(row)));
      expect(tester.getRect(favorite), before);
      await tester.tap(favorite);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
      expect(find.text('Show less'), findsOneWidget);
      expect(tester.getRect(favorite), before);
    },
  );

  testWidgets(
    'phone keyboard resizes the live viewport without rebuilding the scroll view',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final area = ValueNotifier(const Size(390, 844));
      addTearDown(area.dispose);
      final item = MultimediaItem(
        title: 'A tall story',
        url: '/test',
        posterUrl: '',
      );
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: ValueListenableBuilder(
                  valueListenable: area,
                  builder: (_, size, child) =>
                      SizedBox.fromSize(size: size, child: child),
                  child: DetailsDesktopHero(
                    compact: true,
                    showPoster: true,
                    displayItem: item,
                    details: item,
                    detailsState: AsyncValue<MultimediaItem?>.data(item),
                    isMovie: false,
                    itemUrl: item.url,
                    onRefresh: () async {},
                    slivers: const [
                      SliverToBoxAdapter(child: SizedBox(height: 1200)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final view = find.byKey(
        const PageStorageKey<String>('desktop-details-info-tab'),
      );
      final original = tester.widget<CustomScrollView>(view);
      final scroll = find
          .descendant(of: view, matching: find.byType(Scrollable))
          .first;
      final position = tester.state<ScrollableState>(scroll).position;
      position.jumpTo(48);
      await tester.pumpAndSettle();
      final poster = find.byKey(const ValueKey('details-hero-poster'));
      final initial = tester.getRect(poster);
      final end = position.maxScrollExtent;
      for (final height in [720.0, 562.0, 698.0, 844.0]) {
        area.value = Size(390, height);
        await tester.pump();
        expect(tester.widget(view), same(original));
        expect(position.pixels, 48);
        expect(position.viewportDimension, height);
        expect(position.maxScrollExtent, closeTo(end + 844 - height, .01));
        expect(tester.getRect(poster), initial);
      }
      area.value = const Size(340, 698);
      await tester.pump();
      expect(tester.widget(view), isNot(same(original)));
      expect(
        tester.getRect(poster).top,
        closeTo(initial.top - 50 * 9 / 16, .01),
      );
      expect(tester.state<ScrollableState>(scroll).position, same(position));
      expect(position.pixels, 48);
    },
  );
}
