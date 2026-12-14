import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/anime3rb_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/witanime_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/library_lists.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_screen.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/features/library/presentation/widgets/library_phone_shelves.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/shared/widgets/catalog_page.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
// Match the application's Material compatibility import.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';

part 'library_recent_flight_cases.dart';
part 'library_shelf_access_cases.dart';

const _sort = 'library_shelves_sort';
const _hidden = 'library_shelves_hidden';
const _hideEmpty = 'library_shelves_hide_empty';
const _error = 'تعذّر حفظ التصفية. أعد اختيار الإعداد للمحاولة مجددًا.';
const _saving = 'جارٍ حفظ التصفية…';
const _frame = ValueKey('filter-preview');
const _phone = Size(390, 844);
const _wide = Size(1120, 830);

// Drive the real phone and wide Library filters with a controlled local box.
// No account, external catalog, media, or network operation is involved.
class _Store extends MemoryStorageService {
  final writes = <(String, String?)>[];
  final waits = <String, Completer<void>>{};
  final fail = <String>{};
  Completer<void> hold(String key) {
    final gate = Completer<void>();
    waits[key] = gate;
    return gate;
  }

  @override
  Future<void> setString(String key, String? value) async {
    writes.add((key, value));
    final gate = waits.remove(key);
    if (gate != null) await gate.future;
    if (fail.remove(key)) throw StateError('fixture-store-unavailable');
    await super.setString(key, value);
  }

  LibraryShelfPrefs readBack() {
    final prefs = LibraryShelfPrefs(this);
    addTearDown(prefs.dispose);
    return prefs;
  }
}

class _Guest extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

class _LocalAccount extends Fake implements AnimeWitcherAccountService {
  @override
  bool get isSignedIn => false;
  @override
  String? get accountUid => null;
  @override
  bool get hasRestorableSession => false;
  @override
  Future<AnimeWitcherAccountSnapshot> restoreCachedSession() async =>
      const AnimeWitcherAccountSnapshot();
}

class _History extends WatchHistory {
  @override
  List<HistoryItem> build() => const [];
  @override
  Future<void> refreshFromServer() async {}
}

class _Shelves extends Library {
  @override
  LibraryState build() =>
      const LibraryEmpty(LibraryCategory.watching, LibraryMediaKind.anime);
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
    state = LibraryEmpty(category, mediaKind);
  }

  @override
  Future<void> selectMediaKind(LibraryMediaKind mediaKind) =>
      select(mediaKind, state.category);
  @override
  List<MultimediaItem> itemsForCategory(
    LibraryMediaKind kind,
    LibraryCategory category,
  ) => const [];
  @override
  Map<LibraryCategory, List<MultimediaItem>> itemsForSearchShelves(
    LibraryMediaKind kind,
    Iterable<LibraryCategory> categories,
  ) => {for (final category in categories) category: const []};
  @override
  Map<LibraryCategory, int?> categoryCountsFor(
    LibraryMediaKind kind,
    Iterable<LibraryCategory> categories,
  ) => {
    for (final category in categories)
      category: category == LibraryCategory.watching ? 1 : 0,
  };
  @override
  Map<LibraryMediaKind, Map<LibraryCategory, int?>> categoryCounts({
    required bool witanimeAnime,
  }) => {
    for (final kind in LibraryMediaKind.values)
      kind: categoryCountsFor(kind, LibraryCategory.values),
  };
  @override
  LibraryShelfPageInfo pageInfo(
    LibraryMediaKind kind,
    LibraryCategory category, {
    int? loadedLocalCount,
  }) => const LibraryShelfPageInfo(
    loaded: 0,
    hasMore: false,
    loading: false,
    total: 0,
  );
}

// Also exercise the real LibraryScreen → active tab → paging callback;
// page data and completion are local, no account or transport is touched.
class _HeldPages extends _Shelves {
  final requests = <(LibraryMediaKind, LibraryCategory)>[];
  final waits = <LibraryCategory, Completer<void>>{};

  @override
  LibraryShelfPageInfo pageInfo(
    LibraryMediaKind kind,
    LibraryCategory category, {
    int? loadedLocalCount,
  }) => const LibraryShelfPageInfo(
    loaded: 0,
    hasMore: true,
    loading: false,
    total: 3,
  );

  @override
  Future<void> loadNextPage({
    required LibraryMediaKind mediaKind,
    required LibraryCategory category,
  }) async {
    requests.add((mediaKind, category));
    await waits.putIfAbsent(category, Completer<void>.new).future;
  }
}

class _CachedPage extends _HeldPages {
  _CachedPage({this.retry = false});
  final bool retry;
  final cached = [
    MultimediaItem(title: 'القمر', url: 'https://shelf.test/1', posterUrl: ''),
  ];

  @override
  LibraryState build() =>
      LibrarySuccess(cached, LibraryCategory.watching, LibraryMediaKind.anime);

  @override
  List<MultimediaItem> itemsForCategory(
    LibraryMediaKind kind,
    LibraryCategory category,
  ) => cached;

  @override
  LibraryShelfPageInfo pageInfo(
    LibraryMediaKind kind,
    LibraryCategory category, {
    int? loadedLocalCount,
  }) => LibraryShelfPageInfo(
    loaded: 1,
    total: 1200,
    hasMore: true,
    loading: false,
    loadFailed: retry,
  );

  Completer<void> get wait => waits[LibraryCategory.watching]!;
}

