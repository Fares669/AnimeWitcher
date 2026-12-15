import 'dart:ui' show PointerDeviceKind, SemanticsAction;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_hero_carousel.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_card.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
// Keep the app's Material compatibility types in these route tests.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart' show SemanticsNode, RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../../support/test_fonts.dart';
import 'phone_render.dart';

typedef _Changes = ({List<int> ids, bool reduced, ScrollController? scroll});
MultimediaItem _item(int id) => MultimediaItem(
  title: 'عنوان $id',
  url: '/title/$id',
  posterUrl: '',
  provider: 'fixture',
);

class _Hero {
  _Hero(List<int> ids, {bool reduced = false, ScrollController? scroll})
    : state = ValueNotifier<_Changes>((
        ids: ids,
        reduced: reduced,
        scroll: scroll,
      ));
  late HeroCarouselController control;
  final ValueNotifier<_Changes> state;
  MultimediaItem? opened;
  MultimediaItem? played;
  Future<void> start(
    WidgetTester t, {
    bool desktop = false,
    Size? viewport,
    Widget Function(Widget)? shell,
    List<MultimediaItem> Function(List<int>)? entries,
    double scale = 1,
    bool capture = false,
  }) async {
    final visibility = VisibilityDetectorController.instance;
    final interval = visibility.updateInterval,
        fallback = artworkFallbackEnabled.value;
    visibility.updateInterval = Duration.zero;
    artworkFallbackEnabled.value = false;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize =
        viewport ?? (desktop ? const Size(1200, 820) : const Size(412, 820));
    addTearDown(() {
      visibility.updateInterval = interval;
      artworkFallbackEnabled.value = fallback;
      t.view.reset();
      state.dispose();
    });
    if (capture) await useDiscoveryFonts(t);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          deviceProfileProvider.overrideWith(
            (_) async => DeviceProfile(isDesktopOS: desktop),
          ),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: capture
              ? AppTheme.createDarkTheme(null).copyWith(
                  platform: desktop ? TargetPlatform.linux : TargetPlatform.iOS,
                )
              : null,
          home: Scaffold(
            body: ValueListenableBuilder<_Changes>(
              valueListenable: state,
              builder: (context, s, _) {
                final hero = MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    disableAnimations: s.reduced,
                    textScaler: TextScaler.linear(scale),
                  ),
                  child: HomeHeroCarousel(
                    movies:
                        entries?.call(s.ids) ??
                        [for (final id in s.ids) _item(id)],
                    scrollController: s.scroll,
                    onTap: (m) => opened = m,
                    onPlay: (m) => played = m,
                    onControllerReady: (c) => control = c,
                  ),
                );
                Widget content = shell?.call(hero) ?? hero;
                if (capture) {
                  content = RepaintBoundary(key: phoneRegion, child: content);
                }
                return content;
              },
            ),
          ),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 48));
  }

  Future<void> next(WidgetTester t) async {
    control.nextPage();
    await t.pump();
    await t.pump(const Duration(milliseconds: 450));
    await t.pump();
  }

  Future<void> finish(WidgetTester t) async {
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump();
  }
}

class _Scroll extends ScrollController {
  final callbacks = <VoidCallback>{};
  @override
  void addListener(VoidCallback cb) {
    callbacks.add(cb);
    super.addListener(cb);
  }

  @override
  void removeListener(VoidCallback cb) {
    callbacks.remove(cb);
    super.removeListener(cb);
  }
}

