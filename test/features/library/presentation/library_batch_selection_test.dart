import 'dart:ui' show Tristate;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart'
    show animeWitcherNativeProviderId;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_screen.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/debug_shots.dart';
import '../../../support/haptic_probe.dart';
import '../../../support/memory_storage_service.dart';

const _ui = ValueKey('batch-library-fixture');
const _bar = ValueKey('library-selection-bar');
const _delete = ValueKey('library-delete-selection');
const _all = ValueKey('library-select-all');
const _clear = ValueKey('library-clear-selection');
const _confirmTitle = 'حذف العناوين المحددة؟';
const _watching = LibraryCategory.watching;
const _favorite = LibraryCategory.favorite;
const _anime = LibraryMediaKind.anime;
const _manga = LibraryMediaKind.manga;
const _ios = TargetPlatformVariant({TargetPlatform.iOS});

MultimediaItem _item(String title, String key, LibraryMediaKind kind) =>
    MultimediaItem(
      title: title,
      url: 'https://animewitcher.com/${kind.storageKey}/fixture-$key',
      posterUrl: '',
      provider: animeWitcherNativeProviderId,
      contentType: kind == _anime
          ? MultimediaContentType.anime
          : MultimediaContentType.manga,
      year: 2020,
    );

final _a = _item('مدينة الغيوم', 'sky', _anime);
final _b = _item('رحلة إلى الجبال', 'mountain', _anime);
final _c = _item('البحر الهادئ', 'ocean', _anime);
final _m = _item('صدى الربيع', 'spring', _manga);
final _n = _item('بلاد النجوم', 'star', _manga);

// These are deliberately empty fixture posters, not unresolved live titles.
class _NoArtwork extends Fake implements ArtworkFallbackService {
  @override
  ({String? cover, String? banner}) cachedManga(int? malId, String title) =>
      (cover: null, banner: null);

  @override
  String cachedTitleResolution(String title) => '';
}

class _Account extends AnimeWitcherAccountService {
  _Account(StorageService storage)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  @override
  String? accountUid = 'fixture-a';

  @override
  Object? get animeLibrarySessionIdentity => accountUid;
}

class _Shelves extends Library {
  _Shelves(this.kind, {this.hasMore = false});

  LibraryMediaKind kind;
  final bool hasMore;
  var category = _watching;
  final shelves = <(LibraryMediaKind, LibraryCategory), List<MultimediaItem>>{
    (_anime, _watching): [_a, _b, _c],
    (_anime, _favorite): [_a],
    (_manga, _watching): [_m, _n],
  };
  final removed = <(LibraryMediaKind, LibraryCategory, String)>[];

  @override
  LibraryState build() =>
      LibrarySuccess(itemsForCategory(kind, category), category, kind);

  void publish() => state = build();

  @override
  List<MultimediaItem> itemsForCategory(
    LibraryMediaKind kind,
    LibraryCategory category,
  ) => shelves[(kind, category)] ?? const [];

  @override
  LibraryShelfPageInfo pageInfo(
    LibraryMediaKind kind,
    LibraryCategory category, {
    int? loadedLocalCount,
  }) {
    final count = itemsForCategory(kind, category).length;
    return LibraryShelfPageInfo(
      loaded: count,
      total: count + (hasMore ? 3 : 0),
      hasMore: hasMore,
      loading: false,
      // Stop automatic fill on this purposely partial fixture: retry is
      // offered but still cannot expand a selection implicitly.
      loadFailed: hasMore,
    );
  }

  @override
  Map<LibraryCategory, int?> categoryCountsFor(
    LibraryMediaKind kind,
    Iterable<LibraryCategory> categories,
  ) => {
    for (final category in categories)
      category: itemsForCategory(kind, category).length,
  };

  @override
  Map<LibraryMediaKind, Map<LibraryCategory, int?>> categoryCounts({
    required bool witanimeAnime,
  }) => {
    for (final kind in LibraryMediaKind.values)
      kind: categoryCountsFor(kind, LibraryCategory.values),
  };

  @override
  Future<void> refreshVisibleFromServer({
    LibraryCategory? category,
    LibraryMediaKind? mediaKind,
  }) async {}

  @override
  Future<void> select(
    LibraryMediaKind mediaKind,
    LibraryCategory category,
  ) async {
    kind = mediaKind;
    this.category = category;
    publish();
  }

