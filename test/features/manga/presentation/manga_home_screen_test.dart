import 'dart:async';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_section_header.dart';
import 'package:animewitcher/features/home/presentation/widgets/latest_manga_chapters_section.dart';
import 'package:animewitcher/features/manga/presentation/manga_home_prefetch.dart';
import 'package:animewitcher/features/manga/presentation/manga_home_screen.dart';
import 'package:animewitcher/features/manga/presentation/manga_view_all_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

final class _Storage extends StorageService {
  @override
  bool isHighQualityPostersEnabled() => false;

  @override
  bool isEpisodeImagesFromAniZipEnabled() => false;
}

MultimediaItem _manga(String title) => MultimediaItem(
  title: title,
  url: 'https://animewitcher.com/manga/${Uri.encodeComponent(title)}',
  posterUrl: '',
  contentType: MultimediaContentType.manga,
);

final class _MangaSource extends AnimeWitcherNativeProvider {
  _MangaSource() : super(Dio(), SettingsRepository(_Storage()));

  int popularCalls = 0;
  int latestCalls = 0;
  int capabilityReads = 0;
  Completer<ProviderMediaPage>? pendingPopular;
  Completer<MangaLatestChapterPage>? pendingLatest;

  @override
  Set<ProviderType> get supportedTypes {
    capabilityReads++;
    return super.supportedTypes;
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
    if (pendingPopular case final pending?) return pending.future;
    return ProviderMediaPage(
      items: <MultimediaItem>[
        for (var i = offset; i < offset + 20; i++) _manga('Popular $i'),
      ],
      nextOffset: offset + 20,
      hasMore: offset < 20,
    );
  }

  @override
  Future<MangaLatestChapterPage> getLatestMangaViewAllPage({int offset = 0}) =>
      getLatestMangaPage(offset: offset);

  @override
  Future<MangaLatestChapterPage> getLatestMangaPage({
    int offset = 0,
    int limit = 30,
  }) async {
    latestCalls++;
    if (pendingLatest case final pending?) return pending.future;
    return MangaLatestChapterPage(
      items: <MangaLatestChapter>[
        MangaLatestChapter(
          manga: _manga('Fresh Chapter Manga'),
          chapter: const MangaChapter(
            id: 'c9',
            mangaId: 'm9',
            url: '',
            name: 'الفصل 9',
            number: 9,
          ),
        ),
      ],
      nextOffset: 1,
      hasMore: false,
    );
  }
}

final class _Manager extends ExtensionManager {
  _Manager(this.provider);
  final AnimeWitcherProvider provider;

  @override
  List<AnimeWitcherProvider> build() => <AnimeWitcherProvider>[provider];

  void replaceSource(AnimeWitcherProvider next) =>
      state = <AnimeWitcherProvider>[next];
}