void main() {
  Finder caption(int id) => find.byWidgetPredicate(
    (w) =>
        w is Text &&
        w.data == 'عنوان $id' &&
        w.style?.fontWeight == FontWeight.w600,
  );
  testWidgets(
    'Home guard: A held touch opens the title originally pressed across the timer boundary',
    (t) async {
      final h = _Hero([1, 2]);
      await h.start(t);
      await t.pump(const Duration(seconds: 4));
      final held = await t.startGesture(
        t.getCenter(find.byType(HomeHeroCarousel)),
      );
      await t.pump(const Duration(milliseconds: 1900));
      await t.pump(const Duration(milliseconds: 600));
      await held.up();
      await t.pump();
      expect(h.opened?.url, '/title/1');
      expect(find.text('عنوان 2'), findsNothing);
      await h.finish(t);
    },
  );
  testWidgets(
    'Home guard: Cancel resumes only the remaining visible viewing time without getting stuck',
    (t) async {
      final h = _Hero([1, 2]);
      await h.start(t);
      await t.pump(const Duration(milliseconds: 3900));
      final held = await t.startGesture(
        t.getCenter(find.byType(HomeHeroCarousel)),
      );
      await t.pump(const Duration(seconds: 3));
      await held.cancel();
      await t.pump();
      await t.pump(const Duration(milliseconds: 650));
      expect(find.text('عنوان 2'), findsNothing);
      await t.pump(const Duration(milliseconds: 550));
      await t.pump(const Duration(milliseconds: 480));
      expect(find.text('عنوان 2'), findsWidgets);
      expect(h.opened, isNull);
      await h.finish(t);
    },
  );
  testWidgets(
    'Home guard: A hidden navigation branch cannot charge time to the next visible banner',
    (t) async {
      final h = _Hero([1, 2]);
      final ticking = ValueNotifier(true);
      addTearDown(ticking.dispose);
      await h.start(
        t,
        shell: (hero) => ValueListenableBuilder<bool>(
          valueListenable: ticking,
          child: hero,
          builder: (context, value, child) =>
              TickerMode(enabled: value, child: child!),
        ),
      );
      await t.pump(const Duration(seconds: 1));
      ticking.value = false;
      await t.pump();
      await t.pump(const Duration(seconds: 8));
      ticking.value = true;
      await t.pump();
      await t.pump(const Duration(milliseconds: 20));
      await t.pump(const Duration(milliseconds: 540));
      expect(find.text('عنوان 1'), findsWidgets);
      expect(find.text('عنوان 2'), findsNothing);
      await t.pump(const Duration(seconds: 4));
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text('عنوان 2'), findsWidgets);
      await h.finish(t);
    },
  );
  testWidgets(
    'Home guard: Inactive app time cannot silently switch the visible feature',
    (t) async {
      final h = _Hero([1, 2]);
      await h.start(t);
      final binding = t.binding;
      try {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await t.pump(const Duration(seconds: 7));
        await t.pump(const Duration(milliseconds: 480));
      } finally {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      }
      await t.pump();
      expect(find.text('عنوان 1'), findsWidgets);
      expect(find.text('عنوان 2'), findsNothing);
      await t.pump(const Duration(seconds: 6));
      await t.pump(const Duration(milliseconds: 450));
      expect(find.text('عنوان 2'), findsWidgets);
      await h.finish(t);
    },
  );
  testWidgets(
    'Home guard: Two fast desktop Next taps advance twice instead of dropping the second tap',
    (t) async {
      final h = _Hero([1, 2, 3]);
      await h.start(t, desktop: true);
      final local = MaterialLocalizations.of(
        t.element(find.byType(HomeHeroCarousel)),
      );
      final next = find.byTooltip(local.nextPageTooltip);
      await t.tap(next);
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      await t.tap(next);
      await t.pump();
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(milliseconds: 225));
      }
      expect(find.text('عنوان 3'), findsWidgets);
      expect(find.text('عنوان 2'), findsNothing);
      await t.tap(find.text('عنوان 3').first);
      expect(h.opened?.url, '/title/3');
      await h.finish(t);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
  testWidgets(
    'Home guard: A gesture begun on a retired feature cannot page the replacement catalogue',
    (t) async {
      final h = _Hero([1, 2, 3], reduced: true);
      await h.start(t);
      final g = await t.startGesture(
        t.getCenter(find.byType(HomeHeroCarousel)),
      );
      await g.moveBy(const Offset(-35, 0));
      await t.pump(const Duration(milliseconds: 120));
      await g.moveBy(const Offset(-110, 0));
      await t.pump(const Duration(milliseconds: 120));
      h.state.value = (ids: [5, 6], reduced: true, scroll: null);
      await t.pump();
      await g.up();
      await t.pump();
      expect(find.text('عنوان 5'), findsWidgets);
      expect(find.text('عنوان 6'), findsNothing);
      await t.timedDragFrom(
        t.getCenter(find.byType(HomeHeroCarousel)),
        const Offset(-140, 0),
        const Duration(milliseconds: 460),
      );
      await t.pump();
      expect(find.text('عنوان 6'), findsWidgets);
      await h.finish(t);
    },
  );
  testWidgets(
    'Home guard: Restoring the page offset applies caption parallax without a first-scroll jump',
    (t) async {
      final scroll = ScrollController(initialScrollOffset: 125);
      addTearDown(scroll.dispose);
      final h = _Hero([1], scroll: scroll);
      await h.start(
        t,
        shell: (hero) => CustomScrollView(
          controller: scroll,
          slivers: [
            SliverToBoxAdapter(child: hero),
            const SliverToBoxAdapter(child: SizedBox(height: 1800)),
          ],
        ),
      );
      expect(scroll.offset, 125);
      final title = caption(1);
      final start = t.getCenter(title);
      scroll.jumpTo(126);
      await t.pump();
      final moved = t.getCenter(title);
      expect(start.dy - moved.dy, closeTo(1.2, 0.2));
      await h.finish(t);
    },
  );
  testWidgets(
    'Home guard: A long featured rail fits a 320dp phone and lets users wrap to the last title',
    (t) async {
      final h = _Hero(List.generate(30, (i) => i + 1), reduced: true);
      await h.start(t, viewport: const Size(320, 690), capture: true);
      final issue = t.takeException();
      await captureDiscovery(t, 'home-hero-rail');
      expect(issue, isNull);
      await t.timedDragFrom(
        t.getCenter(find.byType(HomeHeroCarousel)),
        const Offset(130, 0),
        const Duration(milliseconds: 450),
      );
      await t.pump();
      expect(find.text('عنوان 30'), findsWidgets);
      expect(t.takeException(), isNull);
      await t.tap(find.text('عنوان 30').first);
      expect(h.opened?.url, '/title/30');
      await h.finish(t);
    },
  );
  testWidgets(
    'Home guard: Indicator work is bounded by the viewport rather than the full endpoint payload',
    (t) async {
      final h = _Hero(List.generate(120, (i) => i + 1), reduced: true);
      await h.start(t);
      final issue = t.takeException();
      final dots = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('hcd_'),
      );
      expect(dots.evaluate().length, inInclusiveRange(1, 24));
      expect(issue, isNull);
      await h.finish(t);
    },
  );
  testWidgets(
    'Home guard: Reduced motion updates the active dot in the same frame as the poster',
    (t) async {
      final h = _Hero([1, 2, 3], reduced: true);
      await h.start(t);
      final first = find.byKey(const ValueKey('hcd_0')),
          second = find.byKey(const ValueKey('hcd_1'));
      final large = t.getSize(first).width, small = t.getSize(second).width;
      expect(large, greaterThan(small));
      h.control.nextPage();
      await t.pump();
      expect(find.text('عنوان 2'), findsWidgets);
      expect(t.getSize(second).width, large);
      expect(t.getSize(first).width, small);
      await h.finish(t);
    },
  );
  testWidgets(
    'Home guard: Slide position supports forward and backward accessibility actions with wraparound',
    (t) async {
      final h = _Hero([1, 2, 3], reduced: true);
      await h.start(t);
      SemanticsNode indicator() {
        final matching = <SemanticsNode>[];
        void visit(SemanticsNode n) {
          if (n.getSemanticsData().hasAction(SemanticsAction.increase)) {
            matching.add(n);
          }
          n.visitChildren((child) {
            visit(child);
            return true;
          });
        }

        visit(t.getSemantics(find.byType(HomeHeroCarousel)));
        expect(matching, hasLength(1));
        return matching.single;
      }

      final local = MaterialLocalizations.of(
        t.element(find.byType(HomeHeroCarousel)),
      );
      String position(int at) =>
          '${local.formatDecimal(at)} / ${local.formatDecimal(3)}';
      final first = indicator();
      final data = first.getSemanticsData();
      expect(data.value, position(1));
      expect(data.increasedValue, position(2));
      expect(data.decreasedValue, position(3));
      first.owner!.performAction(first.id, SemanticsAction.decrease);
      await t.pump();
      expect(find.text('عنوان 3'), findsWidgets);
      final last = indicator();
      expect(last.getSemanticsData().value, position(3));
      last.owner!.performAction(last.id, SemanticsAction.increase);
      await t.pump();
      expect(find.text('عنوان 1'), findsWidgets);
      await h.finish(t);
    },
  );
  testWidgets(
    'Home guard: Empty repeated genre metadata never paints orphan separators',
    (t) async {
      final h = _Hero([1]);
      await h.start(
        t,
        entries: (_) => [
          _item(
            1,
          ).copyWith(tags: const ['  مغامرات ', ' ', 'غموض\n', 'مغامرات', '']),
        ],
      );
      expect(find.text('مغامرات • غموض'), findsOneWidget);
      await t.tap(find.text('مغامرات • غموض'));
      expect(h.opened?.url, '/title/1');
      await h.finish(t);
    },
  );
  testWidgets(
    'Home guard: Compact desktop preserves the title and Play above a long summary at 180 percent',
    (t) async {
      final h = _Hero([1, 2]);
      await h.start(
        t,
        desktop: true,
        viewport: const Size(1240, 364),
        scale: 1.8,
        capture: true,
        entries: (_) => [
          _item(1).copyWith(
            description: List.filled(
              30,
              'يحاول الأصدقاء اكتشاف المدينة المفقودة',
            ).join(' '),
            tags: const ['خيال', 'مغامرة'],
          ),
          _item(2),
        ],
      );
      final hero = find.byType(HomeHeroCarousel);
      final frame = t.getRect(hero);
      final title = t.getRect(caption(1));
      await captureDiscovery(t, 'home-hero-caption');
      expect(title.top, greaterThanOrEqualTo(frame.top));
      final play = AppLocalizations.of(t.element(hero))!.play;
      expect(find.text(play).hitTestable(), findsOneWidget);
      await t.tap(find.text(play));
      expect(h.played?.url, '/title/1');
      expect(h.opened, isNull);
      await h.finish(t);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
  testWidgets(
    'Home guard: Play is a named button for the specific title and does not also open Details',
    (t) async {
      final h = _Hero([1, 2]);
      await h.start(t, desktop: true);
      final hero = find.byType(HomeHeroCarousel);
      final play = AppLocalizations.of(t.element(hero))!.play;
      expect(find.text(play).hitTestable(), findsOneWidget);
      final node = t.getSemantics(find.text(play));
      final data = node.getSemanticsData();
      expect(data.label, contains('عنوان 1'));
      expect(data.label, contains(play));
      expect(data.flagsCollection.isButton, isTrue);
      node.owner!.performAction(node.id, SemanticsAction.tap);
      await t.pump();
      expect(h.played?.url, '/title/1');
      expect(h.opened, isNull);
      await h.finish(t);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
  testWidgets(
    'Home guard: Unlinked featured titles retain their own selection when rows reorder',
    (t) async {
      final h = _Hero([1, 2, 3], reduced: true);
      await h.start(
        t,
        entries: (ids) => [
          for (final id in ids) _item(id).copyWith(url: '', tmdbId: id),
        ],
      );
      await h.next(t);
      expect(find.text('عنوان 2'), findsWidgets);
      h.state.value = (ids: [2, 3, 1], reduced: true, scroll: null);
      await t.pump();
      expect(find.text('عنوان 2'), findsWidgets);
      await t.tap(find.text('عنوان 2').first);
      expect(h.opened?.tmdbId, 2);
      await h.finish(t);
    },
  );
  testWidgets(
    'Home guard: Shrinking a reused provider list cannot leave the selected slide out of range',
    (t) async {
      final h = _Hero([1, 2, 3], reduced: true);
      final data = [_item(1), _item(2), _item(3)];
      await h.start(t, entries: (_) => data);
      await h.next(t);
      expect(find.text('عنوان 2'), findsWidgets);
      data.removeRange(1, data.length);
      h.state.value = (ids: [1], reduced: true, scroll: null);
      await t.pump();
      expect(t.takeException(), isNull);
      expect(find.text('عنوان 1').hitTestable(), findsWidgets);
      await t.tap(find.text('عنوان 1').first);
      expect(h.opened?.url, '/title/1');
      await h.finish(t);
    },
  );
  testWidgets(
    'Home guard: Closing a catalogue while pressed cannot send a stale navigation callback',
    (t) async {
      final h = _Hero([1, 2]);
      await h.start(t);
      final held = await t.startGesture(
        t.getCenter(find.byType(HomeHeroCarousel)),
      );
      await t.pump();
      h.state.value = (ids: [], reduced: false, scroll: null);
      await t.pump();
      await held.up();
      await t.pump();
      expect(h.opened, isNull);
      expect(t.takeException(), isNull);
      h.state.value = (ids: [3, 4], reduced: false, scroll: null);
      await t.pump();
      await t.pump(const Duration(milliseconds: 48));
      await t.pump(const Duration(seconds: 6));
      await t.pump(const Duration(milliseconds: 550));
      expect(find.text('عنوان 4'), findsWidgets);
      await h.finish(t);
    },
  );
  testWidgets(
    'Home guard: Missing artwork cannot overlay a second copy of the title on a small phone',
    (t) async {
      final h = _Hero([1, 2]);
      await h.start(t, viewport: const Size(320, 690), capture: true);
      final titles = find.text('عنوان 1');
      await captureDiscovery(t, 'home-hero-empty-banner');
      expect(titles, findsOneWidget);
      expect(titles.hitTestable(), findsOneWidget);
      await t.tap(titles);
      expect(h.opened?.url, '/title/1');
      await h.finish(t);
    },
  );
  testWidgets(
    'Home guard: Large RTL captions leave clear space around desktop edge buttons',
    (t) async {
      final h = _Hero([1, 2], reduced: true);
      await h.start(
        t,
        desktop: true,
        viewport: const Size(1240, 364),
        scale: 1.8,
        capture: true,
        entries: (ids) => [
          for (final id in ids)
            _item(id).copyWith(tags: const ['خيال', 'مغامرة']),
        ],
      );
      final local = MaterialLocalizations.of(
        t.element(find.byType(HomeHeroCarousel)),
      );
      final button = find.byTooltip(local.nextPageTooltip);
      final arrow = t.getRect(button);
      final genres = t.getRect(find.text('خيال • مغامرة'));
      expect(arrow.top, lessThan(genres.bottom));
      expect(arrow.bottom, greaterThan(genres.top));
      expect(arrow.left - genres.right, greaterThanOrEqualTo(8));
      await t.tap(button);
      await t.pump();
      expect(find.text('عنوان 2'), findsWidgets);
      await h.finish(t);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
  testWidgets(
    'Home guard: A blank translated heading falls back to the catalogue name without changing its link',
    (t) async {
      final h = _Hero([1]);
      await h.start(
        t,
        entries: (_) => [
          _item(1).copyWith(
            title: '  ',
            syncData: const {'englishTitle': '   Midnight Library  '},
          ),
        ],
      );
      final actual = find.text('Midnight Library').hitTestable();
      expect(actual, findsOneWidget);
      await t.tap(actual);
      expect(h.opened?.url, '/title/1');
      await h.finish(t);
    },
  );
  testWidgets(
    'Home guard: A non-Arabic synopsis uses the direction of its first letter while retaining RTL placement',
    (t) async {
      const story = '2031: A new evening in the city.';
      final h = _Hero([1]);
      await h.start(
        t,
        desktop: true,
        entries: (_) => [_item(1).copyWith(description: story)],
      );
      final text = find.text(story);
      expect(text, findsOneWidget);
      final node = t.renderObject<RenderParagraph>(
        find.descendant(of: text, matching: find.byType(RichText)),
      );
      expect(node.textDirection, TextDirection.ltr);
      expect(t.getRect(text).right, closeTo(t.getRect(caption(1)).right, 1));
      await h.finish(t);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    '278 landscape Home hero keeps long captions out of the side cutouts without letterboxing artwork',
    (t) async {
      final fallback = artworkFallbackEnabled.value;
      final interval = VisibilityDetectorController.instance.updateInterval;
      artworkFallbackEnabled.value = false;
      VisibilityDetectorController.instance.updateInterval = Duration.zero;
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(844, 390);
      t.view.viewPadding = const FakeViewPadding(left: 47, right: 47);
      t.view.padding = const FakeViewPadding(left: 47, right: 47);
      addTearDown(() {
        artworkFallbackEnabled.value = fallback;
        VisibilityDetectorController.instance.updateInterval = interval;
        debugDefaultTargetPlatformOverride = null;
        t.view.reset();
      });
      await t.runAsync(() async {
        await TestFonts.loadFamily('Readex Pro', [
          for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold'])
            'assets/fonts/readex_pro/ReadexPro-$weight.ttf',
        ]);
      });
      final label = List.filled(6, 'مغامرات الساحر المجهول').join(' ');
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            deviceProfileProvider.overrideWith(
              (_) async => const DeviceProfile(),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(
              fontFamily: 'Readex Pro',
              platform: TargetPlatform.iOS,
            ),
            home: Scaffold(
              body: HomeHeroCarousel(
                movies: [
                  MultimediaItem(
                    title: label,
                    url: '/catalog/long',
                    posterUrl: '',
                  ),
                ],
                onTap: (_) {},
              ),
            ),
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      final title = find.byWidgetPredicate(
        (w) => w is Text && w.data == label && w.style?.fontSize == 18,
      );
      expect(title, findsOneWidget);
      final bounds = t.getRect(title);
      final artwork = t.getRect(find.byType(FallbackPosterImage));
      debugPrint(
        'DISC278 caption=${bounds.left}..${bounds.right} art=${artwork.left}..${artwork.right}',
      );
      expect(artwork.left, 0);
      expect(artwork.right, 844);
      expect(bounds.left, greaterThanOrEqualTo(47));
      expect(bounds.right, lessThanOrEqualTo(797));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
    },
  );

  testWidgets('235 hovering over a desktop hero pauses slide rotation', (
    t,
  ) async {
    final h = _Hero([1, 2]);
    await h.start(t, desktop: true);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(
      location: t.getCenter(find.byType(HomeHeroCarousel)),
    );
    await t.pump();
    await t.pump(const Duration(seconds: 6));
    await t.pump(const Duration(milliseconds: 450));
    final stillFirst = find.text('عنوان 1').evaluate().isNotEmpty;
    debugPrint('DISC235 hovered6sStillFirst=$stillFirst');
    expect(stillFirst, isTrue);
    await mouse.removePointer();
    await t.pump();
    await t.pump(const Duration(seconds: 5));
    await t.pump(const Duration(milliseconds: 450));
    expect(find.text('عنوان 2'), findsWidgets);
    await h.finish(t);
  });

  testWidgets(
    '236 focused hero never advances unexpectedly during keyboard browsing',
    (t) async {
      final h = _Hero([1, 2]);
      await h.start(t, desktop: true);
      final control = t
          .widgetList<FocusableActionDetector>(
            find.descendant(
              of: find.byType(HomeHeroCarousel),
              matching: find.byType(FocusableActionDetector),
            ),
          )
          .firstWhere((f) => f.focusNode?.debugLabel == 'carousel_anchor');
      control.focusNode!.requestFocus();
      await t.pump();
      await t.pump(const Duration(seconds: 6));
      await t.pump(const Duration(milliseconds: 450));
      final stillFirst = find.text('عنوان 1').evaluate().isNotEmpty;
      debugPrint('DISC236 focused6sStillFirst=$stillFirst');
      expect(stillFirst, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      expect(find.text('عنوان 2'), findsWidgets);
      await h.finish(t);
    },
  );

  testWidgets(
    '237 a crossfade exposes only the incoming title to accessibility',
    (t) async {
      final h = _Hero([1, 2]);
      await h.start(t);
      h.control.nextPage();
      await t.pump();
      await t.pump(const Duration(milliseconds: 170));
      expect(find.text('عنوان 1'), findsWidgets);
      final outgoing = find.bySemanticsLabel(RegExp('عنوان 1'));
      final incoming = find.bySemanticsLabel(RegExp('عنوان 2'));
      debugPrint(
        'DISC237 outgoing=${outgoing.evaluate().length} incoming=${incoming.evaluate().length}',
      );
      expect(outgoing, findsNothing);
      expect(incoming, findsWidgets);
      await h.finish(t);
    },
  );

  testWidgets('238 enabling reduced motion ends an already active crossfade', (
    t,
  ) async {
    final h = _Hero([1, 2]);
    await h.start(t);
    h.control.nextPage();
    await t.pump();
    await t.pump(const Duration(milliseconds: 80));
    expect(find.text('عنوان 1'), findsWidgets);
    h.state.value = (ids: [1, 2], reduced: true, scroll: null);
    await t.pump();
    debugPrint(
      'DISC238 oldTitleAfterReducedMotion=${find.text('عنوان 1').evaluate().length}',
    );
    expect(find.text('عنوان 1'), findsNothing);
    expect(find.text('عنوان 2'), findsWidgets);
    await h.finish(t);
  });

  testWidgets('239 a deliberate slow mobile swipe still moves the hero', (
    t,
  ) async {
    final h = _Hero([1, 2, 3], reduced: true);
    await h.start(t);
    await t.timedDragFrom(
      t.getCenter(find.byType(HomeHeroCarousel)),
      const Offset(-160, 0),
      const Duration(milliseconds: 950),
    );
    await t.pump();
    final onSecond = find.text('عنوان 2').evaluate().isNotEmpty;
    debugPrint('DISC239 slow160pxSwipeAdvanced=$onSecond');
    expect(onSecond, isTrue);
    await h.finish(t);
  });

  testWidgets(
    '240 a slow swipe in the opposite direction reaches the previous hero',
    (t) async {
      final h = _Hero([1, 2, 3], reduced: true);
      await h.start(t);
      await t.timedDragFrom(
        t.getCenter(find.byType(HomeHeroCarousel)),
        const Offset(160, 0),
        const Duration(milliseconds: 950),
      );
      await t.pump();
      expect(find.text('عنوان 3'), findsWidgets);
      await h.finish(t);
    },
  );

  testWidgets('241 an incidental short slow drag does not change the hero', (
    t,
  ) async {
    final h = _Hero([1, 2], reduced: true);
    await h.start(t);
    await t.timedDragFrom(
      t.getCenter(find.byType(HomeHeroCarousel)),
      const Offset(-31, 0),
      const Duration(milliseconds: 260),
    );
    await t.pump();
    expect(find.text('عنوان 1'), findsWidgets);
    expect(find.text('عنوان 2'), findsNothing);
    await h.finish(t);
  });

  testWidgets('242 regular visible idle hero still progresses automatically', (
    t,
  ) async {
    final h = _Hero([1, 2]);
    await h.start(t);
    await t.pump(const Duration(seconds: 5));
    await t.pump(const Duration(milliseconds: 450));
    await t.pump();
    expect(find.text('عنوان 2'), findsWidgets);
    expect(find.text('عنوان 1'), findsNothing);
    await h.finish(t);
  });

  testWidgets(
    '110 a shorter Home refresh while crossfading still renders and opens a surviving card',
    (t) async {
      final h = _Hero([1, 2, 3]);
      await h.start(t);
      await h.next(t);
      h.control.nextPage();
      await t.pump();
      h.state.value = (ids: [5], reduced: false, scroll: null);
      await t.pump();
      final err = t.takeException();
      debugPrint('DISC110 refreshError=${err.runtimeType}');
      expect(err, isNull);
      expect(find.text('عنوان 5'), findsWidgets);
      await t.tap(find.text('عنوان 5').first);
      expect(h.opened?.url, '/title/5');
      await h.finish(t);
    },
  );
  testWidgets(
    '111 a reordered Home response keeps the action on the same provider title',
    (t) async {
      final h = _Hero([1, 2, 3]);
      await h.start(t);
      await h.next(t);
      expect(find.text('عنوان 2'), findsWidgets);
      h.state.value = (ids: [3, 1, 2], reduced: false, scroll: null);
      await t.pump();
      final same = find.text('عنوان 2').evaluate().isNotEmpty;
      debugPrint('DISC111 sameTitleAfterReorder=$same');
      expect(same, isTrue);
      await t.tap(find.text('عنوان 2').first);
      expect(h.opened?.url, '/title/2');
      await h.finish(t);
    },
  );
  testWidgets('112 a lone Home banner does not tick the automatic slideshow', (
    t,
  ) async {
    final h = _Hero([1]);
    await h.start(t);
    await t.pump(const Duration(milliseconds: 750));
    await t.pump();
    final calls = t.binding.transientCallbackCount;
    debugPrint('DISC112 transientFrameCallbacks=$calls');
    expect(calls, 0);
    await h.finish(t);
  });
  testWidgets(
    '113 reduced motion stops automatic Home advancement but manual paging still works',
    (t) async {
      final h = _Hero([1, 2], reduced: true);
      await h.start(t);
      await t.pump(const Duration(seconds: 6));
      await t.pump(const Duration(milliseconds: 450));
      await t.pump();
      final stays = find.text('عنوان 1').evaluate().isNotEmpty;
      debugPrint('DISC113 staysAfter6s=$stays');
      expect(stays, isTrue);
      await h.next(t);
      expect(find.text('عنوان 2'), findsWidgets);
      await h.finish(t);
    },
  );
  testWidgets(
    '114 Arabic desktop hero controls say next and previous and preserve physical directions',
    (t) async {
      final h = _Hero([1, 2]);
      await h.start(t, desktop: true);
      final l = MaterialLocalizations.of(
        t.element(find.byType(HomeHeroCarousel)),
      );
      final next = find.byTooltip(l.nextPageTooltip),
          previous = find.byTooltip(l.previousPageTooltip);
      debugPrint(
        'DISC114 namedNext=${next.evaluate().length} namedPrevious=${previous.evaluate().length}',
      );
      expect(next, findsOneWidget);
      expect(previous, findsOneWidget);
      expect(
        t
            .getSemantics(find.byIcon(Icons.chevron_right_rounded))
            .getSemanticsData()
            .flagsCollection
            .isButton,
        isTrue,
      );
      expect(t.getCenter(next).dx, greaterThan(t.getCenter(previous).dx));
      await t.tap(next);
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      expect(find.text('عنوان 2'), findsWidgets);
      await h.finish(t);
    },
  );
  testWidgets(
    '115 swapping the parent scroll controller releases the old parallax listener',
    (t) async {
      final a = _Scroll(), b = _Scroll();
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      final h = _Hero([1], scroll: a);
      await h.start(t);
      expect(a.callbacks.length, 1);
      h.state.value = (ids: [1], reduced: false, scroll: b);
      await t.pump();
      debugPrint(
        'DISC115 oldListeners=${a.callbacks.length} new=${b.callbacks.length}',
      );
      expect(a.callbacks, isEmpty);
      expect(b.callbacks.length, 1);
      await h.finish(t);
      expect(b.callbacks, isEmpty);
    },
  );
  testWidgets(
    '116 an undated news article does not reserve a phantom line of metadata',
    (t) async {
      await t.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topCenter,
              child: NewsCard(
                compact: false,
                item: NewsItem(id: '42', title: 'موعد العرض', imageUrl: ''),
              ),
            ),
          ),
        ),
      );
      final empty = find.descendant(
        of: find.byType(NewsCard),
        matching: find.text(''),
      );
      debugPrint('DISC116 emptyDateLines=${empty.evaluate().length}');
      expect(empty, findsNothing);
    },
  );
  testWidgets(
    '117 tapping linked anime inside a news card does not also open the article',
    (t) async {
      var article = 0, anime = 0;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NewsCard(
              item: const NewsItem(
                id: '12',
                title: 'خبر',
                imageUrl: '',
                animeId: '9',
              ),
              onOpen: () => article++,
              onAnimeTap: () => anime++,
            ),
          ),
        ),
      );
      await t.tap(find.byTooltip('فتح الأنمي'));
      await t.pump();
      debugPrint('DISC117 anime=$anime article=$article');
      expect((anime, article), (1, 0));
      await t.tap(find.text('خبر'));
      await t.pump();
      expect((anime, article), (1, 1));
    },
  );
}