final _panel = find.byType(LibraryFilterPanel);
final _empty = find.byKey(const ValueKey('library-filter-hide-empty'));
final _favorites = find.byKey(const ValueKey('library-filter-favorite'));
final _recent = find.byKey(const ValueKey('library-filter-recent'));
final _done = find.byKey(const ValueKey('library-filter-completed'));
Finder _choice(String name) => find.widgetWithText(ChoiceChip, name);
Future<void> _tap(WidgetTester t, Finder finder) async {
  await t.ensureVisible(finder);
  await t.pumpAndSettle();
  await t.tap(finder.hitTestable());
  await t.pumpAndSettle();
}

Future<void> _open(WidgetTester t, {bool wide = false}) async {
  await _tap(
    t,
    find.byKey(ValueKey(wide ? 'library-side-filter' : 'library-filter')),
  );
  expect(_panel, findsOneWidget);
}

Future<void> _close(WidgetTester t) async {
  Navigator.of(t.element(_panel)).pop();
  await t.pumpAndSettle();
}

Future<_Store> _route(
  WidgetTester t, {
  _Store? store,
  Size size = _phone,
  double scale = 1,
  bool open = true,
  bool reduced = false,
  bool light = false,
  ValueNotifier<bool>? branch,
  _Shelves? library,
  _History? history,
  _LocalAccount? account,
  _GateAccount? gate,
  ValueNotifier<bool>? foreground,
}) async {
  final box = store ?? _Store();
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  final theme = light
      ? AppTheme.createLightTheme(null)
      : AppTheme.createDarkTheme(null);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountServiceProvider.overrideWithValue(
          account ?? _LocalAccount(),
        ),
        animeWitcherAccountControllerProvider.overrideWith(
          () => gate ?? _Guest(),
        ),
        if (gate != null) ...[
          anime3rbAccountServiceProvider.overrideWith((ref) {
            final auth = _NoAnime3rb();
            ref.onDispose(auth.dispose);
            return auth;
          }),
          witanimeAccountServiceProvider.overrideWith((ref) {
            final auth = _NoWitanime();
            ref.onDispose(auth.dispose);
            return auth;
          }),
        ],
        storageServiceProvider.overrideWithValue(box),
        activeProviderProvider.overrideWithValue(null),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
        libraryProvider.overrideWith(() => library ?? _Shelves()),
        watchHistoryProvider.overrideWith(() => history ?? _History()),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        debugShowCheckedModeBanner: false,
        theme: theme.copyWith(
          platform: TargetPlatform.iOS,
          chipTheme: theme.chipTheme.copyWith(
            labelStyle: theme.chipTheme.labelStyle?.copyWith(
              fontFamily: AppTheme.appFontFamily,
            ),
            secondaryLabelStyle: theme.chipTheme.secondaryLabelStyle?.copyWith(
              fontFamily: AppTheme.appFontFamily,
            ),
          ),
        ),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: RepaintBoundary(
            key: _frame,
            child: ColoredBox(
              color: theme.scaffoldBackgroundColor,
              child: child!,
            ),
          ),
        ),
        home: foreground != null
            ? ValueListenableBuilder<bool>(
                valueListenable: foreground,
                builder: (_, visible, child) =>
                    TickerMode(enabled: visible, child: child!),
                child: const LibraryScreen(),
              )
            : branch == null
            ? const LibraryScreen()
            : ValueListenableBuilder<bool>(
                valueListenable: branch,
                builder: (_, shown, _) => shown
                    ? const LibraryScreen()
                    : const Scaffold(body: Text('وجهة جديدة')),
              ),
      ),
    ),
  );
  await t.pumpAndSettle();
  if (open) await _open(t, wide: size == _wide);
  return box;
}

