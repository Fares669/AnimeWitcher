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
import 'package:animewitcher/features/library/presentation/widgets/library_phone_shelves.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _kind = LibraryMediaKind.anime;
const _favorite = LibraryCategory.favorite;
const _watching = LibraryCategory.watching;
const _draft = 'ورق';
const _firstTitle = 'ورق أخضر';
const _secondTitle = 'حكاية زرقاء';

final _field = find.byKey(const ValueKey<String>('library-search'));
final _pager = find.byKey(const ValueKey<String>('library-list-pager'));
final _results = find.byKey(
  const ValueKey<String>('library-grid-anime-search'),
);
final _firstCard = find.byKey(const ValueKey<String>('fixture:leaf'));
final _secondCard = find.byKey(const ValueKey<String>('fixture:story'));

class _EmptyRevision extends AccountDataRevision {
  @override
  int build() => 0;
}

class _UnusedHistory extends WatchHistory {
  @override
  List<HistoryItem> build() =>
      throw StateError('The fixture has no Recent shelf.');
}

class _Settings extends Fake implements StorageService {
  int writes = 0;

  @override
  String? getString(String key) => key == 'library_shelves_hidden'
      ? 'recent,onHold,pinned,completed,noWatching'
      : null;

  @override
  Future<void> setString(String key, String? value) async {
    writes++;
    throw StateError('Shelf gestures must not edit filter preferences.');
  }
}

// Only these synthetic cards and local selections reach the real handset
// pager. Nothing here mounts an account, catalogue, storage, or artwork client.
class _ShelfFixture extends Library {
  final selections = <(LibraryMediaKind, LibraryCategory)>[];
  final _items = {
    _favorite: [
      MultimediaItem(title: _firstTitle, url: 'fixture:leaf', posterUrl: ''),
    ],
    _watching: [
      MultimediaItem(title: _secondTitle, url: 'fixture:story', posterUrl: ''),
    ],
  };

  @override
  LibraryState build() => LibrarySuccess(_items[_favorite]!, _favorite, _kind);

  @override
  List<MultimediaItem> itemsForCategory(
    LibraryMediaKind kind,
    LibraryCategory category,
  ) => _items[category] ?? const [];

  @override
  Map<LibraryCategory, List<MultimediaItem>> itemsForSearchShelves(
    LibraryMediaKind kind,
    Iterable<LibraryCategory> categories,
  ) => {
    for (final category in categories)
      category: itemsForCategory(kind, category),
  };

  @override
  Map<LibraryCategory, int?> categoryCountsFor(
    LibraryMediaKind kind,
    Iterable<LibraryCategory> categories,
  ) => {
    for (final category in categories) category: _items[category]?.length ?? 0,
  };

  @override
  LibraryShelfPageInfo pageInfo(
    LibraryMediaKind kind,
    LibraryCategory category, {
    int? loadedLocalCount,
  }) => LibraryShelfPageInfo(
    loaded: _items[category]?.length ?? 0,
    hasMore: false,
    loading: false,
  );

  @override
  Future<void> select(LibraryMediaKind kind, LibraryCategory category) async {
    selections.add((kind, category));
    state = LibrarySuccess(itemsForCategory(kind, category), category, kind);
  }

  @override
  Future<void> selectMediaKind(LibraryMediaKind kind) =>
      throw StateError('The fixture does not change library kind.');
}

Future<_ShelfFixture> _open(WidgetTester t) async {
  final library = _ShelfFixture();
  final settings = _Settings();
  final prefs = LibraryShelfPrefs(settings);
  addTearDown(() {
    prefs.dispose();
    expect(settings.writes, 0);
    t.view.reset();
  });
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        activeProviderProvider.overrideWithValue(null),
        accountDataRevisionProvider.overrideWith(_EmptyRevision.new),
        storageServiceProvider.overrideWithValue(settings),
        artworkFallbackServiceProvider.overrideWith(
          (_) => throw StateError('Artwork is disabled for this fixture.'),
        ),
        watchHistoryProvider.overrideWith(_UnusedHistory.new),
        libraryProvider.overrideWith(() => library),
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
  expect(_firstCard.hitTestable(), findsOneWidget);
  return library;
}

String _fieldText(WidgetTester t) =>
    t.widget<TextField>(_field).controller!.text;

void main() {
  testWidgets('Shelf swipe keeps the new list ahead of a queued search draft', (
    t,
  ) async {
    final lib = await _open(t);
    await t.enterText(_field, _draft);
    await t.pump();
    expect(_results, findsNothing);
    final region = t.getRect(_pager);
    await t.dragFrom(
      region.centerLeft + const Offset(8, 0),
      Offset(region.width - 16, 0),
    );
    for (var frame = 0; frame < 30 && lib.selections.isEmpty; frame++) {
      await t.pump(const Duration(milliseconds: 16));
    }
    // The selection was real and has settled before the 500ms search timer.
    expect(lib.selections, [(_kind, _watching)]);
    await t.pump(const Duration(milliseconds: 550));
    await t.pumpAndSettle();
    debugPrint(
      'LIBRARY_SWIPE_DRAFT text=${_fieldText(t)} search=${_results.evaluate().length}',
    );
    expect(_secondCard.hitTestable(), findsOneWidget);
    expect(_results, findsNothing);
    expect(_fieldText(t), isEmpty);
    expect(lib.selections, [(_kind, _watching)]);
    expect(t.takeException(), isNull);
  });

  testWidgets('Shelf short canceled swipe preserves an unfinished search', (
    t,
  ) async {
    final lib = await _open(t);
    await t.enterText(_field, _draft);
    await t.pump();
    await t.timedDrag(
      _pager,
      const Offset(48, 0),
      const Duration(milliseconds: 250),
    );
    await t.pump(const Duration(milliseconds: 550));
    await t.pumpAndSettle();
    expect(lib.selections, isEmpty);
    expect(_fieldText(t), _draft);
    expect(_results.hitTestable(), findsOneWidget);
    expect(_firstCard.hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'Shelf keyboard search submits the newest text before the debounce',
    (t) async {
      final lib = await _open(t);
      await t.enterText(_field, _draft);
      await t.pump();
      await t.enterText(_field, 'حكاية');
      await t.pump();
      await t.testTextInput.receiveAction(TextInputAction.search);
      await t.pump();
      expect(_results.hitTestable(), findsOneWidget);
      expect(_secondCard.hitTestable(), findsOneWidget);
      expect(_firstCard, findsNothing);
      expect(lib.selections, isEmpty);
      await t.pump(const Duration(milliseconds: 550));
      expect(_fieldText(t), 'حكاية');
      expect(t.takeException(), isNull);
    },
  );
}
