import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/library/presentation/library_screen.dart';
import 'package:animewitcher/features/library/presentation/widgets/bookmarks_tab.dart';
import 'package:animewitcher/features/library/presentation/widgets/library_phone_shelves.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _Guest extends Fake implements AnimeWitcherAccountService {
  @override
  String? get accountUid => null;
  @override
  bool get isSignedIn => false;
  @override
  bool get hasRestorableSession => false;
}

class _AccountRevision extends AccountDataRevision {
  @override
  int build() => 0;
}

// Leave Library's real selection, publication, and phone pager in the loop.
class _ShelfStore extends MemoryStorageService {
  _ShelfStore() {
    settings['library_shelves_hidden'] = 'recent';
    settings['library_shelves_hide_empty'] = 'true';
  }

  String selected = 'watching';
  final reads = <String>[];
  final rows = <String, List<MultimediaItem>>{
    'watching': [
      MultimediaItem(title: 'أشاهده', url: 'fixture:watching', posterUrl: ''),
    ],
    'favorite': [
      MultimediaItem(title: 'المفضّل', url: 'fixture:favorite', posterUrl: ''),
    ],
  };

  @override
  String getSelectedLibraryCategory() => selected;

  @override
  Future<void> setSelectedLibraryCategory(String category) async =>
      selected = category;

  @override
  List<MultimediaItem> getLibraryItems({String? category}) =>
      rows[category] ?? const [];

  @override
  ({List<MultimediaItem> items, int total}) getLocalLibraryShelf({
    required String category,
    required bool manga,
    required int limit,
  }) {
    reads.add(category);
    return super.getLocalLibraryShelf(
      category: category,
      manga: manga,
      limit: limit,
    );
  }
}

Future<_ShelfStore> _open(WidgetTester t) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final box = _ShelfStore();
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        activeProviderProvider.overrideWithValue(null),
        animeWitcherAccountServiceProvider.overrideWithValue(_Guest()),
        accountDataRevisionProvider.overrideWith(_AccountRevision.new),
        storageServiceProvider.overrideWithValue(box),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      ],
      child: const MaterialApp(
        locale: Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: LibraryScreen(),
      ),
    ),
  );
  await t.pumpAndSettle();
  return box;
}

Finder _tab(String name) => find.byKey(ValueKey('library-list-tab-$name'));

void main() {
  testWidgets('A moving Library tab reuses the newly published shelf', (
    t,
  ) async {
    final box = await _open(t);
    box.reads.clear();
    await t.tap(_tab('favorite').hitTestable());
    await t.pump();
    await t.pump(const Duration(milliseconds: 16));
    // The destination is being laid out before TabBarView swaps its old
    // builders. That old closure must not read the selected shelf again.
    expect(box.reads.where((category) => category == 'favorite'), ['favorite']);
    await t.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('fixture:favorite')).hitTestable(),
      findsOneWidget,
    );
    expect(box.selected, 'favorite');
  });

  testWidgets('Library filter focus does not rebuild the settled shelf', (
    t,
  ) async {
    await _open(t);
    // Warm up the same route and focus checks a viewer uses while browsing.
    await t.tap(_tab('favorite').hitTestable());
    await t.pumpAndSettle();
    await t.tap(_tab('watching').hitTestable());
    await t.pumpAndSettle();

    var gridBuilds = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is LibraryItemsGrid) gridBuilds++;
    };
    try {
      await t.tap(find.byKey(const ValueKey<String>('library-filter')));
      await t.pumpAndSettle();
      expect(find.byType(LibraryFilterPanel), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.byType(LibraryFilterPanel), findsNothing);
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    expect(gridBuilds, 0);
    expect(
      find.byKey(const ValueKey<String>('fixture:watching')).hitTestable(),
      findsOneWidget,
    );
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
}