void main() {
  setUpAll(loadArabicSurfaceFonts);
  _shelfAccessCases();
  _recentFlightCases();
  group('Local shelf filter', () {
    testWidgets('A late Name save cannot replace a newer Year on restart', (
      t,
    ) async {
      final box = await _route(t);
      final gate = box.hold(_sort);
      await _tap(t, _choice('الاسم'));
      await _tap(t, _choice('السنة'));
      expect(t.widget<ChoiceChip>(_choice('السنة')).selected, isTrue);
      gate.complete();
      await t.pumpAndSettle();
      expect(box.readBack().sort, LibrarySort.year);
      expect(box.writes, [(_sort, 'name'), (_sort, 'year')]);
    });
    testWidgets(
      'Three reversals during one write collapse into the latest hide-empty choice',
      (t) async {
        final box = await _route(t);
        final gate = box.hold(_hideEmpty);
        for (var i = 0; i < 3; i++) {
          await _tap(t, _empty);
        }
        gate.complete();
        await t.pumpAndSettle();
        expect(box.readBack().hideEmpty, isTrue);
        expect(box.writes, [(_hideEmpty, 'true')]);
      },
    );
    testWidgets(
      'A slow visibility write cannot resurrect the last two hidden categories',
      (t) async {
        final box = await _route(
          t,
          store: _Store()..settings[_hidden] = 'unlisted',
        );
        final gate = box.hold(_hidden);
        await _tap(t, _favorites);
        await _tap(t, _done);
        await _tap(t, _recent);
        gate.complete();
        await t.pumpAndSettle();
        final prefs = box.readBack();
        expect(prefs.shows(LibraryCategory.completed), isFalse);
        expect(prefs.shows(LibraryCategory.favorite), isFalse);
        expect(prefs.showsRecent(), isFalse);
        expect(box.getString(_hidden)!.split(','), contains('unlisted'));
        expect(box.writes, hasLength(2));
      },
    );
    testWidgets(
      'A blocked sort key does not delay a visibility or hide-empty write',
      (t) async {
        final box = await _route(t);
        final gate = box.hold(_sort);
        await _tap(t, _choice('الاسم'));
        await _tap(t, _favorites);
        await _tap(t, _empty);
        expect(box.getString(_sort), isNull);
        expect(box.getString(_hidden), 'favorite');
        expect(box.getString(_hideEmpty), 'true');
        gate.complete();
        await t.pumpAndSettle();
        expect(box.readBack().sort, LibrarySort.name);
      },
    );
    testWidgets(
      'An old sort failure is silent once a newer desired sort succeeds',
      (t) async {
        final box = await _route(t);
        final gate = box.hold(_sort);
        await _tap(t, _choice('السنة'));
        await _tap(t, _choice('الاسم'));
        gate.completeError(StateError('fixture interrupted'));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(box.readBack().sort, LibrarySort.name);
        expect(t.widget<ChoiceChip>(_choice('الاسم')).selected, isTrue);
        expect(find.text(_error), findsNothing);
      },
    );
    testWidgets(
      'A failed sort reverts to the last acknowledged value and can be retried',
      (t) async {
        final box = await _route(t);
        await _tap(t, _choice('الاسم'));
        box.fail.add(_sort);
        await _tap(t, _choice('السنة'));
        expect(t.takeException(), isNull);
        expect(t.widget<ChoiceChip>(_choice('الاسم')).selected, isTrue);
        expect(box.readBack().sort, LibrarySort.name);
        expect(find.text(_error), findsOneWidget);
        await _tap(t, _choice('السنة'));
        expect(find.text(_error), findsNothing);
        expect(box.readBack().sort, LibrarySort.year);
      },
    );
    testWidgets(
      'An unsuccessful Favorites toggle returns its shelf and a retry removes it',
      (t) async {
        final box = await _route(t);
        box.fail.add(_hidden);
        await _tap(t, _favorites);
        expect(t.takeException(), isNull);
        expect(t.widget<FilterChip>(_favorites).selected, isTrue);
        expect(find.text(_error), findsOneWidget);
        expect(box.readBack().shows(LibraryCategory.favorite), isTrue);
        await _tap(t, _favorites);
        await _close(t);
        await _open(t);
        expect(t.widget<FilterChip>(_favorites).selected, isFalse);
        expect(box.readBack().shows(LibraryCategory.favorite), isFalse);
      },
    );
    testWidgets(
      'A corrupt saved list field does not prevent other valid preferences from loading',
      (t) async {
        final box = _Store()
          ..settings.addAll({
            _hidden: {'damaged': true},
            _sort: 'year',
            _hideEmpty: 'true',
          });
        await _route(t, store: box);
        expect(t.takeException(), isNull);
        expect(t.widget<ChoiceChip>(_choice('السنة')).selected, isTrue);
        expect(t.widget<SwitchListTile>(_empty).value, isTrue);
        expect(t.widget<FilterChip>(_favorites).selected, isTrue);
        expect(box.writes, isEmpty);
      },
    );
    testWidgets(
      'Restored comma-separated visibility ignores delimiter whitespace without rewriting storage',
      (t) async {
        final box = await _route(
          t,
          store: _Store()
            ..settings[_hidden] = ' recent, ,favorite , completed ',
        );
        expect(t.widget<FilterChip>(_favorites).selected, isFalse);
        expect(t.widget<FilterChip>(_done).selected, isFalse);
        expect(t.widget<FilterChip>(_recent).selected, isFalse);
        expect(box.writes, isEmpty);
      },
    );
    testWidgets(
      'Redundant semantic confirmations cause no storage writes or shelf rebuilds',
      (t) async {
        final box = await _route(t);
        final prefs = t.widget<LibraryFilterPanel>(_panel).prefs;
        var changes = 0;
        prefs.addListener(() => changes++);
        t.widget<FilterChip>(_favorites).onSelected!(true);
        t.widget<SwitchListTile>(_empty).onChanged!(false);
        t.widget<ChoiceChip>(_choice('آخر إضافة')).onSelected!(true);
        await t.pumpAndSettle();
        expect(box.writes, isEmpty);
        expect(changes, 0);
      },
    );
    testWidgets(
      'An outgoing mobile chip is inert during the close transition',
      (t) async {
        final box = await _route(t);
        final old = t.widget<ChoiceChip>(_choice('السنة')).onSelected!;
        Navigator.of(t.element(_panel)).pop();
        old(true);
        await t.pumpAndSettle();
        expect(box.writes, isEmpty);
        expect(box.readBack().sort, LibrarySort.added);
      },
    );
    testWidgets(
      'A phone visibility command expires when the wide filter takes ownership',
      (t) async {
        final box = await _route(t);
        final old = t.widget<FilterChip>(_favorites).onSelected!;
        t.view.physicalSize = _wide;
        await t.pumpAndSettle();
        await _open(t, wide: true);
        old(false);
        await t.pumpAndSettle();
        expect(box.writes, isEmpty);
        expect(t.widget<FilterChip>(_favorites).selected, isTrue);
      },
    );
    testWidgets('A covered wide filter cannot silently enable Hide Empty', (
      t,
    ) async {
      final box = await _route(t, size: _wide);
      final old = t.widget<SwitchListTile>(_empty).onChanged!;
      final nav = Navigator.of(t.element(_panel));
      unawaited(
        nav.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('صفحة أخرى')),
          ),
        ),
      );
      await t.pumpAndSettle();
      old(true);
      await t.pumpAndSettle();
      expect(box.writes, isEmpty);
      nav.pop();
      await t.pumpAndSettle();
      expect(t.widget<SwitchListTile>(_empty).value, isFalse);
    });
    testWidgets(
      'A pending save is announced once without blocking the other controls',
      (t) async {
        final box = await _route(t);
        final gate = box.hold(_sort);
        await _tap(t, _choice('السنة'));
        await captureArabicSurface(t, _frame, 'shelf-filter-saving');
        final pending = find.text(_saving).evaluate().length;
        final live = find
            .ancestor(
              of: find.text(_saving),
              matching: find.byWidgetPredicate(
                (w) => w is Semantics && w.properties.liveRegion == true,
              ),
            )
            .evaluate()
            .length;
        expect(t.widget<FilterChip>(_favorites).onSelected, isNotNull);
        gate.complete();
        await t.pumpAndSettle();
        expect(pending, 1);
        expect(live, greaterThan(0));
        expect(find.text(_saving), findsNothing);
      },
    );
    testWidgets(
      'A failure arriving after dismissal is visible when the filter reopens',
      (t) async {
        final box = await _route(t);
        final gate = box.hold(_hideEmpty);
        await _tap(t, _empty);
        await _close(t);
        gate.completeError(StateError('fixture write interrupted'));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.text(_error), findsNothing);
        await _open(t);
        expect(find.text(_error), findsOneWidget);
        expect(t.widget<SwitchListTile>(_empty).value, isFalse);
        await _tap(t, _empty);
        expect(find.text(_error), findsNothing);
        expect(box.readBack().hideEmpty, isTrue);
      },
    );
    testWidgets(
      'An accepted visibility edit survives a full Library teardown while saving',
      (t) async {
        final box = await _route(t);
        final gate = box.hold(_hidden);
        await _tap(t, _recent);
        await _tap(t, _done);
        await t.pumpWidget(const SizedBox.shrink());
        await t.pumpAndSettle();
        gate.complete();
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        final prefs = box.readBack();
        expect(prefs.showsRecent(), isFalse);
        expect(prefs.shows(LibraryCategory.completed), isFalse);
      },
    );
    testWidgets(
      'A successful independent field cannot erase a different unsaved setting',
      (t) async {
        final box = await _route(t);
        box.fail.add(_hidden);
        await _tap(t, _favorites);
        await _tap(t, _choice('السنة'));
        expect(t.takeException(), isNull);
        expect(find.text(_error), findsOneWidget);
        expect(box.readBack().sort, LibrarySort.year);
        expect(t.widget<FilterChip>(_favorites).selected, isTrue);
        await _tap(t, _favorites);
        expect(find.text(_error), findsNothing);
      },
    );
    testWidgets(
      'Wide Hide Empty failure restores the switch and its empty sidebar destinations',
      (t) async {
        final box = await _route(t, size: _wide);
        box.fail.add(_hideEmpty);
        await _tap(t, _empty);
        expect(t.takeException(), isNull);
        expect(t.widget<SwitchListTile>(_empty).value, isFalse);
        expect(find.text(_error), findsOneWidget);
        await _close(t);
        expect(
          find.byKey(const ValueKey('library-side-anime-favorite')),
          findsOneWidget,
        );
        expect(box.readBack().hideEmpty, isFalse);
      },
    );
    testWidgets(
      'A narrow enlarged phone keeps the active visibility control reachable while saving',
      (t) async {
        final box = await _route(t, size: const Size(320, 530), scale: 2);
        final gate = box.hold(_hideEmpty);
        await _tap(t, _empty);
        await t.ensureVisible(_empty);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(_empty.hitTestable(), findsOneWidget);
        expect(t.widget<SwitchListTile>(_empty).value, isTrue);
        gate.complete();
        await t.pumpAndSettle();
        expect(box.readBack().hideEmpty, isTrue);
      },
    );
  });
  group('Library shelf navigation', () {
    final side = find.byKey(const ValueKey('library-side-list'));
    final current = find.byKey(const ValueKey('library-side-anime-watching'));
    final saved = find.byKey(const ValueKey('library-side-anime-pinned'));
    final fav = find.byKey(const ValueKey('library-side-anime-favorite'));
    final pane = find.byKey(const ValueKey('library-pane-title'));
    final filter = find.byKey(const ValueKey('library-side-filter'));
    final phoneFilter = find.byKey(const ValueKey('library-filter'));
    final title = find.text('أرغب بمشاهدته');
    Finder inRow(Finder row, String label) =>
        find.descendant(of: row, matching: find.text(label));
    Finder action(Finder row) =>
        find.descendant(of: row, matching: find.byType(InkWell));
    Color foreground(WidgetTester t, Finder text) =>
        t.renderObject<RenderParagraph>(text).text.style!.color!;
    double ratio(Color fg, Color bg) {
      final a = Color.alphaBlend(fg, bg).computeLuminance();
      final b = bg.computeLuminance();
      return a > b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
    }

    Color surface(WidgetTester t) =>
        Theme.of(t.element(find.byType(LibraryScreen))).colorScheme.surface;
    Future<NavigatorState> cover(WidgetTester t) async {
      final nav = Navigator.of(t.element(find.byType(LibraryScreen)));
      unawaited(
        nav.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('صفحة أخرى')),
          ),
        ),
      );
      await t.pumpAndSettle();
      return nav;
    }

    testWidgets(
      'A full Arabic name remains visible alongside the count in the enlarged wide list',
      (t) async {
        await _route(t, size: const Size(760, 830), scale: 2, open: false);
        await t.ensureVisible(saved);
        await t.pumpAndSettle();
        await captureArabicSurface(t, _frame, 'shelf-wide-enlarged');
        final label = t.renderObject<RenderParagraph>(title);
        expect(label.didExceedMaxLines, isFalse);
        final count = inRow(saved, '0');
        expect(t.getRect(title).overlaps(t.getRect(count)), isFalse);
        await _tap(t, saved);
        expect(t.widget<Text>(pane).data, 'أنمي · أرغب بمشاهدته');
      },
    );
    testWidgets(
      'The hit area for a shelf reaches 48 points and its outer corner changes destination',
      (t) async {
        await _route(t, size: _wide, open: false);
        final hit = t.getRect(action(saved));
        expect(hit.height, greaterThanOrEqualTo(kMinInteractiveDimension));
        await t.tapAt(hit.topRight + const Offset(-5, 5));
        await t.pumpAndSettle();
        expect(t.widget<Text>(pane).data, 'أنمي · أرغب بمشاهدته');
      },
    );
    testWidgets(
      'Voice navigation announces a shelf and count once without losing selection',
      (t) async {
        await _route(t, size: _wide, open: false);
        final row = t.getSemantics(action(current));
        expect('أشاهده حاليًا'.allMatches(row.label), hasLength(1));
        expect('1'.allMatches(row.label), hasLength(1));
        expect(row.flagsCollection.isSelected, ui.Tristate.isTrue);
        expect(
          row.getSemanticsData().hasAction(ui.SemanticsAction.tap),
          isTrue,
        );
      },
    );
    testWidgets(
      'Reduced motion disables both wide selection effects and preserves the shelf switch',
      (t) async {
        await _route(t, size: _wide, open: false, reduced: true);
        final effects = t.widgetList<AnimatedContainer>(
          find.descendant(
            of: current,
            matching: find.byType(AnimatedContainer),
          ),
        );
        expect(effects.map((e) => e.duration), [Duration.zero, Duration.zero]);
        await _tap(t, fav);
        expect(t.widget<Text>(pane).data, 'أنمي · المفضلة');
      },
    );
    testWidgets(
      'Enlarged narrow tablet pane gives the wrapped title its entire line box',
      (t) async {
        await _route(t, size: const Size(630, 800), scale: 2, open: false);
        await _tap(t, saved);
        await captureArabicSurface(t, _frame, 'shelf-tablet-heading');
        final heading = t.renderObject<RenderParagraph>(pane);
        expect(
          heading.size.height,
          greaterThanOrEqualTo(
            heading.getMaxIntrinsicHeight(heading.size.width) - .5,
          ),
        );
        expect(t.takeException(), isNull);
      },
    );
    testWidgets(
      'Switching shelves gives the selected content pane a navigable spoken heading',
      (t) async {
        await _route(t, size: _wide, open: false);
        await _tap(t, saved);
        final selected = t.getSemantics(pane);
        expect(selected.flagsCollection.isHeader, isTrue);
        expect(selected.label, 'أنمي · أرغب بمشاهدته');
      },
    );
    testWidgets(
      'Light sidebar selected badge remains readable on top of its actual active tint',
      (t) async {
        await _route(t, size: _wide, open: false, light: true);
        final box = t.widget<AnimatedContainer>(
          find
              .descendant(of: current, matching: find.byType(AnimatedContainer))
              .first,
        );
        final bg = Color.alphaBlend(
          (box.decoration! as BoxDecoration).color!,
          surface(t),
        );
        final fg = foreground(t, inRow(current, '1'));
        expect(ratio(fg, bg), greaterThanOrEqualTo(4.5));
      },
    );
    testWidgets(
      'Small light section names reach text contrast even after their alpha is composited',
      (t) async {
        await _route(t, size: _wide, open: false, light: true);
        final selector = inRow(side, 'أنمي');
        expect(
          ratio(foreground(t, selector), surface(t)),
          greaterThanOrEqualTo(4.5),
        );
      },
    );
    testWidgets(
      'The light wide filter glyph is distinguishable and opens the dialog',
      (t) async {
        await _route(t, size: _wide, open: false, light: true);
        final glyph = t.widget<Icon>(
          find.descendant(of: filter, matching: find.byType(Icon)),
        );
        expect(ratio(glyph.color!, surface(t)), greaterThanOrEqualTo(3.0));
        await _open(t, wide: true);
      },
    );
    testWidgets(
      'On a phone the selected light shelf label and underline stand apart from the app bar',
      (t) async {
        await _route(t, open: false, light: true);
        final tabs = t.widget<TabBar>(find.byType(TabBar));
        expect(ratio(tabs.labelColor!, surface(t)), greaterThanOrEqualTo(4.5));
        expect(
          ratio(tabs.indicatorColor!, surface(t)),
          greaterThanOrEqualTo(3),
        );
        await _tap(t, find.byKey(const ValueKey('library-list-tab-favorite')));
        expect(t.widget<TabBar>(find.byType(TabBar)).controller!.index, 1);
      },
    );
    testWidgets(
      'The phone light filter affordance is visible without relying on its tooltip',
      (t) async {
        await _route(t, open: false, light: true);
        final glyph = t.widget<Icon>(
          find.descendant(of: phoneFilter, matching: find.byType(Icon)),
        );
        expect(ratio(glyph.color!, surface(t)), greaterThanOrEqualTo(3.0));
        await _open(t);
      },
    );
    testWidgets(
      'Selected light filter choices are readable after moving from Anime to Manga',
      (t) async {
        await _route(t, light: true);
        await _tap(t, _choice('مانجا'));
        await captureArabicSurface(t, _frame, 'shelf-light-choices');
        final choice = _choice('مانجا');
        final theme = ChipTheme.of(t.element(choice));
        final bg = Color.alphaBlend(theme.secondarySelectedColor!, surface(t));
        final fg = foreground(t, inRow(choice, 'مانجا'));
        expect(ratio(fg, bg), greaterThanOrEqualTo(4.5));
        expect(_recent, findsOneWidget);
        expect(inRow(_recent, 'آخر القراءة'), findsOneWidget);
      },
    );
    testWidgets(
      'The visible light archived shelf checkmark contrasts against the selected chip',
      (t) async {
        await _route(t, light: true);
        final chip = t.widget<FilterChip>(_done);
        final theme = ChipTheme.of(t.element(_done));
        final bg = Color.alphaBlend(
          chip.selectedColor ?? theme.selectedColor!,
          surface(t),
        );
        final fg = chip.checkmarkColor ?? theme.checkmarkColor!;
        expect(ratio(fg, bg), greaterThanOrEqualTo(3));
        await _tap(t, _done);
        expect(t.widget<FilterChip>(_done).selected, isFalse);
      },
    );
    testWidgets(
      'Light pending feedback remains legible while the settings write is held',
      (t) async {
        final box = await _route(t, light: true);
        final gate = box.hold(_sort);
        await _tap(t, _choice('السنة'));
        final value = ratio(foreground(t, find.text(_saving)), surface(t));
        gate.complete();
        await t.pumpAndSettle();
        expect(value, greaterThanOrEqualTo(4.5));
      },
    );
    testWidgets(
      'Dark mode retains its original brand accent and animated wide selection',
      (t) async {
        await _route(t, size: _wide, open: false);
        expect(foreground(t, inRow(current, '1')), AppTheme.animeWitcherAccent);
        final effects = t.widgetList<AnimatedContainer>(
          find.descendant(
            of: current,
            matching: find.byType(AnimatedContainer),
          ),
        );
        expect(effects.map((e) => e.duration), [
          const Duration(milliseconds: 130),
          const Duration(milliseconds: 130),
        ]);
        await _tap(t, saved);
        expect(t.widget<Text>(pane).data, 'أنمي · أرغب بمشاهدته');
      },
    );
    testWidgets(
      'A covered sidebar cannot navigate to another shelf in the background',
      (t) async {
        await _route(t, size: _wide, open: false);
        final stale = t.widget<InkWell>(action(saved)).onTap!;
        final nav = await cover(t);
        stale();
        await t.pumpAndSettle();
        nav.pop();
        await t.pumpAndSettle();
        expect(t.widget<Text>(pane).data, 'أنمي · أشاهده حاليًا');
        await _tap(t, saved);
        expect(t.widget<Text>(pane).data, 'أنمي · أرغب بمشاهدته');
      },
    );
    testWidgets(
      'The outgoing wide filter button cannot put a dialog over a new route',
      (t) async {
        await _route(t, size: _wide, open: false);
        final stale = t.widget<IconButton>(filter).onPressed!;
        final nav = await cover(t);
        stale();
        await t.pumpAndSettle();
        expect(_panel, findsNothing);
        nav.pop();
        await t.pumpAndSettle();
        await _open(t, wide: true);
      },
    );
    testWidgets(
      'The old handset filter cannot unfocus a foreground page or open over it',
      (t) async {
        await _route(t, open: false);
        final stale = t.widget<IconButton>(phoneFilter).onPressed!;
        final nav = await cover(t);
        stale();
        await t.pumpAndSettle();
        expect(_panel, findsNothing);
        nav.pop();
        await t.pumpAndSettle();
        await _open(t);
      },
    );
    testWidgets(
      'A tablet filter cannot reopen from a replaced wide layout after resize',
      (t) async {
        await _route(t, size: _wide, open: false);
        final stale = t.widget<IconButton>(filter).onPressed!;
        t.view.physicalSize = _phone;
        await t.pumpAndSettle();
        stale();
        await t.pumpAndSettle();
        expect(_panel, findsNothing);
        await _open(t);
      },
    );
    testWidgets(
      'A title and its numeric count have a gap on the compact rail',
      (t) async {
        await _route(t, size: _wide, open: false);
        final label = t.getRect(title);
        final number = t.getRect(inRow(saved, '0'));
        expect(label.left - number.right, greaterThanOrEqualTo(8));
      },
    );
    testWidgets(
      'A covered phone shelf cannot discard a pending search by selecting an old tab',
      (t) async {
        await _route(t, open: false);
        final input = find.byKey(const ValueKey('library-search'));
        await t.enterText(input, 'ناروتو');
        await t.pump();
        final stale = t.widget<TabBar>(find.byType(TabBar)).onTap!;
        final nav = await cover(t);
        stale(1);
        await t.pumpAndSettle();
        nav.pop();
        await t.pumpAndSettle();
        expect(find.text('ناروتو'), findsOneWidget);
        await _tap(t, find.byTooltip('مسح'));
        expect(find.text('ناروتو'), findsNothing);
      },
    );
    testWidgets(
      'Replacing the Library branch removes only its orphaned wide dialog',
      (t) async {
        final branch = ValueNotifier(true);
        addTearDown(branch.dispose);
        await _route(t, size: _wide, branch: branch);
        branch.value = false;
        await t.pumpAndSettle();
        expect(_panel, findsNothing);
        expect(find.text('وجهة جديدة'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
    testWidgets(
      'Replacing a Library branch under another route preserves the new route and removes the old dialog',
      (t) async {
        final branch = ValueNotifier(true);
        addTearDown(branch.dispose);
        await _route(t, size: _wide, branch: branch);
        final nav = Navigator.of(t.element(_panel));
        unawaited(
          nav.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('صفحة أخرى')),
            ),
          ),
        );
        await t.pumpAndSettle();
        branch.value = false;
        await t.pumpAndSettle();
        expect(find.text('صفحة أخرى'), findsOneWidget);
        nav.pop();
        await t.pumpAndSettle();
        expect(_panel, findsNothing);
        expect(find.text('وجهة جديدة'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
    testWidgets(
      'Dismissing the phone filter on branch replacement leaves the destination intact',
      (t) async {
        final branch = ValueNotifier(true);
        addTearDown(branch.dispose);
        await _route(t, branch: branch);
        branch.value = false;
        await t.pumpAndSettle();
        expect(_panel, findsNothing);
        expect(find.text('وجهة جديدة'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  });

  group('Library paging routes', () {
    final more = find.widgetWithText(TextButton, 'تحميل المزيد');
    final pendingMore = find.widgetWithText(TextButton, 'جارٍ تحميل المزيد');
    testWidgets(
      'Only the open phone tab may request a page during a shelf switch',
      (t) async {
        final fake = _HeldPages();
        await _route(t, library: fake, open: false);
        expect(fake.requests, [
          (LibraryMediaKind.anime, LibraryCategory.watching),
        ]);
        final shelf = find.byKey(const ValueKey('library-list-tab-favorite'));
        await _tap(t, shelf);
        expect(fake.requests, [
          (LibraryMediaKind.anime, LibraryCategory.watching),
          (LibraryMediaKind.anime, LibraryCategory.favorite),
        ]);
        fake.waits[LibraryCategory.watching]!.complete();
        await t.pumpAndSettle();
        expect(
          t.widget<TextButton>(pendingMore.hitTestable()).onPressed,
          isNull,
        );
        fake.waits[LibraryCategory.favorite]!.complete();
        await t.pumpAndSettle();
        expect(t.widget<TextButton>(more.hitTestable()).onPressed, isNotNull);
        expect(fake.requests, hasLength(2));
      },
    );
    testWidgets(
      'Choosing a different wide shelf with the same count has a distinct pending command',
      (t) async {
        final fake = _HeldPages();
        // Both shelf footers fit the viewport without scrolling.
        await _route(
          t,
          library: fake,
          open: false,
          size: const Size(1120, 980),
        );
        expect(fake.requests, [
          (LibraryMediaKind.anime, LibraryCategory.watching),
        ]);
        await _tap(t, find.byKey(const ValueKey('library-side-manga-pinned')));
        expect(fake.requests, [
          (LibraryMediaKind.anime, LibraryCategory.watching),
          (LibraryMediaKind.manga, LibraryCategory.planToWatch),
        ]);
        fake.waits[LibraryCategory.watching]!.complete();
        await t.pumpAndSettle();
        expect(t.widget<TextButton>(pendingMore).onPressed, isNull);
        fake.waits[LibraryCategory.planToWatch]!.complete();
        await t.pumpAndSettle();
        expect(t.widget<TextButton>(more).onPressed, isNotNull);
        expect(fake.requests, hasLength(2));
      },
    );
  });
  group('Library paging presentation', () {
    final retry = find.widgetWithText(TextButton, 'إعادة المحاولة');
    final load = find.widgetWithText(TextButton, 'تحميل المزيد');
    final count = find.descendant(
      of: find.text('1 / 1200'),
      matching: find.byType(RichText),
    );

    int lines(WidgetTester t, Finder text, int from, int to) => t
        .renderObject<RenderParagraph>(text)
        .getBoxesForSelection(TextSelection(baseOffset: from, extentOffset: to))
        .map((box) => box.top.round())
        .toSet()
        .length;

    Finder live(String label) => find.byWidgetPredicate(
      (w) =>
          w is Semantics &&
          w.properties.liveRegion == true &&
          w.properties.label == label,
    );

    testWidgets(
      'Arabic Retry keeps the entire final word visible beside a cached phone title at large type',
      (t) async {
        final fake = _CachedPage(retry: true);
        await _route(
          t,
          library: fake,
          size: const Size(320, 810),
          scale: 2.5,
          open: false,
        );
        await t.ensureVisible(retry);
        await t.pumpAndSettle();
        await captureArabicSurface(t, _frame, 'shelf-phone-retry');
        expect(t.takeException(), isNull);
        expect(
          lines(
            t,
            find.text('إعادة المحاولة'),
            'إعادة '.length,
            'إعادة المحاولة'.length,
          ),
          1,
        );
        await _tap(t, retry);
        expect(fake.requests.single, (
          LibraryMediaKind.anime,
          LibraryCategory.watching,
        ));
        fake.wait.complete();
        await t.pumpAndSettle();
      },
    );

    testWidgets(
      'The full four digit loaded count stays on one line at an enlarged size',
      (t) async {
        final fake = _CachedPage();
        await _route(t, library: fake, scale: 2, open: false);
        fake.wait.complete();
        await t.pumpAndSettle();
        await captureArabicSurface(t, _frame, 'shelf-phone-count');
        expect(t.takeException(), isNull);
        expect(lines(t, count, 0, '1 / 1200'.length), 1);
        expect(load.hitTestable(), findsOneWidget);
      },
    );

    testWidgets(
      'A right-to-left shelf shows the numerator before the total rather than 1200 / 1',
      (t) async {
        final fake = _CachedPage();
        await _route(t, library: fake, open: false);
        fake.wait.complete();
        await t.pumpAndSettle();
        final p = t.renderObject<RenderParagraph>(count);
        double x(int i) => p
            .getBoxesForSelection(
              TextSelection(baseOffset: i, extentOffset: i + 1),
            )
            .first
            .left;
        expect(x(0), lessThan(x(2)));
        expect(x(2), lessThan(x(4)));
        expect(Directionality.of(t.element(load)), TextDirection.rtl);
      },
    );

    testWidgets(
      'The shelf announces a loaded quantity instead of a spoken slash or reversed ratio',
      (t) async {
        final fake = _CachedPage();
        await _route(t, library: fake, open: false);
        fake.wait.complete();
        await t.pumpAndSettle();
        final row = t.getSemantics(load);
        expect(row.label, contains('تم تحميل 1 من أصل 1200'));
        expect(row.label, isNot(contains('/')));
        expect(
          row.getSemanticsData().hasAction(ui.SemanticsAction.tap),
          isTrue,
        );
      },
    );

    testWidgets(
      'Pending Retry announces that loading has started and clears the live status on completion',
      (t) async {
        final fake = _CachedPage(retry: true);
        await _route(t, library: fake, open: false);
        await _tap(t, retry);
        expect(live('جارٍ تحميل المزيد'), findsOneWidget);
        final node = t.getSemantics(live('جارٍ تحميل المزيد'));
        expect(node.label, contains('جارٍ تحميل المزيد'));
        expect(node.flagsCollection.isLiveRegion, isTrue);
        fake.wait.complete();
        await t.pumpAndSettle();
        expect(live('جارٍ تحميل المزيد'), findsNothing);
        expect(t.widget<TextButton>(retry).onPressed, isNotNull);
      },
    );

    testWidgets(
      'A late page error announces failure without losing the visible cached title',
      (t) async {
        final fake = _CachedPage();
        await _route(t, library: fake, open: false);
        fake.wait.completeError(StateError('fixture-only'));
        await t.pumpAndSettle();
        expect(live('تعذّر تحميل المزيد'), findsOneWidget);
        final node = t.getSemantics(live('تعذّر تحميل المزيد'));
        expect(node.label, contains('تعذّر تحميل المزيد'));
        expect(node.flagsCollection.isLiveRegion, isTrue);
        expect(retry.hitTestable(), findsOneWidget);
        expect(
          find.byKey(ValueKey(fake.cached.first.url)).hitTestable(),
          findsOneWidget,
        );
        expect(t.takeException(), isNull);
      },
    );

    testWidgets(
      'The light footer keeps readable Retry text on its own surface',
      (t) async {
        await _route(
          t,
          library: _CachedPage(retry: true),
          open: false,
          light: true,
        );
        final text = find.text('إعادة المحاولة');
        final color = t.renderObject<RenderParagraph>(text).text.style!.color!;
        final bg = Theme.of(t.element(text)).scaffoldBackgroundColor;
        final surface = bg.computeLuminance();
        final ink = Color.alphaBlend(color, bg).computeLuminance();
        expect((surface + .05) / (ink + .05), greaterThanOrEqualTo(4.5));
      },
    );

    testWidgets(
      'A short landscape shelf can reveal its retry completely at maximum type without a clipped card',
      (t) async {
        final fake = _CachedPage(retry: true);
        await _route(
          t,
          library: fake,
          size: const Size(650, 360),
          scale: 3,
          open: false,
        );
        await t.ensureVisible(retry);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        final text = t.getRect(find.text('إعادة المحاولة'));
        expect(t.getRect(retry).contains(text.center), isTrue);
        expect(t.getRect(retry).height, greaterThanOrEqualTo(text.height));
        expect(retry.hitTestable(), findsOneWidget);
      },
    );

    testWidgets(
      'The cached poster remains in the leading column during a delayed retry',
      (t) async {
        final fake = _CachedPage(retry: true);
        await _route(t, library: fake, open: false, scale: 1.7);
        final card = find.byKey(ValueKey(fake.cached.first.url));
        final box = t.getRect(card);
        expect(box.center.dx, greaterThan(_phone.width / 2));
        await _tap(t, retry);
        expect(t.getRect(card), box);
        fake.wait.complete();
        await t.pumpAndSettle();
        expect(t.getRect(card), box);
      },
    );
  });
}
