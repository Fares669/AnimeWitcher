import 'dart:async';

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
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';

const _kind = LibraryMediaKind.anime;
const _favorite = LibraryCategory.favorite;
const _watching = LibraryCategory.watching;
const _sortKey = 'library_shelves_sort';
const _useIos = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS});
final _filter = find.byKey(const ValueKey<String>('library-filter'));
final _pager = find.byKey(const ValueKey<String>('library-list-pager'));
final _year = find.widgetWithText(ChoiceChip, 'السنة');
final _panel = find.byType(LibraryFilterPanel);
final _saving = find.text('جارٍ حفظ التصفية…');
final _controls = find
    .descendant(of: _panel, matching: find.byType(SingleChildScrollView))
    .first;

class _Revision extends AccountDataRevision {
  @override
  int build() => 0;
}

class _NoHistory extends WatchHistory {
  @override
  List<HistoryItem> build() =>
      throw StateError('Recent is hidden in the fixture.');
}

class _PrefsBox extends Fake implements StorageService {
  _PrefsBox(this.sort);

  String sort;
  final pending = Completer<void>();
  final writes = <String>[];

  @override
  String? getString(String key) => switch (key) {
    'library_shelves_hidden' => 'recent,onHold,pinned,completed,noWatching',
    _sortKey => sort,
    _ => null,
  };

  @override
  Future<void> setString(String key, String? value) async {
    if (key != _sortKey || value == null) {
      throw StateError('Only the sort preference can be changed.');
    }
    writes.add(value);
    await pending.future;
    sort = value;
  }
}

class _MemoryShelf extends Library {
  final selections = <LibraryCategory>[];
  final _items = {
    _favorite: [
      MultimediaItem(title: 'المفضلة', url: 'fixture:other', posterUrl: ''),
    ],
    _watching: [
      MultimediaItem(
        title: 'ورق أخضر',
        url: 'fixture:older',
        posterUrl: '',
        year: 2011,
      ),
      MultimediaItem(
        title: 'حكاية زرقاء',
        url: 'fixture:newer',
        posterUrl: '',
        year: 2020,
      ),
    ],
  };

  @override
  LibraryState build() => LibrarySuccess(_items[_watching]!, _watching, _kind);

  @override
  List<MultimediaItem> itemsForCategory(
    LibraryMediaKind kind,
    LibraryCategory category,
  ) => _items[category] ?? const [];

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
  Future<void> loadNextPage({
    required LibraryMediaKind mediaKind,
    required LibraryCategory category,
  }) => throw StateError('The fixture has no external page.');

  @override
  Future<void> select(LibraryMediaKind kind, LibraryCategory category) async {
    selections.add(category);
    state = LibrarySuccess(itemsForCategory(kind, category), category, kind);
  }
}

Future<({LibraryShelfPrefs prefs, _MemoryShelf shelf})> _mount(
  WidgetTester t,
  _PrefsBox box, {
  required Size size,
  required double scale,
}) async {
  final prefs = LibraryShelfPrefs(box);
  final shelf = _MemoryShelf();
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  addTearDown(prefs.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        activeProviderProvider.overrideWithValue(null),
        accountDataRevisionProvider.overrideWith(_Revision.new),
        artworkFallbackServiceProvider.overrideWith(
          (_) => throw StateError('The fixture uses no artwork providers.'),
        ),
        storageServiceProvider.overrideWithValue(box),
        libraryProvider.overrideWith(() => shelf),
        watchHistoryProvider.overrideWith(_NoHistory.new),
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
  expect(_filter.hitTestable(), findsOneWidget);
  return (prefs: prefs, shelf: shelf);
}

List<String> _watchingOrder(WidgetTester t) => t
    .widget<LibraryItemsGrid>(
      find.byKey(
        ValueKey('library-grid-${_kind.storageKey}-${_watching.storageKey}'),
      ),
    )
    .items
    .map((item) => item.url)
    .toList();

int _page(WidgetTester t) => t.widget<TabBarView>(_pager).controller!.index;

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

Future<void> _open(WidgetTester t) async {
  await t.tap(_filter);
  await t.pumpAndSettle();
  expect(_panel, findsOneWidget);
}

Future<void> _focusYear(WidgetTester t) async {
  for (var i = 0; i < 20 && !_focusWithin(t, _year); i++) {
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
  }
  expect(_focusWithin(t, _year), isTrue);
}

Future<void> _dismiss(WidgetTester t) async {
  await t.binding.handlePopRoute();
  await t.pumpAndSettle();
  expect(_panel, findsNothing);
}

double _bottomClip(WidgetTester t) =>
    t.getBottomLeft(_year).dy - t.getBottomLeft(_controls).dy;

void main() {
  setUpAll(loadArabicSurfaceFonts);

  testWidgets(
    'Library sort stays visible under keyboard focus while its choice saves',
    (t) async {
      final box = _PrefsBox('added');
      final fixture = await _mount(
        t,
        box,
        size: const Size(320, 520),
        scale: 2.2,
      );
      final page = _page(t);
      expect(_watchingOrder(t), ['fixture:older', 'fixture:newer']);
      await _open(t);
      await _focusYear(t);
      final focused = FocusManager.instance.primaryFocus;
      final before = _bottomClip(t);
      expect(_year.hitTestable(), findsOneWidget);
      expect(before, lessThanOrEqualTo(1));

      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(fixture.prefs.sort, LibrarySort.year);
      expect(t.widget<ChoiceChip>(_year).selected, isTrue);
      expect(box.writes, ['year']);
      expect(box.sort, 'added');
      expect(_saving.hitTestable(), findsOneWidget);
      final during = _bottomClip(t);
      debugPrint(
        'LIBRARY_SORT_FOCUS clipBefore=$before clipDuring=$during '
        'focusRetained=${identical(FocusManager.instance.primaryFocus, focused)}',
      );
      expect(FocusManager.instance.primaryFocus, same(focused));
      expect(_year.hitTestable(), findsOneWidget);
      expect(during, lessThanOrEqualTo(1));

      box.pending.complete();
      await t.pumpAndSettle();
      expect(_saving, findsNothing);
      expect(box.sort, 'year');
      await _dismiss(t);
      expect(_page(t), page);
      expect(fixture.shelf.selections, isEmpty);
      expect(_watchingOrder(t), ['fixture:newer', 'fixture:older']);
      expect(t.takeException(), isNull);
    },
    variant: _useIos,
  );

  testWidgets(
    'Library sort dismissal without an edit keeps the active shelf and order',
    (t) async {
      final box = _PrefsBox('year');
      final fixture = await _mount(
        t,
        box,
        size: const Size(390, 844),
        scale: 1,
      );
      final page = _page(t);
      expect(_watchingOrder(t), ['fixture:newer', 'fixture:older']);
      await _open(t);
      expect(t.widget<ChoiceChip>(_year).selected, isTrue);
      await _dismiss(t);
      expect(_page(t), page);
      expect(_watchingOrder(t), ['fixture:newer', 'fixture:older']);
      expect(fixture.prefs.sort, LibrarySort.year);
      expect(fixture.shelf.selections, isEmpty);
      expect(box.writes, isEmpty);
      expect(t.takeException(), isNull);
    },
    variant: _useIos,
  );
}
