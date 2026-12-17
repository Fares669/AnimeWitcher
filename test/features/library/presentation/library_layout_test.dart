import 'package:flutter/services.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:animewitcher/core/theme/app_theme.dart';

import '../../../support/test_fonts.dart';
import '../../../support/debug_shots.dart';

import 'dart:collection';

import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/utils/layout_constants.dart';
import 'package:animewitcher/features/library/presentation/widgets/library_side_list.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/library_screen.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/features/library/presentation/widgets/library_phone_shelves.dart';
import 'package:animewitcher/features/library/presentation/widgets/bookmarks_tab.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_side_menu.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

MultimediaItem _item(
  String title, {
  MultimediaContentType type = MultimediaContentType.anime,
  int? year,
}) => MultimediaItem(
  title: title,
  url: 'https://example.test/${type.name}/$title',
  posterUrl: '',
  contentType: type,
  year: year,
);

final class _LibraryStorage extends MemoryStorageService {
  _LibraryStorage(this.lists);

  final Map<String, List<MultimediaItem>> lists;
  final Map<String, String?> strings = <String, String?>{};
  String selectedCategory = 'watching';

  @override
  String? getString(String key) {
    if (key == 'library_shelves_sort') sortReads++;
    return strings[key];
  }

  int sortReads = 0;

  @override
  Future<void> setString(String key, String? value) async {
    strings[key] = value;
  }

  @override
  String getSelectedLibraryCategory() => selectedCategory;

  @override
  Future<void> setSelectedLibraryCategory(String category) async {
    selectedCategory = category;
  }

  int reads = 0;
  int dateLookups = 0;
  int countReads = 0;

  @override
  Map<String, ({int anime, int manga})> getLocalLibraryCounts() {
    countReads++;
    return super.getLocalLibraryCounts();
  }

  @override
  List<MultimediaItem> getLibraryItems({String? category}) => _read(category);

  List<MultimediaItem> _read(String? category) {
    reads++;
    return _items(category);
  }

  List<MultimediaItem> _items(String? category) => category == null
      ? [for (final list in lists.values) ...list]
      : lists[category] ?? const <MultimediaItem>[];

  @override
  int getLibraryItemUpdatedAt(String url) {
    dateLookups++;
    return 0;
  }

  @override
  bool isLibraryItemFavorite(String url) => false;

  @override
  String? getLibraryItemCategory(String url) => null;
}

final class _History extends WatchHistory {
  _History(this.items);

  final List<HistoryItem> items;
  int serverRefreshes = 0;

  @override
  List<HistoryItem> build() => items;

  @override
  Future<void> refreshFromServer() async {
    serverRefreshes++;
  }

  void replace(List<HistoryItem> rows) => state = List.unmodifiable(rows);

  void publishReadOnlySnapshot(List<HistoryItem> rows) => state = rows;
}

final class _CountedHistorySnapshot extends ListBase<HistoryItem> {
  _CountedHistorySnapshot(this._rows);
  final List<HistoryItem> _rows;
  int reads = 0;

  @override
  int get length => _rows.length;
  @override
  set length(int value) => throw UnsupportedError('read-only history fixture');
  @override
  HistoryItem operator [](int index) {
    reads++;
    return _rows[index];
  }

  @override
  void operator []=(int index, HistoryItem item) =>
      throw UnsupportedError('read-only history fixture');
}

class _CountedSnapshot extends ListBase<MultimediaItem> {
  _CountedSnapshot(this.rows);

  final List<MultimediaItem> rows;
  int reads = 0;

  @override
  int get length => rows.length;

  @override
  set length(int value) => throw UnsupportedError('read-only snapshot');

  @override
  MultimediaItem operator [](int index) {
    reads++;
    return rows[index];
  }

  @override
  void operator []=(int index, MultimediaItem value) =>
      throw UnsupportedError('read-only snapshot');
}

class _ProjectionLibrary extends Library {
  _ProjectionLibrary(this.snapshot);
  final _CountedSnapshot snapshot;

  @override
  LibraryState build() => LibrarySuccess(
    snapshot,
    LibraryCategory.watching,
    LibraryMediaKind.anime,
  );

  @override
  List<MultimediaItem> itemsForCategory(
    LibraryMediaKind kind,
    LibraryCategory category,
  ) => category == LibraryCategory.watching ? snapshot.rows : const [];
}

class _EntryCountingLibrary extends Library {
  int entryReads = 0;
  int countReads = 0;
  final List<(LibraryMediaKind?, LibraryCategory?)> entryScope = [];

  @override
  Map<LibraryMediaKind, Map<LibraryCategory, int?>> categoryCounts({
    required bool witanimeAnime,
  }) {
    countReads++;
    return super.categoryCounts(witanimeAnime: witanimeAnime);
  }

  @override
  Future<void> refreshVisibleFromServer({
    LibraryCategory? category,
    LibraryMediaKind? mediaKind,
  }) async {
    entryReads++;
    entryScope.add((mediaKind, category));
  }
}

class _ShelfCountProbe extends _EntryCountingLibrary {
  int? pinnedCount;
  @override
  Map<LibraryCategory, int?> categoryCountsFor(
    LibraryMediaKind kind,
    Iterable<LibraryCategory> categories,
  ) => {
    for (final category in categories)
      category: category == LibraryCategory.planToWatch ? pinnedCount : 1,
  };
}

class _TitleReadCounter extends MultimediaItem {
  _TitleReadCounter()
    : super(
        title: 'Galaxy catalogue sample distant',
        url: 'https://example.test/galaxy-distant',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
      );

  int reads = 0;

  @override
  String get title {
    reads++;
    return super.title;
  }
}

Future<_LibraryStorage> _pump(
  WidgetTester tester, {
  required Size size,
  String kind = 'manga',
  List<HistoryItem> history = const <HistoryItem>[],
  Map<String, String> strings = const <String, String>{},
  bool? showPageMenuButtons,
  bool visualAudit = false,
  int extraAnime = 0,
  Map<String, List<MultimediaItem>> extraLists = const {},
  Library Function()? libraryOverride,
  Future<DeviceProfile> Function(Ref)? loadDeviceProfile,
  ValueNotifier<bool>? routeVisibility,
}) async {
  final storage =
      _LibraryStorage({
          'watching': [
            _item('Frieren'),
            _item('Berserk', type: MultimediaContentType.manga, year: 1989),
            _item('Vagabond', type: MultimediaContentType.manga, year: 1998),
            for (var i = 0; i < extraAnime; i++) _item('Extra anime $i'),
          ],
          'pinned': [_item('Dandadan', type: MultimediaContentType.manga)],
        })
        ..strings['library_media_kind'] = kind
        ..strings.addAll(strings);
  for (final entry in extraLists.entries) {
    storage.lists.putIfAbsent(entry.key, () => []).addAll(entry.value);
  }
  final account = AnimeWitcherAccountService(
    storage: storage,
    secureStorage: SecureTokenStorage(storage),
  );
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final theme = visualAudit ? AppTheme.createDarkTheme(null) : null;
  // Flutter tester forces Ahem on partially specified Material chip labels.
  // Supply the bundled Arabic typeface for optional screenshots on both arms.
  final captureTheme = theme != null && debugShotDirectory() != null
      ? theme.copyWith(
          chipTheme: theme.chipTheme.copyWith(
            labelStyle: theme.chipTheme.labelStyle?.copyWith(
              fontFamily: AppTheme.appFontFamily,
            ),
            secondaryLabelStyle: theme.chipTheme.secondaryLabelStyle?.copyWith(
              fontFamily: AppTheme.appFontFamily,
            ),
          ),
        )
      : theme;
  final app = MaterialApp(
    theme: captureTheme,
    debugShowCheckedModeBanner: !visualAudit,
    locale: const Locale('ar'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: routeVisibility != null
        ? ValueListenableBuilder<bool>(
            valueListenable: routeVisibility,
            builder: (_, visible, child) =>
                TickerMode(enabled: visible, child: child!),
            child: const LibraryScreen(),
          )
        : showPageMenuButtons == null
        ? const LibraryScreen()
        : AppSideMenuScope(
            open: () {},
            showPageButtons: showPageMenuButtons,
            child: const LibraryScreen(),
          ),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        animeWitcherAccountServiceProvider.overrideWithValue(account),
        watchHistoryProvider.overrideWith(() => _History(history)),
        if (libraryOverride != null)
          libraryProvider.overrideWith(libraryOverride),
        if (loadDeviceProfile != null)
          deviceProfileProvider.overrideWith(loadDeviceProfile),
      ],
      child: visualAudit
          ? RepaintBoundary(
              key: const ValueKey('library-visual-root'),
              child: app,
            )
          : app,
    ),
  );
  await tester.pump();
  await tester.pump();
  return storage;
}

class _LibraryFixtureDevice extends Notifier<DeviceProfile> {
  @override
  DeviceProfile build() => const DeviceProfile();
  void publish(DeviceProfile profile) => state = profile;
}

final _libraryFixtureDevice =
    NotifierProvider<_LibraryFixtureDevice, DeviceProfile>(
      _LibraryFixtureDevice.new,
    );

Future<void> captureLibrary(String name, WidgetTester tester) async {
  final dir = debugShotDirectory();
  if (dir == null) return;
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('library-visual-root')),
    );
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('${dir.path}/$name.png').writeAsBytesSync(
        bytes!.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  });
}