void main() {
  test('manga has no tab until the viewer turns it on', () {
    const settings = GeneralSettings();
    expect(settings.hiddenTaskbarItems, contains('manga'));
    expect(
      visibleTaskbarDestinations(
        settings.taskbarOrder,
        settings.hiddenTaskbarItems,
      ),
      isNot(contains(TaskbarDestination.manga)),
    );
    expect(
      visibleTaskbarDestinations(settings.taskbarOrder, const <String>{}),
      contains(TaskbarDestination.manga),
    );
  });

  test('the manga tab comes after every existing branch', () {
    expect(TaskbarDestination.manga.branchIndex, 5);
    expect(TaskbarDestination.manga.route, '/manga');
  });

  Future<_MangaSource> pumpPage(
    WidgetTester tester, {
    Locale locale = const Locale('ar'),
  }) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final source = _MangaSource();
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const MangaHomeScreen()),
        GoRoute(
          path: '/manga-details',
          builder: (_, state) => Scaffold(
            body: Text(
              'Opened ${(state.extra! as MangaDetailsRouteExtra).item.title}',
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          extensionManagerProvider.overrideWith(() => _Manager(source)),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    return source;
  }

  testWidgets('Manga Home retains latest rail while popular results reload', (
    tester,
  ) async {
    final source = await pumpPage(tester);
    await tester.pumpAndSettle();
    final rail = find.byType(LatestMangaChaptersSection);
    final before = tester.widget<LatestMangaChaptersSection>(rail);
    expect(before.items.single.manga.title, 'Fresh Chapter Manga');
    expect((source.latestCalls, source.popularCalls), (1, 1));

    source.pendingPopular = Completer<ProviderMediaPage>();
    source.pendingLatest = Completer<MangaLatestChapterPage>();
    final refresh = tester.state<RefreshIndicatorState>(
      find.byType(RefreshIndicator),
    );
    unawaited(refresh.show());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect((source.latestCalls, source.popularCalls), (2, 2));

    final busy = tester.widget<LatestMangaChaptersSection>(rail);
    source.pendingPopular!.complete(
      ProviderMediaPage(
        items: [_manga('Replaced most read manga')],
        nextOffset: 1,
        hasMore: false,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Replaced most read manga'), findsWidgets);
    final settledPopular = tester.widget<LatestMangaChaptersSection>(rail);
    final replacements =
        (identical(before, busy) ? 0 : 1) +
        (identical(busy, settledPopular) ? 0 : 1);
    debugPrint(
      'NAV0757 popular_refresh_latest_replacements=$replacements latest_calls=${source.latestCalls} popular_calls=${source.popularCalls}',
    );
    expect(replacements, 0);
    expect(settledPopular.items.single.manga.title, 'Fresh Chapter Manga');

    source.pendingLatest!.complete(
      MangaLatestChapterPage(
        items: [
          MangaLatestChapter(
            manga: _manga('Replaced latest manga'),
            chapter: const MangaChapter(
              id: 'c2',
              mangaId: 'm2',
              url: '',
              name: 'الفصل 2',
            ),
          ),
        ],
        nextOffset: 1,
        hasMore: false,
      ),
    );
    await tester.pumpAndSettle();
    final current = tester.widget<LatestMangaChaptersSection>(rail);
    expect(current, isNot(same(settledPopular)));
    expect(current.items.single.manga.title, 'Replaced latest manga');
    expect(find.text('Replaced latest manga'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Manga opening an in-flight warmup resolves its registry once', (
    tester,
  ) async {
    final source = _MangaSource()
      ..pendingPopular = Completer<ProviderMediaPage>()
      ..pendingLatest = Completer<MangaLatestChapterPage>();
    final registry = _Manager(source);
    final container = ProviderContainer(
      overrides: [
        extensionManagerProvider.overrideWith(() => registry),
        storageServiceProvider.overrideWithValue(_Storage()),
      ],
    );
    addTearDown(container.dispose);
    final warmup = container.read(mangaHomeWarmupProvider);
    warmup.prefetch(() => source);
    expect((source.latestCalls, source.popularCalls), (1, 1));
    expect(source.capabilityReads, 0);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          locale: Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: MangaHomeScreen(),
        ),
      ),
    );
    await tester.pump();
    final routeReads = source.capabilityReads;
    debugPrint(
      'NAV0742 manga_warm_capability_reads=$routeReads '
      'manga_latest_calls=${source.latestCalls} manga_popular_calls=${source.popularCalls}',
    );
    source.pendingPopular!.complete(
      ProviderMediaPage(
        items: [_manga('Adopted popular warmup')],
        nextOffset: 1,
        hasMore: false,
      ),
    );
    final concrete = _MangaSource();
    source.pendingLatest!.complete(await concrete.getLatestMangaPage());
    await tester.pumpAndSettle();
    expect(find.text('Adopted popular warmup'), findsWidgets);
    expect(find.text('Fresh Chapter Manga'), findsWidgets);
    expect((source.latestCalls, source.popularCalls), (1, 1));
    expect(tester.takeException(), isNull);
    expect(routeReads, 1);
  });

  testWidgets(
    'Manga does not adopt a warm page after its registry is replaced',
    (tester) async {
      final original = _MangaSource()
        ..pendingPopular = Completer<ProviderMediaPage>()
        ..pendingLatest = Completer<MangaLatestChapterPage>();
      final live = _MangaSource();
      final registry = _Manager(original);
      final container = ProviderContainer(
        overrides: [
          extensionManagerProvider.overrideWith(() => registry),
          storageServiceProvider.overrideWithValue(_Storage()),
        ],
      );
      addTearDown(container.dispose);
      container.read(mangaHomeWarmupProvider).prefetch(() => original);
      // This post-frame job is registered before the route schedules its load.
      tester.binding.addPostFrameCallback((_) => registry.replaceSource(live));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: MangaHomeScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      original.pendingPopular!.complete(
        ProviderMediaPage(
          items: [_manga('Stale warm page')],
          nextOffset: 1,
          hasMore: false,
        ),
      );
      original.pendingLatest!.complete(
        const MangaLatestChapterPage(items: [], nextOffset: 0, hasMore: false),
      );
      await tester.pumpAndSettle();
      expect(find.text('Stale warm page'), findsNothing);
      expect(find.text('Popular 0'), findsWidgets);
      expect((original.latestCalls, original.popularCalls), (1, 1));
      expect((live.latestCalls, live.popularCalls), (1, 1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Manga Home ignores unrelated window keyboard inset changes', (
    tester,
  ) async {
    final source = await pumpPage(tester);
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.view.resetPadding);
    final latest = find.byType(LatestMangaChaptersSection);
    final popular = find.byKey(const ValueKey('manga-popular-header'));
    final title = find.text('المانجا');
    expect(latest, findsOneWidget);
    final top = tester.getTopLeft(title).dy;
    var latestConfigs = 0;
    var popularConfigs = 0;
    for (final bottom in [40.0, 100.0, 200.0, 270.0, 240.0, 195.0, 80.0, 0.0]) {
      final latestBefore = tester.widget(latest);
      final popularBefore = tester.widget(popular);
      tester.view.viewInsets = FakeViewPadding(bottom: bottom);
      await tester.pumpAndSettle();
      if (!identical(tester.widget(latest), latestBefore)) latestConfigs++;
      if (!identical(tester.widget(popular), popularBefore)) popularConfigs++;
      expect(tester.getTopLeft(title).dy, top);
    }
    debugPrint(
      'NAV0743 keyboard_ticks=8 latest_configs=$latestConfigs '
      'popular_configs=$popularConfigs popular_requests=${source.popularCalls}',
    );
    tester.view.padding = const FakeViewPadding(top: 32);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(title).dy, top + 32);
    expect((source.latestCalls, source.popularCalls), (1, 1));
    expect(tester.takeException(), isNull);
    expect((latestConfigs, popularConfigs), (0, 0));
  });

  testWidgets('the manga page shows new chapters and two rows of most read', (
    tester,
  ) async {
    final source = await pumpPage(tester);

    expect(find.text('المانجا'), findsOneWidget);
    expect(find.text('فصول جديدة'), findsOneWidget);
    expect(find.text('Fresh Chapter Manga'), findsWidgets);
    expect(find.text('الأكثر قراءة'), findsOneWidget);
    expect(find.text('Popular 0'), findsWidgets);
    // Two rows only; the rest are behind "عرض الكل".
    expect(find.text('Popular 19'), findsNothing);
    expect(find.byType(HomeViewAllButton), findsNWidgets(2));
    expect(source.popularCalls, 1);
    await tester.pump(const Duration(milliseconds: 100));
  });

  for (final language in ['ar', 'en']) {
    testWidgets('Most Read View All follows catalogue direction ($language)', (
      tester,
    ) async {
      final rtl = language == 'ar';
      final source = await pumpPage(tester, locale: Locale(language));

      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('manga-popular-header')),
          matching: find.byType(HomeViewAllButton),
        ),
      );
      await tester.pumpAndSettle();

      final page = find.byType(MangaViewAllScreen<MultimediaItem>);
      expect(page, findsOneWidget);
      final heading = find.descendant(
        of: page,
        matching: find.text(rtl ? 'الأكثر قراءة' : 'Most read'),
      );
      expect(
        tester.getCenter(heading).dx,
        closeTo(tester.view.physicalSize.width / 2, 1),
      );
      Finder card(String title) => find.descendant(
        of: page,
        matching: find.byWidgetPredicate(
          (widget) => widget is MultimediaCard && widget.title == title,
        ),
      );
      final first = card('Popular 0');
      final second = card('Popular 1');
      expect(first.hitTestable(), findsOneWidget);
      expect(second.hitTestable(), findsOneWidget);
      final firstCenter = tester.getCenter(first);
      final secondCenter = tester.getCenter(second);
      debugPrint('Most Read $language: $firstCenter, $secondCenter');
      expect(firstCenter.dy, closeTo(secondCenter.dy, 0.1));
      expect(
        firstCenter.dx,
        rtl ? greaterThan(secondCenter.dx) : lessThan(secondCenter.dx),
      );
      expect(source.popularCalls, greaterThan(1));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('عرض الكل on new chapters opens them all', (tester) async {
    await pumpPage(tester);

    await tester.tap(find.byType(HomeViewAllButton).first);
    await tester.pumpAndSettle();

    expect(find.byType(MangaViewAllScreen<MangaLatestChapter>), findsOneWidget);
    expect(find.text('Fresh Chapter Manga'), findsWidgets);
    expect(
      tester.getCenter(find.text('فصول جديدة')).dx,
      closeTo(tester.view.physicalSize.width / 2, 1),
    );
    await tester.pump(const Duration(milliseconds: 100));
  });

  for (final popular in [false, true]) {
    testWidgets(
      '${popular ? 'most read' : 'new chapters'} View all opens one manga with rapid card taps',
      (tester) async {
        await pumpPage(tester);
        await tester.tap(find.byType(HomeViewAllButton).at(popular ? 1 : 0));
        await tester.pumpAndSettle();
        final first = popular ? 'Popular 0' : 'Fresh Chapter Manga';
        final second = popular ? 'Popular 1' : first;
        await tester.tap(find.text(first).first);
        await tester.tap(find.text(second).first);
        await tester.pumpAndSettle();
        expect(find.text('Opened $first'), findsOneWidget);
        if (popular) expect(find.text('Opened $second'), findsNothing);
        GoRouter.of(tester.element(find.text('Opened $first'))).pop();
        await tester.pumpAndSettle();
        expect(find.text(first), findsWidgets);
        expect(find.byType(MangaHomeScreen), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
