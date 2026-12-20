import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/characters/presentation/character_card.dart';
import 'package:animewitcher/shared/widgets/cards_wrapper.dart';
import 'package:animewitcher/features/search/data/recent_searches.dart';
import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/animated_sort_menu_button.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../../../support/memory_storage_service.dart';
import '../../../../support/test_fonts.dart';

const _title = 'الإبلاغ عن رحلة إلى المريخ';
const _capture = ValueKey<String>('discovery-search-route-frame');
final _row = MultimediaItem(
  title: _title,
  url: '/catalog/mars',
  posterUrl: '',
  provider: 'fixture',
);

final class _Catalog extends WitanimeProvider {
  _Catalog()
    : super((uri, {cancelToken}) async {
        throw StateError('Unexpected external catalog request');
      });

  final filters = <ProviderSearchFilters>[];
  final searchPageQueries = <String>[];
  final suggestions = <String>[];
  Completer<ProviderMediaPage>? pendingPage;
  Completer<ProviderMediaPage>? pendingSortedPage;
  bool paginate = false;
  bool emptySuggestions = false;
  List<MultimediaItem>? committedItems;
  List<MultimediaItem>? suggestionItems;
  Completer<List<MultimediaItem>>? pendingSuggestion;
  int initialCount = 30;
  bool emptyFirst = false;
  final offsets = <int>[];
  Completer<ProviderMediaPage>? append;

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    this.filters.add(filters);
    searchPageQueries.add(query);
    offsets.add(offset);
    if (pendingSortedPage case final hold? when filters.sort == 'name_desc') {
      pendingSortedPage = null;
      return hold.future;
    }
    if (paginate && offset > 0) return append!.future;
    if (emptyFirst && offset == 0) {
      return ProviderMediaPage(
        items: const [],
        nextOffset: paginate ? 30 : 0,
        hasMore: paginate,
      );
    }
    if (paginate) {
      return ProviderMediaPage(
        items: [
          for (var i = 0; i < initialCount; i++)
            MultimediaItem(
              title: 'عنوان القائمة $i',
              url: '/result/$i',
              posterUrl: '',
              provider: 'fixture',
            ),
        ],
        nextOffset: 30,
        hasMore: true,
      );
    }
    if (pendingPage case final hold? when query.isNotEmpty) {
      return hold.future;
    }
    return ProviderMediaPage(
      items: committedItems ?? [_row],
      nextOffset: 30,
      hasMore: false,
    );
  }

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async {
    suggestions.add(query);
    final held = pendingSuggestion;
    if (held != null) return held.future;
    return emptySuggestions ? const [] : (suggestionItems ?? [_row]);
  }
}

class _OtherCatalogs extends AnimeWitcherNativeProvider {
  _OtherCatalogs({
    this.failFirstManga = true,
    this.characterItems = const [],
    this.mangaItems,
  }) : super(Dio(), SettingsRepository(MemoryStorageService()));

  final bool failFirstManga;
  final List<Actor> characterItems;
  final List<MultimediaItem>? mangaItems;

  final requests = <String>[];

  @override
  Future<ProviderMediaPage> searchAnimationPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    requests.add('animation');
    return const ProviderMediaPage(items: [], nextOffset: 0, hasMore: false);
  }

  @override
  Future<ProviderMediaPage> searchMangaPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    requests.add('manga');
    if (failFirstManga &&
        requests.where((type) => type == 'manga').length == 1) {
      throw StateError('fixture manga failure');
    }
    return ProviderMediaPage(
      items:
          mangaItems ??
          [
            MultimediaItem(
              title: 'مانجا بعد إعادة المحاولة',
              url: '/manga/fixture',
              posterUrl: '',
              contentType: MultimediaContentType.manga,
            ),
          ],
      nextOffset: 1,
      hasMore: false,
    );
  }

  @override
  Future<ProviderCharacterPage> searchCharacterPage(
    String query, {
    int page = 0,
    CancelToken? cancelToken,
  }) async {
    requests.add('characters');
    return ProviderCharacterPage(
      items: characterItems,
      page: 0,
      hasMore: false,
    );
  }
}

final class _Extensions extends ExtensionManager {
  _Extensions(this.catalog, this.extraCatalog);
  final _Catalog catalog;
  final AnimeWitcherProvider? extraCatalog;
  @override
  List<AnimeWitcherProvider> build() => [catalog, ?extraCatalog];
}

final class _Route {
  final catalog = _Catalog();
  late final ProviderContainer container;

  Future<void> start(
    WidgetTester t, {
    Size size = const Size(390, 844),
    double scale = 1,
    double keyboard = 0,
    TargetPlatform platform = TargetPlatform.iOS,
    ProviderSearchFilters? filters,
    bool empty = false,
    List<String> recents = const [],
    bool all = false,
    bool backStack = false,
    SearchDomain? domain,
    AnimeWitcherProvider? extraCatalog,
  }) async {
    final fallback = artworkFallbackEnabled.value;
    artworkFallbackEnabled.value = false;
    debugDefaultTargetPlatformOverride = platform;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    t.view.viewInsets = FakeViewPadding(bottom: keyboard);
    addTearDown(() {
      t.view.reset();
      debugDefaultTargetPlatformOverride = null;
      artworkFallbackEnabled.value = fallback;
    });
    await t.runAsync(() async {
      await TestFonts.loadFamily('Readex Pro', [
        for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold'])
          'assets/fonts/readex_pro/ReadexPro-$weight.ttf',
      ]);
      await TestFonts.loadFamily('MaterialIcons', [
        TestFonts.materialFont('MaterialIcons-Regular.otf'),
      ]);
    });
    container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(empty ? null : catalog),
        extensionManagerProvider.overrideWith(
          () => _Extensions(catalog, extraCatalog),
        ),
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      ],
    );
    addTearDown(container.dispose);
    if (all || domain != null) {
      container
          .read(searchDomainProvider.notifier)
          .set(all ? SearchDomain.all : domain!);
    }
    final history = container.read(recentSearchesProvider.notifier);
    for (final query in recents.reversed) {
      history.record(query);
    }
    if (filters != null) {
      container.read(searchProviderFiltersProvider.notifier).set(filters);
    }
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createLightTheme(null),
          debugShowCheckedModeBanner: false,
          builder: (context, navigator) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: RepaintBoundary(key: _capture, child: navigator!),
          ),
          home: backStack
              ? Builder(
                  builder: (context) => Scaffold(
                    body: TextButton(
                      key: const ValueKey('open-search-lifecycle-fixture'),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const SearchScreen(),
                        ),
                      ),
                      child: const Text('صفحة البداية في الاختبار'),
                    ),
                  ),
                )
              : const SearchScreen(),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 450));
    if (backStack) {
      await t.tap(find.byKey(const ValueKey('open-search-lifecycle-fixture')));
      await t.pumpAndSettle();
    }
  }

  ScrollPosition resultsPosition(WidgetTester t) {
    final scroll = find
        .byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        )
        .first;
    return t.state<ScrollableState>(scroll).position;
  }

  Future<void> triggerAppend(WidgetTester t) async {
    resultsPosition(t).jumpTo(resultsPosition(t).maxScrollExtent - 30);
    await t.pump(const Duration(milliseconds: 150));
    expect(catalog.offsets, [0, 30]);
  }

  EditableText edit(WidgetTester t) =>
      t.widget<EditableText>(find.byType(EditableText).first);
  ProviderSearchFilters get current =>
      container.read(searchProviderFiltersProvider);
}

