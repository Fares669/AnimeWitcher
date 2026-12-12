import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/recoverable_network_state.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../home/presentation/discovery/phone_render.dart';

const _query = 'رحلة إلى القمر';
const _empty = 'لم يتم العثور على نتائج';
const _narrowed = 'لا توجد نتائج تطابق الفلاتر الحالية';
const _clearLabel = 'مسح الفلاتر';
const _selected = ProviderSearchFilters(
  genres: {'مغامرات'},
  years: {'2024'},
  seasons: {'شتاء'},
  studios: {'استوديو محلي'},
  sort: 'name_desc',
);
final _match = MultimediaItem(
  title: 'قصة الغروب',
  url: '/local/unfiltered-match',
  posterUrl: '',
  contentType: MultimediaContentType.series,
);

/// Inject an already resolved catalogue snapshot. The route itself is real,
/// but neither a transport, app startup, nor a user record is involved.
class _OfflineResults extends PagedSearchNotifier {
  _OfflineResults({
    required this.showUnfiltered,
    required this.showMatch,
    required this.fail,
  });

  final bool showUnfiltered;
  final bool showMatch;
  final bool fail;
  final observed = <ProviderSearchFilters>[];

  @override
  SearchAggregateState build() {
    final filters = ref.watch(searchProviderFiltersProvider);
    observed.add(filters);
    if (fail) return const SearchAggregateState(errorMessage: 'test failure');
    if (!showMatch && (!showUnfiltered || filters.isNotEmpty)) {
      return const SearchAggregateState();
    }
    return SearchAggregateState(
      results: [
        ProviderSearchResult(
          providerId: 'offline.fixture',
          providerName: 'اختبار محلي',
          results: [_match],
        ),
      ],
    );
  }
}

class _NoDraft extends SearchSuggestionController {
  @override
  SearchSuggestionState build() => const SearchSuggestionState();
}

