import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/navigation/app_layout_style.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_screen.dart';
import 'package:animewitcher/features/home/presentation/home_sections_provider.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/onboarding/first_run_setup_screen.dart';
import 'package:animewitcher/features/search/data/mal_rankings.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/recoverable_network_state.dart';
import 'package:animewitcher/shared/widgets/shimmer_placeholder.dart';
import 'package:dio/dio.dart';
// Match the app shell's Material compatibility API.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../support/memory_storage_service.dart';
import '../../../support/test_fonts.dart';

const _recent = 'الحلقات الجديدة';
const _title = 'Fixture first result';

typedef _Catalogue = Map<String, List<MultimediaItem>>;

Dio _offlineDio() => Dio()
  ..interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) => handler.reject(
        DioException(
          requestOptions: options,
          error: StateError('The fixture has no external transport'),
        ),
      ),
    ),
  );

class _HeldCatalogue extends AnimeWitcherNativeProvider {
  _HeldCatalogue(MemoryStorageService storage, {required this.original})
    : super(_offlineDio(), SettingsRepository(storage));

  final bool original;
  final first = Completer<_Catalogue>();
  final second = Completer<_Catalogue>();
  int primaryCalls = 0;
  int newsCalls = 0;

  @override
  String get packageName =>
      original ? super.packageName : 'fixture.generic.home';

  @override
  Set<ProviderType> get supportedTypes => const {ProviderType.anime};

  @override
  Future<_Catalogue> getHome() {
    primaryCalls++;
    return switch (primaryCalls) {
      1 => first.future,
      2 => second.future,
      _ => throw StateError('Unexpected additional Home request'),
    };
  }

  @override
  Future<_Catalogue> getOfficialHomeMedia({
    bool Function(String id)? includeSection,
  }) => getHome();

  @override
  Future<List<AnimeWitcherHomeSection>> getHomeLayoutSections() async => const [
    AnimeWitcherHomeSection(
      title: _recent,
      type: 'anime_recent',
      indexName: 'recent',
      searchText: '',
      hitsPerPage: 10,
      order: 0,
      enabled: true,
      autoScroll: false,
    ),
  ];

  @override
  Future<ProviderNewsPage> getHomeNewsPage({
    int offset = 0,
    int limit = 10,
  }) async {
    newsCalls++;
    return const ProviderNewsPage(items: [], nextOffset: 0, hasMore: false);
  }

  _Catalogue result() => {
    _recent: [
      MultimediaItem(
        title: _title,
        url: 'https://fixture.invalid/watch/first',
        posterUrl: '',
        provider: packageName,
      ),
    ],
  };
}

class _Guest extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

class _History extends ContinueWatchingNotifier {
  @override
  List<HistoryItem> build() => const [];

  @override
  Future<void> refreshFromServer() async {}
}

class _Settings extends GeneralSettingsNotifier {
  @override
  GeneralSettings build() => const GeneralSettings(hiddenTaskbarItems: {});
}

List<SemanticsNode> _nodes(WidgetTester tester) =>
    tester.semantics.simulatedAccessibilityTraversal().toList();

Future<void> _paint(WidgetTester tester) async {
  for (var frame = 0; frame < 10; frame++) {
    await tester.pump(const Duration(milliseconds: 32));
  }
}

