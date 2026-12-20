import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/library_lists.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/features/library/presentation/widgets/library_phone_shelves.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
// Match the application's Material compatibility import.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

const _kind = LibraryMediaKind.anime;
const _favorite = LibraryCategory.favorite;
const _watching = LibraryCategory.watching;
const _detailKey = ValueKey<String>('fixture-layout-detail');
final _grid = find.byKey(const ValueKey<String>('library-grid-anime-favorite'));
final _viewport = find.descendant(of: _grid, matching: find.byType(Scrollable));

Finder _poster(int index) => find.byKey(ValueKey('fixture:layout-$index'));

class _Settings extends Fake implements StorageService {
  @override
  String? getString(String key) => key == 'library_shelves_hidden'
      ? 'recent,onHold,pinned,completed,noWatching'
      : null;

  @override
  Future<void> setString(String key, String? value) =>
      throw StateError('The fixture never persists preferences.');
}

class _Revision extends AccountDataRevision {
  @override
  int build() => 0;
}

class _UnusedHistory extends WatchHistory {
  @override
  List<HistoryItem> build() =>
      throw StateError('History is unavailable in this fixture.');
}

class _LocalShelf extends Library {
  final _favorites = List<MultimediaItem>.unmodifiable([
    for (var i = 0; i < 12; i++)
      MultimediaItem(
        title: 'أعمال $i',
        url: 'fixture:layout-$i',
        posterUrl: '',
      ),
  ]);
  final _other = [
    MultimediaItem(title: 'عمل آخر', url: 'fixture:other', posterUrl: ''),
  ];

  @override
  LibraryState build() => LibrarySuccess(_favorites, _favorite, _kind);

  @override
  List<MultimediaItem> itemsForCategory(
    LibraryMediaKind kind,
    LibraryCategory category,
  ) => switch (category) {
    _favorite => _favorites,
    _watching => _other,
    _ => const [],
  };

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
    loaded: loadedLocalCount ?? itemsForCategory(kind, category).length,
    hasMore: false,
    loading: false,
  );

  @override
  Future<void> select(LibraryMediaKind kind, LibraryCategory category) =>
      throw StateError('This fixture stays on its current shelf.');
}

Future<void> _open(WidgetTester t) async {
  final storage = _Settings();
  final prefs = LibraryShelfPrefs(storage);
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => LibraryPhoneShelves(prefs: prefs),
      ),
      GoRoute(
        path: const DetailsRoute().location,
        builder: (_, state) => Scaffold(
          body: TextButton(
            autofocus: true,
            onPressed: () {},
            child: Text(
              (state.extra! as DetailsRouteExtra).item.url,
              key: _detailKey,
            ),
          ),
        ),
      ),
    ],
  );
  t.view.physicalSize = const Size(390, 740);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  addTearDown(prefs.dispose);
  addTearDown(router.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        libraryProvider.overrideWith(_LocalShelf.new),
        activeProviderProvider.overrideWithValue(null),
        accountDataRevisionProvider.overrideWith(_Revision.new),
        animeWitcherAccountControllerProvider.overrideWith(
          () => throw StateError('No account in this fixture.'),
        ),
        watchHistoryProvider.overrideWith(_UnusedHistory.new),
        artworkFallbackServiceProvider.overrideWith(
          (_) => throw StateError('No poster lookup in this fixture.'),
        ),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ),
    ),
  );
  await t.pumpAndSettle();
  expect(_poster(0).hitTestable(), findsOneWidget);
}

bool _isFocused(WidgetTester t, Finder poster) {
  final element = t.element(poster);
  var contains = false;
  FocusManager.instance.primaryFocus?.context?.visitAncestorElements((e) {
    if (identical(element, e)) contains = true;
    return !contains;
  });
  return contains;
}

Future<void> _focusPoster(WidgetTester t, Finder target) async {
  for (var i = 0; i < 20 && !_isFocused(t, target); i++) {
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
  }
  expect(_isFocused(t, target), isTrue);
}

double _pixels(WidgetTester t) =>
    t.state<ScrollableState>(_viewport).position.pixels;