Future<(ProviderContainer, _OfflineResults)> _mount(
  WidgetTester tester, {
  ProviderSearchFilters filters = _selected,
  bool showUnfiltered = false,
  bool showMatch = false,
  bool fail = false,
}) async {
  final oldPlatform = debugDefaultTargetPlatformOverride;
  final oldArtwork = artworkFallbackEnabled.value;
  final oldUnreachable = malArtworkUnreachable.value;
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  artworkFallbackEnabled.value = false;
  malArtworkUnreachable.value = false;
  tester.view.physicalSize = const Size(390, 750);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    debugDefaultTargetPlatformOverride = oldPlatform;
    artworkFallbackEnabled.value = oldArtwork;
    malArtworkUnreachable.value = oldUnreachable;
    tester.view.reset();
  });
  await useDiscoveryFonts(tester);
  final source = _OfflineResults(
    showUnfiltered: showUnfiltered,
    showMatch: showMatch,
    fail: fail,
  );
  final container = ProviderContainer(
    overrides: [
      deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      activeProviderProvider.overrideWithValue(null),
      searchPagedResultsProvider.overrideWith(() => source),
      searchSuggestionControllerProvider.overrideWith(_NoDraft.new),
    ],
  );
  addTearDown(container.dispose);
  container.read(searchQueryProvider.notifier).set(_query);
  container.read(searchProviderFiltersProvider.notifier).set(filters);
  await tester.pumpWidget(
    RepaintBoundary(
      key: phoneRegion,
      child: UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createLightTheme(null),
          debugShowCheckedModeBanner: false,
          home: const SearchScreen(),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (container, source);
}

void main() {
  testWidgets('Filtered Search empty: One action broadens the committed search', (
    tester,
  ) async {
    final (container, source) = await _mount(tester, showUnfiltered: true);
    final reset = find.text(_clearLabel);
    await captureDiscovery(tester, 'filtered-search-empty');
    debugPrint(
      'Filtered empty: initial reset targets=${reset.evaluate().length}',
    );
    expect(container.read(searchProviderFiltersProvider).count, 4);
    expect(reset.hitTestable(), findsOneWidget);
    await tester.tap(reset);
    await tester.pumpAndSettle();

    final after = container.read(searchProviderFiltersProvider);
    debugPrint(
      'Filtered empty: observed filter counts=${source.observed.map((filters) => filters.count).toList()}',
    );
    expect(source.observed.map((filters) => filters.count), [4, 0]);
    expect(after.sort, 'name_desc');
    expect(container.read(searchDomainProvider), SearchDomain.anime);
    expect(container.read(searchQueryProvider), _query);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      _query,
    );
    expect(find.text('شتاء'), findsNothing);
    expect(find.byKey(ValueKey(_match.url)).hitTestable(), findsOneWidget);
    expect(reset, findsNothing);
  });

  testWidgets(
    'Filtered Search empty: Feedback distinguishes active filters from a bare search',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await _mount(tester);
        final notice = find.text(_narrowed);
        expect(notice, findsOneWidget);
        var live = false;
        for (var node = tester.getSemantics(notice); ;) {
          live |= node.getSemanticsData().flagsCollection.isLiveRegion;
          final parent = node.parent;
          if (parent == null) break;
          node = parent;
        }
        expect(live, isTrue);
        expect(find.text(_empty), findsNothing);
        await tester.tap(find.text(_clearLabel));
        await tester.pumpAndSettle();
        expect(notice, findsNothing);
        expect(find.text(_clearLabel), findsNothing);
        expect(find.text(_empty), findsOneWidget);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'Filtered Search empty: A choice of order alone is not a filter',
    (tester) async {
      final (container, _) = await _mount(
        tester,
        filters: const ProviderSearchFilters(sort: 'name_desc'),
      );
      expect(find.text(_empty), findsOneWidget);
      expect(find.text(_clearLabel), findsNothing);
      expect(container.read(searchProviderFiltersProvider).sort, 'name_desc');
    },
  );

  testWidgets(
    'Filtered Search empty: A failed search still shows its own recovery',
    (tester) async {
      await _mount(tester, fail: true);
      expect(find.byType(RecoverableNetworkState), findsOneWidget);
      expect(find.text(_clearLabel), findsNothing);
      expect(find.text(_narrowed), findsNothing);
    },
  );

  testWidgets(
    'Active Search filters: Same value names its own group and action',
    (tester) async {
      const duplicates = ProviderSearchFilters(
        genres: {'خيال'},
        tags: {'خيال'},
        sort: 'name_desc',
      );
      final (container, source) = await _mount(
        tester,
        filters: duplicates,
        showMatch: true,
      );
      final filters = container.read(searchProviderFiltersProvider.notifier);
      final bareLabel = find.text('خيال');
      final bareAction = find.byTooltip('إزالة الفلتر: خيال');
      const genreLabel = 'التصنيفات: خيال';
      const tagLabel = 'الوسوم: خيال';
      const genreAction = 'إزالة الفلتر: $genreLabel';
      const tagAction = 'إزالة الفلتر: $tagLabel';
      final removeGenre = find.byTooltip(genreAction).hitTestable();
      final removeTag = find.byTooltip(tagAction).hitTestable();
      await captureDiscovery(tester, 'active-filters-same-value');
      debugPrint(
        'Active filters: bare labels=${bareLabel.evaluate().length}; '
        'bare remove names=${bareAction.evaluate().length}; '
        'named group controls=${removeGenre.evaluate().length + removeTag.evaluate().length}',
      );
      expect(find.text(genreLabel), findsOneWidget);
      expect(find.text(tagLabel), findsOneWidget);
      expect(bareAction, findsNothing);
      expect(removeGenre, findsOneWidget);
      expect(removeTag, findsOneWidget);

      final tagNode = tester.getSemantics(removeTag);
      final tagSemantics = tagNode.getSemanticsData();
      expect([tagSemantics.label, tagSemantics.tooltip], contains(tagAction));
      expect(tagSemantics.hasAction(ui.SemanticsAction.tap), isTrue);
      tagNode.owner!.performAction(tagNode.id, ui.SemanticsAction.tap);
      await tester.pumpAndSettle();
      var current = container.read(searchProviderFiltersProvider);
      expect(current.tags, isEmpty);
      expect(current.genres, {'خيال'});
      expect(bareAction, findsOneWidget);

      // Reset just the injected fixture, then check the other actual removal.
      filters.set(duplicates);
      await tester.pumpAndSettle();
      final genreSemantics = tester
          .getSemantics(removeGenre)
          .getSemanticsData();
      expect([
        genreSemantics.label,
        genreSemantics.tooltip,
      ], contains(genreAction));
      expect(genreSemantics.hasAction(ui.SemanticsAction.tap), isTrue);
      await tester.tap(removeGenre);
      await tester.pumpAndSettle();
      current = container.read(searchProviderFiltersProvider);
      expect(current.genres, isEmpty);
      expect(current.tags, {'خيال'});
      expect(current.sort, 'name_desc');
      expect(bareAction, findsOneWidget);
      expect(container.read(searchDomainProvider), SearchDomain.anime);
      expect(container.read(searchQueryProvider), _query);
      expect(find.byKey(ValueKey(_match.url)).hitTestable(), findsOneWidget);
      final selectionSizes = source.observed
          .map((state) => (state.genres.length, state.tags.length))
          .toList();
      debugPrint('Active filters: (genre, tag) counts=$selectionSizes');
      expect(selectionSizes, [(1, 1), (1, 0), (1, 1), (0, 1)]);
    },
  );

  testWidgets(
    'Active Search filters: A unique label and its touch target stay compact',
    (tester) async {
      final (container, _) = await _mount(
        tester,
        filters: const ProviderSearchFilters(genres: {'خيال'}),
        showMatch: true,
      );
      final label = find.text('خيال');
      final remove = find.byTooltip('إزالة الفلتر: خيال').hitTestable();
      expect(label, findsOneWidget);
      expect(remove, findsOneWidget);
      final labelRect = tester.getRect(label);
      final removeRect = tester.getRect(remove);
      debugPrint('Active filters: unique label=$labelRect; remove=$removeRect');
      expect(labelRect.overlaps(removeRect), isFalse);
      expect(removeRect.width, greaterThanOrEqualTo(44));
      expect(removeRect.height, greaterThanOrEqualTo(44));
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(container.read(searchProviderFiltersProvider).genres, isEmpty);
      expect(remove, findsNothing);
    },
  );
}
