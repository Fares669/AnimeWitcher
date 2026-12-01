import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _CommittedCharacters extends PagedSearchNotifier {
  @override
  SearchAggregateState build() => SearchAggregateState(
    characters: [Actor(id: 'test-character', name: 'Visible character')],
  );
}

class _PreviewEvents extends SearchSuggestionController {
  @override
  SearchSuggestionState build() => const SearchSuggestionState();

  void publish(int event) {
    state = SearchSuggestionState(
      query: 'preview $event',
      characters: [Actor(id: 'preview-$event', name: 'Hidden preview $event')],
    );
  }
}

void main() {
  testWidgets('hidden instant updates do not rebuild committed Characters', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final events = _PreviewEvents();
    final container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(null),
        extensionManagerProvider.overrideWithValue(const []),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        searchPagedResultsProvider.overrideWith(_CommittedCharacters.new),
        searchSuggestionControllerProvider.overrideWith(() => events),
      ],
    );
    addTearDown(container.dispose);
    final previewSubscription = container.listen(
      searchSuggestionControllerProvider,
      (_, _) {},
    );
    addTearDown(previewSubscription.close);
    container.read(searchDomainProvider.notifier).set(SearchDomain.characters);
    container.read(searchQueryProvider.notifier).set('visible');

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
    final grid = find.byType(CustomScrollView).first;
    var previous = tester.widget<CustomScrollView>(grid);
    var replacements = 0;
    for (var event = 0; event < 5; event++) {
      events.publish(event);
      await tester.pump();
      final current = tester.widget<CustomScrollView>(grid);
      if (!identical(previous, current)) replacements++;
      previous = current;
      expect(find.text('Visible character'), findsWidgets);
      expect(find.text('Hidden preview $event'), findsNothing);
    }
    debugPrint(
      'NAV0695 preview_events=5 character_grid_replacements=$replacements',
    );
    expect(replacements, 0);
  });
}
