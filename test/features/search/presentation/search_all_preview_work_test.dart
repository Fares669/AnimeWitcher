import 'dart:collection';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _ReadCountedRows extends ListBase<MultimediaItem> {
  _ReadCountedRows(String category)
    : _rows = [
        for (var index = 0; index < 18; index++)
          MultimediaItem(
            title: '$category $index',
            url: 'https://fixture.invalid/$category/$index',
            posterUrl: '',
          ),
      ];

  final List<MultimediaItem> _rows;
  int reads = 0;

  @override
  int get length => _rows.length;

  @override
  set length(int value) => throw UnsupportedError('read-only fixture');

  @override
  MultimediaItem operator [](int index) {
    reads++;
    return _rows[index];
  }

  @override
  void operator []=(int index, MultimediaItem value) =>
      throw UnsupportedError('read-only fixture');
}

final class _SearchResults extends PagedSearchNotifier {
  _SearchResults(this.stateFixture);

  final SearchAggregateState stateFixture;

  @override
  SearchAggregateState build() => stateFixture;
}

void main() {
  testWidgets('Search All does not copy every offscreen preview card', (
    tester,
  ) async {
    final originalPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final originalFallback = artworkFallbackEnabled.value;
    artworkFallbackEnabled.value = false;
    tester.view.physicalSize = const Size(390, 430);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.reset();
      artworkFallbackEnabled.value = originalFallback;
      debugDefaultTargetPlatformOverride = originalPlatform;
    });
    final anime = _ReadCountedRows('Anime');
    final animation = _ReadCountedRows('Animation');
    final manga = _ReadCountedRows('Manga');
    final state = SearchAggregateState(
      results: [
        ProviderSearchResult(
          providerId: 'anime',
          providerName: 'anime',
          results: anime,
        ),
        ProviderSearchResult(
          providerId: 'animation',
          providerName: 'animation',
          results: animation,
        ),
        ProviderSearchResult(
          providerId: 'manga',
          providerName: 'manga',
          results: manga,
        ),
      ],
    );
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        extensionManagerProvider.overrideWithValue(const []),
        activeProviderProvider.overrideWithValue(null),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
        searchPagedResultsProvider.overrideWith(() => _SearchResults(state)),
      ],
    );
    addTearDown(container.dispose);
    container.read(searchDomainProvider.notifier).set(SearchDomain.all);
    container.read(searchQueryProvider.notifier).set('fixture');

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
    expect(find.text('Anime 0'), findsWidgets);
    final beforeScroll = manga.reads;
    debugPrint('NAV0683 offscreen_manga_reads=$beforeScroll');
    expect(beforeScroll, lessThan(6));

    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView).first)
        .controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('Manga 5'), findsWidgets);
    expect(find.text('Manga 6'), findsNothing);
    expect(manga.reads, greaterThan(beforeScroll));

    // Changing one nonempty committed query to another should not replace
    // the handset header when the results are already being displayed.
    final back = find.byKey(const ValueKey<String>('search-results-back'));
    final firstHeader = tester.widget<IconButton>(back);
    container.read(searchQueryProvider.notifier).set('next fixture');
    await tester.pumpAndSettle();
    final replaced = !identical(tester.widget<IconButton>(back), firstHeader);
    debugPrint('NAV0688 nonempty_query_replaces_back_button=$replaced');
    expect(replaced, isFalse);
    container.read(searchQueryProvider.notifier).set('');
    await tester.pumpAndSettle();
    expect(back, findsNothing);
  });
}