void main() {
  testWidgets(
    'Library grid retains its keyboard target across a larger text layout',
    (t) async {
      await _open(t);
      final target = _poster(4);
      await _focusPoster(t, target);
      await t.drag(_viewport, const Offset(0, -88));
      await t.pumpAndSettle();
      expect(_isFocused(t, target), isTrue);
      final before = _pixels(t);
      expect(before, greaterThan(0));

      t.platformDispatcher.textScaleFactorTestValue = 2.2;
      await t.pumpAndSettle();
      expect(target.hitTestable(), findsOneWidget);
      final focused = _isFocused(t, target);
      debugPrint(
        'LIBRARY_GRID_TEXT_SWITCH focus=$focused before=$before after=${_pixels(t)}',
      );
      expect(focused, isTrue);
      expect(_pixels(t), closeTo(before, 1));

      t.platformDispatcher.textScaleFactorTestValue = 1;
      await t.pumpAndSettle();
      expect(_isFocused(t, target), isTrue);
      expect(_pixels(t), closeTo(before, 1));
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(t.widget<Text>(find.byKey(_detailKey)).data, 'fixture:layout-4');
      expect(t.takeException(), isNull);
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS}),
  );

  testWidgets(
    'Library short Activate keys still open details, while holding Select selects',
    (t) async {
      await _open(t);
      final poster = _poster(4);
      final dock = find.byKey(const ValueKey('library-selection-bar'));
      await _focusPoster(t, poster);
      final focus = FocusManager.instance.primaryFocus;
      for (final key in [
        LogicalKeyboardKey.enter,
        LogicalKeyboardKey.space,
        LogicalKeyboardKey.select,
      ]) {
        // Flutter's Windows test scan-code map does not include Select.
        await t.sendKeyEvent(
          key,
          platform: key == LogicalKeyboardKey.select ? 'android' : null,
        );
        await t.pumpAndSettle();
        expect(t.widget<Text>(find.byKey(_detailKey)).data, 'fixture:layout-4');
        expect(dock, findsNothing);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(_isFocused(t, poster), isTrue);
        expect(FocusManager.instance.primaryFocus, same(focus));
      }

      await t.sendKeyDownEvent(LogicalKeyboardKey.select, platform: 'android');
      await t.pumpAndSettle();
      expect(dock, findsNothing);
      await t.sendKeyRepeatEvent(
        LogicalKeyboardKey.select,
        platform: 'android',
      );
      await t.pumpAndSettle();
      expect(dock, findsOneWidget);
      await t.sendKeyUpEvent(LogicalKeyboardKey.select, platform: 'android');
      await t.pumpAndSettle();
      expect(find.byKey(_detailKey), findsNothing);
      expect(FocusManager.instance.primaryFocus, same(focus));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(dock, findsNothing);
      expect(_isFocused(t, poster), isTrue);
      expect(t.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets(
    'Library grid keeps twelve items and three ordinary right-to-left columns',
    (t) async {
      await _open(t);
      final sliver = t.widget<SliverGrid>(
        find.descendant(of: _grid, matching: find.byType(SliverGrid)),
      );
      expect(sliver.delegate.estimatedChildCount, 12);
      final first = t.getCenter(_poster(0));
      final second = t.getCenter(_poster(1));
      final third = t.getCenter(_poster(2));
      expect(first.dy, second.dy);
      expect(second.dy, third.dy);
      expect(first.dx, greaterThan(second.dx));
      expect(second.dx, greaterThan(third.dx));
      expect(t.getCenter(_poster(3)).dy, greaterThan(third.dy));
      await t.tap(_poster(2));
      await t.pumpAndSettle();
      expect(t.widget<Text>(find.byKey(_detailKey)).data, 'fixture:layout-2');
      expect(t.takeException(), isNull);
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS}),
  );

  testWidgets('Library grid resize never takes focus from open details', (
    t,
  ) async {
    await _open(t);
    await _focusPoster(t, _poster(4));
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    final control = find.ancestor(
      of: find.byKey(_detailKey),
      matching: find.byType(TextButton),
    );
    expect(_isFocused(t, control), isTrue);
    final detailsFocus = FocusManager.instance.primaryFocus;

    t.platformDispatcher.textScaleFactorTestValue = 2.2;
    await t.pumpAndSettle();
    expect(_isFocused(t, control), isTrue);
    expect(FocusManager.instance.primaryFocus, same(detailsFocus));
    expect(t.widget<Text>(find.byKey(_detailKey)).data, 'fixture:layout-4');
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'Library Back restores its visible poster after a covered text layout change',
    (t) async {
      await _open(t);
      final target = _poster(4);
      final neighbor = _poster(5);
      expect(t.getCenter(target).dy, t.getCenter(neighbor).dy);
      expect(t.getCenter(target).dx, greaterThan(t.getCenter(neighbor).dx));
      await _focusPoster(t, target);
      final originalFocus = FocusManager.instance.primaryFocus;
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(t.widget<Text>(find.byKey(_detailKey)).data, 'fixture:layout-4');
      final coveredFocus = FocusManager.instance.primaryFocus;

      t.platformDispatcher.textScaleFactorTestValue = 2.2;
      await t.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, same(coveredFocus));
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.byKey(_detailKey), findsNothing);
      expect(target.hitTestable(), findsOneWidget);

      final sourceFocus = _isFocused(t, target);
      final restoredFocus = FocusManager.instance.primaryFocus;
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(
        (sourceFocus, find.byKey(_detailKey).evaluate().length),
        (true, 1),
        reason: 'Back and Enter must work without having to retab the grid.',
      );
      expect(restoredFocus, same(originalFocus));
      expect(t.widget<Text>(find.byKey(_detailKey)).data, 'fixture:layout-4');
      expect(t.takeException(), isNull);
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS}),
  );
}
