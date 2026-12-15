import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/navigation/app_layout_style.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_hero_carousel.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/onboarding/first_run_setup_screen.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../../support/memory_storage_service.dart';

final _hero = MultimediaItem(
  title: 'مسلسل المقدمة',
  url: 'https://hero.fixture.invalid/watch/hero',
  posterUrl: '',
  provider: 'fixture.hero',
);

final class _Source extends AnimeWitcherProvider {
  @override
  String get packageName => 'fixture.hero';
  @override
  String get name => 'Fixture';
  @override
  String get mainUrl => 'https://hero.fixture.invalid';
  @override
  String get version => '1';
  @override
  List<String> get languages => const ['ar'];
  @override
  Set<ProviderType> get supportedTypes => const {ProviderType.anime};

  @override
  Future<MultimediaItem> getDetails(String url) async =>
      throw StateError('Details must stop at the fake route boundary.');
  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => const {};
  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async => const [];
  @override
  Future<List<StreamResult>> loadStreams(String url) async => const [];
}

final class _SignedOut extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

final class _EmptyHistory extends ContinueWatchingNotifier {
  @override
  List<HistoryItem> build() => const [];
  @override
  Future<void> refreshFromServer() async {}
}

final class _HomeCatalogue extends HomeData {
  @override
  HomeState build() => HomeSuccess({
    'Trending': [_hero],
    for (var i = 0; i < 10; i++)
      'مجموعة $i': [
        MultimediaItem(
          title: 'عمل $i',
          url: 'https://hero.fixture.invalid/work/$i',
          posterUrl: '',
        ),
      ],
  });
}

final class _RouteProbe {
  late final GoRouter router;
  DetailsRouteExtra? opened;
}

Future<_RouteProbe> _mount(WidgetTester t) async {
  final original = debugDefaultTargetPlatformOverride;
  final fallback = artworkFallbackEnabled.value;
  final interval = VisibilityDetectorController.instance.updateInterval;
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  artworkFallbackEnabled.value = false;
  VisibilityDetectorController.instance.updateInterval = Duration.zero;
  t.view.physicalSize = const Size(1400, 900);
  t.view.devicePixelRatio = 1;
  addTearDown(() {
    debugDefaultTargetPlatformOverride = original;
    artworkFallbackEnabled.value = fallback;
    VisibilityDetectorController.instance.updateInterval = interval;
    t.view.reset();
  });
  final storage = MemoryStorageService()
    ..settings[FirstRunSetup.storageKey] = 'done'
    ..settings[AppLayoutStyleNotifier.storageKey] =
        AppLayoutStyle.sideRail.name;
  final source = _Source();
  final container = ProviderContainer(
    overrides: [
      storageServiceProvider.overrideWithValue(storage),
      extensionManagerProvider.overrideWithValue([source]),
      activeProviderProvider.overrideWithValue(source),
      animeWitcherAccountControllerProvider.overrideWith(_SignedOut.new),
      continueWatchingProvider.overrideWith(_EmptyHistory.new),
      homeDataProvider.overrideWith(_HomeCatalogue.new),
      mangaHasOwnTabProvider.overrideWithValue(false),
      deviceProfileProvider.overrideWith(
        (_) async => const DeviceProfile(isDesktopOS: true),
      ),
    ],
  );
  final fixture = _RouteProbe();
  final router = fixture.router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, _) => const HomeScreen()),
      GoRoute(
        path: '/details',
        builder: (_, route) {
          fixture.opened = route.extra! as DetailsRouteExtra;
          return const Scaffold(body: Text('حدّ التفاصيل الوهمي'));
        },
      ),
    ],
  );
  addTearDown(() {
    router.dispose();
    container.dispose();
  });
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        routerConfig: router,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData.dark(),
      ),
    ),
  );
  await t.pumpAndSettle();
  expect(find.byType(HomeScreen), findsOneWidget);
  expect(_playLabel(), findsOneWidget);
  return fixture;
}

Finder _playLabel() => find.descendant(
  of: find.byType(HomeHeroCarousel),
  matching: find.text('تشغيل'),
);

