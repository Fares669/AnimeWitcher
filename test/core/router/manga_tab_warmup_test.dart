import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/navigation/app_layout_style.dart';
import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/providers/locale_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_poster_rail_layout.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_section_header.dart';
import 'package:animewitcher/features/home/presentation/widgets/latest_manga_chapters_section.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/manga/presentation/manga_home_screen.dart';
import 'package:animewitcher/features/manga/presentation/manga_view_all_screen.dart';
import 'package:animewitcher/features/onboarding/first_run_setup_screen.dart';
import 'package:animewitcher/features/search/data/mal_rankings.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/paged_rail.dart';
import 'package:dio/dio.dart';
// Match the app shell's Material compatibility API.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../support/memory_storage_service.dart';

MultimediaItem _item(String title) => MultimediaItem(
  title: title,
  url: 'https://example.test/manga/${Uri.encodeComponent(title)}',
  posterUrl: '',
  contentType: MultimediaContentType.manga,
);

class _Source extends AnimeWitcherNativeProvider {
  _Source(StorageService storage)
    : super(
        Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) => handler.reject(
                DioException(
                  requestOptions: options,
                  error: StateError('No external requests in the fixture'),
                ),
              ),
            ),
          ),
        SettingsRepository(storage),
      );

  int latestCalls = 0;
  int latestCount = 1;
  int popularCalls = 0;
  Future<String>? nextLatest;
  Future<String>? nextPopular;

  @override
  Future<MangaLatestChapterPage> getLatestMangaPage({
    int offset = 0,
    int limit = 30,
  }) async {
    latestCalls++;
    final title = await nextLatest ?? 'Fixture latest';
    return MangaLatestChapterPage(
      items: [
        for (var index = 0; index < latestCount; index++)
          MangaLatestChapter(
            // The first two share one title and an empty chapter URL, as
            // on the compact native feed. Their chapter IDs stay distinct.
            manga: _item(index < 2 ? title : '$title ${index + 1}'),
            chapter: MangaChapter(
              id: 'chapter-${index + 2}',
              mangaId: index < 2 ? 'fixture' : 'fixture-$index',
              url: '',
              name: 'الفصل ${index + 2}',
              number: (index + 2).toDouble(),
            ),
          ),
      ],
      nextOffset: latestCount,
      hasMore: false,
    );
  }

  @override
  Future<ProviderMediaPage> searchMangaPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    popularCalls++;
    final title = await nextPopular ?? 'Fixture popular';
    return ProviderMediaPage(
      items: [_item(title)],
      nextOffset: 1,
      hasMore: false,
    );
  }
}

class _Extensions extends ExtensionManager {
  _Extensions(this._source);
  final _Source _source;
  @override
  List<AnimeWitcherProvider> build() => [_source];

  void replaceSource(_Source source) => state = [source];
}

class _Home extends HomeData {
  @override
  HomeState build() => const HomeSuccess({});
}

class _History extends ContinueWatchingNotifier {
  @override
  List<HistoryItem> build() => const [];
}

class _Account extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

class _Settings extends GeneralSettingsNotifier {
  @override
  GeneralSettings build() => const GeneralSettings(hiddenTaskbarItems: {});
}

class _NoArtwork extends ArtworkFallbackService {
  _NoArtwork(StorageService storage) : super(Dio(), storage);

  @override
  Future<({String? cover, String? banner})> mangaArtwork({
    int? malId,
    String title = '',
  }) async => (cover: null, banner: null);
}

class _LocaleStorage extends MemoryStorageService {
  @override
  String getLanguage() => getString('language') ?? 'ar';

  @override
  Future<void> setLanguage(String value) => setString('language', value);
}

