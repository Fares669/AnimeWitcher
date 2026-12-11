import 'dart:ui' show PointerDeviceKind;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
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
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../../support/test_fonts.dart';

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
  Future<void> start(WidgetTester t, {bool desktop = false}) async {
    final visibility = VisibilityDetectorController.instance;
    final interval = visibility.updateInterval,
        fallback = artworkFallbackEnabled.value;
    visibility.updateInterval = Duration.zero;
    artworkFallbackEnabled.value = false;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = desktop
        ? const Size(1200, 820)
        : const Size(412, 820);
    addTearDown(() {
      visibility.updateInterval = interval;
      artworkFallbackEnabled.value = fallback;
      t.view.reset();
      state.dispose();
    });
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
          home: Scaffold(
            body: ValueListenableBuilder<_Changes>(
              valueListenable: state,
              builder: (context, s, _) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(disableAnimations: s.reduced),
                child: HomeHeroCarousel(
                  movies: [for (final id in s.ids) _item(id)],
                  scrollController: s.scroll,
                  onTap: (m) => opened = m,
                  onControllerReady: (c) => control = c,
                ),
              ),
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