ScrollController _homeScroll(WidgetTester t) =>
    t.widget<HomeHeroCarousel>(find.byType(HomeHeroCarousel)).scrollController!;

Future<void> _fadeHero(WidgetTester t) async {
  final hero = t.getSize(find.byType(HomeHeroCarousel));
  final controller = _homeScroll(t);
  expect(controller.position.maxScrollExtent, greaterThan(0.52 * hero.height));
  controller.jumpTo(hero.height * 0.52);
  await t.pumpAndSettle();
  final opacity = find.ancestor(
    of: _playLabel(),
    matching: find.byWidgetPredicate((w) => w is Opacity && w.opacity == 0),
  );
  expect(opacity, findsOneWidget);
}

DetailsRouteExtra? _opened(_RouteProbe fixture) => fixture.opened;

Future<void> _settleRoute(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 450));
}

void main() {
  testWidgets('hover keeps the Home Play control and its focus node mounted', (
    tester,
  ) async {
    final router = await _mount(tester);
    final hero = find.byType(HomeHeroCarousel);
    final play = tester.renderObject(_playLabel());
    final focus = Focus.of(tester.element(_playLabel()));
    final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);

    await pointer.addPointer(location: tester.getCenter(hero));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 87));
    expect(tester.renderObject(_playLabel()), same(play));
    expect(Focus.of(tester.element(_playLabel())), same(focus));
    await pointer.removePointer();
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(_playLabel())), same(focus));

    await tester.tap(_playLabel());
    await _settleRoute(tester);
    expect(_opened(router)?.item, same(_hero));
    expect(_opened(router)?.autoPlay, isTrue);
  });

  testWidgets(
    '290 transparent Home hero Play does not intercept a normal poster content tap',
    (t) async {
      final router = await _mount(t);
      await _fadeHero(t);
      final hit = t.getCenter(_playLabel());
      final origin = t.getRect(find.byType(HomeHeroCarousel));
      expect(origin.contains(hit), isTrue);
      expect(hit.dy, greaterThan(70));
      // Direct test of the Play InkWell hit path, independent of route fields.
      final play = find
          .ancestor(of: _playLabel(), matching: find.byType(InkWell))
          .first;
      expect(play, findsOneWidget);
      final hitPlay = play.hitTestable().evaluate().isNotEmpty;
      debugPrint('DISC290 hiddenPlayHittable=$hitPlay point=$hit');
      await t.tapAt(hit);
      await _settleRoute(t);
      expect(_opened(router)?.item, same(_hero));
      expect(_opened(router)?.autoPlay, isFalse);
      expect(hitPlay, isFalse);
    },
  );

  testWidgets('291 faded Play is not a keyboard focus target', (t) async {
    await _mount(t);
    final before = Focus.of(t.element(_playLabel()));
    expect(before.canRequestFocus, isTrue);
    await _fadeHero(t);
    final hidden = Focus.of(t.element(_playLabel()));
    debugPrint('DISC291 hiddenCanFocus=${hidden.canRequestFocus}');
    expect(hidden.canRequestFocus, isFalse);
    hidden.requestFocus();
    await t.pump();
    expect(hidden.hasPrimaryFocus, isFalse);
  });

  testWidgets(
    '292 visible Home Play starts the selected title rather than only opening its description',
    (t) async {
      final router = await _mount(t);
      await t.tap(_playLabel());
      await _settleRoute(t);
      final result = _opened(router);
      debugPrint('DISC292 visiblePlayAutoPlay=${result?.autoPlay}');
      expect(result?.item, same(_hero));
      expect(result?.autoPlay, isTrue);
    },
  );

  testWidgets(
    '293 a normal visible Home hero title opens its details without autoplay',
    (t) async {
      final router = await _mount(t);
      final title = find
          .descendant(
            of: find.byType(HomeHeroCarousel),
            matching: find.text(_hero.title),
          )
          .hitTestable();
      expect(title, findsOneWidget);
      await t.tap(title);
      await _settleRoute(t);
      expect(_opened(router)?.item, same(_hero));
      expect(_opened(router)?.autoPlay, isFalse);
    },
  );
}
