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
import 'package:flutter/services.dart';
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
final _filter = find.byKey(const ValueKey<String>('library-filter'));
final _editFilters = find.widgetWithText(OutlinedButton, 'تعديل التصفية');
final _noResults = find.byKey(const ValueKey<String>('library-search-empty'));
final _coverage = find.text(
  'قد تجد عناوين أخرى بعد فتح إحدى القوائم وتحميل المزيد.',
);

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
  _Settings({this.allowFilterEdits = false});

  static const _hiddenKey = 'library_shelves_hidden';
  final bool allowFilterEdits;
  String? _hidden = 'recent,onHold,pinned,completed,noWatching';
  int writes = 0;

  @override
  String? getString(String key) => key == _hiddenKey ? _hidden : null;

  @override
  Future<void> setString(String key, String? value) async {
    writes++;
    if (!allowFilterEdits || key != _hiddenKey) {
      throw StateError('Unexpected write from the Library fixture.');
    }
    _hidden = value;
  }
}

// Only these synthetic cards and local selections reach the real handset
// pager. Nothing here mounts an account, catalogue, storage, or artwork client.
class _ShelfFixture extends Library {
  _ShelfFixture({required this.partialSearch});

  final bool partialSearch;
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
    hasMore: partialSearch && category == _watching,
    loading: false,
  );

  @override
  Future<void> loadNextPage({
    required LibraryMediaKind mediaKind,
    required LibraryCategory category,
  }) => throw StateError('The fixture never loads another page.');

  @override
  Future<void> select(LibraryMediaKind kind, LibraryCategory category) async {
    selections.add((kind, category));
    state = LibrarySuccess(itemsForCategory(kind, category), category, kind);
  }

  @override
  Future<void> selectMediaKind(LibraryMediaKind kind) =>
      throw StateError('The fixture does not change library kind.');
}

