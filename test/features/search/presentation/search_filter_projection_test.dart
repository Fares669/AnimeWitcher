import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/widgets/m3_feedback_pill.dart';
import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:animewitcher/features/home/presentation/widgets/provider_search_filter_dialog.dart';
import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_action_buttons.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_result_section.dart';
import 'package:animewitcher/shared/widgets/animated_sort_menu_button.dart';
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

const _genreA = 'أكشن تجريبي';
const _genreB = 'مغامرة تجريبية';
const _genreC = 'غموض تجريبي';

class _ApplySelection extends ActiveProvider {
  _ApplySelection(this.initial);

  final AnimeWitcherProvider initial;

  @override
  AnimeWitcherProvider build() => initial;

  void replace(AnimeWitcherProvider provider) => state = provider;
}

class _ApplyAnime extends _LocalAnime {
  final requests = <({int offset, List<String> genres, String query})>[];

  Completer<ProviderSearchFilterOptions>? holdOptions;

  @override
  Future<ProviderSearchFilterOptions> getSearchFilterOptions() async {
    optionsLoads++;
    final pending = holdOptions;
    holdOptions = null;
    return pending == null
        ? const ProviderSearchFilterOptions(genres: [_genreA, _genreB, _genreC])
        : await pending.future;
  }

  final rows = [
    for (var index = 0; index < 72; index++)
      MultimediaItem(
        title: 'نتيجة $index',
        url: 'https://fixture.invalid/title/$index',
        posterUrl: '',
      ),
  ];
  bool more = false;

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async => rows.take(3).toList(growable: false);

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    requests.add((
      offset: offset,
      genres: filters.genres.toList(),
      query: query,
    ));
    final pending = holdNextPage;
    holdNextPage = null;
    return pending == null
        ? ProviderMediaPage(items: rows, nextOffset: 72, hasMore: more)
        : await pending.future;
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
    'a failed first filter load can retry from the real Search route',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final anime = _ApplyAnime();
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
      final router = GoRouter(
        routes: [GoRoute(path: '/', builder: (_, _) => const SearchScreen())],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
            builder: (_, child) => M3ToastOverlay(child: child!),
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final response = Completer<ProviderSearchFilterOptions>();
      anime.holdOptions = response;
      await tester.tap(find.byTooltip('الفلاتر'));
      await tester.pump();
      response.completeError(StateError('offline boundary'));
      await tester.pumpAndSettle();
      final failure = find.text('تعذر تحميل الفلاتر');
      expect(failure.hitTestable(), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      final pill = find.ancestor(
        of: failure,
        matching: find.byType(M3FeedbackPill),
      );
      final retry = find
          .descendant(
            of: pill,
            matching: find.widgetWithText(TextButton, 'إعادة المحاولة'),
          )
          .hitTestable();
      expect(retry, findsOneWidget);
      // The existing Search action spinner runs behind the open modal. Wait
      // for the modal transition and inspect its contents, not all animations.
      await tester.tap(retry);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
      expect(anime.optionsLoads, 2);
      expect(find.byType(ProviderSearchFilterDialog), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('filterChip-$_genreB')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('filterApply')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
      expect(container.read(searchProviderFiltersProvider).genres, {_genreB});
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final size in [const Size(390, 844), const Size(1260, 900)]) {
    testWidgets(
      'opening filter options affects only its action at ${size.width}',
      (tester) async {
        final oldPlatform = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(() {
          tester.view.reset();
          debugDefaultTargetPlatformOverride = oldPlatform;
        });
        final anime = _ApplyAnime();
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
        final router = GoRouter(
          routes: [GoRoute(path: '/', builder: (_, _) => const SearchScreen())],
        );
        addTearDown(router.dispose);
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
        await tester.pumpAndSettle();
        final filter = find.byTooltip('الفلاتر');
        final sort = find.byType(AnimatedSortMenuButton);
        final field = find.byType(AppSearchField);
        final section = find.byType(SearchResultSection);
        final options = Completer<ProviderSearchFilterOptions>();
        anime.holdOptions = options;
        final initial = (
          tester.widget<AppSearchField>(field),
          tester.widget<AnimatedSortMenuButton>(sort),
          tester.widget<SearchResultSection>(section),
        );
        final results = container.read(searchPagedResultsProvider);
        await tester.tap(filter);
        await tester.pump();
        final busy = (
          tester.widget<AppSearchField>(field),
          tester.widget<AnimatedSortMenuButton>(sort),
          tester.widget<SearchResultSection>(section),
        );
        expect(
          find.descendant(
            of: filter,
            matching: find.byType(CircularProgressIndicator),
          ),
          findsOneWidget,
        );
        // Hit the actual disabled square while the options are held.
        await tester.tap(filter);
        await tester.pump(const Duration(milliseconds: 120));
        expect(anime.optionsLoads, 1);
        options.complete(const ProviderSearchFilterOptions(genres: [_genreA]));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        expect(find.byType(ProviderSearchFilterDialog), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey<String>('filterBack')));
        await tester.pumpAndSettle();
        expect(find.byType(ProviderSearchFilterDialog), findsNothing);
        final ended = (
          tester.widget<AppSearchField>(field),
          tester.widget<AnimatedSortMenuButton>(sort),
          tester.widget<SearchResultSection>(section),
        );
        int replacements(Widget first, Widget second, Widget third) =>
            (identical(first, second) ? 0 : 1) +
            (identical(second, third) ? 0 : 1);
        final changes = (
          replacements(initial.$1, busy.$1, ended.$1),
          replacements(initial.$2, busy.$2, ended.$2),
          replacements(initial.$3, busy.$3, ended.$3),
        );
        expect(ended.$1.controller, same(initial.$1.controller));
        expect(ended.$1.focusNode, same(initial.$1.focusNode));
        expect(anime.requests, hasLength(1));
        expect(container.read(searchPagedResultsProvider), same(results));
        expect(anime.optionsLoads, 1);
        expect(
          find.descendant(
            of: filter,
            matching: find.byType(CircularProgressIndicator),
          ),
          findsNothing,
        );
        debugPrint(
          'NAV0786 width=${size.width} field=${changes.$1} sort=${changes.$2} results=${changes.$3} option_calls=${anime.optionsLoads}',
        );
        const stock = bool.fromEnvironment('NAV0786_0787_STOCK');
        if (stock) {
          expect(changes.$1 + changes.$2 + changes.$3, greaterThan(0));
        } else {
          expect(changes, (0, 0, 0));
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'unchanged healthy Arabic filter Apply retains the committed grid',
    (tester) async {
      final oldPlatform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(() {
        tester.view.reset();
        debugDefaultTargetPlatformOverride = oldPlatform;
      });
      final anime = _ApplyAnime();
      final selection = _ApplySelection(anime);
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(MemoryStorageService()),
          extensionManagerProvider.overrideWith(() => _Extensions([anime])),
          activeProviderProvider.overrideWith(() => selection),
          deviceProfileProvider.overrideWith(
            (_) async => const DeviceProfile(),
          ),
        ],
      );
      addTearDown(container.dispose);
      container
          .read(searchProviderFiltersProvider.notifier)
          .set(
            const ProviderSearchFilters(
              genres: {_genreA, _genreB},
              sort: 'name_asc',
            ),
          );
      final router = GoRouter(
        routes: [GoRoute(path: '/', builder: (_, _) => const SearchScreen())],
      );
      addTearDown(router.dispose);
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
      await tester.pumpAndSettle();
      expect(anime.requests.single.genres, [_genreA, _genreB]);
      final controller = tester
          .widgetList<CustomScrollView>(find.byType(CustomScrollView))
          .singleWhere((view) => view.controller != null)
          .controller!;
      expect(controller.position.maxScrollExtent, greaterThan(1500));
      const startingScroll = 720.0;
      controller.jumpTo(startingScroll);
      await tester.pumpAndSettle();
      final filter = find.byTooltip('الفلاتر');
      final button = find.byKey(const ValueKey('filterApply'));
      final dialog = find.byType(ProviderSearchFilterDialog);

      Future<void> fixedFrames() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pump();
      }

      Future<void> open() async {
        await tester.tap(filter);
        await fixedFrames();
        expect(dialog, findsOneWidget);
      }

      Future<void> apply() async {
        await tester.tap(button);
        await fixedFrames();
        expect(dialog, findsNothing);
      }

      Future<void> toggle(String label) async {
        final chip = find.descendant(
          of: find.byKey(const ValueKey('filterCard-genres')),
          matching: find.text(label),
        );
        await tester.ensureVisible(chip);
        await tester.pump();
        await tester.tap(chip);
        await tester.pump();
      }

      final baseline = anime.requests.length;
      final initialResults = container.read(searchPagedResultsProvider);
      for (var tap = 0; tap < 6; tap++) {
        await open();
        await apply();
      }
      final duplicateRequests = anime.requests.length - baseline;
      final retainedScroll = controller.offset;
      const stock = bool.fromEnvironment('NAV0782_STOCK');
      debugPrint(
        'NAV0782 healthy_unchanged_requests=$duplicateRequests scroll_before=$startingScroll scroll_after=$retainedScroll',
      );
      expect(duplicateRequests, stock ? 6 : 0);
      expect(retainedScroll, stock ? 0.0 : startingScroll);
      if (!stock) {
        expect(
          container.read(searchPagedResultsProvider),
          same(initialResults),
        );
      }

      // Same membership but a new selected order is a real wire/UI change.
      final beforeOrder = anime.requests.length;
      await open();
      await toggle(_genreA);
      await toggle(_genreA);
      await apply();
      expect(anime.requests.length, beforeOrder + 1);
      expect(anime.requests.last.genres, [_genreB, _genreA]);
      expect(controller.offset, 0.0);

      // Failing a real filter change keeps the old visible posters and clears
      // the UI error string. This is not a healthy successful request.
      final heldFirst = Completer<ProviderMediaPage>();
      anime.holdNextPage = heldFirst;
      await open();
      await toggle(_genreC);
      await apply();
      expect(anime.requests.last.genres, [_genreB, _genreA, _genreC]);
      heldFirst.completeError(StateError('held first page failed'));
      await tester.pumpAndSettle();
      final stale = container.read(searchPagedResultsProvider);
      expect(stale.errorMessage, isNull);
      expect(stale.results.single.results, same(anime.rows));
      final beforeRetry = anime.requests.length;
      anime.more = true;
      await open();
      await apply();
      expect(anime.requests.length, beforeRetry + 1);
      expect(anime.requests.last.offset, 0);
      expect(anime.requests.last.genres, [_genreB, _genreA, _genreC]);

      // An append's transient error is also deliberately not a reusable page.
      final heldMore = Completer<ProviderMediaPage>();
      anime.holdNextPage = heldMore;
      controller.jumpTo(controller.position.maxScrollExtent);
      await fixedFrames();
      expect(anime.requests.last.offset, 72);
      heldMore.completeError(StateError('held append failed'));
      await tester.pumpAndSettle();
      final beforeAppendRetry = anime.requests.length;
      anime.more = false;
      await open();
      await apply();
      expect(anime.requests.length, beforeAppendRetry + 1);
      expect(anime.requests.last.offset, 0);

      // An unsubmitted raw input owns the instant panel, not the committed
      // result projection. Apply still follows the prior path in this case.
      final text = find.byType(TextField).first;
      await tester.enterText(text, 'عنوان غير مرسل');
      await fixedFrames();
      final suggestions = container.read(searchSuggestionControllerProvider);
      expect(suggestions.query, 'عنوان غير مرسل');
      expect(suggestions.hasResults, isTrue);
      expect(container.read(searchQueryProvider), '');
      final beforeTyping = anime.requests.length;
      await open();
      await apply();
      expect(anime.requests.length, beforeTyping + 1);
      expect(anime.requests.last.query, '');
      expect(tester.widget<TextField>(text).controller!.text, 'عنوان غير مرسل');
      // A replacement may carry the same package name. Its old results
      // still cannot make an otherwise unchanged filter Apply reusable.
      await tester.enterText(text, '');
      await fixedFrames();
      final replacement = _ApplyAnime();
      expect(replacement.packageName, anime.packageName);
      await open();
      selection.replace(replacement);
      await fixedFrames();
      expect(replacement.requests, isEmpty);
      await apply();
      expect(replacement.requests.single.offset, 0);
      expect(replacement.requests.single.genres, [_genreB, _genreA, _genreC]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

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
    // The eight choices belong to anime. Until manga's options are known,
    // none may be counted, reset as manga, or returned by Apply.
    expectCount(0, resetEnabled: false);
    expect(tester.widget<FilledButton>(apply).onPressed, isNull);
    expect(find.descendant(of: dialog, matching: find.text('8')), findsNothing);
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