  @override
  Future<bool> removeSelectedFromShelf(
    MultimediaItem item, {
    required LibraryMediaKind kind,
    required LibraryCategory category,
    required bool Function() isCurrent,
  }) async {
    expect(isCurrent(), isTrue);
    final rows = shelves[(kind, category)]!;
    if (!rows.contains(item)) return false;
    removed.add((kind, category, item.url));
    shelves[(kind, category)] = rows.where((row) => row != item).toList();
    publish();
    return true;
  }
}

class _Recent extends WatchHistory {
  final removed = <String>[];

  @override
  List<HistoryItem> build() => [
    for (final (i, item) in [_a, _c, _m, _n].indexed)
      HistoryItem(item: item, position: 0, duration: 0, timestamp: 30 - i),
  ];

  @override
  Future<void> refreshFromServer() async {}

  @override
  Future<void> refreshMangaFromServer() async {}

  @override
  Future<bool> removeSelectedFromHistory(
    MultimediaItem item, {
    required bool Function() isCurrent,
  }) async {
    expect(isCurrent(), isTrue);
    removed.add(item.url);
    state = state.where((entry) => entry.item != item).toList();
    return true;
  }
}

Future<
  ({
    _Shelves shelves,
    _Recent recent,
    _Account account,
    ProviderContainer container,
  })
>
_open(
  WidgetTester tester, {
  LibraryMediaKind kind = _anime,
  Locale locale = const Locale('ar'),
  Size viewport = const Size(390, 844),
  double textScale = 1,
  bool hasMore = false,
}) async {
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final prefs = MemoryStorageService();
  final account = _Account(prefs);
  final shelves = _Shelves(kind, hasMore: hasMore);
  final recent = _Recent();
  final container = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      storageServiceProvider.overrideWithValue(prefs),
      animeWitcherAccountServiceProvider.overrideWithValue(account),
      activeProviderProvider.overrideWithValue(null),
      artworkFallbackServiceProvider.overrideWith((_) => _NoArtwork()),
      deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      libraryProvider.overrideWith(() => shelves),
      watchHistoryProvider.overrideWith(() => recent),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: RepaintBoundary(
        key: _ui,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
          home: const LibraryScreen(),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (
    shelves: shelves,
    recent: recent,
    account: account,
    container: container,
  );
}

Finder _card(MultimediaItem item) => find
    .byWidgetPredicate(
      (widget) => widget is MultimediaCard && widget.title == item.title,
    )
    .hitTestable();

Future<void> _hold(WidgetTester tester, MultimediaItem item) async {
  await tester.longPress(_card(item));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.tap(target.hitTestable());
  await tester.pumpAndSettle();
}

Future<void> _verifySuccessAndDismiss(
  WidgetTester tester,
  ProviderContainer container,
) async {
  final notices = container.read(notificationServiceProvider);
  expect(notices.toasts.single.type, ToastType.success);
  // pumpAndSettle only awaits frames; the notification's production
  // expiration is a non-visual timer and must elapse before teardown.
  await tester.pump(NotificationService.defaultDuration);
  expect(notices.toasts, isEmpty);
}

Finder _tab(String key) => find.byKey(ValueKey('library-list-tab-$key'));
Finder _control(Key key) => find.byKey(key);
Finder _confirm() => find.descendant(
  of: find.byType(AlertDialog),
  matching: find.widgetWithText(FilledButton, 'حذف'),
);

Future<FocusNode> _tabTo(WidgetTester t, Finder target) async {
  bool hasPrimaryFocus() {
    final element = t.element(target);
    var found = false;
    FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
      if (identical(element, e)) found = true;
      return !found;
    });
    return found;
  }

  for (var i = 0; i < 32 && !hasPrimaryFocus(); i++) {
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
  }
  expect(
    hasPrimaryFocus(),
    isTrue,
    reason: 'Tab must reach the visible control',
  );
  return FocusManager.instance.primaryFocus!;
}