void main() {
  setUpAll(() async {
    if (debugShotDirectory() != null) {
      final faces = [
        for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold'])
          'assets/fonts/readex_pro/ReadexPro-$weight.ttf',
      ];
      await TestFonts.loadFamily(AppTheme.appFontFamily, faces);
      await TestFonts.loadFamily('MaterialIcons', [
        TestFonts.materialFont('MaterialIcons-Regular.otf'),
      ]);
    }
  });
  Future<void> searchFor(WidgetTester tester, String query) async {
    await tester.enterText(find.byKey(const ValueKey('library-search')), query);
    await tester.pump(const Duration(milliseconds: 510));
    await tester.pump();
  }

  testWidgets(
    'UI629 keyboard clear returns focus to the library search field',
    (t) async {
      await _pump(t, size: const Size(320, 720));
      final field = find.byKey(const ValueKey('library-search'));
      await searchFor(t, 'berserk');
      expect(find.text('Berserk').hitTestable(), findsWidgets);
      final clear = find.byTooltip('مسح').hitTestable();
      bool inside(Finder parent) {
        final target = t.element(parent);
        var contained = false;
        FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
          if (e == target) contained = true;
          return !contained;
        });
        return contained;
      }

      for (var i = 0; i < 12 && !inside(clear); i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
      }
      expect(inside(clear), isTrue, reason: 'reach the clear control by Tab');
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(t.widget<TextField>(field).controller!.text, isEmpty);
      expect(
        inside(field),
        isTrue,
        reason: 'the removed button leaves focus at the editor',
      );
      await t.testTextInput.receiveAction(TextInputAction.search);
      await t.pump();
      expect(find.byKey(const ValueKey('library-search-empty')), findsNothing);
    },
  );

  testWidgets('UI630 clearing a no-match screen dismisses the iOS keyboard', (
    t,
  ) async {
    await _pump(t, size: const Size(320, 700));
    final field = find.byKey(const ValueKey('library-search'));
    await searchFor(t, 'لا يوجد هذا العنوان');
    expect(t.testTextInput.isVisible, isTrue);
    final empty = find.byKey(const ValueKey('library-search-empty'));
    expect(empty.hitTestable(), findsOneWidget);
    await t.tap(find.text('مسح البحث').hitTestable());
    await t.pumpAndSettle();
    expect(t.widget<TextField>(field).controller!.text, isEmpty);
    expect(t.testTextInput.isVisible, isFalse);
    expect(find.text('Berserk').hitTestable(), findsWidgets);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets('UI631 selecting a shelf still dismisses the search keyboard', (
    t,
  ) async {
    await _pump(t, size: const Size(390, 820));
    await searchFor(t, 'berserk');
    expect(t.testTextInput.isVisible, isTrue);
    final pinned = find.byKey(const ValueKey('library-list-tab-pinned'));
    await t.ensureVisible(pinned);
    await t.pumpAndSettle();
    await t.tap(pinned.hitTestable());
    await t.pumpAndSettle();
    expect(t.testTextInput.isVisible, isFalse);
    expect(find.text('Dandadan').hitTestable(), findsWidgets);
    expect(
      find.byKey(const ValueKey('library-grid-manga-search')),
      findsNothing,
    );
  });

  testWidgets('UI658 a pending Library search does not hydrate a hidden page', (
    t,
  ) async {
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    final distant = _TitleReadCounter();
    await _pump(
      t,
      size: const Size(390, 844),
      kind: 'anime',
      routeVisibility: visible,
      extraLists: {
        'favorite': [distant],
      },
    );
    final input = find.byKey(const ValueKey('library-search'));
    await t.enterText(input, 'galaxy catalogue');
    await t.pump();
    visible.value = false;
    await t.pump();
    distant.reads = 0;
    await t.pump(const Duration(milliseconds: 600));
    await t.pump();
    expect(
      distant.reads,
      0,
      reason: 'normalized titles should not be read while hidden',
    );
    visible.value = true;
    await t.pumpAndSettle();
    expect(find.text(distant.title).hitTestable(), findsWidgets);
  });

  testWidgets('UI659 native Search submits before the debounce expires', (
    t,
  ) async {
    await _pump(t, size: const Size(390, 820));
    final field = find.byKey(const ValueKey('library-search'));
    await t.enterText(field, 'berserk');
    await t.pump(const Duration(milliseconds: 45));
    final search = find.byKey(const ValueKey('library-grid-manga-search'));
    expect(search, findsNothing);
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pump();
    expect(search.hitTestable(), findsOneWidget);
    expect(find.text('Berserk').hitTestable(), findsWidgets);
    expect(t.testTextInput.isVisible, isFalse);
  });

  testWidgets(
    'UI660 changing sort while typing applies the final preference to the first result',
    (t) async {
      final older = _item('Orbit before', year: 1991);
      final newer = _item('Orbit after', year: 2020);
      await _pump(
        t,
        size: const Size(390, 844),
        kind: 'anime',
        extraLists: {
          'favorite': [older, newer],
        },
      );
      final field = find.byKey(const ValueKey('library-search'));
      await t.enterText(field, 'orbit');
      await t.pump();
      await t.tap(find.byKey(const ValueKey('library-filter')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 220));
      await t.tap(find.widgetWithText(ChoiceChip, 'السنة').hitTestable());
      await t.pumpAndSettle();
      await t.tapAt(const Offset(194, 16));
      await t.pumpAndSettle();
      final grid = find.byKey(const ValueKey('library-grid-anime-search'));
      expect(t.widget<LibraryItemsGrid>(grid).items, [newer, older]);
      expect(t.widget<TextField>(field).controller!.text, 'orbit');
    },
  );

  testWidgets(
    'UI674 a desktop shelf explicitly hidden while active remains reachable until leaving it',
    (t) async {
      await _pump(t, size: const Size(1400, 900), kind: 'manga');
      final current = find.byKey(const ValueKey('library-side-manga-watching'));
      final alternative = find.byKey(
        const ValueKey('library-side-manga-pinned'),
      );
      expect(t.widget<LibrarySideRow>(current).selected, isTrue);
      await t.tap(
        find.byKey(const ValueKey('library-side-filter')).hitTestable(),
      );
      await t.pumpAndSettle();
      await t.tap(
        find.byKey(const ValueKey('library-filter-watching')).hitTestable(),
      );
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(current.hitTestable(), findsOneWidget);
      await t.ensureVisible(alternative);
      await t.tap(alternative.hitTestable());
      await t.pumpAndSettle();
      expect(current, findsNothing);
      expect(find.text('Dandadan').hitTestable(), findsWidgets);
    },
  );

  testWidgets(
    'UI675 a chosen phone shelf remains the active desktop shelf after resize',
    (t) async {
      await _pump(t, size: const Size(390, 844));
      final pinned = find.byKey(const ValueKey('library-list-tab-pinned'));
      await t.ensureVisible(pinned);
      await t.pumpAndSettle();
      await t.tap(pinned.hitTestable());
      await t.pumpAndSettle();
      expect(find.text('Dandadan').hitTestable(), findsWidgets);
      t.view.physicalSize = const Size(1400, 900);
      await t.pumpAndSettle();
      final row = find.byKey(const ValueKey('library-side-manga-pinned'));
      expect(t.widget<LibrarySideRow>(row).selected, isTrue);
      expect(find.text('Dandadan').hitTestable(), findsWidgets);
    },
  );

  testWidgets(
    'UI676 hide-empty keeps an unknown shelf and removes it once a zero is confirmed',
    (t) async {
      final lib = _ShelfCountProbe();
      await _pump(
        t,
        size: const Size(390, 844),
        libraryOverride: () => lib,
        strings: const {'library_shelves_hide_empty': 'true'},
      );
      final shelf = find.byKey(const ValueKey('library-list-tab-pinned'));
      await t.ensureVisible(shelf);
      await t.pumpAndSettle();
      expect(shelf.hitTestable(), findsOneWidget);
      expect(
        find.descendant(of: shelf, matching: find.textContaining(' 0')),
        findsNothing,
      );
      lib.pinnedCount = 0;
      lib.refresh();
      await t.pumpAndSettle();
      expect(shelf, findsNothing);
      expect(find.text('Berserk').hitTestable(), findsWidgets);
    },
  );

  testWidgets(
    'UI677 a desktop filter keyboard dismissal restores its exact opener',
    (t) async {
      final storage = await _pump(t, size: const Size(1400, 900));
      final button = find.byKey(const ValueKey('library-side-filter'));
      final target = t.element(button);
      bool insideButton() {
        var contained = false;
        FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
          if (e == target) contained = true;
          return !contained;
        });
        return contained;
      }

      for (var i = 0; i < 20 && !insideButton(); i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
      }
      expect(insideButton(), isTrue);
      final before = FocusManager.instance.primaryFocus;
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('library-filter-sheet')),
        findsOneWidget,
      );
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('library-filter-sheet')), findsNothing);
      expect(FocusManager.instance.primaryFocus, same(before));
      expect(storage.strings['library_shelves_hidden'], isNull);
    },
  );

  testWidgets(
    'UI678 changing desktop filter display preferences does not reread catalogue counts',
    (t) async {
      final storage = await _pump(t, size: const Size(1400, 900));
      await t.tap(
        find.byKey(const ValueKey('library-side-filter')).hitTestable(),
      );
      await t.pumpAndSettle();
      final previous = storage.countReads;
      await t.tap(
        find.byKey(const ValueKey('library-filter-hide-empty')).hitTestable(),
      );
      await t.pumpAndSettle();
      expect(storage.strings['library_shelves_hide_empty'], 'true');
      expect(storage.countReads, previous);
      await t.tap(find.widgetWithText(ChoiceChip, 'السنة').hitTestable());
      await t.pumpAndSettle();
      expect(storage.strings['library_shelves_sort'], 'year');
      expect(storage.countReads, previous);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.text('Vagabond').hitTestable(), findsWidgets);
    },
  );

  testWidgets(
    'UI699 Library switches between two separately retained shelf scroll positions',
    (t) async {
      await _pump(
        t,
        size: const Size(390, 844),
        kind: 'anime',
        extraAnime: 75,
        extraLists: {
          'pinned': [
            for (var index = 0; index < 70; index++)
              _item('Pinned fixture $index'),
          ],
        },
      );
      final watching = find.byKey(const ValueKey('library-list-tab-watching'));
      final pinned = find.byKey(const ValueKey('library-list-tab-pinned'));
      Finder grid(String shelf) =>
          find.byKey(ValueKey('library-grid-anime-$shelf'));
      ScrollPosition position(String shelf) => t
          .state<ScrollableState>(
            find.descendant(of: grid(shelf), matching: find.byType(Scrollable)),
          )
          .position;
      await t.drag(grid('watching').hitTestable(), const Offset(0, -420));
      await t.pumpAndSettle();
      final first = position('watching').pixels;
      expect(first, greaterThan(250));
      await t.ensureVisible(pinned);
      await t.tap(pinned.hitTestable());
      await t.pumpAndSettle();
      expect(position('pinned').pixels, 0);
      await t.drag(grid('pinned').hitTestable(), const Offset(0, -650));
      await t.pumpAndSettle();
      final second = position('pinned').pixels;
      expect(second, greaterThan(first));
      await t.ensureVisible(watching);
      await t.tap(watching.hitTestable());
      await t.pumpAndSettle();
      expect(position('watching').pixels, closeTo(first, 1));
      await t.ensureVisible(pinned);
      await t.tap(pinned.hitTestable());
      await t.pumpAndSettle();
      expect(position('pinned').pixels, closeTo(second, 1));
    },
  );

  testWidgets('UI595 first activation loads a prebuilt hidden Library once', (
    t,
  ) async {
    final visible = ValueNotifier(false);
    addTearDown(visible.dispose);
    final library = _EntryCountingLibrary();
    await _pump(
      t,
      size: const Size(390, 844),
      kind: 'anime',
      libraryOverride: () => library,
      routeVisibility: visible,
    );
    final container = ProviderScope.containerOf(
      t.element(find.byType(LibraryScreen)),
    );
    final recent = container.read(watchHistoryProvider.notifier) as _History;
    expect(library.entryReads, 0);
    expect(recent.serverRefreshes, 0);
    visible.value = true;
    await t.pumpAndSettle();
    expect(library.entryScope, [
      (LibraryMediaKind.anime, LibraryCategory.watching),
    ]);
    expect(recent.serverRefreshes, 1);
    visible.value = false;
    await t.pumpAndSettle();
    visible.value = true;
    await t.pumpAndSettle();
    expect(library.entryReads, 1);
  });

  testWidgets('a warm wide Library does not recount on visibility alone', (
    t,
  ) async {
    final visible = ValueNotifier(false);
    addTearDown(visible.dispose);
    final library = _EntryCountingLibrary();
    await _pump(
      t,
      size: const Size(1280, 860),
      kind: 'anime',
      libraryOverride: () => library,
      routeVisibility: visible,
    );
    expect(library.entryReads, 0);
    visible.value = true;
    await t.pumpAndSettle();
    expect(library.entryReads, 1);
    final reads = library.countReads;
    expect(reads, greaterThan(0));
    visible.value = false;
    await t.pumpAndSettle();
    visible.value = true;
    await t.pumpAndSettle();
    expect(library.entryReads, 1);
    expect(library.countReads, reads);
  });

  testWidgets(
    'UI596 wide-to-phone transition does not refetch the already open shelf',
    (t) async {
      final library = _EntryCountingLibrary();
      await _pump(
        t,
        size: const Size(1200, 900),
        libraryOverride: () => library,
      );
      await t.pumpAndSettle();
      expect(library.entryReads, 1);
      t.view.physicalSize = const Size(390, 844);
      await t.pumpAndSettle();
      expect(find.byType(LibraryPhoneShelves), findsOneWidget);
      expect(library.entryReads, 1);
    },
  );

  testWidgets(
    'UI597 narrowing Library closes the obsolete desktop dialog only',
    (t) async {
      await _pump(t, size: const Size(1200, 900));
      await t.tap(
        find.byKey(const ValueKey('library-side-filter')).hitTestable(),
      );
      await t.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      t.view.physicalSize = const Size(390, 844);
      await t.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      final handsetFilter = find
          .byKey(const ValueKey('library-filter'))
          .hitTestable();
      expect(handsetFilter, findsOneWidget);
      await t.tap(handsetFilter);
      await t.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('library-filter-sheet')),
        findsOneWidget,
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'UI598 a different query starts at the top of a large Library result',
    (t) async {
      await _pump(
        t,
        size: const Size(390, 720),
        kind: 'anime',
        extraLists: {
          'favorite': [
            for (var i = 0; i < 24; i++) _item('Atlas result $i'),
            for (var i = 0; i < 24; i++) _item('Nebula result $i'),
          ],
        },
      );
      final results = find.byKey(const ValueKey('library-grid-anime-search'));
      final scroll = find.descendant(
        of: results,
        matching: find.byType(Scrollable),
      );
      await searchFor(t, 'Atlas');
      final first = t.state<ScrollableState>(scroll).position;
      expect(first.maxScrollExtent, greaterThan(800));
      first.jumpTo(650);
      await t.pump();
      // Case variants normalize to the same words and keep the current view.
      await searchFor(t, 'ATLAS');
      expect(t.state<ScrollableState>(scroll).position.pixels, 650);
      await searchFor(t, 'Nebula');
      expect(t.state<ScrollableState>(scroll).position.pixels, 0);
      expect(find.text('Nebula result 0').hitTestable(), findsWidgets);
    },
  );

  testWidgets(
    'UI599 tapping a shelf intentionally leaves search and shows its contents',
    (t) async {
      final shows = _item('The Pilgrim');
      await _pump(
        t,
        size: const Size(390, 844),
        kind: 'anime',
        extraLists: {
          'pinned': [shows],
        },
      );
      await searchFor(t, 'Frieren');
      expect(
        find.byKey(const ValueKey('library-grid-anime-search')),
        findsOneWidget,
      );
      final pinned = find.byKey(const ValueKey('library-list-tab-pinned'));
      await t.ensureVisible(pinned);
      await t.tap(pinned.hitTestable());
      await t.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('library-grid-anime-search')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('library-grid-anime-pinned')),
        findsOneWidget,
      );
      expect(find.text(shows.title).hitTestable(), findsWidgets);
      expect(
        t.widget<EditableText>(find.byType(EditableText)).controller.text,
        isEmpty,
      );
    },
  );

  testWidgets(
    'UI600 partial library search does not claim to cover unloaded titles',
    (t) async {
      await _pump(t, size: const Size(390, 844), kind: 'anime', extraAnime: 62);
      await searchFor(t, 'title not in the fixture');
      expect(find.text('لا توجد نتائج في العناصر المحمّلة'), findsOneWidget);
      expect(find.text('لا توجد نتائج'), findsNothing);
      final coverage = find.text(
        'افتح إحدى القوائم لتحميل المزيد من العناوين.',
      );
      expect(coverage, findsOneWidget);
      await searchFor(t, 'Frieren');
      expect(find.text('Frieren').hitTestable(), findsWidgets);
      expect(coverage, findsOneWidget);
    },
  );

  testWidgets('UI605 more results show both an action and the loaded count', (
    t,
  ) async {
    t.view.physicalSize = const Size(390, 400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    var requests = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LibraryItemsGrid(
            items: [for (var i = 0; i < 6; i++) _item('Known poster $i')],
            totalCount: 9,
            hasMore: true,
            onLoadMore: () async {
              requests++;
            },
          ),
        ),
      ),
    );
    final footer = find.byKey(const ValueKey('library-lazy-loading-0'));
    await t.scrollUntilVisible(footer, 150);
    final action = find.descendant(
      of: footer,
      matching: find.byType(TextButton),
    );
    await Scrollable.ensureVisible(t.element(action), alignment: .5);
    await t.pumpAndSettle();
    expect(action, findsOneWidget);
    expect(
      find.descendant(of: action, matching: find.text('تحميل المزيد')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: action, matching: find.text('6 / 9')),
      findsOneWidget,
    );
    final before = requests;
    await t.tap(action);
    await t.pump();
    expect(requests, before + 1);
  });

  testWidgets(
    'UI606 typed dashes and slashes do not require the exact title punctuation',
    (t) async {
      await _pump(
        t,
        size: const Size(390, 844),
        kind: 'anime',
        extraLists: {
          'favorite': [_item('One Punch Man')],
        },
      );
      await searchFor(t, 'one–punch / man');
      final actual = t.widget<LibraryItemsGrid>(
        find.byKey(const ValueKey('library-grid-anime-search')),
      );
      expect(actual.items.single.title, 'One Punch Man');
    },
  );

  testWidgets(
    'UI607 bidi display controls do not interrupt Arabic title lookup',
    (t) async {
      const displayed = 'المغ\u200fامرة الكبرى';
      await _pump(
        t,
        size: const Size(390, 844),
        kind: 'anime',
        extraLists: {
          'favorite': [_item(displayed)],
        },
      );
      await searchFor(t, 'المغامرة الكبرى');
      final actual = t.widget<LibraryItemsGrid>(
        find.byKey(const ValueKey('library-grid-anime-search')),
      );
      expect(actual.items.single.title, displayed);
    },
  );

  testWidgets(
    'UI608 refinements do not renormalize an already indexed offscreen title',
    (t) async {
      final distant = _TitleReadCounter();
      await _pump(
        t,
        size: const Size(390, 560),
        kind: 'anime',
        extraLists: {
          'favorite': [
            _item('Galaxy focused match'),
            for (var i = 0; i < 24; i++) _item('Galaxy filler $i'),
            distant,
          ],
        },
      );
      distant.reads = 0;
      await searchFor(t, 'galaxy');
      final finder = find.byKey(const ValueKey('library-grid-anime-search'));
      expect(t.widget<LibraryItemsGrid>(finder).items, contains(distant));
      expect(
        find.text('Galaxy catalogue sample distant').hitTestable(),
        findsNothing,
      );
      expect(distant.reads, greaterThan(0));
      distant.reads = 0;
      await searchFor(t, 'galaxy focused');
      expect(
        t.widget<LibraryItemsGrid>(finder).items.single.title,
        'Galaxy focused match',
      );
      expect(distant.reads, 0);
    },
  );

  testWidgets(
    'UI551 Arabic title search finds vocalized alif and yeh variants without changing the displayed name',
    (tester) async {
      const title = 'أُسْطُورَةُ الهُدَى';
      await _pump(
        tester,
        size: const Size(390, 844),
        kind: 'anime',
        extraLists: {
          'watching': [_item(title)],
        },
      );
      await searchFor(tester, 'اسطورة الهدي');
      expect(find.text(title).hitTestable(), findsWidgets);
      expect(find.text('Frieren'), findsNothing);
      expect(find.byKey(const ValueKey('library-search-empty')), findsNothing);
    },
  );

  testWidgets('UI552 Arabic keyboard numbers find a title with Latin digits', (
    tester,
  ) async {
    const title = 'الموسم 12';
    await _pump(
      tester,
      size: const Size(390, 844),
      kind: 'anime',
      extraLists: {
        'watching': [_item(title), _item('الموسم 11')],
      },
    );
    await searchFor(tester, 'الموسم ١٢');
    expect(find.text(title).hitTestable(), findsWidgets);
    expect(find.text('الموسم 11'), findsNothing);
  });

  testWidgets(
    'UI553 pasted Persian keyboard numbers match Android title data but preserve title glyphs',
    (tester) async {
      const title = 'موسم ۱۲';
      await _pump(
        tester,
        size: const Size(390, 844),
        kind: 'anime',
        extraLists: {
          'watching': [_item(title), _item('موسم ۱۲۳')],
        },
      );
      await searchFor(tester, 'موسم 12');
      expect(find.text(title).hitTestable(), findsWidgets);
      expect(find.byKey(const ValueKey('library-search-empty')), findsNothing);
    },
  );

  testWidgets(
    'UI554 typing decoration only does not replace the current shelf with a global result grid',
    (tester) async {
      await _pump(
        tester,
        size: const Size(390, 844),
        kind: 'anime',
        extraLists: {
          'pinned': [_item('Only in favorites')],
        },
      );
      await searchFor(tester, '  ـــَ ْ ');
      expect(
        find.byKey(const ValueKey('library-grid-anime-search')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('library-grid-anime-watching')),
        findsOneWidget,
      );
      expect(find.text('Frieren').hitTestable(), findsWidgets);
      expect(find.text('Only in favorites'), findsNothing);
    },
  );

  testWidgets(
    'UI555 clearing from the result body returns to the selected shelf without a settings detour',
    (tester) async {
      await _pump(tester, size: const Size(360, 780), visualAudit: true);
      await searchFor(tester, 'no matching title');
      await captureLibrary('ui555-library-search-no-results', tester);
      final clear = find.text('مسح البحث').hitTestable();
      expect(clear, findsOneWidget);
      await tester.tap(clear);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('library-grid-manga-watching')),
        findsOneWidget,
      );
      expect(find.text('Berserk').hitTestable(), findsWidgets);
      expect(find.byKey(const ValueKey('library-filter-sheet')), findsNothing);
    },
  );

  testWidgets(
    'UI556 rapid activation of the filter does not stack a second sheet',
    (tester) async {
      await _pump(tester, size: const Size(390, 844));
      final filter = tester.widget<IconButton>(
        find.byKey(const ValueKey('library-filter')),
      );
      filter.onPressed!();
      filter.onPressed!();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('library-filter-sheet')),
        findsOneWidget,
      );
      final route = tester.element(
        find.byKey(const ValueKey('library-filter-sheet')),
      );
      Navigator.of(route).pop();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('library-filter-sheet')), findsNothing);
      expect(find.text('Vagabond').hitTestable(), findsWidgets);
    },
  );

  testWidgets(
    'UI557 no-match search message is discoverable with the accessible action and a live region',
    (tester) async {
      await _pump(tester, size: const Size(320, 680));
      final handle = tester.ensureSemantics();
      try {
        await searchFor(tester, 'nothing');
        final empty = find.byKey(const ValueKey('library-search-empty'));
        expect(tester.getSemantics(empty).flagsCollection.isLiveRegion, isTrue);
        expect(find.text('مسح البحث').hitTestable(), findsOneWidget);
      } finally {
        handle.dispose();
      }
    },
  );

  testWidgets(
    'UI558 search input containing actual zero is not mistaken for an empty query',
    (tester) async {
      await _pump(
        tester,
        size: const Size(390, 844),
        kind: 'anime',
        extraLists: {
          'watching': [_item('الحلقة 0'), _item('الحلقة 1')],
        },
      );
      await searchFor(tester, '٠');
      expect(
        find.byKey(const ValueKey('library-grid-anime-search')),
        findsOneWidget,
      );
      expect(find.text('الحلقة 0').hitTestable(), findsWidgets);
      expect(find.text('الحلقة 1'), findsNothing);
    },
  );

  testWidgets('UI568 tablet shelf menu clears asymmetric safe edges', (
    tester,
  ) async {
    tester.view.padding = const FakeViewPadding(top: 28, left: 47, right: 33);
    addTearDown(tester.view.resetPadding);
    await _pump(
      tester,
      size: const Size(1024, 768),
      kind: 'manga',
      showPageMenuButtons: true,
    );
    final menu = find
        .byKey(const ValueKey('app-side-menu-button'))
        .hitTestable();
    final list = find.byKey(const ValueKey('library-side-list'));
    final title = find.byKey(const ValueKey('library-pane-title'));
    expect(menu, findsOneWidget);
    expect(tester.getTopLeft(menu).dx, greaterThanOrEqualTo(47));
    expect(tester.getTopLeft(menu).dy, greaterThanOrEqualTo(28));
    expect(tester.getTopLeft(list).dy, greaterThanOrEqualTo(28));
    expect(tester.getTopRight(title).dx, lessThanOrEqualTo(1024 - 33));
    expect(find.text('Berserk').hitTestable(), findsWidgets);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
    'UI569 a second desktop filter activation cannot leave another dialog behind',
    (tester) async {
      await _pump(tester, size: const Size(1400, 900));
      final filter = tester.widget<IconButton>(
        find.byKey(const ValueKey('library-side-filter')),
      );
      filter.onPressed!();
      filter.onPressed!();
      await tester.pumpAndSettle();
      final panel = find
          .byKey(const ValueKey('library-filter-sheet'))
          .hitTestable();
      expect(panel, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('Berserk').hitTestable(), findsWidgets);
    },
  );

  testWidgets(
    'UI571 desktop library keeps a sort that was changed in its narrow layout',
    (tester) async {
      await _pump(tester, size: const Size(390, 844));
      await tester.tap(find.byKey(const ValueKey('library-filter')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('السنة'));
      await tester.pumpAndSettle();
      Navigator.of(
        tester.element(find.byKey(const ValueKey('library-filter-sheet'))),
      ).pop();
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(1200, 900);
      await tester.pumpAndSettle();
      final grid = tester.widget<LibraryItemsGrid>(
        find.byType(LibraryItemsGrid),
      );
      expect(
        grid.items.map((item) => item.title),
        orderedEquals(['Vagabond', 'Berserk']),
      );
    },
  );

  testWidgets(
    'UI572 tablet library applies hide-empty without reopening after resize',
    (tester) async {
      await _pump(tester, size: const Size(390, 844));
      await tester.tap(find.byKey(const ValueKey('library-filter')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('library-filter-hide-empty')));
      await tester.pumpAndSettle();
      Navigator.of(
        tester.element(find.byKey(const ValueKey('library-filter-sheet'))),
      ).pop();
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(1200, 900);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('library-side-manga-completed')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('library-side-manga-watching')).hitTestable(),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'UI573 resizing with the old mobile filter open restores usable wide shelf controls',
    (tester) async {
      await _pump(tester, size: const Size(390, 844));
      await tester.tap(find.byKey(const ValueKey('library-filter')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('library-filter-sheet')),
        findsOneWidget,
      );
      tester.view.physicalSize = const Size(1200, 900);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('library-filter-sheet')), findsNothing);
      final filter = find
          .byKey(const ValueKey('library-side-filter'))
          .hitTestable();
      expect(filter, findsOneWidget);
      await tester.tap(filter);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'UI579 a hidden Recent shelf skips the handset history startup read',
    (tester) async {
      await _pump(
        tester,
        size: const Size(390, 844),
        kind: 'anime',
        strings: const {'library_shelves_hidden': 'recent'},
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(LibraryPhoneShelves)),
      );
      final history = container.read(watchHistoryProvider.notifier) as _History;
      expect(history.serverRefreshes, 0);
      expect(
        find.byKey(const ValueKey('library-list-tab-recent')),
        findsNothing,
      );
      expect(find.text('Frieren').hitTestable(), findsWidgets);
    },
  );

  testWidgets(
    'UI580 opting back into Recent starts one deferred refresh and subsequent filter choices do not restart it',
    (tester) async {
      await _pump(
        tester,
        size: const Size(390, 844),
        kind: 'anime',
        strings: const {'library_shelves_hidden': 'recent'},
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(LibraryPhoneShelves)),
      );
      final history = container.read(watchHistoryProvider.notifier) as _History;
      final initial = history.serverRefreshes;
      await tester.tap(find.byKey(const ValueKey('library-filter')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('library-filter-recent')));
      await tester.pumpAndSettle();
      expect(history.serverRefreshes - initial, 1);
      await tester.tap(find.text('السنة'));
      await tester.pumpAndSettle();
      expect(history.serverRefreshes - initial, 1);
      expect(
        find.byKey(
          const ValueKey('library-list-tab-recent'),
          skipOffstage: false,
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'UI581 desktop Library does not scan progress snapshots for a hidden Recent shelf',
    (tester) async {
      await _pump(
        tester,
        size: const Size(1400, 900),
        kind: 'anime',
        strings: const {'library_shelves_hidden': 'recent'},
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(LibraryScreen)),
      );
      final recent = container.read(watchHistoryProvider.notifier) as _History;
      final updated = _CountedHistorySnapshot([
        for (var i = 0; i < 32; i++)
          HistoryItem(
            item: _item('History $i'),
            timestamp: i,
            position: 100,
            duration: 200,
          ),
      ]);
      recent.publishReadOnlySnapshot(updated);
      await tester.pump();
      expect(updated.reads, 0);
      expect(find.byKey(const ValueKey('library-side-recent')), findsNothing);
      expect(
        find.byKey(const ValueKey('library-side-anime-watching')).hitTestable(),
        findsOneWidget,
      );
    },
  );

  // Drive the real phone Library controls; storage and account are local fixtures.
  testWidgets('UI035 a pending search cannot bleed into a different section', (
    tester,
  ) async {
    await _pump(tester, size: const Size(390, 844), kind: 'anime');
    await tester.enterText(
      find.byKey(const ValueKey('library-search')),
      'not-a-manga',
    );
    await tester.tap(find.byKey(const ValueKey('library-filter')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 280));
    await tester.tap(find.byKey(const ValueKey('library-section-manga')));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(194, 16));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 550));
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('library-search')))
          .controller!
          .text,
      '',
    );
    expect(find.text('Berserk'), findsWidgets);
    expect(find.byKey(const ValueKey('library-search-empty')), findsNothing);
  });
  testWidgets('UI036 a typed query can be cleared before its debounce fires', (
    tester,
  ) async {
    await _pump(tester, size: const Size(390, 844));
    await tester.enterText(
      find.byKey(const ValueKey('library-search')),
      'wrong',
    );
    await tester.pump();
    await tester.tap(find.byTooltip('مسح'));
    await tester.pump(const Duration(milliseconds: 550));
    expect(find.text('Berserk'), findsWidgets);
    expect(find.byKey(const ValueKey('library-search-empty')), findsNothing);
    expect(find.byTooltip('مسح'), findsNothing);
  });
  testWidgets(
    'UI150 desktop library media groups have independent semantic headings',
    (t) async {
      await _pump(t, size: const Size(1400, 900), kind: 'anime');
      final side = find.byKey(const ValueKey('library-side-list'));
      for (final label in ['أنمي', 'مانجا', 'الشخصيات']) {
        final title = find.descendant(of: side, matching: find.text(label));
        await t.ensureVisible(title);
        await t.pumpAndSettle();
        expect(
          t.getSemantics(title).flagsCollection.isHeader,
          isTrue,
          reason: label,
        );
      }
    },
  );
  testWidgets(
    'UI151 Tab and Enter open a different library shelf without a pointer',
    (t) async {
      await _pump(t, size: const Size(1400, 900), kind: 'anime');
      expect(find.text('Frieren'), findsWidgets);
      const desired = ValueKey('library-side-manga-pinned');
      bool focused() =>
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<LibrarySideRow>()
              ?.key ==
          desired;
      for (var i = 0; i < 60 && !focused(); i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
      }
      expect(
        focused(),
        isTrue,
        reason: 'The Manga favorites shelf must be reachable by keyboard.',
      );
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(find.text('Dandadan'), findsWidgets);
      expect(find.text('Frieren'), findsNothing);
    },
  );
  testWidgets(
    'UI037 favorite characters never display an ineffective shelves search',
    (tester) async {
      await _pump(tester, size: const Size(390, 844));
      await tester.tap(find.byKey(const ValueKey('library-filter')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('library-section-characters')),
      );
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(194, 12));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('library-characters')), findsOneWidget);
      expect(find.byKey(const ValueKey('library-search')), findsNothing);
      expect(
        find.byKey(const ValueKey('library-list-tab-characters')),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'UI038 hidden shelves explain their absence and can be restored in place',
    (tester) async {
      final hidden = [
        'recent',
        ...LibraryCategory.values.map((c) => c.storageKey),
      ].join(',');
      await _pump(
        tester,
        size: const Size(390, 844),
        visualAudit: true,
        strings: {'library_shelves_hidden': hidden},
      );
      await tester.pumpAndSettle();
      await captureLibrary('library-hidden-shelves', tester);
      await tester.tap(find.widgetWithText(OutlinedButton, 'تعديل التصفية'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('library-filter-watching')));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(194, 12));
      await tester.pumpAndSettle();
      expect(find.text('Berserk'), findsWidgets);
    },
  );
  testWidgets(
    'UI039 characters do not offer a hide-empty control that affects other shelves',
    (tester) async {
      await _pump(tester, size: const Size(390, 844));
      await tester.tap(find.byKey(const ValueKey('library-filter')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('library-section-characters')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('library-filter-hide-empty')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('library-section-manga')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('library-filter-hide-empty')),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'UI040 readers can navigate the section, lists and sort headings',
    (tester) async {
      await _pump(tester, size: const Size(390, 844));
      await tester.tap(find.byKey(const ValueKey('library-filter')));
      await tester.pumpAndSettle();
      for (final label in ['القسم', 'القوائم الظاهرة', 'الترتيب']) {
        expect(
          tester.getSemantics(find.text(label)).flagsCollection.isHeader,
          isTrue,
          reason: label,
        );
      }
    },
  );
  testWidgets(
    'UI041 list visibility is conveyed by a checkmark as well as color',
    (tester) async {
      await _pump(tester, size: const Size(390, 844), visualAudit: true);
      await tester.tap(find.byKey(const ValueKey('library-filter')));
      await tester.pumpAndSettle();
      await captureLibrary('library-filter', tester);
      final chip = find.byKey(const ValueKey('library-filter-watching'));
      expect(tester.widget<FilterChip>(chip).showCheckmark, isTrue);
      expect(tester.widget<FilterChip>(chip).selected, isTrue);
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(tester.widget<FilterChip>(chip).selected, isFalse);
    },
  );
  testWidgets(
    'UI042 a short Library viewport keeps the signed-out action reachable',
    (tester) async {
      await _pump(tester, size: const Size(390, 844), kind: 'anime');
      await tester.tap(find.byKey(const ValueKey('library-list-tab-favorite')));
      await tester.pumpAndSettle();
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.view.physicalSize = const Size(390, 310);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final login = find.widgetWithText(FilledButton, 'تسجيل الدخول');
      await tester.ensureVisible(login);
      await tester.pumpAndSettle();
      expect(login.hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'UI574 handset and wide library share one persistent preferences read',
    (tester) async {
      final storage = await _pump(
        tester,
        size: const Size(400, 860),
        strings: const {'library_shelves_sort': 'year'},
      );
      await tester.pumpAndSettle();
      expect(find.byType(LibraryPhoneShelves), findsOneWidget);
      final items = tester
          .widget<LibraryItemsGrid>(find.byType(LibraryItemsGrid))
          .items;
      expect(
        items.map((item) => item.title),
        orderedEquals(['Vagabond', 'Berserk']),
      );
      debugPrint('NAV0736 phone_prefs_sort_reads=${storage.sortReads}');
      expect(storage.sortReads, 1);
    },
  );

  testWidgets(
    'desktop Library ignores six device profiles with the same TV mode',
    (tester) async {
      await _pump(
        tester,
        size: const Size(1440, 900),
        loadDeviceProfile: (ref) async => ref.watch(_libraryFixtureDevice),
      );
      await tester.pumpAndSettle();
      final finder = find.byType(LibrarySideList);
      final grid = find.byType(LibraryItemsGrid);
      final firstItems = tester.widget<LibraryItemsGrid>(grid).items;
      final container = ProviderScope.containerOf(
        tester.element(find.byType(LibraryScreen)),
      );
      final source = container.read(_libraryFixtureDevice.notifier);
      var replacements = 0;
      for (var index = 0; index < 6; index++) {
        final previous = tester.widget<LibrarySideList>(finder);
        final next = DeviceProfile(
          isTablet: index.isEven,
          isDesktopOS: index.isOdd,
        );
        source.publish(next);
        await tester.pumpAndSettle();
        expect(container.read(deviceProfileProvider).asData?.value, same(next));
        if (!identical(tester.widget<LibrarySideList>(finder), previous))
          replacements++;
      }
      debugPrint(
        'NAV0737 non_tv_profiles=6 sidebar_replacements=$replacements',
      );
      expect(
        tester.widget<LibraryItemsGrid>(grid).items,
        orderedEquals(firstItems),
      );
      final priorTvChange = tester.widget<LibrarySideList>(finder);
      const tv = DeviceProfile(isTv: true);
      source.publish(tv);
      await tester.pumpAndSettle();
      expect(container.read(deviceProfileProvider).asData?.value, same(tv));
      expect(
        tester.widget<LibrarySideList>(finder),
        isNot(same(priorTvChange)),
      );
      expect(tester.takeException(), isNull);
      expect(replacements, 0);
    },
  );

  testWidgets('phone shelf rebuilds do not scan the published item URLs', (
    tester,
  ) async {
    final snapshot = _CountedSnapshot([
      for (var i = 0; i < 30; i++) _item('Fixture $i'),
    ]);
    await _pump(
      tester,
      size: const Size(400, 860),
      kind: 'anime',
      libraryOverride: () => _ProjectionLibrary(snapshot),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(LibraryPhoneShelves)),
    );
    final history = container.read(watchHistoryProvider.notifier) as _History;
    history.replace([
      HistoryItem(
        item: _item('recent'),
        timestamp: 1,
        position: 0,
        duration: 0,
      ),
    ]);
    await tester.pump();
    expect(find.text('Fixture 0'), findsWidgets);
    expect(snapshot.reads, 0);
  });

  for (final kind in ['anime', 'manga']) {
    testWidgets('$kind shelf only rebuilds for watch history it needs', (
      tester,
    ) async {
      await _pump(tester, size: const Size(400, 860), kind: kind);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(LibraryPhoneShelves)),
      );
      final history = container.read(watchHistoryProvider.notifier) as _History;
      final previous = debugOnRebuildDirtyWidget;
      var rebuilds = 0;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        if (element.widget is LibraryPhoneShelves) rebuilds++;
        previous?.call(element, builtOnce);
      };
      try {
        history.replace([
          HistoryItem(
            item: _item('recent'),
            timestamp: 1,
            position: 0,
            duration: 0,
          ),
        ]);
        await tester.pump();
      } finally {
        debugOnRebuildDirtyWidget = previous;
      }
      expect(rebuilds, kind == 'anime' ? greaterThan(0) : 0);
    });
  }

  testWidgets('unchanged history badge count does not rebuild phone shelves', (
    tester,
  ) async {
    final movie = _item('recent');
    HistoryItem progress(int position) => HistoryItem(
      item: movie,
      timestamp: 1,
      position: position,
      duration: 100,
    );
    await _pump(
      tester,
      size: const Size(400, 860),
      kind: 'anime',
      history: [progress(1)],
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(LibraryPhoneShelves)),
    );
    final history = container.read(watchHistoryProvider.notifier) as _History;
    final previous = debugOnRebuildDirtyWidget;
    var rebuilds = 0;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      if (element.widget is LibraryPhoneShelves) rebuilds++;
      previous?.call(element, builtOnce);
    };
    try {
      for (var position = 2; position <= 6; position++) {
        history.replace([progress(position)]);
        await tester.pump();
      }
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    expect(rebuilds, 0);
  });

  testWidgets(
    'phone hidden Recent avoids history scans and resumes with fresh results',
    (tester) async {
      const stock = bool.fromEnvironment('LIBRARY_HIDDEN_HISTORY_STOCK');
      final recentTab = find.byKey(const ValueKey('library-list-tab-recent'));
      final searchGrid = find.byKey(
        const ValueKey('library-grid-anime-search'),
      );
      await _pump(
        tester,
        size: const Size(400, 860),
        kind: 'anime',
        strings: {'library_shelves_hidden': 'recent'},
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(LibraryPhoneShelves)),
      );
      final history = container.read(watchHistoryProvider.notifier) as _History;
      List<HistoryItem> entries(int count) => [
        for (var i = 0; i < count; i++)
          HistoryItem(
            item: _item(i == 0 ? 'Frieren from history' : 'Played $i'),
            timestamp: count - i,
            position: 0,
            duration: 0,
          ),
      ];

      Future<void> toggleRecent() async {
        await tester.tap(find.byKey(const ValueKey('library-filter')));
        await tester.pumpAndSettle();
        final showRecent = find.byKey(const ValueKey('library-filter-recent'));
        await tester.tap(showRecent);
        await tester.pumpAndSettle();
        Navigator.of(tester.element(showRecent)).pop();
        await tester.pumpAndSettle();
      }

      expect(recentTab, findsNothing);
      final idle = _CountedHistorySnapshot(entries(1200));
      history.publishReadOnlySnapshot(idle);
      await tester.pump();
      expect(idle.reads, stock ? greaterThanOrEqualTo(1200) : 0);
      expect(find.text('Frieren'), findsWidgets);

      await tester.enterText(
        find.byKey(const ValueKey('library-search')),
        'Frieren',
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(searchGrid, findsOneWidget);
      expect(find.text('Frieren from history'), findsNothing);
      final gridBefore = tester.widget<LibraryItemsGrid>(searchGrid);
      final live = _CountedHistorySnapshot(entries(1500));
      history.publishReadOnlySnapshot(live);
      await tester.pump();
      debugPrint(
        'LIBRARY_HIDDEN_HISTORY idle_1200=${idle.reads} search_1500=${live.reads}',
      );
      expect(live.reads, stock ? greaterThanOrEqualTo(1500) : 0);
      if (!stock)
        expect(tester.widget<LibraryItemsGrid>(searchGrid), same(gridBefore));
      expect(find.text('Frieren'), findsWidgets);
      expect(find.text('Frieren from history'), findsNothing);
      expect(recentTab, findsNothing);

      final beforeNoOp = tester.widget<LibraryItemsGrid>(searchGrid);
      history.publishReadOnlySnapshot(live);
      await tester.pump();
      expect(tester.widget<LibraryItemsGrid>(searchGrid), same(beforeNoOp));

      await toggleRecent();
      expect(recentTab, findsOneWidget);
      expect(find.text('آخر المشاهدات 1500'), findsOneWidget);
      expect(
        tester
            .widget<LibraryItemsGrid>(searchGrid)
            .items
            .map((item) => item.title),
        ['Frieren', 'Frieren from history'],
      );
      final short = _CountedHistorySnapshot(entries(2));
      history.publishReadOnlySnapshot(short);
      await tester.pump();
      expect(short.reads, greaterThanOrEqualTo(2));
      expect(find.text('آخر المشاهدات 2'), findsOneWidget);
      expect(find.text('Frieren from history'), findsWidgets);

      await toggleRecent();
      expect(recentTab, findsNothing);
      expect(find.text('Frieren'), findsWidgets);
      expect(find.text('Frieren from history'), findsNothing);
      final disabledAgain = _CountedHistorySnapshot(entries(3));
      history.publishReadOnlySnapshot(disabledAgain);
      await tester.pump();
      debugPrint(
        'LIBRARY_HIDDEN_HISTORY disable_again_3=${disabledAgain.reads}',
      );
      expect(disabledAgain.reads, stock ? greaterThanOrEqualTo(3) : 0);
      expect(history.serverRefreshes, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('native library keeps its existing history refresh', (
    tester,
  ) async {
    await _pump(tester, size: const Size(400, 860), kind: 'anime');
    await tester.pump();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(LibraryPhoneShelves)),
    );
    final history = container.read(watchHistoryProvider.notifier) as _History;
    expect(history.serverRefreshes, 1);
  });

  testWidgets('known three-item shelf never requests a redundant extra page', (
    tester,
  ) async {
    var requests = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LibraryItemsGrid(
            items: [_item('one'), _item('two'), _item('three')],
            totalCount: 3,
            hasMore: true, // Simulates a stale cursor/placeholder flag.
            onLoadMore: () async => requests++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(requests, 0);
    expect(find.text('3 / 3'), findsNothing);
    expect(find.byKey(const ValueKey('library-lazy-loading-0')), findsNothing);
  });

  testWidgets('page of 30 can fetch more when server total is 31', (
    tester,
  ) async {
    var requests = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LibraryItemsGrid(
            items: [for (var i = 0; i < 30; i++) _item('Anime $i')],
            totalCount: 31,
            hasMore: true,
            onLoadMore: () async => requests++,
          ),
        ),
      ),
    );
    await tester.scrollUntilVisible(
      find.text('30 / 31'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    expect(requests, greaterThan(0));
  });

  testWidgets(
    'underfilled library requests next page without scroll and only once',
    (tester) async {
      var requests = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibraryItemsGrid(
              items: const [],
              hasMore: true,
              onLoadMore: () async {
                requests++;
              },
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(requests, 1);
    },
  );
  testWidgets('library paging displays poster skeletons instead of a spinner', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: LibraryItemsGrid(items: [], hasMore: true, loadingMore: true),
        ),
      ),
    );
    expect(find.byType(AnimePosterShimmer), findsWidgets);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('failed library page exposes manual retry instead of a spinner', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: LibraryItemsGrid(items: [], hasMore: true, loadFailed: true),
        ),
      ),
    );
    expect(find.text('إعادة المحاولة'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
  testWidgets('phone guest library loads 30 cards then next batch on scroll', (
    tester,
  ) async {
    await _pump(
      tester,
      size: const Size(400, 860),
      kind: 'anime',
      extraAnime: 45,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(LibraryPhoneShelves)),
    );
    final provider = container.read(libraryProvider.notifier);
    expect(
      provider.itemsForCategory(
        LibraryMediaKind.anime,
        LibraryCategory.watching,
      ),
      hasLength(30),
    );
    await tester.drag(
      find.byKey(const ValueKey('library-grid-anime-watching')),
      const Offset(0, -4000),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      provider.itemsForCategory(
        LibraryMediaKind.anime,
        LibraryCategory.watching,
      ),
      hasLength(46),
    );
    final scrollable = tester.state<ScrollableState>(
      find.descendant(
        of: find.byKey(const ValueKey('library-grid-anime-watching')),
        matching: find.byType(Scrollable),
      ),
    );
    final offsetAfterScroll = scrollable.position.pixels;
    expect(offsetAfterScroll, greaterThan(0));
    provider.refresh();
    await tester.pump();
    expect(scrollable.position.pixels, offsetAfterScroll);
  });
  testWidgets('PC: menu appears top left and hides with the top bar', (
    tester,
  ) async {
    await _pump(tester, size: const Size(1400, 900), showPageMenuButtons: true);
    final button = find.byKey(const ValueKey('app-side-menu-button'));
    expect(button, findsOneWidget);
    final rect = tester.getRect(button);
    expect(rect.left, 12);
    expect(rect.top, 8);

    await _pump(
      tester,
      size: const Size(1400, 900),
      showPageMenuButtons: false,
    );
    expect(button, findsNothing);
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('phone: the selected library list is always a grid', (
    tester,
  ) async {
    await _pump(tester, size: const Size(400, 860));

    expect(find.byKey(const ValueKey('library-search')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('library-grid-manga-watching')),
      findsOneWidget,
    );
    expect(find.text('Berserk'), findsWidgets);
    expect(find.text('Vagabond'), findsWidgets);
    expect(find.text('Dandadan'), findsNothing);
    expect(
      find.byKey(const ValueKey('library-shelf-manga-watching')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets(
    'phone: anime category bar shows recent plus six lists with counts',
    (tester) async {
      await _pump(
        tester,
        size: const Size(400, 860),
        kind: 'anime',
        history: [
          HistoryItem(
            item: _item('One Piece'),
            position: 10,
            duration: 20,
            timestamp: 1,
          ),
        ],
      );

      expect(
        find.byKey(const ValueKey('library-list-tab-recent')),
        findsOneWidget,
      );
      expect(find.text('آخر المشاهدات 1'), findsOneWidget);
      expect(find.text('المفضلة 0'), findsOneWidget);
      expect(find.text('أشاهده حاليًا 1'), findsOneWidget);
      expect(find.text('أكملها لاحقًا 0'), findsOneWidget);
      expect(find.text('أرغب بمشاهدته 0'), findsOneWidget);
      expect(find.text('تمت مشاهدته 0'), findsOneWidget);
      expect(find.text('لا أرغب بمشاهدته 0'), findsOneWidget);
    },
  );

  testWidgets('phone: library filter sits on the physical right of search', (
    tester,
  ) async {
    await _pump(tester, size: const Size(400, 860));

    final search = tester.getRect(find.byKey(const ValueKey('library-search')));
    final filter = tester.getRect(find.byKey(const ValueKey('library-filter')));

    expect(
      filter.center.dx,
      greaterThan(search.right),
      reason: 'the library filter belongs to the physical right of search',
    );
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('phone: search stays a plain grid without list badges', (
    tester,
  ) async {
    await _pump(tester, size: const Size(400, 860));

    await tester.enterText(find.byKey(const ValueKey('library-search')), 'vag');
    await tester.pump(const Duration(milliseconds: 600));

    expect(
      find.byKey(const ValueKey('library-grid-manga-search')),
      findsOneWidget,
    );
    expect(find.text('Vagabond'), findsWidgets);
    expect(find.text('Berserk'), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('library-grid-manga-search')),
        matching: find.text('أقرأها حاليًا'),
      ),
      findsNothing,
    );
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets(
    'phone: filter picks anime manga or characters and hides empty tabs',
    (tester) async {
      final storage = await _pump(tester, size: const Size(400, 860));

      await tester.tap(find.byKey(const ValueKey('library-filter')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('library-section-anime')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('library-section-manga')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('library-section-characters')),
        findsOneWidget,
      );
      expect(find.text('العرض'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('library-filter-hide-empty')));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(200, 40));
      await tester.pumpAndSettle();

      expect(find.text('المفضلة 0'), findsNothing);
      expect(find.text('أقرأها حاليًا 2'), findsOneWidget);
      expect(find.text('أرغب بقراءتها 1'), findsOneWidget);
      expect(storage.strings['library_shelves_hide_empty'], 'true');
      await tester.pump(const Duration(milliseconds: 100));
    },
  );

  testWidgets('phone: characters section contains only favorite characters', (
    tester,
  ) async {
    await _pump(tester, size: const Size(400, 860), kind: 'anime');

    await tester.tap(find.byKey(const ValueKey('library-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('library-section-characters')));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(200, 40));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('library-list-tab-characters')),
      findsOneWidget,
    );
    expect(find.text('الشخصيات المفضلة'), findsOneWidget);
    expect(find.byKey(const ValueKey('library-characters')), findsOneWidget);
    expect(find.textContaining('أشاهده حاليًا'), findsNothing);
    expect(find.textContaining('أقرأها حاليًا'), findsNothing);
  });

  testWidgets('phone: the always-grid view sorts by year', (tester) async {
    await _pump(
      tester,
      size: const Size(400, 860),
      strings: {'library_shelves_sort': 'year'},
    );

    final vagabond = tester.getTopRight(find.text('Vagabond').first);
    final berserk = tester.getTopRight(find.text('Berserk').first);
    expect(vagabond.dx, greaterThan(berserk.dx));
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets(
    'Wide Library keeps the shelf heading above the first row after resize and selection',
    (tester) async {
      await _pump(
        tester,
        size: const Size(1920, 1080),
        kind: 'anime',
        extraAnime: 16,
      );

      void checkHeading(MultimediaItem first) {
        final title = tester.getRect(
          find.byKey(const ValueKey('library-pane-title')),
        );
        final poster = tester.getRect(find.byKey(ValueKey(first.url)));
        expect(title.top, greaterThan(0));
        expect(
          title.bottom,
          lessThanOrEqualTo(LayoutConstants.dashboardHeaderHeight),
        );
        expect(
          poster.top,
          LayoutConstants.dashboardHeaderHeight + LayoutConstants.spacingMd,
        );
      }

      checkHeading(_item('Frieren'));
      tester.view.physicalSize = const Size(1366, 768);
      await tester.pumpAndSettle();
      checkHeading(_item('Frieren'));
      tester.view.physicalSize = const Size(1024, 768);
      await tester.pumpAndSettle();
      checkHeading(_item('Frieren'));

      final manga = find.byKey(const ValueKey('library-side-manga-watching'));
      await tester.ensureVisible(manga);
      await tester.pumpAndSettle();
      await tester.tap(manga);
      await tester.pumpAndSettle();
      checkHeading(_item('Berserk', type: MultimediaContentType.manga));
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.macOS,
      TargetPlatform.linux,
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  testWidgets(
    'Wide Library heading grows for 200% text and can scroll at 300%',
    (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      const size = Size(800, 360);
      await _pump(tester, size: size, kind: 'anime', showPageMenuButtons: true);
      final title = find.byKey(const ValueKey('library-pane-title'));
      final viewport = find
          .ancestor(of: title, matching: find.byType(Scrollable))
          .first;
      final position = tester.state<ScrollableState>(viewport).position;
      final first = find.byKey(ValueKey(_item('Frieren').url));
      final largerHeaderEnd = tester.getTopLeft(first).dy;
      expect(
        largerHeaderEnd,
        greaterThan(
          LayoutConstants.dashboardHeaderHeight + LayoutConstants.spacingMd,
        ),
      );
      expect(
        largerHeaderEnd,
        lessThanOrEqualTo(size.height * .45 + LayoutConstants.spacingMd),
      );

      tester.platformDispatcher.textScaleFactorTestValue = 3;
      await tester.pumpAndSettle();
      expect(position.maxScrollExtent, greaterThan(0));
      expect(
        tester.getTopLeft(first).dy,
        lessThanOrEqualTo(size.height * .45 + LayoutConstants.spacingMd),
      );
      await tester.drag(viewport, const Offset(0, -180));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(0));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('PC: every list in the side column, both halves', (tester) async {
    await _pump(
      tester,
      size: const Size(1400, 900),
      kind: 'anime',
      history: [
        HistoryItem(
          item: _item('One Piece'),
          position: 10,
          duration: 20,
          timestamp: 1,
        ),
      ],
    );

    expect(find.byKey(const ValueKey('library-side-list')), findsOneWidget);
    expect(find.text('أشاهده حاليًا'), findsOneWidget);
    expect(find.text('أقرأها حاليًا'), findsOneWidget);
    expect(find.text('آخر المشاهدات'), findsOneWidget);
    expect(find.text('Frieren'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('library-side-manga-pinned')));
    await tester.pump();
    await tester.pump();
    expect(find.text('Dandadan'), findsWidgets);
    expect(find.text('Frieren'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('library-side-recent')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('library-recent')), findsOneWidget);
    expect(find.text('One Piece'), findsWidgets);
    // The poster fallback batches its artwork lookups on a short timer.
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('PC: the filter hides empty lists from the side column', (
    tester,
  ) async {
    final storage = await _pump(
      tester,
      size: const Size(1400, 900),
      kind: 'anime',
    );
    expect(
      find.byKey(const ValueKey('library-side-manga-favorite')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('library-side-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('library-filter-hide-empty')));
    await tester.pumpAndSettle();

    expect(storage.strings['library_shelves_hide_empty'], 'true');
    expect(
      find.byKey(const ValueKey('library-side-manga-favorite')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('library-side-manga-watching')),
      findsOneWidget,
    );
    // The list on screen keeps its row.
    expect(
      find.byKey(const ValueKey('library-side-anime-watching')),
      findsOneWidget,
    );
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('PC: the filter sort orders آخر المشاهدات too', (tester) async {
    await _pump(
      tester,
      size: const Size(1400, 900),
      kind: 'anime',
      strings: {'library_shelves_sort': 'year'},
      history: [
        HistoryItem(
          item: _item('Older', year: 1999),
          position: 0,
          duration: 0,
          timestamp: 2,
        ),
        HistoryItem(
          item: _item('Newer', year: 2026),
          position: 0,
          duration: 0,
          timestamp: 1,
        ),
      ],
    );
    await tester.tap(find.byKey(const ValueKey('library-side-recent')));
    await tester.pump();
    await tester.pump();

    final newer = tester.getTopRight(find.text('Newer').first);
    final older = tester.getTopRight(find.text('Older').first);
    // By year, not by when it was watched: 2026 first, on the right.
    expect(newer.dx, greaterThan(older.dx));
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('phone: selecting a list tab shows its full grid', (
    tester,
  ) async {
    final storage = _LibraryStorage({
      'pinned': [
        for (var i = 1; i <= 12; i++)
          _item('Manga $i', type: MultimediaContentType.manga),
      ],
    })..strings['library_media_kind'] = 'manga';
    final account = AnimeWitcherAccountService(
      storage: storage,
      secureStorage: SecureTokenStorage(storage),
    );
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          animeWitcherAccountServiceProvider.overrideWithValue(account),
          watchHistoryProvider.overrideWith(() => _History(const [])),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const LibraryScreen(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    final pinnedTab = find.byKey(const ValueKey('library-list-tab-pinned'));
    await tester.ensureVisible(pinnedTab);
    await tester.pumpAndSettle();
    await tester.tap(pinnedTab);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('library-grid-manga-pinned')),
      findsOneWidget,
    );
    final grid = tester.widget<GridView>(
      find.descendant(
        of: find.byKey(const ValueKey('library-grid-manga-pinned')),
        matching: find.byType(GridView),
      ),
    );
    expect(grid.childrenDelegate.estimatedChildCount, 12);
    expect(find.text('عرض الكل'), findsNothing);
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('phone: swiping the library pager changes lists', (tester) async {
    final storage = await _pump(tester, size: const Size(400, 860));

    expect(find.byType(TabBarView), findsOneWidget);
    expect(find.text('Berserk'), findsWidgets);

    await tester.drag(find.byType(TabBarView), const Offset(300, 0));
    await tester.pumpAndSettle();

    expect(find.text('Berserk'), findsNothing);
    expect(storage.selectedCategory, isNot('watching'));
  });

  testWidgets('PC: favourite characters have their own section after manga', (
    tester,
  ) async {
    await _pump(tester, size: const Size(1400, 900), kind: 'anime');

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('library-side-characters')),
      200,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('library-side-list')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(find.text('الشخصيات'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('الشخصيات')).dy,
      greaterThan(
        tester
            .getBottomLeft(
              find.byKey(const ValueKey('library-side-manga-noWatching')),
            )
            .dy,
      ),
    );
    expect(
      tester
          .getTopLeft(find.byKey(const ValueKey('library-side-characters')))
          .dy,
      greaterThan(tester.getBottomLeft(find.text('الشخصيات')).dy),
    );

    await tester.ensureVisible(
      find.byKey(const ValueKey('library-side-characters')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('library-side-characters')));
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const ValueKey('library-characters')), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('library-pane-title')))
          .data,
      'الشخصيات المفضلة',
    );
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('phone: manga bar has recent reading and the six reading lists', (
    tester,
  ) async {
    await _pump(
      tester,
      size: const Size(400, 860),
      kind: 'manga',
      history: [
        HistoryItem(
          item: _item('Kingdom', type: MultimediaContentType.manga),
          position: 0,
          duration: 0,
          timestamp: 20,
        ),
        HistoryItem(
          item: _item('One Piece', type: MultimediaContentType.anime),
          position: 0,
          duration: 0,
          timestamp: 30,
        ),
      ],
    );

    expect(
      find.byKey(const ValueKey('library-list-tab-recent')),
      findsOneWidget,
    );
    expect(find.text('آخر القراءة 1'), findsOneWidget);
    expect(find.text('المفضلة 0'), findsOneWidget);
    expect(find.text('أقرأها حاليًا 2'), findsOneWidget);
    expect(find.text('أكملها لاحقًا 0'), findsOneWidget);
    expect(find.text('أرغب بقراءتها 1'), findsOneWidget);
    expect(find.text('تمت قراءتها 0'), findsOneWidget);
    expect(find.text('لا أرغب بقراءتها 0'), findsOneWidget);

    await tester.drag(find.byType(TabBar), const Offset(-260, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('library-list-tab-recent')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('library-manga-recent')), findsOneWidget);
    expect(find.text('Kingdom'), findsWidgets);
    expect(find.text('One Piece'), findsNothing);
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('PC: manga sidebar has آخر القراءة separate from anime آخر المشاهدات', (
    tester,
  ) async {
    await _pump(
      tester,
      size: const Size(1400, 900),
      kind: 'manga',
      history: [
        HistoryItem(
          item: _item('Kingdom', type: MultimediaContentType.manga),
          position: 0,
          duration: 0,
          timestamp: 20,
        ),
        HistoryItem(
          item: _item('One Piece', type: MultimediaContentType.anime),
          position: 0,
          duration: 0,
          timestamp: 30,
        ),
      ],
    );

    expect(find.byKey(const ValueKey('library-side-recent')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('library-side-manga-recent')),
      findsOneWidget,
    );
    expect(find.text('آخر القراءة'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('library-side-manga-recent')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('library-manga-recent')), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('library-pane-title')))
          .data,
      'آخر القراءة',
    );
    expect(find.text('Kingdom'), findsWidgets);
    expect(find.text('One Piece'), findsNothing);
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('phone: search reads deferred local shelves only once', (
    tester,
  ) async {
    final storage = await _pump(tester, size: const Size(400, 860));
    final before = storage.reads;

    await tester.enterText(find.byKey(const ValueKey('library-search')), 'ber');
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Berserk'), findsWidgets);
    final firstSearchReads = storage.reads;
    expect(
      firstSearchReads,
      lessThanOrEqualTo(before + LibraryCategory.values.length),
    );
    await tester.enterText(find.byKey(const ValueKey('library-search')), '');
    await tester.pump(const Duration(milliseconds: 600));

    // Lazy shelf setup may read each local category exactly once the first
    // time search spans them. Editing or clearing the query does not reload.
    expect(storage.reads, firstSearchReads);
    await tester.enterText(find.byKey(const ValueKey('library-search')), 'vag');
    await tester.pump(const Duration(milliseconds: 600));
    expect(storage.reads, firstSearchReads);
    expect(storage.dateLookups, 0);
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('phone: exact Arabic search during refinements and widening', (
    tester,
  ) async {
    final alpha = _item('أفق Alpha');
    final alphaFilm = _item(
      'أفق ALPHA Film',
      type: MultimediaContentType.movie,
    );
    final beta = _item('أفق Beta');
    final horizon = _item('أفق History');
    final history = <HistoryItem>[
      for (var i = 0; i < 320; i++)
        HistoryItem(
          item: _item('Recently watched $i'),
          timestamp: i + 1,
          position: 0,
          duration: 1,
        ),
      HistoryItem(item: alpha, timestamp: 1000, position: 0, duration: 1),
      HistoryItem(item: horizon, timestamp: 999, position: 0, duration: 1),
    ];
    await _pump(
      tester,
      size: const Size(390, 780),
      kind: 'anime',
      history: history,
      extraLists: {
        for (final category in LibraryCategory.values)
          category.storageKey: [
            if (category == LibraryCategory.favorite) alpha,
            if (category == LibraryCategory.watching) ...[beta, alpha],
            if (category == LibraryCategory.completed) alphaFilm,
            for (var i = 0; i < 24; i++)
              _item('Archived ${category.storageKey} $i'),
          ],
      },
    );
    final field = find.byKey(const ValueKey('library-search'));
    final grid = find.byKey(const ValueKey('library-grid-anime-search'));
    expect(Directionality.of(tester.element(field)), TextDirection.rtl);

    Future<void> search(String query, List<MultimediaItem> expected) async {
      await tester.enterText(field, query);
      await tester.pump(const Duration(milliseconds: 501));
      await tester.pump();
      if (expected.isEmpty) {
        expect(
          find.byKey(const ValueKey('library-search-empty')),
          findsOneWidget,
        );
      } else {
        expect(tester.widget<LibraryItemsGrid>(grid).items, expected);
        expect(
          find
              .descendant(
                of: grid,
                matching: find.byKey(ValueKey(expected.first.url)),
              )
              .hitTestable(),
          findsOneWidget,
        );
      }
      expect(
        tester
            .widget<EditableText>(
              find.descendant(of: field, matching: find.byType(EditableText)),
            )
            .focusNode
            .hasFocus,
        isTrue,
      );
    }

    await search('أف', [alpha, beta, alphaFilm, horizon]);
    await search(' أفق  AL ', [alpha, alphaFilm]);
    await search('أفق alp', [alpha, alphaFilm]);
    await search(' أفق\tALPHA ', [alpha, alphaFilm]);
    await search('   أفق  alpha ', [alpha, alphaFilm]);
    await search('أفق', [alpha, beta, alphaFilm, horizon]);
    await search('أفق BETA', [beta]);
    await search('غير موجود', []);
    await search('غير موجودة', []);

    await tester.tap(find.byTooltip('مسح'));
    await tester.pumpAndSettle();
    expect(find.byType(TabBarView), findsOneWidget);
    expect(find.byKey(const ValueKey('library-search-empty')), findsNothing);
  });

  testWidgets('phone: history search keeps exact ties in Latest and Year', (
    tester,
  ) async {
    final history = List<HistoryItem>.unmodifiable([
      for (var i = 0; i < 347; i++)
        HistoryItem(
          item: _item('ذاكرة $i', year: i.isEven ? 2000 + i % 12 : null),
          timestamp: (i * 193) % 67,
          position: 3,
          duration: 100,
        ),
    ]);
    final input = List<HistoryItem>.of(history);
    final chronology = List<HistoryItem>.of(history)
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    final latest = List<HistoryItem>.of(chronology)
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    final year = List<HistoryItem>.of(chronology)
      ..sort((a, b) => (b.item.year ?? 0).compareTo(a.item.year ?? 0));
    await _pump(
      tester,
      size: const Size(390, 825),
      kind: 'anime',
      history: history,
    );
    final field = find.byKey(const ValueKey('library-search'));
    expect(Directionality.of(tester.element(field)), TextDirection.rtl);
    await tester.enterText(field, 'ذاكرة');
    await tester.pump(const Duration(milliseconds: 501));
    await tester.pump();
    final grid = find.byKey(const ValueKey('library-grid-anime-search'));
    List<MultimediaItem> shown() => tester.widget<LibraryItemsGrid>(grid).items;
    expect(shown(), orderedEquals(latest.map((row) => row.item)));
    await tester.tap(find.byKey(const ValueKey('library-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'السنة'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(200, 40));
    await tester.pumpAndSettle();
    expect(shown(), orderedEquals(year.map((row) => row.item)));
    expect(history, orderedEquals(input));
  });

  testWidgets('phone: active search follows changed shelf sources and kind', (
    tester,
  ) async {
    final once = _item('أفق One', year: 1995);
    final duplicate = once.copyWith(title: 'أفق Duplicate');
    final second = _item('أفق Two', year: 2025);
    final manga = _item('أفق Manga', type: MultimediaContentType.manga);
    final historical = _item('أفق History');
    final storage = await _pump(
      tester,
      size: const Size(390, 780),
      kind: 'anime',
      extraLists: {
        'favorite': [once, second],
        'watching': [duplicate, manga],
      },
      history: [
        HistoryItem(item: historical, timestamp: 2, position: 0, duration: 1),
      ],
    );
    final field = find.byKey(const ValueKey('library-search'));
    final filter = find.byKey(const ValueKey('library-filter'));
    final container = ProviderScope.containerOf(
      tester.element(find.byType(LibraryPhoneShelves)),
    );
    final history = container.read(watchHistoryProvider.notifier) as _History;

    List<MultimediaItem> shown(String kind) => tester
        .widget<LibraryItemsGrid>(
          find.byKey(ValueKey('library-grid-$kind-search')),
        )
        .items;
    Future<void> search(String text) async {
      await tester.enterText(field, text);
      await tester.pump(const Duration(milliseconds: 501));
      await tester.pump();
    }

    Future<void> openFilters() async {
      await tester.tap(filter);
      await tester.pumpAndSettle();
    }

    Future<void> closeFilters() async {
      await tester.tapAt(const Offset(200, 40));
      await tester.pumpAndSettle();
    }

    await search('أفق');
    expect(shown('anime'), [once, second, historical]);

    final freshHistory = historical.copyWith(title: 'أفق Refreshed');
    history.replace([
      HistoryItem(item: freshHistory, timestamp: 3, position: 0, duration: 1),
    ]);
    await tester.pump();
    expect(shown('anime'), [once, second, freshHistory]);

    final freshSecond = second.copyWith(title: 'أفق Renamed');
    final favorites = storage.lists['favorite']!;
    favorites[favorites.indexOf(second)] = freshSecond;
    container.read(libraryProvider.notifier).refresh();
    await tester.pump();
    expect(shown('anime'), [once, freshSecond, freshHistory]);

    final priorCountReads = storage.countReads;
    expect(priorCountReads, greaterThan(0));
    await openFilters();
    await tester.tap(find.widgetWithText(ChoiceChip, 'السنة'));
    await tester.pumpAndSettle();
    await closeFilters();
    expect(shown('anime'), [freshSecond, once, freshHistory]);
    expect(storage.countReads, priorCountReads);
    expect(storage.strings['library_shelves_sort'], 'year');

    await openFilters();
    await tester.tap(find.byKey(const ValueKey('library-filter-favorite')));
    await tester.pumpAndSettle();
    await closeFilters();
    expect(shown('anime'), [duplicate, freshHistory]);

    await openFilters();
    await tester.tap(find.byKey(const ValueKey('library-filter-recent')));
    await tester.pumpAndSettle();
    await closeFilters();
    expect(shown('anime'), [duplicate]);

    await openFilters();
    await tester.tap(find.byKey(const ValueKey('library-section-manga')));
    await tester.pumpAndSettle();
    await closeFilters();
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(
      find.byKey(const ValueKey('library-grid-anime-search')),
      findsNothing,
    );
    await search('أفق');
    expect(shown('manga'), [manga]);
  });
}
