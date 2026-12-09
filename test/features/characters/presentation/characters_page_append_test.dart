import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/characters/presentation/character_card.dart';
import 'package:animewitcher/features/characters/presentation/character_page_append.dart';
import 'package:animewitcher/features/characters/presentation/characters_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _Guest extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

class _Catalogue extends AnimeWitcherNativeProvider {
  _Catalogue(StorageService storage)
    : super(Dio(), SettingsRepository(storage));

  final requests = <int>[];

  @override
  Future<AnimeWitcherCharacterPage> getCharactersPage({
    int page = 0,
    int hitsPerPage = animeWitcherCharacterBrowseHitsPerPage,
  }) async {
    requests.add(page);
    final next = page * 18 + 2;
    return AnimeWitcherCharacterPage(
      items: [
        if (page > 0)
          const AnimeWitcherCharacterHit(id: '0', name: 'Duplicate incorrect'),
        for (var j = page == 0 ? 0 : next; j < next + 18; j++)
          AnimeWitcherCharacterHit(id: '$j', name: 'Catalog $j'),
        if (page > 0)
          AnimeWitcherCharacterHit(id: '$next', name: 'Duplicate incorrect'),
      ],
      page: page,
      hasMore: page < 3,
    );
  }
}

void main() {
  test('a long character shelf keeps old rows and first new payload in source order', () {
    const original = AnimeWitcherCharacterHit(id: 'first', name: 'Original');
    const replaced = AnimeWitcherCharacterHit(id: 'first', name: 'Wrong');
    const next = AnimeWitcherCharacterHit(id: 'next', name: 'First new');
    final hits = [
      original,
      for (var n = 0; n < 107; n++)
        AnimeWitcherCharacterHit(id: '$n', name: 'Saved $n'),
    ];
    appendCharacterPage(hits, [next, next, replaced], (item) => item.id);
    expect(hits, hasLength(109));
    expect(hits.first, same(original));
    expect(hits.last, same(next));
  });

  testWidgets(
    'character catalogue scroll preserves first payload and page order',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final storage = MemoryStorageService();
      final source = _Catalogue(storage);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeProviderProvider.overrideWithValue(source),
            extensionManagerProvider.overrideWithValue([source]),
            storageServiceProvider.overrideWithValue(storage),
            animeWitcherAccountControllerProvider.overrideWith(_Guest.new),
          ],
          child: const MaterialApp(
            locale: Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: CharactersScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Finder card(int id) => find.byKey(ValueKey('catalog-$id'));
      void expectOriginal(int id) {
        expect(card(id), findsOneWidget);
        expect(
          tester.widget<CharacterPosterCard>(card(id)).character.name,
          'Catalog $id',
        );
      }

      expectOriginal(0);
      final grid = find.byType(GridView);
      final position = tester.widget<GridView>(grid).controller!.position;
      for (var i = 0; i < 14 && source.requests.length < 4; i++) {
        position.jumpTo(position.maxScrollExtent);
        await tester.pumpAndSettle();
      }
      expect(source.requests, [0, 1, 2, 3]);
      for (var i = 0; i < 10 && card(73).evaluate().isEmpty; i++) {
        position.jumpTo(position.maxScrollExtent);
        await tester.pumpAndSettle();
      }
      expectOriginal(73);
      expect(find.text('Duplicate incorrect'), findsNothing);
      position.jumpTo(0);
      await tester.pumpAndSettle();
      expectOriginal(0);
      expect(tester.takeException(), isNull);
    },
  );
}