void main() {
  for (final (label, size, recent) in [
    ('phone shelf', const Size(390, 844), false),
    ('wide shelf', const Size(1280, 900), false),
    ('wide Recent', const Size(1280, 900), true),
  ]) {
    testWidgets('library selection toggles rebuild only changed cards ($label)', (
      tester,
    ) async {
      final fx = await _open(tester, viewport: size);
      if (recent) {
        await _tap(tester, find.byKey(const ValueKey('library-side-recent')));
      }
      final items = recent ? [_a, _c] : [_a, _b, _c];
      final second = items[1];
      await _hold(tester, _a);
      expect(find.text('1 محدد'), findsOneWidget);
      for (final item in items) {
        expect(_card(item), findsOneWidget);
      }
      final rows = {for (final item in items) item.url: tester.element(_card(item))};
      final bounds = {for (final item in items) item.url: tester.getRect(_card(item))};
      final directions = {
        for (final item in items) item.url: Directionality.of(rows[item.url]!),
      };
      var allBuilds = 0;
      var changedBuilds = 0;
      final previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previous?.call(element, builtOnce);
        if (rows.containsValue(element)) allBuilds++;
        if (identical(element, rows[second.url])) changedBuilds++;
      };
      const toggles = 6;
      const baseline = bool.fromEnvironment('LIBRARY_SELECTION_ROW_BASELINE');
      final semantics = tester.ensureSemantics();
      try {
        for (var i = 0; i < toggles; i++) {
          await _tap(tester, _card(second));
          final selected = i.isEven;
          expect(find.text('${selected ? 2 : 1} محدد'), findsOneWidget);
          for (final item in items) {
            final card = _card(item);
            final expected = item == _a || (item == second && selected);
            expect(tester.widget<MultimediaCard>(card).selection, expected);
            expect(tester.getSemantics(card).flagsCollection.isSelected,
                expected ? Tristate.isTrue : Tristate.isFalse);
            expect(tester.element(card), same(rows[item.url]));
            expect(tester.getRect(card), bounds[item.url]);
            expect(Directionality.of(tester.element(card)), directions[item.url]);
          }
        }
        debugPrint('LIBRARY_SELECTION_ROWS scope=$label toggles=$toggles '
            'mounted=${rows.length} card_builds=$allBuilds changed=$changedBuilds');
        expect(allBuilds, baseline ? toggles * rows.length : toggles);
        expect(changedBuilds, toggles);
      } finally {
        debugOnRebuildDirtyWidget = previous;
        semantics.dispose();
      }
      await _tap(tester, _control(_all));
      expect(find.text('${items.length} محدد'), findsOneWidget);
      for (final item in items) {
        expect(tester.widget<MultimediaCard>(_card(item)).selection, isTrue);
      }
      await _tap(tester, _control(_all));
      expect(_control(_bar), findsNothing);
      for (final item in items) {
        expect(tester.widget<MultimediaCard>(_card(item)).selection, isNull);
      }
      // A new account must retire an active selection even if URLs match.
      await _hold(tester, _a);
      await _tap(tester, _card(second));
      fx.account.accountUid = 'fixture-b';
      fx.container.read(accountDataRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();
      expect(_control(_bar), findsNothing);
      for (final card in tester.widgetList<MultimediaCard>(find.byType(MultimediaCard))) {
        expect(card.selection, isNull);
      }
      expect(fx.shelves.removed, isEmpty);
      expect(fx.recent.removed, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('each successful Library selection hold emits one medium impact', (
    tester,
  ) async {
    await _open(tester);
    final haptics = recordHapticVibrations();
    await _hold(tester, _a);
    expect(tester.widget<MultimediaCard>(_card(_a)).selection, isTrue);
    expect(haptics, [nativeLongPressImpact]);

    await _hold(tester, _b);
    expect(tester.widget<MultimediaCard>(_card(_b)).selection, isTrue);
    expect(haptics, [nativeLongPressImpact, nativeLongPressImpact]);

    await _hold(tester, _a);
    expect(tester.widget<MultimediaCard>(_card(_a)).selection, isFalse);
    expect(haptics, List.filled(3, nativeLongPressImpact));
    expect(tester.takeException(), isNull);
  }, variant: _ios);

  for (final (label, locale, kind, item, shortcut, shifted) in [
    (
      'Context Menu',
      const Locale('en'),
      _anime,
      _a,
      LogicalKeyboardKey.contextMenu,
      false,
    ),
    ('Shift+F10', const Locale('ar'), _manga, _m, LogicalKeyboardKey.f10, true),
  ]) {
    testWidgets('Desktop Library keyboard selection — $label', (t) async {
      final fx = await _open(
        t,
        kind: kind,
        viewport: const Size(1280, 770),
        locale: locale,
        textScale: 1.65,
      );
      final poster = _card(item);
      final posterFocus = await _tabTo(t, poster);
      expect(_control(_bar), findsNothing);

      await t.sendKeyEvent(LogicalKeyboardKey.f10);
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.f10);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.f10);
      await t.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.pumpAndSettle();
      expect(_control(_bar), findsNothing);
      expect(FocusManager.instance.primaryFocus, same(posterFocus));

      Future<void> toggle({bool repeat = false}) async {
        if (shifted) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await t.sendKeyDownEvent(shortcut);
        if (repeat) {
          await t.pumpAndSettle();
          expect(t.widget<MultimediaCard>(poster).selection, isTrue);
          // The next event is a repeat of the same physical key, not another
          // discrete press; it must not reverse the first selection.
          await t.sendKeyRepeatEvent(shortcut);
        }
        await t.sendKeyUpEvent(shortcut);
        if (shifted) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await t.pumpAndSettle();
      }

      await toggle(repeat: true);
      expect(poster, findsOneWidget);
      expect(
        _control(_bar),
        findsOneWidget,
        reason: 'A discrete keyboard action must initiate bulk selection.',
      );
      expect(t.widget<MultimediaCard>(poster).selection, isTrue);
      expect(FocusManager.instance.primaryFocus, same(posterFocus));

      await toggle();
      expect(_control(_bar), findsNothing);
      expect(t.widget<MultimediaCard>(poster).selection, isNull);
      await toggle();
      expect(_control(_bar), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(_control(_bar), findsNothing);
      expect(FocusManager.instance.primaryFocus, same(posterFocus));
      expect(fx.shelves.removed, isEmpty);
      expect(t.takeException(), isNull);
    }, variant: const TargetPlatformVariant({TargetPlatform.windows}));
  }

  setUpAll(() async {
    if (debugShotDirectory() != null) await loadArabicSurfaceFonts();
  });

  testWidgets(
    'desktop Recent supports context selection and the normal Space toggle',
    (t) async {
      final fx = await _open(
        t,
        viewport: const Size(1280, 770),
        locale: const Locale('en'),
      );
      await _tabTo(t, find.byKey(const ValueKey('library-side-recent')));
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      final first = _card(_a);
      final second = _card(_c);
      await _tabTo(t, first);
      await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await t.pumpAndSettle();
      expect(t.widget<MultimediaCard>(first).selection, isTrue);
      expect(t.widget<MultimediaCard>(second).selection, isFalse);
      await _tabTo(t, second);
      await t.sendKeyEvent(LogicalKeyboardKey.space);
      await t.pumpAndSettle();
      expect(t.widget<MultimediaCard>(first).selection, isTrue);
      expect(t.widget<MultimediaCard>(second).selection, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(_control(_bar), findsNothing);
      expect(fx.recent.removed, isEmpty);
      expect(fx.shelves.removed, isEmpty);
      expect(t.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets(
    'narrow desktop enables shelf shortcuts but mixed Library search stays read-only',
    (t) async {
      final fx = await _open(t, viewport: const Size(780, 770));
      expect(find.byKey(const ValueKey('library-side-list')), findsOneWidget);
      final poster = _card(_a);
      await _tabTo(t, poster);
      await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await t.pumpAndSettle();
      expect(_control(_bar), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(_control(_bar), findsNothing);

      // Resize into the compact Library layout, where search mixes shelves.
      t.view.physicalSize = const Size(530, 770);
      await t.pumpAndSettle();
      final search = find.byKey(const ValueKey('library-search'));
      expect(search, findsOneWidget);
      await t.enterText(search, _a.title);
      await t.pump(const Duration(milliseconds: 510));
      await t.pumpAndSettle();
      final results = find.byKey(const ValueKey('library-grid-anime-search'));
      final matchingPoster = find.descendant(of: results, matching: poster);
      expect(matchingPoster, findsOneWidget);
      await _tabTo(t, matchingPoster);
      await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.f10);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.pumpAndSettle();
      expect(matchingPoster, findsOneWidget);
      expect(t.widget<MultimediaCard>(matchingPoster).selection, isNull);
      expect(_control(_bar), findsNothing);
      expect(fx.shelves.removed, isEmpty);
      expect(t.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets(
    'a phone long press selects without deleting, then scopes a batch',
    (tester) async {
      final fx = await _open(tester);
      final semantics = tester.ensureSemantics();
      try {
        await _hold(tester, _a);
        expect(_control(_bar).hitTestable(), findsOneWidget);
        expect(
          tester.getSemantics(_card(_a)).flagsCollection.isSelected,
          Tristate.isTrue,
        );
        expect(
          tester.getSemantics(_card(_b)).flagsCollection.isSelected,
          Tristate.isFalse,
        );
      } finally {
        semantics.dispose();
      }
      expect(fx.shelves.removed, isEmpty);

      await _tap(tester, _card(_b));
      expect(find.text('2 محدد'), findsOneWidget);
      await captureArabicSurface(tester, _ui, 'library-anime-selection');
      await _tap(tester, _control(_delete));
      expect(find.text(_confirmTitle), findsOneWidget);
      expect(find.text('عدد العناوين: 2'), findsOneWidget);
      expect(find.text('من «أشاهده حاليًا» فقط.'), findsOneWidget);
      expect(find.textContaining('تنزيلاتك'), findsNothing);
      await captureArabicSurface(tester, _ui, 'library-selection-confirmation');
      expect(fx.shelves.removed, isEmpty);
      await _tap(tester, find.widgetWithText(TextButton, 'إلغاء'));
      expect(find.text('2 محدد'), findsOneWidget);
      expect(fx.shelves.removed, isEmpty);
      await _tap(tester, _control(_delete));
      await _tap(tester, _confirm());
      expect(fx.shelves.removed, [
        (_anime, _watching, _a.url),
        (_anime, _watching, _b.url),
      ]);
      expect(fx.shelves.shelves[(_anime, _favorite)], [_a]);
      expect(_card(_c), findsOneWidget);
      expect(_control(_bar), findsNothing);
      await _verifySuccessAndDismiss(tester, fx.container);
      expect(tester.takeException(), isNull);
    },
    variant: _ios,
  );

  testWidgets(
    'the English removal prompt uses the visible shelf and the title',
    (tester) async {
      final fx = await _open(tester, locale: const Locale('en'));
      expect(find.text('Watching 3'), findsOneWidget);
      await _hold(tester, _a);
      await _tap(tester, _control(_delete));
      final dialog = find.byType(AlertDialog);
      expect(find.text('Remove this title?'), findsOneWidget);
      expect(
        find.descendant(of: dialog, matching: find.text(_a.title)),
        findsOneWidget,
      );
      expect(find.text('From “Watching” only.'), findsOneWidget);
      expect(find.textContaining('downloads'), findsNothing);
      await _tap(tester, find.widgetWithText(TextButton, 'Cancel'));
      expect(fx.shelves.removed, isEmpty);
      expect(_control(_bar), findsOneWidget);
    },
    variant: _ios,
  );

  testWidgets(
    'manga selection covers all loaded titles and Escape cancels it',
    (tester) async {
      final fx = await _open(tester, kind: _manga, hasMore: true);
      await _hold(tester, _m);
      expect(find.byTooltip('تحديد كل العناوين المعروضة'), findsOneWidget);
      await _tap(tester, _control(_all));
      expect(find.text('2 محدد'), findsOneWidget);
      await captureArabicSurface(tester, _ui, 'library-manga-selection');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(_control(_bar), findsNothing);
      expect(fx.shelves.removed, isEmpty);
      await _hold(tester, _n);
      await _tap(tester, _control(_all));
      await _tap(tester, _control(_delete));
      expect(find.text('من «أقرأها حاليًا» فقط.'), findsOneWidget);
      expect(find.text('عدد العناوين: 2'), findsOneWidget);
      await _tap(tester, _confirm());
      expect(
        fx.shelves.removed,
        unorderedEquals([
          (_manga, _watching, _m.url),
          (_manga, _watching, _n.url),
        ]),
      );
      expect(fx.shelves.shelves[(_anime, _watching)], [_a, _b, _c]);
      await _verifySuccessAndDismiss(tester, fx.container);
      expect(tester.takeException(), isNull);
    },
    variant: _ios,
  );

  testWidgets('Recent watch removes only the reviewed history entries', (
    tester,
  ) async {
    final fx = await _open(tester);
    await tester.ensureVisible(_tab('recent'));
    await _tap(tester, _tab('recent'));
    await _hold(tester, _a);
    await _tap(tester, _control(_all));
    expect(find.text('2 محدد'), findsOneWidget);
    await captureArabicSurface(tester, _ui, 'library-recent-watch-selection');
    await _tap(tester, _control(_delete));
    expect(find.text('من «آخر المشاهدات» فقط.'), findsOneWidget);
    await _tap(tester, _confirm());
    expect(fx.recent.removed, [_a.url, _c.url]);
    expect(fx.container.read(watchHistoryProvider).map((e) => e.item), [
      _m,
      _n,
    ]);
    expect(fx.shelves.shelves[(_anime, _watching)], [_a, _b, _c]);
    await _verifySuccessAndDismiss(tester, fx.container);
    expect(tester.takeException(), isNull);
  }, variant: _ios);

  testWidgets('phone shelf changes clear selection for a shared poster', (
    tester,
  ) async {
    final fx = await _open(tester);
    await _hold(tester, _a);
    expect(_control(_bar).hitTestable(), findsOneWidget);

    await tester.ensureVisible(_tab('favorite'));
    await _tap(tester, _tab('favorite'));
    expect(_control(_bar), findsNothing);
    await _hold(tester, _a);
    expect(_control(_bar).hitTestable(), findsOneWidget);

    await tester.ensureVisible(_tab('watching'));
    await _tap(tester, _tab('watching'));
    expect(_control(_bar), findsNothing);
    expect(fx.shelves.removed, isEmpty);
    expect(tester.takeException(), isNull);
  }, variant: _ios);

  testWidgets('desktop large type: switching shelves clears selection', (
    tester,
  ) async {
    final fx = await _open(
      tester,
      viewport: const Size(1280, 770),
      textScale: 1.65,
    );
    await _hold(tester, _a);
    expect(find.text('1 محدد'), findsOneWidget);
    final watching = find.byKey(const ValueKey('library-side-recent'));
    await tester.ensureVisible(watching);
    await _tap(tester, watching);
    expect(_control(_bar), findsNothing);
    expect(fx.shelves.removed, isEmpty);

    final reading = find.byKey(const ValueKey('library-side-manga-recent'));
    // The title can be outside the mounted sidebar rows at large text sizes.
    await tester.scrollUntilVisible(
      reading,
      200,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('library-side-list')),
        matching: find.byType(Scrollable),
      ),
    );
    await _tap(tester, reading);
    await _hold(tester, _m);
    expect(find.text('1 محدد'), findsOneWidget);
    expect(_control(_clear).hitTestable(), findsOneWidget);
    await captureArabicSurface(tester, _ui, 'library-desktop-recent-read');
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    expect(await navigator.maybePop(), isTrue);
    await tester.pumpAndSettle();
    expect(_control(_bar), findsNothing);
    expect(fx.recent.removed, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('confirmation cannot delete another account’s same title', (
    tester,
  ) async {
    final fx = await _open(tester);
    await _hold(tester, _a);
    await _tap(tester, _control(_delete));
    expect(find.text('حذف هذا العنوان؟'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text(_a.title),
      ),
      findsOneWidget,
    );
    fx.account.accountUid = 'fixture-b';
    fx.container.read(accountDataRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();
    await _tap(tester, _confirm());
    expect(fx.shelves.removed, isEmpty);
    expect(_control(_bar), findsNothing);
    expect(_card(_a), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an arrival during confirmation is not added to a batch', (
    tester,
  ) async {
    final fx = await _open(tester);
    await _hold(tester, _a);
    await _tap(tester, _control(_all));
    await _tap(tester, _control(_delete));
    final arrival = _item('نجمة جديدة', 'arrival', _anime);
    fx.shelves.shelves[(_anime, _watching)] = [arrival, _a, _b, _c];
    fx.shelves.publish();
    await tester.pumpAndSettle();
    await _tap(tester, _confirm());
    expect(fx.shelves.shelves[(_anime, _watching)], [arrival]);
    expect(fx.shelves.removed.map((row) => row.$3), [_a.url, _b.url, _c.url]);
    expect(_card(arrival), findsOneWidget);
    await _verifySuccessAndDismiss(tester, fx.container);
    expect(tester.takeException(), isNull);
  });
}
