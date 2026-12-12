import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/library_lists.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/features/library/presentation/widgets/bookmarks_tab.dart';
import 'package:animewitcher/features/library/presentation/widgets/library_phone_shelves.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
// Match the application's Material compatibility import.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';

const _kind = LibraryMediaKind.anime;
const _category = LibraryCategory.watching;
const _ios = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS});
final _grid = find.byKey(
  ValueKey<String>('library-grid-${_kind.storageKey}-${_category.storageKey}'),
);

String _url(int id) => 'fixture:year-$id';

MultimediaItem _item(int id, int? year) => MultimediaItem(
  title: 'العنوان $id',
  url: _url(id),
  posterUrl: '',
  year: year,
);

final class _RevisionFixture extends AccountDataRevision {
  @override
  int build() => 0;
}

final class _UnusedHistory extends WatchHistory {
  @override
  List<HistoryItem> build() =>
      throw StateError('The fixture hides the Recent shelf.');
}

final class _YearPreference extends Fake implements StorageService {
  int writes = 0;

  @override
  String? getString(String key) => switch (key) {
    'library_shelves_sort' => 'year',
    'library_shelves_hidden' =>
      'recent,favorite,onHold,completed,pinned,noWatching',
    _ => null,
  };

  @override
  Future<void> setString(String key, String? value) async {
    writes++;
    throw StateError('Publishing rows must not rewrite shelf preferences.');
  }
}

final class _MemoryShelf extends Library {
  _MemoryShelf(this._rows);

  List<MultimediaItem> _rows;

  @override
  LibraryState build() => LibrarySuccess(_rows, _category, _kind);

  void append(MultimediaItem item) {
    _rows = [..._rows, item];
    state = LibrarySuccess(_rows, _category, _kind);
  }

  @override
  List<MultimediaItem> itemsForCategory(
    LibraryMediaKind kind,
    LibraryCategory category,
  ) => kind == _kind && category == _category ? _rows : const [];

  @override
  Map<LibraryCategory, int?> categoryCountsFor(
    LibraryMediaKind kind,
    Iterable<LibraryCategory> categories,
  ) => {
    for (final category in categories)
      category: itemsForCategory(kind, category).length,
  };

  @override
  LibraryShelfPageInfo pageInfo(
    LibraryMediaKind kind,
    LibraryCategory category, {
    int? loadedLocalCount,
  }) => LibraryShelfPageInfo(
    loaded: itemsForCategory(kind, category).length,
    hasMore: false,
    loading: false,
  );

  @override
  Future<void> loadNextPage({
    required LibraryMediaKind mediaKind,
    required LibraryCategory category,
  }) => throw StateError('The fixture has no external page.');
}

Future<({_MemoryShelf shelf, _YearPreference prefs})> _mount(
  WidgetTester t,
  List<MultimediaItem> rows,
) async {
  final box = _YearPreference();
  final prefs = LibraryShelfPrefs(box);
  final shelf = _MemoryShelf(rows);
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  addTearDown(prefs.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        activeProviderProvider.overrideWithValue(null),
        accountDataRevisionProvider.overrideWith(_RevisionFixture.new),
        artworkFallbackServiceProvider.overrideWith(
          (_) => throw StateError('The fixture does not load external art.'),
        ),
        storageServiceProvider.overrideWithValue(box),
        watchHistoryProvider.overrideWith(_UnusedHistory.new),
        libraryProvider.overrideWith(() => shelf),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null),
        home: LibraryPhoneShelves(prefs: prefs),
      ),
    ),
  );
  await t.pumpAndSettle();
  expect(_grid, findsOneWidget);
  return (shelf: shelf, prefs: box);
}

List<String> _displayOrder(WidgetTester t) =>
    t.widget<LibraryItemsGrid>(_grid).items.map((item) => item.url).toList();

void main() {
  setUpAll(loadArabicSurfaceFonts);

  testWidgets(
    'Library Year keeps existing equally dated posters in place as a title arrives',
    (t) async {
      final rows = [
        for (var index = 0; index < 33; index++) _item(index, 2024),
      ];
      final original = rows.map((item) => item.url).toList();
      final fixture = await _mount(t, rows);
      final first = find.byKey(ValueKey<String>(_url(0)));
      expect(_displayOrder(t), original);
      expect(first.hitTestable(), findsOneWidget);
      final position = t.getTopRight(first);

      // An older loaded row arrives at the end of the user’s already
      // newest-added input. Year shouldn't move existing tied posters.
      fixture.shelf.append(_item(33, 2024));
      await t.pumpAndSettle();
      final order = _displayOrder(t);
      debugPrint(
        'LIBRARY_SHELF_YEAR first=${order.first} count=${order.length}',
      );
      expect(order, [...original, _url(33)]);
      expect(first.hitTestable(), findsOneWidget);
      expect(t.getTopRight(first), position);
      expect(rows.map((item) => item.url), original);
      expect(fixture.prefs.writes, 0);
      expect(t.takeException(), isNull);
    },
    variant: _ios,
  );

  testWidgets(
    'Library Year still orders distinct dates newest first and unknown last',
    (t) async {
      final rows = [
        _item(0, null),
        _item(1, 2020),
        _item(2, 2025),
        _item(3, 2023),
      ];
      final fixture = await _mount(t, rows);
      expect(_displayOrder(t), [_url(2), _url(3), _url(1), _url(0)]);
      expect(rows.map((item) => item.url), [
        _url(0),
        _url(1),
        _url(2),
        _url(3),
      ]);
      expect(fixture.prefs.writes, 0);
      expect(t.takeException(), isNull);
    },
    variant: _ios,
  );
}
