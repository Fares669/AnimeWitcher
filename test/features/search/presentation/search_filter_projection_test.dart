import 'dart:async';

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/home/presentation/widgets/provider_search_filter_dialog.dart';
import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_action_buttons.dart';
import 'package:animewitcher/shared/widgets/app_search_field.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
// Match the app's Material compatibility imports.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../../support/memory_storage_service.dart';

class _LocalAnime extends WitanimeProvider {
  _LocalAnime()
    : super((uri, {cancelToken}) async {
        throw StateError('No network expected: $uri');
      });

  int optionsLoads = 0;
  Completer<ProviderMediaPage>? holdNextPage;
  int pageLoads = 0;
  static const emptyPage = ProviderMediaPage(
    items: [],
    nextOffset: 0,
    hasMore: false,
  );

  Future<ProviderSearchFilterOptions> rawOptions() =>
      super.getSearchFilterOptions();

  @override
  Future<ProviderSearchFilterOptions> getSearchFilterOptions() {
    optionsLoads++;
    return rawOptions();
  }

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    pageLoads++;
    final pending = holdNextPage;
    holdNextPage = null;
    return pending == null ? emptyPage : await pending.future;
  }
}

class _LocalManga extends _LocalAnime {
  final availableOptions = Completer<ProviderSearchFilterOptions>();
  int mangaOptionsLoads = 0;

  @override
  String get packageName => 'fixture.manga';
  @override
  Set<ProviderType> get supportedTypes => const {ProviderType.manga};

  @override
  Future<ProviderSearchFilterOptions> getMangaSearchFilterOptions() {
    mangaOptionsLoads++;
    return availableOptions.future;
  }

  @override
  Future<ProviderMediaPage> searchMangaPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async => const ProviderMediaPage(items: [], nextOffset: 0, hasMore: false);
}

class _Extensions extends ExtensionManager {
  _Extensions(this.providers);
  final List<AnimeWitcherProvider> providers;

  @override
  List<AnimeWitcherProvider> build() => providers;
}

