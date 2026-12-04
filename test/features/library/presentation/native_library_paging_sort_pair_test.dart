import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_screen.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/features/library/presentation/widgets/bookmarks_tab.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

String _key(int index) => 'https://animewitcher.com/watch/fixture-$index';
String _title(int index) => 'عنوان ${index.toString().padLeft(3, '0')}';

final class _StockRows {
  int nameKeyReads = 0;
}

final class _Item extends MultimediaItem {
  _Item(this.work, int index, {String? fullPoster})
    : super(
        title: _title(index),
        url: _key(index),
        posterUrl: '',
        fullPosterUrl: fullPoster,
      );

  final _StockRows work;

  @override
  String get title {
    // At the existing sortLibraryRowsByTitle construction site one getter
    // produces one lower-case key. All card rendering is excluded.
    if (StackTrace.current.toString().contains('sortLibraryRowsByTitle')) {
      work.nameKeyReads++;
    }
    return super.title;
  }
}

final class _Storage extends MemoryStorageService {
  _Storage() {
    settings['library_shelves_sort'] = 'name';
  }

  @override
  String getSelectedLibraryCategory() => 'watching';

  @override
  List<MultimediaItem> getLibraryItems({String? category}) => const [];
}

final class _History extends WatchHistory {
  @override
  List<HistoryItem> build() => const [];

  @override
  Future<void> refreshFromServer() async {}
}

final class _AlternateCatalog extends Fake implements AnimeWitcherProvider {
  @override
  String get packageName => 'fixture.alternate';
}

final class _CatalogPicker extends ActiveProvider {
  @override
  AnimeWitcherProvider? build() => null;
  void pick(AnimeWitcherProvider? value) => state = value;
}

final class _Cursor extends Fake implements AnimeWitcherLibraryCursor {
  _Cursor(this.start);
  final int start;
}

final class _HeldPage {
  _HeldPage(this.counts, this.offset);

  final _StockRows counts;
  final int offset;
  final response = Completer<AnimeWitcherLibraryPage>();

  void complete({int limit = 30, int base = 0, String? fullPoster}) =>
      response.complete(
        AnimeWitcherLibraryPage(
          items: [
            for (var index = offset + limit - 1; index >= offset; index--)
              _Item(
                counts,
                base + index,
                fullPoster: index == offset ? fullPoster : null,
              ),
          ],
          total: 130,
          nextCursor: offset + limit < 130 ? _Cursor(offset + limit) : null,
        ),
      );
}

final class _NativeAccount extends AnimeWitcherAccountService {
  _NativeAccount(StorageService storage, this.counts)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  final _StockRows counts;
  final opened = <_HeldPage>[];
  String owner = 'fixture-only-account';

  @override
  bool get isSignedIn => true;

  @override
  String get accountUid => owner;

  @override
  Future<Map<LibraryCategory, int>> fetchLibraryCounts({
    bool manga = false,
  }) async => {LibraryCategory.watching: 130};

  @override
  Future<AnimeWitcherLibraryPage> fetchLibraryPage({
    required LibraryCategory category,
    bool manga = false,
    AnimeWitcherLibraryCursor? cursor,
  }) {
    expect(category, LibraryCategory.watching);
    expect(manga, isFalse);
    final held = _HeldPage(counts, (cursor as _Cursor?)?.start ?? 0);
    opened.add(held);
    return held.response.future;
  }
}

Future<void> _frames(WidgetTester tester, [int count = 8]) async {
  for (var frame = 0; frame < count; frame++) {
    await tester.pump(const Duration(milliseconds: 40));
  }
}