Future<_Source> _pumpHome(
  WidgetTester tester, {
  Locale? systemLocale,
  int latestCount = 1,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final visibility = VisibilityDetectorController.instance;
  final originalInterval = visibility.updateInterval;
  visibility.updateInterval = Duration.zero;
  addTearDown(() => visibility.updateInterval = originalInterval);
  final storage = _LocaleStorage()
    ..settings[FirstRunSetup.storageKey] = 'done'
    ..settings[AppLayoutStyleNotifier.storageKey] = AppLayoutStyle.dock.name;
  if (systemLocale != null) {
    tester.platformDispatcher.localesTestValue = [systemLocale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await storage.setLanguage(AppLanguage.system.preference);
  }
  final source = _Source(storage)..latestCount = latestCount;
  final router = GoRouter(
    initialLocation: '/home',
    navigatorKey: rootNavigatorKey,
    routes: $appRoutes,
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
        extensionManagerProvider.overrideWith(() => _Extensions(source)),
        homeDataProvider.overrideWith(_Home.new),
        continueWatchingProvider.overrideWith(_History.new),
        animeWitcherAccountControllerProvider.overrideWith(_Account.new),
        generalSettingsProvider.overrideWith(_Settings.new),
        artworkFallbackServiceProvider.overrideWithValue(_NoArtwork(storage)),
        homeMalRankingPageProvider.overrideWith(
          (ref, ranking) async =>
              const ProviderMediaPage(items: [], nextOffset: 0, hasMore: false),
        ),
      ],
      child: Consumer(
        builder: (_, ref, _) => MaterialApp.router(
          routerConfig: router,
          locale: systemLocale == null
              ? const Locale('ar')
              : ref.watch(localeProvider).localeOverride,
          localeListResolutionCallback: resolveAppLocale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ),
    ),
  );
  await tester.pump();
  expect(find.byType(HomeScreen), findsOneWidget);
  return source;
}

Future<void> _openManga(WidgetTester tester) async {
  await tester.tap(find.byIcon(TaskbarDestination.manga.icon).hitTestable());
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  expect(find.byType(MangaHomeScreen), findsOneWidget);
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

void main() {
  for (final (locale, arabic) in [
    (const Locale('en', 'GB'), false),
    (const Locale('ar', 'EG'), true),
  ]) {
    testWidgets('Manga dock keeps compact New Chapters right-to-left in $locale', (
      tester,
    ) async {
      final source = await _pumpHome(
        tester,
        systemLocale: locale,
        latestCount: 9,
      );
      expect((source.latestCalls, source.popularCalls), (0, 0));
      await _openManga(tester);
      await tester.pumpAndSettle();
      final screen = find.byType(MangaHomeScreen);
      final screenState = tester.state(screen);
      final route = ModalRoute.of(tester.element(screen));
      final shelf = find.descendant(
        of: screen,
        matching: find.byType(LatestMangaChaptersSection),
      );
      final rail = find.descendant(of: shelf, matching: find.byType(PagedRail));
      final viewport = find.descendant(
        of: rail,
        matching: find.byType(ListView),
      );
      final scrollable = find.descendant(
        of: viewport,
        matching: find.byType(Scrollable),
      );
      final railElement = tester.element(rail);
      final scrollHost = tester.state<ScrollableState>(scrollable);
      final (
        horizontalPadding: inset,
        spacing: gap,
        :cardWidth,
        listHeight: _,
      ) = homePosterRailLayout(
        railElement,
        isPortrait: true,
      );
      final pager = tester.widget<PagedRail>(rail);
      final stride = pager.itemExtent;
      final controller = pager.controller!;
      expect(
        Localizations.localeOf(railElement).languageCode,
        locale.languageCode,
      );
      expect((source.latestCalls, source.popularCalls), (1, 1));

      List<MangaLatestChapter> entries() =>
          tester.widget<LatestMangaChaptersSection>(shelf).items;
      final original = entries();
      expect(original.map((entry) => entry.chapter.id), [
        for (var i = 2; i <= 10; i++) 'chapter-$i',
      ]);
      expect(original.first.manga.url, original[1].manga.url);
      expect(original.first.chapter.url, isEmpty);
      expect(original[1].chapter.url, isEmpty);
      Finder card(int index) => find.descendant(
        of: rail,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is LatestMangaChapterCard &&
              widget.entry.chapter.id == original[index].chapter.id,
        ),
      );
      Rect cardRect(int index) => tester.getRect(card(index));
      double leading(int index) {
        final box = tester.getRect(viewport);
        final poster = cardRect(index);
        return box.right - poster.right;
      }

      expect(card(0).hitTestable(), findsOneWidget);
      expect(card(1).hitTestable(), findsOneWidget);
      expect(cardRect(0).width, closeTo(cardWidth, .5));
      final head = leading(0);
      final first = cardRect(0);
      final second = cardRect(1);
      final physicalGap = first.left - second.right;
      final direction = Directionality.of(railElement);
      expect(
        Directionality.of(tester.element(card(0))),
        arabic ? TextDirection.rtl : TextDirection.ltr,
      );
      final axis = scrollHost.position.axisDirection;
      void expectHeader({required bool isArabic}) {
        final title = find.descendant(
          of: shelf,
          matching: find.text(isArabic ? 'فصول جديدة' : 'New chapters'),
        );
        final viewAll = find.descendant(
          of: shelf,
          matching: find.byType(HomeViewAllButton),
        );
        expect(title.hitTestable(), findsOneWidget);
        expect(viewAll.hitTestable(), findsOneWidget);
        final titleBox = tester.getRect(title);
        final actionBox = tester.getRect(viewAll);
        // Long test-font labels may fill the available column. Touching
        // layout bounds still leave the action's own built-in padding.
        expect(titleBox.center.dx, greaterThan(actionBox.center.dx));
        expect(titleBox.left, greaterThanOrEqualTo(actionBox.right - .5));
      }

      expectHeader(isArabic: arabic);

      final drag = await tester.startGesture(tester.getCenter(viewport));
      await drag.moveBy(const Offset(24, 0));
      await tester.pump();
      await drag.moveBy(Offset(stride, 0));
      await tester.pump(const Duration(milliseconds: 350));
      await drag.up();
      await tester.pumpAndSettle();
      final offset = controller.offset;
      final witness =
          '${locale.languageCode} direction=$direction axis=$axis '
          'x=${first.center.dx},${second.center.dx} head=$head gap=$physicalGap '
          'drag-offset=$offset stride=$stride reads=${source.latestCalls}/${source.popularCalls}';
      debugPrint('MANGA_COMPACT_DIRECTION $witness');
      expect(direction, TextDirection.rtl, reason: witness);
      expect(axis, AxisDirection.left, reason: witness);
      expect(head, closeTo(inset, .5), reason: witness);
      expect(physicalGap, closeTo(gap, .5), reason: witness);
      expect(offset, greaterThan(0), reason: witness);
      final selected = (offset / stride).round();
      expect(selected, inExclusiveRange(0, original.length - 1));
      expect(offset, closeTo(selected * stride, .5), reason: witness);
      expect(leading(selected), closeTo(inset, .5));
      expect((source.latestCalls, source.popularCalls), (1, 1));

      // Keep the same dock route, catalogue snapshot and offset as the
      // platform locale flips while a scrolled chapter is visible.
      tester.platformDispatcher.localesTestValue = [
        arabic ? const Locale('en', 'GB') : const Locale('ar', 'EG'),
      ];
      await tester.pumpAndSettle();
      expect(tester.state(screen), same(screenState));
      expect(ModalRoute.of(tester.element(screen)), same(route));
      expect(tester.element(rail), same(railElement));
      expect(tester.state<ScrollableState>(scrollable), same(scrollHost));
      expect(tester.widget<PagedRail>(rail).controller, same(controller));
      expect(controller.offset, closeTo(offset, .5));
      expect(entries(), same(original));
      expectHeader(isArabic: !arabic);
      expect(card(selected).hitTestable(), findsOneWidget);
      expect(leading(selected), closeTo(inset, .5));
      expect(scrollHost.position.axisDirection, AxisDirection.left);
      expect(
        Directionality.of(tester.element(card(selected))),
        arabic ? TextDirection.ltr : TextDirection.rtl,
      );
      expect(
        tester.widget<LatestMangaChapterCard>(card(selected)).entry,
        same(original[selected]),
      );
      // At the last page, measure the real poster rather than its trailing
      // Padding. The outside margin should still match the leading one.
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      final box = tester.getRect(viewport);
      final last = cardRect(original.length - 1);
      expect(card(original.length - 1).hitTestable(), findsOneWidget);
      final tail = last.left - box.left;
      expect(tail, closeTo(inset, .5));
      expect((source.latestCalls, source.popularCalls), (1, 1));
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });
  }

  testWidgets('first Manga tab entry before idle does not fetch twice', (
    tester,
  ) async {
    final source = await _pumpHome(tester);
    expect((source.latestCalls, source.popularCalls), (0, 0));
    await _openManga(tester);
    expect((source.latestCalls, source.popularCalls), (1, 1));
    expect(find.text('Fixture latest'), findsWidgets);
    expect(find.text('Fixture popular'), findsWidgets);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    // Home is retained offstage when Manga is opened via the real dock.
    expect(find.byType(HomeScreen, skipOffstage: false), findsOneWidget);
    expect((source.latestCalls, source.popularCalls), (1, 1));
    await tester.tap(find.byIcon(TaskbarDestination.home.icon).hitTestable());
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(HomeScreen), findsOneWidget);
    await _openManga(tester);
    expect(find.text('Fixture latest'), findsWidgets);
    expect((source.latestCalls, source.popularCalls), (1, 1));
    await _unmount(tester);
  });

  testWidgets('Manga adopts both pending rails and paints each on completion', (
    tester,
  ) async {
    final source = await _pumpHome(tester);
    final latest = Completer<String>();
    final popular = Completer<String>();
    source.nextLatest = latest.future;
    source.nextPopular = popular.future;
    await tester.pump(const Duration(seconds: 6));
    expect((source.latestCalls, source.popularCalls), (1, 1));

    await _openManga(tester);
    expect((source.latestCalls, source.popularCalls), (1, 1));
    latest.complete('Held latest');
    await tester.pump();
    expect(find.text('Held latest'), findsWidgets);
    expect(find.text('Held popular'), findsNothing);
    popular.complete('Held popular');
    await tester.pump();
    expect(find.text('Held popular'), findsWidgets);
    expect((source.latestCalls, source.popularCalls), (1, 1));

    // Pull refresh is an independent, explicitly requested request.
    source.nextLatest = null;
    source.nextPopular = null;
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pump();
    expect((source.latestCalls, source.popularCalls), (2, 2));
    expect(find.text('Fixture latest'), findsWidgets);
    expect(find.text('Fixture popular'), findsWidgets);

    // View All owns its own paged request; returning keeps the settled tab.
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('manga-popular-header')),
        matching: find.byType(HomeViewAllButton),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(MangaViewAllScreen<MultimediaItem>), findsOneWidget);
    expect(source.popularCalls, 3);
    Navigator.of(
      tester.element(find.byType(MangaViewAllScreen<MultimediaItem>)),
    ).pop();
    await tester.pumpAndSettle();
    expect(find.byType(MangaHomeScreen), findsOneWidget);
    expect(find.text('Fixture popular'), findsWidgets);
    await _unmount(tester);
  });

  testWidgets('a failed pending warm-up has a visible retry', (tester) async {
    final source = await _pumpHome(tester);
    final warmPopular = Completer<String>();
    source.nextPopular = warmPopular.future;
    await tester.pump(const Duration(seconds: 6));
    expect(source.popularCalls, 1);
    source.nextPopular = null;

    await _openManga(tester);
    expect(source.popularCalls, 1);
    warmPopular.completeError(StateError('speculative work failed'));
    await tester.pump();
    expect(source.popularCalls, 2);
    expect(find.text('Fixture popular'), findsWidgets);
    await _unmount(tester);
  });

  testWidgets('a settled prefetch is shown immediately and then refreshed', (
    tester,
  ) async {
    final source = await _pumpHome(tester);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    expect((source.latestCalls, source.popularCalls), (1, 1));

    final latest = Completer<String>();
    final popular = Completer<String>();
    source.nextLatest = latest.future;
    source.nextPopular = popular.future;
    await _openManga(tester);
    expect((source.latestCalls, source.popularCalls), (2, 2));
    expect(find.text('Fixture latest'), findsWidgets);
    expect(find.text('Fixture popular'), findsWidgets);

    latest.complete('Refreshed latest');
    popular.complete('Refreshed popular');
    await tester.pump();
    expect(find.text('Refreshed latest'), findsWidgets);
    expect(find.text('Refreshed popular'), findsWidgets);
    await _unmount(tester);
  });

  testWidgets('first entry adopts only the still-pending rail', (tester) async {
    final source = await _pumpHome(tester);
    final warmLatest = Completer<String>();
    final warmPopular = Completer<String>();
    source.nextLatest = warmLatest.future;
    source.nextPopular = warmPopular.future;
    await tester.pump(const Duration(seconds: 6));
    expect((source.latestCalls, source.popularCalls), (1, 1));
    warmLatest.complete('Partially settled latest');
    await tester.pump();

    final freshLatest = Completer<String>();
    source.nextLatest = freshLatest.future;
    await _openManga(tester);
    expect(find.text('Partially settled latest'), findsWidgets);
    expect((source.latestCalls, source.popularCalls), (2, 1));

    warmPopular.complete('Still held popular');
    await tester.pump();
    expect(find.text('Still held popular'), findsWidgets);
    expect(find.text('Partially settled latest'), findsWidgets);

    freshLatest.complete('Fresh latest after partial warmup');
    await tester.pump();
    expect(find.text('Fresh latest after partial warmup'), findsWidgets);
    expect((source.latestCalls, source.popularCalls), (2, 1));
    await _unmount(tester);
  });

  testWidgets('late adopted rails cannot override a newer visible refresh', (
    tester,
  ) async {
    final source = await _pumpHome(tester);
    final warmLatest = Completer<String>();
    final warmPopular = Completer<String>();
    source.nextLatest = warmLatest.future;
    source.nextPopular = warmPopular.future;
    await tester.pump(const Duration(seconds: 6));
    await _openManga(tester);
    expect((source.latestCalls, source.popularCalls), (1, 1));

    source.nextLatest = Future<String>.value('Refreshed while latest is held');
    source.nextPopular = Future<String>.value(
      'Refreshed while popular is held',
    );
    await tester
        .widget<RefreshIndicator>(find.byType(RefreshIndicator))
        .onRefresh();
    await tester.pump();
    expect((source.latestCalls, source.popularCalls), (2, 2));
    expect(find.text('Refreshed while latest is held'), findsWidgets);
    expect(find.text('Refreshed while popular is held'), findsWidgets);

    warmLatest.complete('Stale adopted latest');
    warmPopular.completeError(StateError('late failure of adopted popular'));
    await tester.pump();
    expect((source.latestCalls, source.popularCalls), (2, 2));
    expect(find.text('Stale adopted latest'), findsNothing);
    expect(find.text('Refreshed while latest is held'), findsWidgets);
    expect(find.text('Refreshed while popular is held'), findsWidgets);

    await tester.tap(find.byIcon(TaskbarDestination.home.icon).hitTestable());
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(HomeScreen), findsOneWidget);
    await _openManga(tester);
    expect(find.text('Refreshed while latest is held'), findsWidgets);
    expect(find.text('Refreshed while popular is held'), findsWidgets);
    expect((source.latestCalls, source.popularCalls), (2, 2));
    await _unmount(tester);
  });

  testWidgets('first entry rejects pending warmup from a replaced source', (
    tester,
  ) async {
    final source = await _pumpHome(tester);
    final warmLatest = Completer<String>();
    final warmPopular = Completer<String>();
    source.nextLatest = warmLatest.future;
    source.nextPopular = warmPopular.future;
    await tester.pump(const Duration(seconds: 6));
    expect((source.latestCalls, source.popularCalls), (1, 1));

    final container = ProviderScope.containerOf(
      tester.element(find.byType(HomeScreen)),
      listen: false,
    );
    final replacement = _Source(container.read(storageServiceProvider))
      ..nextLatest = Future<String>.value('Replacement latest')
      ..nextPopular = Future<String>.value('Replacement popular');
    final registry =
        container.read(extensionManagerProvider.notifier) as _Extensions;
    registry.replaceSource(replacement);
    await tester.pump();
    await _openManga(tester);
    expect((replacement.latestCalls, replacement.popularCalls), (1, 1));
    expect(find.text('Replacement latest'), findsWidgets);
    expect(find.text('Replacement popular'), findsWidgets);

    warmLatest.complete('Old source latest');
    warmPopular.complete('Old source popular');
    await tester.pump();
    expect((source.latestCalls, source.popularCalls), (1, 1));
    expect((replacement.latestCalls, replacement.popularCalls), (1, 1));
    expect(find.text('Old source latest'), findsNothing);
    expect(find.text('Old source popular'), findsNothing);
    expect(find.text('Replacement latest'), findsWidgets);
    expect(find.text('Replacement popular'), findsWidgets);
    await _unmount(tester);
  });
}