void main() {
  testWidgets(
    'phone filter selections keep the AppBar and badge when unchanged',
    (tester) async {
      final oldPlatform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(() {
        tester.view.reset();
        debugDefaultTargetPlatformOverride = oldPlatform;
      });
      final anime = _LocalAnime();
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(MemoryStorageService()),
          extensionManagerProvider.overrideWith(() => _Extensions([anime])),
          activeProviderProvider.overrideWithValue(anime),
          deviceProfileProvider.overrideWith(
            (_) async => const DeviceProfile(),
          ),
        ],
      );
      addTearDown(container.dispose);
      final prefs = container.read(searchProviderFiltersProvider.notifier);
      void genres(Set<String> values, {String sort = 'name_asc'}) {
        prefs.set(ProviderSearchFilters(genres: values, sort: sort));
      }

      genres({'أكشن رقم صفر'});
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: SearchScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final fieldFinder = find.byType(AppSearchField);
      final actionFinder = find.byType(SearchActionButtons);
      final appBarFinder = find.byType(AppBar);
      final baselineAppBar = tester.widget<AppBar>(appBarFinder);
      final baselineField = tester.widget<AppSearchField>(fieldFinder);
      final baselineActions = tester.widget<SearchActionButtons>(actionFinder);
      expect(baselineAppBar.bottom, isNotNull);
      expect(baselineActions.filterCount, 1);

      final initialPageLoads = anime.pageLoads;
      var fieldUpdates = 0;
      var actionUpdates = 0;
      var appBarUpdates = 0;
      var field = baselineField;
      var actions = baselineActions;
      var appBar = baselineAppBar;
      var label = 'أكشن رقم صفر';
      for (var i = 1; i <= 6; i++) {
        final nextLabel = 'خيال رقم $i';
        genres({nextLabel});
        await tester.pumpAndSettle();
        final currentField = tester.widget<AppSearchField>(fieldFinder);
        final currentActions = tester.widget<SearchActionButtons>(actionFinder);
        final currentAppBar = tester.widget<AppBar>(appBarFinder);
        if (!identical(field, currentField)) fieldUpdates++;
        if (!identical(actions, currentActions)) actionUpdates++;
        if (!identical(appBar, currentAppBar)) appBarUpdates++;
        field = currentField;
        actions = currentActions;
        appBar = currentAppBar;
        expect(find.text(label), findsNothing);
        expect(find.text(nextLabel), findsOneWidget);
        expect(actions.filterCount, 1);
        expect(actions.sortValue, 'name_asc');
        label = nextLabel;
      }
      debugPrint(
        'NAV0747 filter_replacements=6 field=$fieldUpdates actions=$actionUpdates app_bar=$appBarUpdates',
      );
      expect((actionUpdates, appBarUpdates), (0, 0));
      expect(anime.pageLoads, initialPageLoads + 6);
      expect(field.controller, same(baselineField.controller));
      expect(field.focusNode, same(baselineField.focusNode));
      expect(field.textDirection, TextDirection.rtl);

      final initialHeight = appBar.preferredSize.height;
      final pending = Completer<ProviderMediaPage>();
      anime.holdNextPage = pending;
      genres({label, 'مغامرات'}, sort: 'rating');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        tester.widget<AppSearchField>(fieldFinder).suffixIcon,
        isA<Padding>(),
      );
      expect(tester.widget<AppBar>(appBarFinder), same(appBar));
      expect(tester.widget<SearchActionButtons>(actionFinder).filterCount, 2);
      expect(
        tester.widget<SearchActionButtons>(actionFinder).sortValue,
        'rating',
      );
      expect(
        tester.widget<AppBar>(appBarFinder).preferredSize.height,
        initialHeight,
      );
      pending.complete(_LocalAnime.emptyPage);
      await tester.pumpAndSettle();
      expect(tester.widget<AppSearchField>(fieldFinder).suffixIcon, isNull);
      expect(tester.widget<AppBar>(appBarFinder), same(appBar));

      genres({});
      await tester.pumpAndSettle();
      expect(tester.widget<AppBar>(appBarFinder).bottom, isNull);
      expect(tester.widget<SearchActionButtons>(actionFinder).filterCount, 0);
      expect(find.text(label), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('Search filter badge, Reset and Apply use only offered choices', (
    tester,
  ) async {
    final oldPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.reset();
      debugDefaultTargetPlatformOverride = oldPlatform;
    });

    final anime = _LocalAnime();
    final manga = _LocalManga();
    final options = await anime.rawOptions();
    expect(options.studios.length, greaterThan(250));
    final selectedStudio = options.studios.last;
    final selectedGenre = options.genres.last;
    final initial = ProviderSearchFilters(
      statuses: {options.statuses.last},
      types: {options.types.last},
      ageRatings: {'not offered'},
      countries: {options.countries.last},
      years: {options.years.last},
      // No selected season, so Apply stays enabled as categories change.
      genres: {selectedGenre},
      tags: {'not offered'},
      studios: {selectedStudio, 'not offered'},
      sources: {options.sources.last},
      versions: {options.versions.last},
      sort: 'name_asc',
    );
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        extensionManagerProvider.overrideWith(
          () => _Extensions([anime, manga]),
        ),
        activeProviderProvider.overrideWithValue(anime),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      ],
    );
    addTearDown(container.dispose);
    container.read(searchProviderFiltersProvider.notifier).set(initial);
    final router = GoRouter(
      routes: [GoRoute(path: '/', builder: (_, _) => const SearchScreen())],
    );
    addTearDown(router.dispose);
    // Search can keep animating behind the sheet. Advance modal and chip
    // transitions without waiting for the whole route to cease painting.
    Future<void> settleModal() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
    }

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          routerConfig: router,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ),
    );
    await settleModal();

    final filter = find.byTooltip('الفلاتر');
    final apply = find.byKey(const ValueKey('filterApply'));
    final reset = find.byKey(const ValueKey('filterReset'));
    final dialog = find.byType(ProviderSearchFilterDialog);

    void expectCount(int count, {required bool resetEnabled}) {
      expect(tester.widget<TextButton>(reset).enabled, resetEnabled);
      expect(
        find.descendant(
          of: apply,
          matching: find.text(count > 0 ? 'تطبيق ($count)' : 'تطبيق'),
        ),
        findsOneWidget,
      );
      if (count > 0) {
        expect(
          find.descendant(of: dialog, matching: find.text('$count')),
          findsOneWidget,
        );
      }
    }

    await tester.tap(filter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    expect(tester.widget<ProviderSearchFilterDialog>(dialog).asSheet, isTrue);
    expect(anime.optionsLoads, 1);
    expectCount(8, resetEnabled: true);
    await settleModal();

    await tester.tap(find.byKey(const ValueKey('filterCategory-manga')));
    await tester.pump();
    expect(manga.mangaOptionsLoads, 1);
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    expectCount(8, resetEnabled: true);
    manga.availableOptions.complete(
      ProviderSearchFilterOptions(genres: [selectedGenre]),
    );
    await settleModal();
    expectCount(1, resetEnabled: true);

    await tester.tap(find.byKey(const ValueKey('filterCategory-characters')));
    await settleModal();
    expectCount(0, resetEnabled: false);
    await tester.tap(find.byKey(const ValueKey('filterCategory-manga')));
    await settleModal();
    expectCount(1, resetEnabled: true);
    expect(manga.mangaOptionsLoads, 1);
    await tester.tap(apply);
    await settleModal();
    expect(container.read(searchDomainProvider), SearchDomain.manga);
    final picked = container.read(searchProviderFiltersProvider);
    expect(picked.count, 1);
    expect(picked.genres, {selectedGenre});
    expect(picked.sort, 'name_asc');

    await tester.tap(filter);
    await settleModal();
    expectCount(1, resetEnabled: true);
    await tester.tap(reset);
    await settleModal();
    expectCount(0, resetEnabled: false);
    await tester.tap(apply);
    await settleModal();
    expect(container.read(searchProviderFiltersProvider).isEmpty, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