Future<_ShelfFixture> _open(
  WidgetTester t, {
  _Settings? editablePrefs,
  bool partialSearch = false,
  double textScale = 1,
}) async {
  final library = _ShelfFixture(partialSearch: partialSearch);
  final settings = editablePrefs ?? _Settings();
  final prefs = LibraryShelfPrefs(settings);
  addTearDown(() {
    prefs.dispose();
    if (editablePrefs == null) expect(settings.writes, 0);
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
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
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

Future<void> _submit(WidgetTester t, String text) async {
  await t.enterText(_field, text);
  await t.testTextInput.receiveAction(TextInputAction.search);
  await t.pumpAndSettle();
}

Future<void> _tap(WidgetTester t, Finder target) async {
  expect(target.hitTestable(), findsOneWidget);
  await t.tap(target);
  await t.pumpAndSettle();
}

Future<void> _toggleShelf(WidgetTester t, LibraryCategory category) =>
    _tap(t, find.byKey(ValueKey('library-filter-${category.storageKey}')));

Future<void> _backFromFilter(WidgetTester t) async {
  expect(find.byType(LibraryFilterPanel), findsOneWidget);
  await t.binding.handlePopRoute();
  await t.pumpAndSettle();
  expect(find.byType(LibraryFilterPanel), findsNothing);
}

bool _focusWithin(WidgetTester t, Finder target) {
  final element = t.element(target);
  final focusContext = FocusManager.instance.primaryFocus?.context;
  var contains = identical(focusContext, element);
  focusContext?.visitAncestorElements((ancestor) {
    if (identical(ancestor, element)) contains = true;
    return !contains;
  });
  return contains;
}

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

  testWidgets('Shelf search can reopen filters after all lists are hidden', (
    t,
  ) async {
    final settings = _Settings(allowFilterEdits: true);
    final lib = await _open(t, editablePrefs: settings);
    await _submit(t, _draft);
    expect(_firstCard.hitTestable(), findsOneWidget);
    await _tap(t, _filter);
    await _toggleShelf(t, _favorite);
    await _toggleShelf(t, _watching);
    await _backFromFilter(t);
    expect(_fieldText(t), _draft);
    expect(_firstCard, findsNothing);
    expect(_secondCard, findsNothing);
    debugPrint(
      'LIBRARY_FILTER_RECOVERY edit=${_editFilters.evaluate().length} '
      'noMatches=${_noResults.evaluate().length}',
    );
    await _tap(t, _editFilters);
    await _toggleShelf(t, _favorite);
    await _backFromFilter(t);
    expect(_fieldText(t), _draft);
    expect(_results.hitTestable(), findsOneWidget);
    expect(_firstCard.hitTestable(), findsOneWidget);
    expect(_secondCard, findsNothing);
    expect(lib.selections, isEmpty);
    expect(settings.writes, 3);
    expect(t.takeException(), isNull);
  });

  testWidgets('Shelf search shows a real no-match state with a visible list', (
    t,
  ) async {
    final settings = _Settings(allowFilterEdits: true);
    await _open(t, editablePrefs: settings);
    await _submit(t, _draft);
    await _tap(t, _filter);
    await _toggleShelf(t, _favorite);
    await _backFromFilter(t);
    expect(_noResults.hitTestable(), findsOneWidget);
    expect(_editFilters, findsNothing);
    expect(_fieldText(t), _draft);
    await _tap(t, find.widgetWithText(OutlinedButton, 'مسح البحث'));
    expect(_secondCard.hitTestable(), findsOneWidget);
    expect(settings.writes, 1);
    expect(t.takeException(), isNull);
  });

  testWidgets('Shelf browsing still offers filter recovery with no query', (
    t,
  ) async {
    final settings = _Settings(allowFilterEdits: true);
    await _open(t, editablePrefs: settings);
    await _tap(t, _filter);
    await _toggleShelf(t, _favorite);
    await _toggleShelf(t, _watching);
    await _backFromFilter(t);
    expect(_noResults, findsNothing);
    await _tap(t, _editFilters);
    await _toggleShelf(t, _watching);
    await _backFromFilter(t);
    expect(_fieldText(t), isEmpty);
    expect(_secondCard.hitTestable(), findsOneWidget);
    expect(settings.writes, 3);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'Library coverage notice and matches stay reachable over the landscape keyboard',
    (t) async {
      final lib = await _open(t, partialSearch: true, textScale: 3.2);
      await t.enterText(_field, _draft);
      await t.pump(const Duration(milliseconds: 501));
      await t.pumpAndSettle();
      expect(_coverage.hitTestable(), findsOneWidget);
      expect(_firstCard.hitTestable(), findsOneWidget);

      t.view.physicalSize = const Size(740, 360);
      t.view.viewInsets = const FakeViewPadding(bottom: 180);
      await t.pumpAndSettle();
      final scroller = find.descendant(
        of: _results,
        matching: find.byType(Scrollable),
      );
      final area = t.getRect(scroller);
      final layoutError = t.takeException();
      debugPrint(
        'LIBRARY_COVERAGE_VIEWPORT height=${area.height} '
        'overflow=${layoutError != null} visible=${_firstCard.hitTestable().evaluate().length}',
      );
      expect(layoutError, isNull);
      expect(area.height, greaterThanOrEqualTo(48));
      expect(t.getRect(_coverage).overlaps(area), isTrue);
      for (
        var i = 0;
        i < 8 && _firstCard.hitTestable().evaluate().isEmpty;
        i++
      ) {
        await t.dragFrom(
          Offset(area.center.dx, area.bottom - 4),
          const Offset(0, -72),
        );
        await t.pumpAndSettle();
      }
      expect(_firstCard.hitTestable(), findsOneWidget);
      expect(_secondCard, findsNothing);
      expect(_fieldText(t), _draft);
      expect(lib.selections, isEmpty);
      expect(t.takeException(), isNull);
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS}),
  );

  testWidgets('Library coverage notice and match fit a regular handset', (
    t,
  ) async {
    final lib = await _open(t, partialSearch: true);
    await _submit(t, _draft);
    expect(_coverage.hitTestable(), findsOneWidget);
    expect(_firstCard.hitTestable(), findsOneWidget);
    expect(
      t.getBottomLeft(_coverage).dy,
      lessThan(t.getTopLeft(_firstCard).dy),
    );
    expect(lib.selections, isEmpty);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'Library handset filter returns keyboard focus to its opener after Back',
    (t) async {
      final lib = await _open(t);
      for (var i = 0; i < 15 && !_focusWithin(t, _filter); i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
      }
      expect(_focusWithin(t, _filter), isTrue);
      final original = FocusManager.instance.primaryFocus;
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(find.byType(LibraryFilterPanel), findsOneWidget);
      await _backFromFilter(t);

      final focused = _focusWithin(t, _filter);
      debugPrint('LIBRARY_FILTER_KEY_RETURN openerFocus=$focused');
      expect(focused, isTrue);
      expect(FocusManager.instance.primaryFocus, same(original));
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(find.byType(LibraryFilterPanel), findsOneWidget);
      await _backFromFilter(t);
      expect(lib.selections, isEmpty);
      expect(t.takeException(), isNull);
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS}),
  );

  testWidgets(
    'Library handset filter touch dismisses the keyboard but keeps the query',
    (t) async {
      final lib = await _open(t);
      await t.enterText(_field, _draft);
      await t.pump();
      expect(t.testTextInput.isVisible, isTrue);
      await _tap(t, _filter);
      expect(find.byType(LibraryFilterPanel), findsOneWidget);
      expect(t.testTextInput.isVisible, isFalse);
      await _backFromFilter(t);
      await t.pump(const Duration(milliseconds: 550));
      await t.pumpAndSettle();
      expect(_fieldText(t), _draft);
      expect(_results.hitTestable(), findsOneWidget);
      expect(_firstCard.hitTestable(), findsOneWidget);
      expect(t.testTextInput.isVisible, isFalse);
      expect(lib.selections, isEmpty);
      expect(t.takeException(), isNull);
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS}),
  );
}