void main() {
  testWidgets(
    'phone Library retains only the current native name sort on paging metadata',
    (tester) async {
      final platform = debugDefaultTargetPlatformOverride;
      final fallback = artworkFallbackEnabled.value;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      artworkFallbackEnabled.value = false;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.reset();
        debugDefaultTargetPlatformOverride = platform;
        artworkFallbackEnabled.value = fallback;
      });

      final storage = _Storage();
      final work = _StockRows();
      final account = _NativeAccount(storage, work);
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          activeProviderProvider.overrideWith(_CatalogPicker.new),
          animeWitcherAccountServiceProvider.overrideWithValue(account),
          watchHistoryProvider.overrideWith(_History.new),
          deviceProfileProvider.overrideWith(
            (_) async => const DeviceProfile(),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: LibraryScreen(),
          ),
        ),
      );
      await _frames(tester);
      expect(account.opened.map((r) => r.offset), [0]);
      account.opened.single.complete();
      await tester.pumpAndSettle();
      final finder = find.byKey(const ValueKey('library-grid-anime-watching'));
      LibraryItemsGrid grid() => tester.widget<LibraryItemsGrid>(finder);
      LibrarySuccess state() =>
          container.read(libraryProvider) as LibrarySuccess;
      ScrollableState scrollable() => tester.state<ScrollableState>(
        find.descendant(of: finder, matching: find.byType(Scrollable)),
      );
      Iterable<String> urls(int count) => [
        for (var index = 0; index < count; index++) _key(index),
      ];
      expect(grid().items.map((i) => i.url), urls(30));
      expect(grid().totalCount, 130);
      expect(
        Directionality.of(tester.element(find.byType(LibraryScreen))),
        TextDirection.rtl,
      );

      Future<_HeldPage> loadFromRealScroll(int visible) async {
        final before = account.opened.length;
        final position = scrollable().position;
        expect(position.maxScrollExtent, greaterThan(800));
        position.jumpTo(position.maxScrollExtent - 690);
        await tester.pump();
        expect(account.opened, hasLength(before));
        await tester.drag(finder, const Offset(0, -320));
        await _frames(tester);
        expect(account.opened, hasLength(before + 1));
        expect(account.opened.last.offset, visible);
        expect(grid().loadingMore, isTrue);
        expect(grid().hasMore, isTrue);
        expect(scrollable().position, same(position));
        expect(position.pixels, greaterThan(0));
        return account.opened.last;
      }

      final heldWork = <int>[];
      for (final visible in [30, 60, 90]) {
        final renderedBefore = grid().items;
        final sourceBefore = state().items;
        final keyReadsBefore = work.nameKeyReads;
        final pending = await loadFromRealScroll(visible);
        expect(state().items, same(sourceBefore));
        expect(grid().items, same(renderedBefore));
        expect(grid().items.map((i) => i.url), urls(visible));
        final newKeys = work.nameKeyReads - keyReadsBefore;
        expect(newKeys, 0);
        heldWork.add(newKeys);
        pending.complete();
        await tester.pumpAndSettle();
        expect(grid().loadingMore, isFalse);
        expect(state().items, isNot(same(sourceBefore)));
        expect(grid().items.map((i) => i.url), urls(visible + 30));
        expect(grid().totalCount, 130);
      }
      expect(account.opened.map((r) => r.offset), [0, 30, 60, 90]);
      debugPrint(
        'NATIVE_LIBRARY_PAGING_SORT_CANDIDATE held_keys=${heldWork.join(",")} '
        'total_redundant=0 keep_raw_snapshots=3 visible=120',
      );

      final oldRows = state().items;
      final oldSorted = grid().items;
      final beforeFailureKeyReads = work.nameKeyReads;
      final last = await loadFromRealScroll(120);
      expect(grid().items, same(oldSorted));
      expect(work.nameKeyReads, beforeFailureKeyReads);
      last.response.completeError(
        StateError('fixture native page unavailable'),
      );
      await tester.pumpAndSettle();
      expect(state().items, same(oldRows));
      expect(grid().items, same(oldSorted));
      expect(grid().items.map((i) => i.url), urls(120));
      expect(work.nameKeyReads, beforeFailureKeyReads);
      expect(grid().loadFailed, isTrue);
      // A lazy footer may be below the cache extent. Moving while failed
      // does not request another page until the visible Retry is tapped.
      scrollable().position.jumpTo(scrollable().position.maxScrollExtent);
      await tester.pumpAndSettle();
      final retry = find.widgetWithText(TextButton, 'إعادة المحاولة');
      await tester.ensureVisible(retry);
      await tester.pumpAndSettle();
      expect(retry.hitTestable(), findsOneWidget);
      await tester.tap(retry);
      await _frames(tester);
      expect(account.opened.map((r) => r.offset), [0, 30, 60, 90, 120, 120]);
      expect(grid().items, same(oldSorted));
      expect(work.nameKeyReads, beforeFailureKeyReads);
      account.opened.last.complete(limit: 10);
      await tester.pumpAndSettle();
      expect(grid().loadFailed, isFalse);
      expect(grid().hasMore, isFalse);
      expect(grid().loadingMore, isFalse);
      expect(grid().items.map((i) => i.url), urls(130));
      expect(tester.takeException(), isNull);
      debugPrint(
        'NATIVE_LIBRARY_PAGING_SORT_CONTROLS fresh_pages=4 cursor_retry=120 '
        'final_visible=130 exact_order=1',
      );
      final sortedName = grid().items;
      final source = state().items;
      final settledRequests = account.opened.length;
      await tester.tap(find.byKey(const ValueKey<String>('library-filter')));
      await tester.pumpAndSettle();
      final latest = find.widgetWithText(ChoiceChip, 'آخر إضافة');
      final name = find.widgetWithText(ChoiceChip, 'الاسم');
      await tester.tap(latest);
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(latest).selected, isTrue);
      expect(state().items, same(source));
      expect(grid().items, isNot(same(sortedName)));
      expect(grid().items.map((i) => i.url), source.map((i) => i.url));
      await tester.tap(name);
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(name).selected, isTrue);
      expect(grid().items.map((i) => i.url), urls(130));
      final watchingVisibility = find.byKey(
        const ValueKey<String>('library-filter-watching'),
      );
      final watchingTab = find.byKey(
        const ValueKey<String>('library-list-tab-watching'),
      );
      await tester.tap(watchingVisibility);
      await tester.pumpAndSettle();
      expect(tester.widget<FilterChip>(watchingVisibility).selected, isFalse);
      expect(watchingTab, findsNothing);
      await tester.tap(watchingVisibility);
      await tester.pumpAndSettle();
      expect(tester.widget<FilterChip>(watchingVisibility).selected, isTrue);
      expect(watchingTab, findsOneWidget);
      expect(grid().items.map((i) => i.url), urls(130));
      Navigator.of(tester.element(name)).pop();
      await tester.pumpAndSettle();
      expect(account.opened, hasLength(settledRequests));

      final picker =
          container.read(activeProviderProvider.notifier) as _CatalogPicker;
      final beforeProvider = grid().items;
      picker.pick(_AlternateCatalog());
      await tester.pumpAndSettle();
      expect(state().items, same(source));
      expect(grid().items, isNot(same(beforeProvider)));
      expect(grid().items.map((i) => i.url), urls(130));
      picker.pick(null);
      await tester.pumpAndSettle();

      // Reset the real scroll position before changing owner: otherwise the
      // previous owner's bottom offset clamps into the new 30-row grid and
      // admits a genuine append before the intended picture refresh.
      final previousPosition = scrollable().position;
      await tester.drag(finder, Offset(0, previousPosition.pixels + 800));
      await tester.pumpAndSettle();
      expect(scrollable().position.pixels, 0);
      expect(account.opened, hasLength(settledRequests));

      account.owner = 'fixture-second-account';
      container.read(accountDataRevisionProvider.notifier).bump();
      await _frames(tester);
      expect(container.read(libraryProvider), isA<LibraryEmpty>());
      if (finder.evaluate().isNotEmpty) expect(grid().items, isEmpty);
      final library = container.read(libraryProvider.notifier);
      final newOwner = library.refreshVisibleFromServer();
      await _frames(tester);
      expect(account.opened, hasLength(settledRequests + 1));
      expect(account.opened.last.offset, 0);
      account.opened.last.complete(base: 500);
      await newOwner;
      await tester.pumpAndSettle();
      expect(grid().items.map((i) => i.url), [
        for (var index = 500; index < 530; index++) _key(index),
      ]);
      expect(grid().items.first.fullPosterUrl, isNull);
      expect(scrollable().position.pixels, 0);
      expect(grid().loadingMore, isFalse);
      expect(account.opened, hasLength(settledRequests + 1));
      expect(account.opened.last.offset, 0);

      final beforePictureInput = state().items;
      final beforePictureOutput = grid().items;
      final updatePictures = library.refreshVisibleFromServer();
      await _frames(tester);
      expect(account.opened, hasLength(settledRequests + 2));
      expect(account.opened.last.offset, 0);
      account.opened.last.complete(base: 500, fullPoster: 'fixture-new-poster');
      await updatePictures;
      await tester.pumpAndSettle();
      expect(state().items, isNot(same(beforePictureInput)));
      expect(grid().items, isNot(same(beforePictureOutput)));
      expect(grid().items.first.fullPosterUrl, 'fixture-new-poster');
      expect(grid().items.map((i) => i.url), [
        for (var index = 500; index < 530; index++) _key(index),
      ]);
      expect(tester.takeException(), isNull);
      debugPrint(
        'NATIVE_LIBRARY_PAGING_SORT_GUARDS sort_ui=1 provider=1 owner=1 '
        'picture=1 visibility=1 visible_order=1',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