Future<void> _shot(WidgetTester t, String name) async {
  final dir = Platform.environment['ANIMEWITCHER_DISCOVERY_SHOTS'];
  if (dir == null || dir.isEmpty) return;
  await t.runAsync(() async {
    final boundary = t.renderObject<RenderRepaintBoundary>(
      find.byKey(_capture),
    );
    final image = await boundary.toImage();
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      final output = File('$dir/$name.png');
      await output.parent.create(recursive: true);
      await output.writeAsBytes(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  });
}

Future<void> _failSearchSort(WidgetTester t, _Route route) async {
  final held = route.catalog.pendingSortedPage = Completer<ProviderMediaPage>();
  await t.tap(find.byType(AnimatedSortMenuButton));
  await t.pumpAndSettle();
  final choice = find.text('الاسم من ي إلى أ');
  expect(choice.hitTestable(), findsOneWidget);
  await t.tap(choice);
  await t.pump();
  await t.pump(const Duration(milliseconds: 450));
  expect(route.catalog.filters.last.sort, 'name_desc');
  held.completeError(StateError('fixture page-zero sort failure'));
  await t.pumpAndSettle();
}

Future<void> _commitTestQuery(WidgetTester t, String query) async {
  await t.enterText(find.byType(TextField), query);
  await t.testTextInput.receiveAction(TextInputAction.search);
  await t.pumpAndSettle();
}

Future<void> _typeTestDraft(WidgetTester t, String draft) async {
  await t.enterText(find.byType(TextField), draft);
  await t.pump();
  await t.pump(const Duration(milliseconds: 450));
  await t.pump(const Duration(milliseconds: 180));
}

void main() {
  for (final domain in [SearchDomain.characters, SearchDomain.all]) {
    testWidgets('character result keyboard round trip in ${domain.name}', (
      t,
    ) async {
      final route = _Route()..catalog.committedItems = [];
      final catalog = _OtherCatalogs(
        failFirstManga: false,
        mangaItems: [],
        characterItems: [
          Actor(id: 'first', name: 'الشخصية الأولى'),
          Actor(id: 'second', name: 'الشخصية الثانية'),
        ],
      );
      await route.start(
        t,
        platform: TargetPlatform.linux,
        size: const Size(1200, 820),
        domain: domain,
        extraCatalog: catalog,
      );
      await _commitTestQuery(t, 'الشخصية');
      final results = route.container.read(searchPagedResultsProvider);
      expect(results.results, isEmpty);
      expect(results.characters, hasLength(2));
      final first = find.byKey(const ValueKey('search-character-first'));
      expect(first.hitTestable(), findsOneWidget);
      // Flutter's IME test action may finish editing as it submits the query;
      // start the keyboard interaction from the actual query field again.
      await t.tap(find.byType(TextField));
      await t.pump();
      expect(route.edit(t).focusNode.hasPrimaryFocus, isTrue);
      final requests = List.of(catalog.requests);

      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
      final focused = FocusManager.instance.primaryFocus?.context;
      final card = focused
          ?.findAncestorWidgetOfExactType<CharacterPosterCard>();
      debugPrint(
        'Character keyboard ${domain.name}: focused=${card?.key}, '
        'stillEditing=${route.edit(t).focusNode.hasPrimaryFocus}',
      );
      expect(card?.key, const ValueKey('search-character-first'));

      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pumpAndSettle();
      expect(route.edit(t).focusNode.hasPrimaryFocus, isTrue);
      expect(route.edit(t).controller.text, 'الشخصية');
      expect(catalog.requests, requests);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('character result keyboard leaves earlier media first in All', (
    t,
  ) async {
    final route = _Route();
    await route.start(
      t,
      platform: TargetPlatform.linux,
      size: const Size(1200, 820),
      domain: SearchDomain.all,
      extraCatalog: _OtherCatalogs(
        failFirstManga: false,
        mangaItems: [],
        characterItems: [Actor(id: 'first', name: 'الشخصية الأولى')],
      ),
    );
    await _commitTestQuery(t, 'نتيجة');
    final results = route.container.read(searchPagedResultsProvider);
    expect(results.results.single.results, [_row]);
    expect(results.characters, hasLength(1));
    await t.tap(find.byType(TextField));
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pumpAndSettle();
    final mediaFocus = find.descendant(
      of: find.byKey(ValueKey(_row.url)),
      matching: find.byType(Focus),
    );
    expect(
      t.widget<Focus>(mediaFocus.first).focusNode?.hasPrimaryFocus,
      isTrue,
    );
    expect(t.takeException(), isNull);
  });

  testWidgets(
    '295 dismissing a desktop draft backdrop restores the existing committed results',
    (t) async {
      final route = _Route();
      await route.start(
        t,
        platform: TargetPlatform.linux,
        size: const Size(1200, 820),
      );
      await _commitTestQuery(t, 'البحث الأصلي');
      final before = route.container.read(searchPagedResultsProvider).results;
      await _typeTestDraft(t, 'اقتراح جديد');
      final barrier = find.byKey(const ValueKey('search-results-barrier'));
      expect(barrier, findsOneWidget);
      await t.tapAt(t.getRect(barrier).bottomRight - const Offset(26, 22));
      await t.pumpAndSettle();
      debugPrint(
        'DISC295 committedAfterBarrier=${route.container.read(searchQueryProvider)} calls=${route.catalog.searchPageQueries}',
      );
      expect(route.edit(t).controller.text, 'البحث الأصلي');
      expect(route.container.read(searchQueryProvider), 'البحث الأصلي');
      expect(
        route.container.read(searchPagedResultsProvider).results,
        same(before),
      );
      expect(route.catalog.searchPageQueries, ['', 'البحث الأصلي']);
      expect(barrier, findsNothing);
    },
  );

  testWidgets(
    '296 Escape cancels a held draft without resetting the committed result generation',
    (t) async {
      final route = _Route();
      await route.start(
        t,
        platform: TargetPlatform.linux,
        size: const Size(1200, 820),
      );
      await _commitTestQuery(t, 'نتيجة ثابتة');
      final pending = route.catalog.pendingSuggestion =
          Completer<List<MultimediaItem>>();
      await _typeTestDraft(t, 'استعلام مؤقت');
      expect(route.catalog.suggestions.last, 'استعلام مؤقت');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      pending.complete([_row]);
      await t.pumpAndSettle();
      debugPrint(
        'DISC296 committedAfterEscape=${route.container.read(searchQueryProvider)}',
      );
      expect(route.edit(t).controller.text, 'نتيجة ثابتة');
      expect(route.container.read(searchQueryProvider), 'نتيجة ثابتة');
      expect(route.catalog.searchPageQueries, ['', 'نتيجة ثابتة']);
      expect(
        route.container.read(searchSuggestionControllerProvider).query,
        isEmpty,
      );
      expect(
        find.byKey(const ValueKey('search-results-barrier')),
        findsNothing,
      );
    },
  );

  testWidgets(
    '297 empty instant desktop search still offers a pointer action for full results',
    (t) async {
      final route = _Route();
      route.catalog.emptySuggestions = true;
      await route.start(
        t,
        platform: TargetPlatform.linux,
        size: const Size(1200, 820),
      );
      await _typeTestDraft(t, 'نتيجة من البحث الكامل');
      final more = find.byKey(const ValueKey('search-empty-preview-see-all'));
      debugPrint('DISC297 fullSearchFromEmpty=${more.evaluate().length}');
      await _shot(t, 'desktop-search-empty-draft');
      expect(more.hitTestable(), findsOneWidget);
      await t.tap(more);
      await t.pumpAndSettle();
      expect(route.catalog.searchPageQueries, ['', 'نتيجة من البحث الكامل']);
      expect(
        route.container.read(searchQueryProvider),
        'نتيجة من البحث الكامل',
      );
      expect(
        route.container
            .read(searchPagedResultsProvider)
            .results
            .single
            .results
            .single,
        same(_row),
      );
    },
  );

  testWidgets(
    '298 desktop empty-preview recovery joins the existing arrow focus path',
    (t) async {
      final route = _Route();
      route.catalog.emptySuggestions = true;
      await route.start(
        t,
        platform: TargetPlatform.linux,
        size: const Size(930, 400),
      );
      await _typeTestDraft(t, 'لا توجد اقتراحات');
      expect(route.edit(t).focusNode.hasFocus, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pump();
      final more = find.byKey(const ValueKey('search-empty-preview-see-all'));
      final focused =
          !route.edit(t).focusNode.hasFocus && more.evaluate().isNotEmpty;
      debugPrint('DISC298 emptyPreviewKeyboardFocus=$focused');
      expect(t.widget<FilledButton>(more).focusNode?.hasFocus, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pump();
      expect(route.edit(t).focusNode.hasFocus, isTrue);
      expect(route.edit(t).controller.text, 'لا توجد اقتراحات');
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '299 mobile Back cancels the draft before dropping committed results under the keyboard',
    (t) async {
      final route = _Route();
      await route.start(
        t,
        size: const Size(320, 568),
        keyboard: 200,
        platform: TargetPlatform.android,
        backStack: true,
      );
      await _commitTestQuery(t, 'نتائج قديمة');
      final before = route.container.read(searchPagedResultsProvider).results;
      await _typeTestDraft(t, 'عنوان مؤقت');
      await Navigator.of(t.element(find.byType(SearchScreen))).maybePop();
      await t.pumpAndSettle();
      debugPrint(
        'DISC299 committedAfterBack=${route.container.read(searchQueryProvider)}',
      );
      expect(find.byType(SearchScreen), findsOneWidget);
      expect(route.edit(t).controller.text, 'نتائج قديمة');
      expect(
        route.container.read(searchPagedResultsProvider).results,
        same(before),
      );
      expect(route.catalog.searchPageQueries, ['', 'نتائج قديمة']);
      expect(route.edit(t).focusNode.hasFocus, isFalse);
    },
  );

  testWidgets(
    '300 mobile Back clears an unsubmitted draft before popping the Search route',
    (t) async {
      final route = _Route();
      await route.start(t, platform: TargetPlatform.android, backStack: true);
      await _typeTestDraft(t, 'كتابة بلا إرسال');
      await Navigator.of(t.element(find.byType(SearchScreen))).maybePop();
      await t.pumpAndSettle();
      final remains = find.byType(SearchScreen).evaluate().isNotEmpty;
      debugPrint('DISC300 searchRemainsAfterDraftBack=$remains');
      expect(remains, isTrue);
      expect(route.edit(t).controller.text, isEmpty);
      expect(route.catalog.searchPageQueries, ['']);
      await Navigator.of(t.element(find.byType(SearchScreen))).maybePop();
      await t.pumpAndSettle();
      expect(find.byType(SearchScreen), findsNothing);
      expect(
        find.byKey(const ValueKey('open-search-lifecycle-fixture')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    '301 mobile Back on a submitted query with no draft returns to the Search start first',
    (t) async {
      final route = _Route();
      await route.start(t, platform: TargetPlatform.android, backStack: true);
      await _commitTestQuery(t, 'استعلام مكتمل');
      expect(route.container.read(searchQueryProvider), 'استعلام مكتمل');
      await Navigator.of(t.element(find.byType(SearchScreen))).maybePop();
      await t.pumpAndSettle();
      expect(find.byType(SearchScreen), findsOneWidget);
      expect(route.edit(t).controller.text, isEmpty);
      expect(route.container.read(searchQueryProvider), isEmpty);
      expect(route.catalog.searchPageQueries, ['', 'استعلام مكتمل', '']);
    },
  );

  testWidgets(
    '302 a no-draft Search route still pops normally to its actual back-stack entry',
    (t) async {
      final route = _Route();
      await route.start(t, platform: TargetPlatform.android, backStack: true);
      await Navigator.of(t.element(find.byType(SearchScreen))).maybePop();
      await t.pumpAndSettle();
      expect(find.byType(SearchScreen), findsNothing);
      expect(
        find.byKey(const ValueKey('open-search-lifecycle-fixture')),
        findsOneWidget,
      );
      expect(route.catalog.searchPageQueries, ['']);
    },
  );

  testWidgets(
    '303 rapid Clear all taps do not stack duplicate recent-history confirmations',
    (t) async {
      final route = _Route();
      await route.start(t, recents: const ['عنوان محفوظ']);
      final button = find.widgetWithText(TextButton, 'مسح الكل');
      final where = t.getCenter(button.hitTestable());
      await t.tapAt(where);
      await t.tapAt(where);
      await t.pumpAndSettle();
      final dialogs = find.byType(AlertDialog, skipOffstage: false);
      debugPrint(
        'DISC303 simultaneousConfirmations=${dialogs.evaluate().length}',
      );
      expect(dialogs, findsOneWidget);
      await Navigator.of(t.element(dialogs)).maybePop();
      await t.pumpAndSettle();
      expect(dialogs, findsNothing);
      expect(route.container.read(recentSearchesProvider), ['عنوان محفوظ']);
    },
  );

  testWidgets(
    '304 system Back cancels a history confirmation and still allows a later confirmation',
    (t) async {
      final route = _Route();
      await route.start(t, recents: const ['عنوان محفوظ']);
      final button = find.widgetWithText(TextButton, 'مسح الكل');
      await t.tap(button);
      await t.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      await Navigator.of(t.element(dialog)).maybePop();
      await t.pumpAndSettle();
      expect(route.container.read(recentSearchesProvider), ['عنوان محفوظ']);
      await t.tap(button);
      await t.pumpAndSettle();
      expect(dialog, findsOneWidget);
      final delete = find.descendant(
        of: dialog,
        matching: find.text('مسح الكل'),
      );
      await t.tap(delete);
      await t.pumpAndSettle();
      expect(route.container.read(recentSearchesProvider), isEmpty);
      expect(dialog, findsNothing);
    },
  );

  testWidgets(
    '305 an active Search chip glyph fits below the narrow iOS toolbar at enlarged text',
    (t) async {
      final route = _Route();
      await route.start(
        t,
        size: const Size(320, 568),
        scale: 3,
        keyboard: 200,
        filters: const ProviderSearchFilters(studios: {'MAPPA'}),
      );
      final name = find.text('MAPPA');
      expect(name, findsOneWidget);
      final scroll = find
          .ancestor(of: name, matching: find.byType(SingleChildScrollView))
          .first;
      final paragraph = t.renderObject<RenderParagraph>(name);
      final glyph = paragraph
          .getBoxesForSelection(
            const TextSelection(baseOffset: 0, extentOffset: 5),
          )
          .first;
      final top = paragraph.localToGlobal(Offset(glyph.left, glyph.top)).dy;
      final bottom = paragraph
          .localToGlobal(Offset(glyph.right, glyph.bottom))
          .dy;
      final viewport = t.getRect(scroll);
      debugPrint(
        'DISC305 glyph=$top..$bottom clip=${viewport.top}..${viewport.bottom} error=${t.takeException()}',
      );
      await _shot(t, 'narrow-search-chip');
      expect(top, greaterThanOrEqualTo(viewport.top));
      expect(bottom, lessThanOrEqualTo(viewport.bottom));
      expect(
        find.byTooltip('إزالة الفلتر: MAPPA').hitTestable(),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    '306 desktop Manga suggestion identifies its content as Manga, not an anime series',
    (t) async {
      final route = _Route();
      await route.start(
        t,
        platform: TargetPlatform.linux,
        size: const Size(1200, 820),
        domain: SearchDomain.manga,
        extraCatalog: _OtherCatalogs(failFirstManga: false),
      );
      await _typeTestDraft(t, 'مانجا أسماء');
      final card = find.byKey(const ValueKey('search-instant-top'));
      expect(card, findsOneWidget);
      final manga = find.descendant(of: card, matching: find.text('مانجا'));
      final series = find.descendant(of: card, matching: find.text('مسلسل'));
      debugPrint(
        'DISC306 mangaMeta=${manga.evaluate().length} wrongSeries=${series.evaluate().length}',
      );
      expect(manga.hitTestable(), findsOneWidget);
      expect(series, findsNothing);
    },
  );

  testWidgets(
    '307 the desktop best match preserves a punctuated Latin name in the Arabic interface',
    (t) async {
      final route = _Route();
      const title = '٢٠٢٤ Élan (2)';
      route.catalog.suggestionItems = [
        MultimediaItem(title: title, url: '/mixed', posterUrl: ''),
      ];
      await route.start(
        t,
        platform: TargetPlatform.linux,
        size: const Size(1200, 820),
      );
      await _typeTestDraft(t, 'عنوان لاتيني');
      final card = find.byKey(const ValueKey('search-instant-top'));
      final label = find.descendant(of: card, matching: find.text(title));
      expect(label, findsOneWidget);
      final direction = t.renderObject<RenderParagraph>(label).textDirection;
      debugPrint('DISC307 desktopTitleDirection=$direction');
      expect(direction, TextDirection.ltr);
    },
  );

  testWidgets(
    '308 compact desktop preview keeps both year and rating readable at accessibility text size',
    (t) async {
      final route = _Route();
      route.catalog.suggestionItems = [
        MultimediaItem(
          title: 'اسم عمل الرسوم المتحركة',
          url: '/accessibility',
          posterUrl: '',
          contentType: MultimediaContentType.anime,
          year: 2026,
          score: 9.5,
        ),
      ];
      await route.start(
        t,
        platform: TargetPlatform.linux,
        size: const Size(600, 350),
        scale: 2.5,
      );
      await _typeTestDraft(t, 'عنوان ذو تقييم');
      final card = find.byKey(const ValueKey('search-instant-top'));
      expect(card, findsOneWidget);
      final failure = t.takeException();
      debugPrint('DISC308 detailLayoutError=$failure');
      expect(failure, isNull);
      final year = find.descendant(
        of: card,
        matching: find.text('مسلسل  •  2026'),
      );
      final score = find.descendant(of: card, matching: find.text('9.5'));
      await t.ensureVisible(score);
      await t.pumpAndSettle();
      final cardRect = t.getRect(card);
      expect(cardRect.contains(t.getCenter(year)), isTrue);
      expect(cardRect.contains(t.getCenter(score)), isTrue);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '309 the visible mobile Search Back button discards the draft before its committed page',
    (t) async {
      final route = _Route();
      await route.start(t, size: const Size(390, 844));
      await _commitTestQuery(t, 'صفحة ثابتة');
      final before = route.container.read(searchPagedResultsProvider).results;
      await _typeTestDraft(t, 'تعديل حالي');
      final back = find.byKey(const ValueKey('search-results-back'));
      expect(back.hitTestable(), findsOneWidget);
      await t.tap(back);
      await t.pumpAndSettle();
      debugPrint(
        'DISC309 committedAfterVisibleBack=${route.container.read(searchQueryProvider)}',
      );
      expect(route.edit(t).controller.text, 'صفحة ثابتة');
      expect(
        route.container.read(searchPagedResultsProvider).results,
        same(before),
      );
      expect(route.catalog.searchPageQueries, ['', 'صفحة ثابتة']);
      expect(route.edit(t).focusNode.hasFocus, isFalse);
      await t.tap(back);
      await t.pumpAndSettle();
      expect(route.container.read(searchQueryProvider), isEmpty);
    },
  );

  testWidgets(
    '279 Search All labels a partial category failure without hiding good results',
    (t) async {
      final route = _Route();
      final others = _OtherCatalogs();
      await route.start(t, all: true, extraCatalog: others);
      final message = find.text('تعذّر تحميل بعض أقسام البحث.');
      debugPrint(
        'DISC279 partialNotice=${message.evaluate().length} requests=${others.requests}',
      );
      expect(
        route.container
            .read(searchPagedResultsProvider)
            .results
            .single
            .results
            .single,
        same(_row),
      );
      expect(message.hitTestable(), findsOneWidget);
      expect(find.text('مانجا').hitTestable(), findsOneWidget);
      expect(find.text('انميشن').hitTestable(), findsNothing);
      expect(
        others.requests,
        unorderedEquals(['animation', 'manga', 'characters']),
      );
    },
  );

  testWidgets(
    '280 Retry from partial Search All opens only the failing Manga category',
    (t) async {
      final route = _Route();
      final others = _OtherCatalogs();
      await route.start(t, all: true, extraCatalog: others);
      final retry = find.text('مانجا').hitTestable();
      expect(retry, findsOneWidget);
      await t.tap(retry);
      await t.pumpAndSettle();
      expect(route.container.read(searchDomainProvider), SearchDomain.manga);
      expect(route.catalog.offsets, [0]);
      expect(
        others.requests,
        unorderedEquals(['animation', 'manga', 'manga', 'characters']),
      );
      expect(find.text('مانجا بعد إعادة المحاولة'), findsWidgets);
      expect(find.text('تعذّر تحميل بعض أقسام البحث.'), findsNothing);
    },
  );

  testWidgets(
    '281 partially failed Search All with no returned cards does not imply a complete empty search',
    (t) async {
      final route = _Route();
      route.catalog.emptyFirst = true;
      await route.start(t, all: true, extraCatalog: _OtherCatalogs());
      final message = find.text(
        'لم تظهر نتائج في الأقسام التي اكتمل البحث فيها.',
      );
      debugPrint('DISC281 partialEmptyNotice=${message.evaluate().length}');
      expect(message.hitTestable(), findsOneWidget);
      expect(find.text('مانجا').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '282 Search All never labels unavailable provider capabilities as failed connections',
    (t) async {
      final route = _Route();
      await route.start(t, all: true);
      expect(
        route.container
            .read(searchPagedResultsProvider)
            .results
            .single
            .results
            .single,
        same(_row),
      );
      expect(find.text('تعذّر تحميل بعض أقسام البحث.'), findsNothing);
      expect(route.catalog.offsets, [0]);
    },
  );

  testWidgets(
    '277 Search with one visible non-scrollable result can advance the provider cursor',
    (t) async {
      final route = _Route();
      route.catalog.paginate = true;
      route.catalog.initialCount = 1;
      route.catalog.append = Completer<ProviderMediaPage>();
      await route.start(t);
      final position = route.resultsPosition(t);
      final more = find.text('تحميل نتائج أكثر');
      debugPrint(
        'DISC277 maxScroll=${position.maxScrollExtent} continuation=${more.evaluate().length} offsets=${route.catalog.offsets}',
      );
      expect(position.maxScrollExtent, 0);
      expect(route.catalog.offsets, [0]);
      expect(find.text('عنوان القائمة 0'), findsWidgets);
      expect(more.hitTestable(), findsOneWidget);
      await t.tap(more);
      await t.pump(const Duration(milliseconds: 150));
      expect(route.catalog.offsets, [0, 30]);
      // Skeleton cards signal pagination; do not show a redundant text footer.
      expect(find.text('جارٍ تحميل النتائج…'), findsNothing);
      route.catalog.append!.complete(
        ProviderMediaPage(
          items: [
            MultimediaItem(
              title: 'عنوان منتظر',
              url: '/next-result',
              posterUrl: '',
            ),
          ],
          nextOffset: 31,
          hasMore: false,
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('عنوان القائمة 0'), findsWidgets);
      expect(find.text('عنوان منتظر'), findsWidgets);
      expect(more, findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '269 failed Search sort labels visible results as old instead of making them look current',
    (t) async {
      final route = _Route();
      await route.start(t);
      final before = route.container.read(searchPagedResultsProvider).results;
      expect(before.single.results.single.title, _title);
      await _failSearchSort(t, route);
      final notice = find.text('تعذّر تحديث البحث. هذه هي النتائج السابقة.');
      debugPrint('DISC269 visibleStaleNotice=${notice.evaluate().length}');
      expect(
        route.container.read(searchPagedResultsProvider).results,
        same(before),
      );
      await _shot(t, 'search-sort-stale');
      expect(notice.hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    '270 retry of failed sort keeps prior cards in flight and requests the same visible sort',
    (t) async {
      final route = _Route();
      await route.start(t);
      await _failSearchSort(t, route);
      final before = route.container.read(searchPagedResultsProvider).results;
      final retry = find.text('إعادة محاولة تحديث البحث');
      expect(retry.hitTestable(), findsOneWidget);
      final hold = route.catalog.pendingSortedPage =
          Completer<ProviderMediaPage>();
      await t.tap(retry);
      await t.pump(const Duration(milliseconds: 150));
      expect(route.catalog.offsets, [0, 0, 0]);
      expect(route.catalog.filters.map((f) => f.sort), [
        'favorites',
        'name_desc',
        'name_desc',
      ]);
      expect(
        route.container.read(searchPagedResultsProvider).results,
        same(before),
      );
      expect(find.text('جارٍ تحديث البحث…'), findsOneWidget);
      hold.complete(
        ProviderMediaPage(
          items: [
            MultimediaItem(
              title: 'النتيجة بعد الترتيب',
              url: '/sorted',
              posterUrl: '',
            ),
          ],
          nextOffset: 1,
          hasMore: false,
        ),
      );
      await t.pumpAndSettle();
      final active = route.container.read(searchPagedResultsProvider).results;
      expect(active.single.results.single.title, 'النتيجة بعد الترتيب');
      expect(retry, findsNothing);
      expect(
        find.text('تعذّر تحديث البحث. هذه هي النتائج السابقة.'),
        findsNothing,
      );
    },
  );

  testWidgets(
    '271 an older failed sort cannot label a newer successful search as stale',
    (t) async {
      final route = _Route();
      await route.start(t);
      final pending = route.catalog.pendingSortedPage =
          Completer<ProviderMediaPage>();
      route.container
          .read(searchProviderFiltersProvider.notifier)
          .set(const ProviderSearchFilters(sort: 'name_desc'));
      await t.pump(const Duration(milliseconds: 100));
      await t.enterText(find.byType(TextField), 'اختبار البحث الجديد');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await t.pumpAndSettle();
      pending.completeError(StateError('superseded fixture response'));
      await t.pumpAndSettle();
      expect(route.catalog.searchPageQueries.last, 'اختبار البحث الجديد');
      expect(
        route.container
            .read(searchPagedResultsProvider)
            .results
            .single
            .results
            .single,
        same(_row),
      );
      expect(
        find.text('تعذّر تحديث البحث. هذه هي النتائج السابقة.'),
        findsNothing,
      );
    },
  );

  testWidgets(
    '251 short Search viewport leaves history scrollable under the keyboard',
    (t) async {
      final route = _Route();
      await route.start(
        t,
        size: const Size(644, 320),
        keyboard: 236,
        scale: 2,
        empty: true,
        recents: const ['Monster (2004)', 'ون بيس'],
      );
      final err = t.takeException();
      debugPrint('DISC251 shortRecentSearchError=${err.runtimeType}');
      expect(err, isNull);
      expect(find.byType(TextField).hitTestable(), findsOneWidget);
      t.view.viewInsets = const FakeViewPadding();
      await t.pumpAndSettle();
      expect(find.text('Monster (2004)').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    '252 Search All leaves history scrollable under its short keyboard viewport',
    (t) async {
      final route = _Route();
      await route.start(
        t,
        size: const Size(644, 320),
        keyboard: 236,
        scale: 2,
        empty: true,
        recents: const ['Monster (2004)'],
        all: true,
      );
      expect(t.takeException(), isNull);
      expect(find.byType(TextField).hitTestable(), findsOneWidget);
      t.view.viewInsets = const FakeViewPadding();
      await t.pumpAndSettle();
      expect(find.text('Monster (2004)').hitTestable(), findsOneWidget);
    },
  );

  testWidgets('phone suggestion ink leaves the search field paint idle', (
    t,
  ) async {
    final route = _Route();
    await route.start(t);
    final field = find.byType(TextField);
    await t.enterText(field, 'تجربة رائجة');
    await t.pump(const Duration(milliseconds: 420));
    // Keep focus changes and keyboard motion out of the paint sample.
    route.edit(t).focusNode.unfocus();
    await t.pumpAndSettle();
    final row = find.byKey(ValueKey('phone-suggestion-${_row.url}'));
    final editor = t.renderObject(field);
    final panel = t.renderObject(
      find.byKey(const ValueKey('phone-suggestion-box')),
    );
    final touch = await t.startGesture(t.getCenter(row));
    await t.pump(const Duration(milliseconds: 120));
    final previous = debugOnProfilePaint;
    var inkPainted = false;
    var editorPainted = false;
    try {
      debugOnProfilePaint = (node) {
        if (node == panel) inkPainted = true;
        if (node == editor) editorPainted = true;
        previous?.call(node);
      };
      await t.pump(const Duration(milliseconds: 16));
    } finally {
      debugOnProfilePaint = previous;
      await touch.cancel();
    }
    await t.pumpAndSettle();
    expect(inkPainted, isTrue);
    expect(editorPainted, isFalse);
    expect(row.hitTestable(), findsOneWidget);
  });

  testWidgets(
    '253 Arrow Down moves from phone search to its actual first suggestion',
    (t) async {
      final route = _Route();
      await route.start(t);
      await t.enterText(find.byType(TextField), 'تجربة رائجة');
      await t.pump(const Duration(milliseconds: 420));
      await t.pump();
      final suggestion = find.byKey(
        const ValueKey<String>('phone-suggestion-/catalog/mars'),
      );
      expect(suggestion.hitTestable(), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pump();
      final ink = t.widget<InkWell>(suggestion);
      final moved = ink.focusNode?.hasFocus == true;
      debugPrint(
        'DISC253 suggestionsReceivesFocus=$moved fieldFocused=${route.edit(t).focusNode.hasFocus}',
      );
      expect(moved, isTrue);
      expect(route.edit(t).focusNode.hasFocus, isFalse);
    },
  );

  testWidgets(
    '254 Arrow Up from the first phone suggestion returns to its unchanged input',
    (t) async {
      final route = _Route();
      await route.start(t);
      await t.enterText(find.byType(TextField), 'تجربة أخرى');
      await t.pump(const Duration(milliseconds: 420));
      await t.pump();
      final suggestion = find.byKey(
        const ValueKey<String>('phone-suggestion-/catalog/mars'),
      );
      expect(suggestion.hitTestable(), findsOneWidget);
      // Use the row's actually mounted focus region in both versions, not
      // the candidate-only focus-node injection from the Down-entry fix.
      final label = find.descendant(
        of: suggestion,
        matching: find.text(_title),
      );
      final node = Focus.of(t.element(label));
      node.requestFocus();
      await t.pump();
      expect(route.edit(t).focusNode.hasFocus, isFalse);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pump();
      expect(route.edit(t).focusNode.hasFocus, isTrue);
      expect(route.edit(t).controller.text, 'تجربة أخرى');
    },
  );

  testWidgets(
    '255 an empty Search page with a forward cursor still offers continuation',
    (t) async {
      final route = _Route();
      route.catalog.emptyFirst = true;
      route.catalog.paginate = true;
      route.catalog.append = Completer<ProviderMediaPage>();
      await route.start(t);
      final next = find.text('تحميل نتائج أكثر');
      debugPrint('DISC255 sparsePageControls=${next.evaluate().length}');
      expect(next.hitTestable(), findsOneWidget);
      await t.tap(next);
      await t.pump();
      expect(route.catalog.offsets, [0, 30]);
      route.catalog.append!.complete(
        ProviderMediaPage(items: [_row], nextOffset: 31, hasMore: false),
      );
      await t.pumpAndSettle();
      expect(find.text(_title), findsWidgets);
      expect(next, findsNothing);
    },
  );

  testWidgets(
    '256 an exhausted empty Search page never shows a continuation control',
    (t) async {
      final route = _Route();
      route.catalog.emptyFirst = true;
      await route.start(t);
      expect(find.text('تحميل نتائج أكثر'), findsNothing);
      expect(route.catalog.offsets, [0]);
      expect(route.container.read(searchPagedResultsProvider).hasMore, isFalse);
    },
  );

  testWidgets(
    '257 after an available sparse page fails its next request, retry is visible in the empty state',
    (t) async {
      final route = _Route();
      route.catalog.emptyFirst = true;
      route.catalog.paginate = true;
      route.catalog.append = Completer<ProviderMediaPage>();
      await route.start(t);
      // Start the same paged request in both versions to isolate the error
      // feedback from whether the previous continuation button is present.
      final request = route.container
          .read(searchPagedResultsProvider.notifier)
          .loadMore();
      await t.pump();
      route.catalog.append!.completeError(
        StateError('fixture sparse request failed'),
      );
      await request;
      await t.pumpAndSettle();
      final next = find.text('تحميل نتائج أكثر');
      final retry = find.text('إعادة محاولة تحميل المزيد');
      expect(next, findsNothing);
      expect(retry.hitTestable(), findsOneWidget);
      expect(route.catalog.offsets, [0, 30]);
    },
  );

  testWidgets('243 append failure keeps existing results and exposes retry', (
    t,
  ) async {
    final route = _Route();
    route.catalog.paginate = true;
    route.catalog.append = Completer<ProviderMediaPage>();
    await route.start(t);
    await route.triggerAppend(t);
    final old = route.container
        .read(searchPagedResultsProvider)
        .results
        .first
        .results;
    route.catalog.append!.completeError(StateError('fixture page error'));
    await t.pumpAndSettle();
    final live = route.container
        .read(searchPagedResultsProvider)
        .results
        .first
        .results;
    final retry = find.text('إعادة محاولة تحميل المزيد');
    debugPrint(
      'DISC243 retainedRows=${live.length} appendRetry=${retry.evaluate().length}',
    );
    expect(identical(old, live), isTrue);
    await t.ensureVisible(retry);
    await t.pumpAndSettle();
    expect(retry.hitTestable(), findsOneWidget);
  });

  testWidgets(
    '244 scrolling after a failed append does not silently request the same page again',
    (t) async {
      final route = _Route();
      route.catalog.paginate = true;
      route.catalog.append = Completer<ProviderMediaPage>();
      await route.start(t);
      await route.triggerAppend(t);
      route.catalog.append!.completeError(
        StateError('fixture repeatable failure'),
      );
      await t.pumpAndSettle();
      final position = route.resultsPosition(t);
      for (var i = 0; i < 4; i++) {
        position.jumpTo(position.maxScrollExtent - 8 - i);
        await t.pumpAndSettle();
      }
      debugPrint('DISC244 scrollAfterFailedOffsets=${route.catalog.offsets}');
      expect(route.catalog.offsets, [0, 30]);
    },
  );

  testWidgets(
    '245 an explicitly retried append uses the failed cursor, without resetting to page zero',
    (t) async {
      final route = _Route();
      route.catalog.paginate = true;
      route.catalog.append = Completer<ProviderMediaPage>();
      await route.start(t);
      await route.triggerAppend(t);
      route.catalog.append!.completeError(
        StateError('fixture recoverable failure'),
      );
      await t.pumpAndSettle();

      final retry = find.text('إعادة محاولة تحميل المزيد');
      expect(retry, findsOneWidget);
      await t.ensureVisible(retry);
      await t.pumpAndSettle();
      route.catalog.append = Completer<ProviderMediaPage>();
      await t.tap(retry);
      await t.pump(const Duration(milliseconds: 100));
      expect(route.catalog.offsets, [0, 30, 30]);
      route.catalog.append!.complete(
        ProviderMediaPage(
          items: [
            MultimediaItem(
              title: 'صفحة جديدة مؤكدة',
              url: '/catalog/new/31',
              posterUrl: '',
            ),
          ],
          nextOffset: 31,
          hasMore: false,
        ),
      );
      await t.pumpAndSettle();
      final result = route.container
          .read(searchPagedResultsProvider)
          .results
          .single
          .results;
      expect(result.length, 31);
      expect(result.last.title, 'صفحة جديدة مؤكدة');
      expect(retry, findsNothing);
    },
  );

  testWidgets(
    '246 an inconsistent advancing flag shows recovery instead of an endless cursor',
    (t) async {
      final route = _Route();
      route.catalog.paginate = true;
      route.catalog.append = Completer<ProviderMediaPage>();
      await route.start(t);
      await route.triggerAppend(t);
      route.catalog.append!.complete(
        const ProviderMediaPage(items: [], nextOffset: 30, hasMore: true),
      );
      await t.pumpAndSettle();
      final retry = find.text('إعادة محاولة تحميل المزيد');
      debugPrint('DISC246 stalledCursorRetry=${retry.evaluate().length}');
      expect(retry, findsOneWidget);
      expect(route.catalog.offsets, [0, 30]);
    },
  );

  testWidgets(
    '247 search footers do not show retry on a legitimately exhausted result',
    (t) async {
      final route = _Route();
      route.catalog.paginate = true;
      route.catalog.append = Completer<ProviderMediaPage>();
      await route.start(t);
      await route.triggerAppend(t);
      route.catalog.append!.complete(
        const ProviderMediaPage(items: [], nextOffset: 30, hasMore: false),
      );
      await t.pumpAndSettle();
      expect(find.text('إعادة محاولة تحميل المزيد'), findsNothing);
      expect(route.container.read(searchPagedResultsProvider).hasMore, isFalse);
      expect(route.catalog.offsets, [0, 30]);
    },
  );

  testWidgets(
    '248 a blocked append control disappears after typing a different submitted query',
    (t) async {
      final route = _Route();
      route.catalog.paginate = true;
      route.catalog.append = Completer<ProviderMediaPage>();
      await route.start(t);
      await route.triggerAppend(t);
      route.catalog.append!.completeError(StateError('fixture page error'));
      await t.pumpAndSettle();
      final retry = find.text('إعادة محاولة تحميل المزيد');
      expect(retry, findsOneWidget);
      route.catalog.paginate = false;
      await t.enterText(find.byType(TextField), 'بحث آخر');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await t.pumpAndSettle();
      expect(retry, findsNothing);
      expect(route.container.read(searchQueryProvider), 'بحث آخر');
      expect(route.catalog.offsets, [0, 30, 0]);
    },
  );

  testWidgets(
    '225 committed studio is visible and removable from the Search header',
    (t) async {
      final route = _Route();
      await route.start(
        t,
        filters: const ProviderSearchFilters(studios: {'MAPPA'}),
      );
      await _shot(t, 'search-committed-studio');
      final chip = find.text('MAPPA');
      debugPrint('DISC225 studioChips=${chip.evaluate().length}');
      expect(chip, findsOneWidget);
      await t.tap(find.byTooltip('إزالة الفلتر: MAPPA').hitTestable());
      await t.pumpAndSettle();
      expect(route.current.studios, isEmpty);
      expect(route.catalog.filters.last.studios, isEmpty);
    },
  );

  testWidgets('226 committed source is visible and independently removable', (
    t,
  ) async {
    final route = _Route();
    await route.start(
      t,
      filters: const ProviderSearchFilters(
        sources: {'رواية خفيفة'},
        genres: {'مغامرات'},
      ),
    );
    final chip = find.text('رواية خفيفة');
    debugPrint('DISC226 sourceChips=${chip.evaluate().length}');
    expect(chip, findsOneWidget);
    await t.tap(find.byTooltip('إزالة الفلتر: رواية خفيفة').hitTestable());
    await t.pumpAndSettle();
    expect(route.current.sources, isEmpty);
    expect(route.current.genres, {'مغامرات'});
  });

  testWidgets('227 committed release version is visible and removable', (
    t,
  ) async {
    final route = _Route();
    await route.start(
      t,
      filters: const ProviderSearchFilters(versions: {'مدبلج'}),
    );
    final chip = find.text('مدبلج');
    debugPrint('DISC227 releaseVersionChips=${chip.evaluate().length}');
    expect(chip, findsOneWidget);
    await t.tap(find.byTooltip('إزالة الفلتر: مدبلج').hitTestable());
    await t.pumpAndSettle();
    expect(route.current.versions, isEmpty);
    expect(find.text('مدبلج'), findsNothing);
  });

  testWidgets('228 each active filter announces its own remove label', (
    t,
  ) async {
    final route = _Route();
    await route.start(
      t,
      filters: const ProviderSearchFilters(genres: {'أكشن'}, years: {'2026'}),
    );
    final removeGenre = find.byTooltip('إزالة الفلتر: أكشن');
    final removeYear = find.byTooltip('إزالة الفلتر: 2026');
    debugPrint(
      'DISC228 specificControls=${removeGenre.evaluate().length + removeYear.evaluate().length}',
    );
    expect(removeGenre, findsOneWidget);
    expect(removeYear, findsOneWidget);
    await t.tap(removeGenre);
    await t.pumpAndSettle();
    expect(route.current.genres, isEmpty);
    expect(route.current.years, {'2026'});
  });

  testWidgets(
    '229 choosing a numeric-prefix Latin title changes the real field direction',
    (t) async {
      final route = _Route();
      await route.start(t);
      await t.enterText(find.byType(TextField), '٢٠٢٤ Dandadan');
      await t.pump();
      expect(route.edit(t).textDirection, TextDirection.ltr);
    },
  );

  testWidgets(
    '230 a non-trailing arrow on an Arabic desktop query does not move focus into Clear',
    (t) async {
      final route = _Route();
      await route.start(
        t,
        size: const Size(1120, 800),
        platform: TargetPlatform.linux,
      );
      const query = 'ناروتو';
      await t.enterText(find.byType(TextField), query);
      route.edit(t).controller.selection = const TextSelection.collapsed(
        offset: query.length,
      );
      await t.pump();
      expect(route.edit(t).focusNode.hasFocus, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump();
      final stayed = route.edit(t).focusNode.hasFocus;
      debugPrint('DISC230 rightArrowKeepsArabicFieldFocus=$stayed');
      expect(stayed, isTrue);
    },
  );

  testWidgets(
    '231 short landscape keyboard viewport does not overflow the Search invitation',
    (t) async {
      final route = _Route();
      await route.start(
        t,
        size: const Size(644, 320),
        keyboard: 236,
        scale: 2,
        empty: true,
      );
      final error = t.takeException();
      debugPrint(
        'DISC231 keyboardInsets=236 viewportHeight=320 error=${error.runtimeType}',
      );
      expect(error, isNull);
      expect(find.byType(TextField).hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    '232 clearing a held submitted query stays available while waiting',
    (t) async {
      final route = _Route();
      route.catalog.pendingPage = Completer<ProviderMediaPage>();
      await route.start(t);
      const query = 'عنوان مختلف';
      await t.enterText(find.byType(TextField), query);
      await t.testTextInput.receiveAction(TextInputAction.search);
      await t.pump(const Duration(milliseconds: 100));
      expect(route.catalog.searchPageQueries, contains(query));
      final clear = find.byTooltip('مسح');
      debugPrint('DISC232 clearWhileBusy=${clear.evaluate().length}');
      expect(clear.hitTestable(), findsOneWidget);
      await t.tap(clear);
      await t.pump();
      expect(route.edit(t).controller.text, isEmpty);
      expect(route.container.read(searchQueryProvider), isEmpty);
      route.catalog.pendingPage!.complete(
        ProviderMediaPage(
          items: [
            MultimediaItem(
              title: 'نتيجة قديمة محجوزة',
              url: '/stale',
              posterUrl: '',
            ),
          ],
          nextOffset: 30,
          hasMore: false,
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('نتيجة قديمة محجوزة'), findsNothing);
    },
  );

  testWidgets(
    '233 the filter count excludes sorting, without dispatching sort as a filter',
    (t) async {
      final route = _Route();
      await route.start(
        t,
        filters: const ProviderSearchFilters(sort: 'name_desc'),
      );
      expect(route.current.count, 0);
      expect(find.text('الاسم من ي إلى أ'), findsNothing);
      expect(find.byTooltip('الترتيب حسب: الاسم من ي إلى أ'), findsOneWidget);
      expect(route.catalog.filters.last.sort, 'name_desc');
    },
  );

  testWidgets(
    '234 phone full results commits the current query, not stale provider rows',
    (t) async {
      final route = _Route();
      await route.start(t);
      await t.enterText(find.byType(TextField), 'تجربة رائجة');
      await t.pump(const Duration(milliseconds: 420));
      await t.pump();
      final footer = find.byKey(
        const ValueKey<String>('phone-suggestion-see-all'),
      );
      expect(footer.hitTestable(), findsOneWidget);
      await t.tap(footer);
      await t.pumpAndSettle();
      expect(route.catalog.searchPageQueries.last, 'تجربة رائجة');
      expect(route.container.read(searchQueryProvider), 'تجربة رائجة');
      expect(footer, findsNothing);
    },
  );
  group('late Search history keyboard', () {
    const newest = 'عنوان البحث المحفوظ الجديد';
    const older = 'عنوان البحث المحفوظ القديم';
    const _keyboardSize = Size(1280, 900);
    Finder chip(String title) => find.byKey(ValueKey('search-recent-$title'));

    bool chipHasFocus(WidgetTester t, String title) {
      final anchor = t.element(chip(title));
      final focused = FocusManager.instance.primaryFocus?.context;
      if (focused == anchor) return true;
      if (focused == null) return false;
      var found = false;
      focused.visitAncestorElements((ancestor) {
        found = ancestor == anchor;
        return !found;
      });
      return found;
    }

    Future<void> focusFirstRecentByTab(WidgetTester t) async {
      await t.tap(find.byType(TextField));
      await t.pump();
      for (
        int attempts = 0;
        attempts < 12 && !chipHasFocus(t, newest);
        attempts++
      ) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pumpAndSettle();
      }
      expect(chipHasFocus(t, newest), true);
    }

    testWidgets(
      '322 Arrow Down from an empty search enters visible recent history before catalogue cards',
      (t) async {
        final route = _Route();
        await route.start(
          t,
          size: _keyboardSize,
          platform: TargetPlatform.linux,
          recents: [newest, older],
        );
        await t.tap(find.byType(TextField));
        await t.pump();
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await t.pumpAndSettle();
        expect(chipHasFocus(t, newest), true);
        expect(route.catalog.searchPageQueries, ['']);
      },
    );

    testWidgets(
      '323 Arrow Up from the first focused history chip returns to the Search input',
      (t) async {
        final route = _Route();
        await route.start(
          t,
          size: _keyboardSize,
          platform: TargetPlatform.linux,
          recents: [newest, older],
        );
        await focusFirstRecentByTab(t);
        await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await t.pumpAndSettle();
        expect(route.edit(t).focusNode.hasPrimaryFocus, true);
        expect(route.catalog.searchPageQueries, ['']);
      },
    );

    testWidgets(
      '324 Delete removes only the focused history chip and leaves its neighbor focused',
      (t) async {
        final route = _Route();
        await route.start(
          t,
          size: _keyboardSize,
          platform: TargetPlatform.linux,
          recents: [newest, older],
        );
        await focusFirstRecentByTab(t);
        await t.sendKeyEvent(LogicalKeyboardKey.delete);
        await t.pumpAndSettle();
        expect(chip(newest), findsNothing);
        expect(chipHasFocus(t, older), true);
        expect(route.container.read(recentSearchesProvider), [older]);
        expect(route.catalog.searchPageQueries, ['']);
      },
    );

    testWidgets(
      '325 Pointer removal of the final currently focused chip makes the query editable from the keyboard again',
      (t) async {
        final route = _Route();
        await route.start(
          t,
          size: _keyboardSize,
          platform: TargetPlatform.linux,
          recents: [newest],
        );
        await focusFirstRecentByTab(t);
        await t.tap(
          find
              .byTooltip('إزالة «$newest» من عمليات البحث الأخيرة')
              .hitTestable(),
        );
        await t.pumpAndSettle();
        expect(chip(newest), findsNothing);
        expect(route.edit(t).focusNode.hasPrimaryFocus, true);
        expect(route.edit(t).controller.text, isEmpty);
        expect(route.catalog.searchPageQueries, ['']);
      },
    );

    testWidgets(
      '326 Typing Enter on a history chip submits that search once and restores query focus after the chip disappears',
      (t) async {
        final route = _Route();
        await route.start(
          t,
          size: _keyboardSize,
          platform: TargetPlatform.linux,
          recents: [newest, older],
        );
        await focusFirstRecentByTab(t);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.pumpAndSettle();
        expect(route.edit(t).controller.text, newest);
        expect(route.catalog.searchPageQueries, ['', newest]);
        expect(chip(newest), findsNothing);
        expect(route.edit(t).focusNode.hasPrimaryFocus, true);
      },
    );

    testWidgets(
      '327 Pointer removing a history chip never submits it or removes its sibling',
      (t) async {
        final route = _Route();
        await route.start(
          t,
          size: _keyboardSize,
          platform: TargetPlatform.linux,
          recents: [newest, older],
        );
        await t.tap(
          find
              .byTooltip('إزالة «$newest» من عمليات البحث الأخيرة')
              .hitTestable(),
        );
        await t.pumpAndSettle();
        expect(chip(newest), findsNothing);
        expect(chip(older), findsOneWidget);
        expect(route.catalog.searchPageQueries, ['']);
      },
    );
  });
  group('late dedicated route cases', () {
    testWidgets(
      '[345] Search arrow navigation reveals the first saved title after history was scrolled',
      (t) async {
        final entries = [
          for (var i = 0; i < 12; i++)
            'عنوان البحث الطويل' +
                ' — الجزء المفضل من عنوان المسلسل ' * 3 +
                '$i',
        ];
        final route = _Route();
        await route.start(
          t,
          size: const Size(1280, 900),
          platform: TargetPlatform.linux,
          recents: entries,
        );
        final history = find.byKey(const ValueKey('search-recent-searches'));
        final scroll = t
            .state<ScrollableState>(
              find
                  .descendant(of: history, matching: find.byType(Scrollable))
                  .first,
            )
            .position;
        expect(scroll.maxScrollExtent, greaterThan(600));
        scroll.jumpTo(scroll.maxScrollExtent);
        await t.pump();
        final first = find.byKey(ValueKey('search-recent-${entries.first}'));
        expect(first.hitTestable(), findsNothing);
        await t.tap(find.byType(TextField));
        await t.pump();
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await t.pumpAndSettle();
        expect(first.hitTestable(), findsOneWidget);
        expect(route.catalog.searchPageQueries, ['']);
      },
    );

    Future<Object> typedRoute(
      WidgetTester t,
      MultimediaItem item, {
      bool manga = false,
    }) async {
      t.view.physicalSize = const Size(780, 850);
      t.view.devicePixelRatio = 1;
      final fallback = artworkFallbackEnabled.value;
      artworkFallbackEnabled.value = false;
      addTearDown(() {
        t.view.reset();
        artworkFallbackEnabled.value = fallback;
      });
      final first = _Catalog()..committedItems = manga ? [] : [item];
      final second = manga
          ? _OtherCatalogs(failFirstManga: false, mangaItems: [item])
          : null;
      final state = ProviderContainer(
        overrides: [
          activeProviderProvider.overrideWithValue(first),
          extensionManagerProvider.overrideWith(
            () => _Extensions(first, second),
          ),
          deviceProfileProvider.overrideWith(
            (_) async => const DeviceProfile(),
          ),
          storageServiceProvider.overrideWithValue(MemoryStorageService()),
        ],
      );
      if (manga)
        state.read(searchDomainProvider.notifier).set(SearchDomain.manga);
      addTearDown(state.dispose);
      Object? pushedExtra;
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const SearchScreen()),
          GoRoute(
            path: '/details',
            builder: (_, state) {
              pushedExtra = state.extra;
              return const Scaffold(body: Text('Anime destination'));
            },
          ),
          GoRoute(
            path: '/manga-details',
            builder: (_, state) {
              pushedExtra = state.extra;
              return const Scaffold(body: Text('Manga destination'));
            },
          ),
        ],
      );
      addTearDown(router.dispose);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: state,
          child: MaterialApp.router(
            routerConfig: router,
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await t.pumpAndSettle();
      await _commitTestQuery(t, 'عنوان خارجي');
      await t.tap(find.text(item.title).hitTestable().last);
      await t.pumpAndSettle();
      return pushedExtra!;
    }

    testWidgets(
      '[346] Committed Search card preserves the provider’s exact valid episode handoff to Details',
      (t) async {
        const expected = 'https://witanime.site/watch/shadows/ep-4';
        final hit = MultimediaItem(
          title: 'حلقة خاصة من الظلال',
          posterUrl: '',
          provider: WitanimeProvider.id,
          url: 'https://witanime.site/anime/shadows',
          syncData: {WitanimeProvider.watchUrlKey: expected},
        );
        final handoff = await typedRoute(t, hit);
        expect(find.text('Anime destination'), findsOneWidget);
        final extra = handoff as DetailsRouteExtra;
        expect(extra.item, same(hit));
        expect(extra.resumeEpisodeUrl, expected);
        expect(extra.autoPlay, isFalse);
      },
    );

    testWidgets(
      '[347] Mismatched episode metadata cannot redirect Search to another work',
      (t) async {
        final hit = MultimediaItem(
          title: 'العمل المطلوب',
          posterUrl: '',
          provider: WitanimeProvider.id,
          url: 'https://witanime.site/anime/right',
          syncData: {
            WitanimeProvider.watchUrlKey:
                'https://witanime.site/watch/wrong/ep-4',
          },
        );
        final handoff = await typedRoute(t, hit);
        expect(find.text('Anime destination'), findsOneWidget);
        final extra = handoff as DetailsRouteExtra;
        expect(extra.item, same(hit));
        expect(extra.resumeEpisodeUrl, isNull);
        expect(extra.autoPlay, isFalse);
      },
    );

    testWidgets(
      '[348] Committed Manga card still opens its typed Manga route and exact catalogue item',
      (t) async {
        final hit = MultimediaItem(
          title: 'عنوان مانجا مستقل',
          posterUrl: '',
          url: '/manga/route-manga',
          contentType: MultimediaContentType.manga,
        );
        final handoff = await typedRoute(t, hit, manga: true);
        expect(find.text('Manga destination'), findsOneWidget);
        final extra = handoff as MangaDetailsRouteExtra;
        expect(extra.item, same(hit));
      },
    );

  });
}