void main() {
  for (final (sourceName, original, locale, reduce, failFirst) in [
    ('original', true, const Locale('ar'), false, false),
    ('generic', false, const Locale('en'), true, true),
  ]) {
    testWidgets('Cold Home announces one localized, inert status: $sourceName', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final visibility = VisibilityDetectorController.instance;
      final previousInterval = visibility.updateInterval;
      visibility.updateInterval = Duration.zero;
      addTearDown(() => visibility.updateInterval = previousInterval);
      await tester.runAsync(TestFonts.loadWalkthroughFonts);

      final storage = MemoryStorageService()
        ..settings[FirstRunSetup.storageKey] = 'done'
        ..settings[AppLayoutStyleNotifier.storageKey] =
            AppLayoutStyle.dock.name;
      final source = _HeldCatalogue(storage, original: original);
      final providers = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          deviceProfileProvider.overrideWith(
            (_) async => const DeviceProfile(),
          ),
          extensionManagerProvider.overrideWithValue([source]),
          activeProviderProvider.overrideWithValue(source),
          animeWitcherAccountControllerProvider.overrideWith(_Guest.new),
          continueWatchingProvider.overrideWith(_History.new),
          generalSettingsProvider.overrideWith(_Settings.new),
          mangaHasOwnTabProvider.overrideWithValue(true),
          artworkFallbackServiceProvider.overrideWithValue(
            ArtworkFallbackService(_offlineDio(), storage),
          ),
          homeMalRankingPageProvider.overrideWith(
            (_, _) async => const ProviderMediaPage(
              items: [],
              nextOffset: 0,
              hasMore: false,
            ),
          ),
        ],
      );
      addTearDown(providers.dispose);
      final router = GoRouter(
        initialLocation: '/home',
        navigatorKey: rootNavigatorKey,
        routes: $appRoutes,
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: providers,
          child: MaterialApp.router(
            routerConfig: router,
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(fontFamily: 'NotoSansArabic'),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                reduceMotion: reduce,
                disableAnimations: reduce,
                textScaler: const TextScaler.linear(2),
              ),
              child: child!,
            ),
          ),
        ),
      );
      await _paint(tester);
      final home = find.byType(HomeScreen);
      final l10n = AppLocalizations.of(tester.element(home))!;
      final route = ModalRoute.of(tester.element(home));
      final loadingBody = find.descendant(
        of: home,
        matching: find.byType(AnimePosterShimmer),
      );
      expect(route?.isCurrent, isTrue);
      expect(originalHomeSource(source) != null, original);
      expect(providers.read(homeDataProvider), isA<HomeLoading>());
      expect(loadingBody, findsWidgets);
      expect(source.primaryCalls, 1);
      expect(source.newsCalls, 1);
      expect(find.byType(RecoverableNetworkState), findsNothing);
      expect(find.text(_title), findsNothing);

      List<SemanticsNode> status() =>
          _nodes(tester).where((node) => node.label == l10n.loading).toList();
      int fakeRailActions() => _nodes(tester).where((node) {
        final data = node.getSemanticsData();
        return data.hasAction(ui.SemanticsAction.scrollLeft) ||
            data.hasAction(ui.SemanticsAction.scrollRight);
      }).length;
      int tappableSearch() => _nodes(tester).where((node) {
        final data = node.getSemanticsData();
        return data.label.contains(l10n.search) &&
            data.hasAction(ui.SemanticsAction.tap);
      }).length;

      final before = status();
      final beforeId = before.firstOrNull?.id;
      final initialScrolls = fakeRailActions();
      expect(tappableSearch(), greaterThan(0));
      await tester.pump(const Duration(seconds: 4));
      await _paint(tester);
      final pending = status();
      final pendingId = pending.firstOrNull?.id;
      final pendingData = pending.firstOrNull?.getSemanticsData();
      final pendingScrolls = fakeRailActions();
      expect(providers.read(homeDataProvider), isA<HomeLoading>());
      expect(loadingBody, findsWidgets);
      expect(find.byType(ShimmerSweep), reduce ? findsNothing : findsWidgets);
      expect(source.primaryCalls, 1);
      expect(tappableSearch(), greaterThan(0));

      var retryCount = pending.length;
      if (failFirst) {
        source.first.completeError(StateError('Fixture cold request failed'));
        await _paint(tester);
        expect(providers.read(homeDataProvider), isA<HomeError>());
        expect(find.byType(RecoverableNetworkState), findsOneWidget);
        expect(status(), isEmpty);
        expect(loadingBody, findsNothing);
        final error = find.text('Couldn’t load content');
        final failureStatus = tester.getSemantics(error).flagsCollection;
        expect(failureStatus.isHeader, isTrue);
        expect(failureStatus.isLiveRegion, isTrue);
        final retry = find.text(l10n.retry).hitTestable();
        expect(retry, findsOneWidget);
        expect(source.primaryCalls, 1);
        await tester.tap(retry);
        await _paint(tester);
        expect(providers.read(homeDataProvider), isA<HomeLoading>());
        expect(source.primaryCalls, 2);
        retryCount = status().length;
        source.second.complete(source.result());
      } else {
        source.first.complete(source.result());
      }
      await _paint(tester);
      expect(providers.read(homeDataProvider), isA<HomeSuccess>());
      expect(find.text(_title).hitTestable(), findsWidgets);
      expect(loadingBody, findsNothing);
      expect(status(), isEmpty);
      expect(ModalRoute.of(tester.element(home)), same(route));
      expect(source.primaryCalls, failFirst ? 2 : 1);
      expect(source.newsCalls, failFirst ? 2 : 1);
      expect(tester.takeException(), isNull);
      debugPrint(
        'C18 $sourceName status=${before.length}/${pending.length}/$retryCount '
        'decorativeScroll=$initialScrolls/$pendingScrolls',
      );
      expect(
        (
          before.length,
          pending.length,
          retryCount,
          initialScrolls,
          pendingScrolls,
        ),
        (1, 1, 1, 0, 0),
      );
      expect(pendingId, beforeId);
      final data = pendingData!;
      expect(data.flagsCollection.isLiveRegion, isTrue);
      expect(data.hasAction(ui.SemanticsAction.tap), isFalse);
      expect(data.hasAction(ui.SemanticsAction.scrollUp), isFalse);
      expect(data.hasAction(ui.SemanticsAction.scrollDown), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
