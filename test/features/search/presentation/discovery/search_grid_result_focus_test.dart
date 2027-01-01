import 'dart:async';
import 'dart:collection';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_result_section.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/catalog_direction.dart';
import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

MultimediaItem _item(String id, String label) => MultimediaItem(
  title: label,
  url: '/local-result/$id',
  posterUrl: '',
  contentType: MultimediaContentType.anime,
);

final _first = _item('a', 'نتيجة أولى');
final _second = _item('b', 'رحلة القمر');
final _third = _item('c', 'مدينة السحاب');
final _fourth = _item('d', 'قصة البحر');
final _append = _item('e', 'مغامرة ليلية');

const _observeOnlyPinned = bool.fromEnvironment(
  'AW_SEARCH_ENTRY_OBSERVE_ONLY_PINNED',
  defaultValue: true,
);

// The section's entry reset reads results.first. Count that exact operation
// in the actual widget rather than counting an artificial focus helper.
class _CountingResults extends ListBase<MultimediaItem> {
  _CountingResults(List<MultimediaItem> items)
    : _items = List.unmodifiable(items);

  final List<MultimediaItem> _items;
  int firstReads = 0;

  @override
  MultimediaItem get first {
    firstReads++;
    return _items.first;
  }

  @override
  int get length => _items.length;

  @override
  set length(int value) => throw UnsupportedError('Immutable fixture');

  @override
  MultimediaItem operator [](int index) => _items[index];

  @override
  void operator []=(int index, MultimediaItem value) =>
      throw UnsupportedError('Immutable fixture');
}

class _OfflineGrid {
  _OfflineGrid({List<MultimediaItem>? initialResults})
    : items = ValueNotifier(initialResults ?? [_first, _second, _third, _fourth]);

  final ValueNotifier<List<MultimediaItem>> items;
  final firstCard = FocusNode(debugLabel: 'synthetic Search first card');
  late final entryNode = ValueNotifier<FocusNode?>(firstCard);

  void dispose() {
    items.dispose();
    entryNode.dispose();
    firstCard.dispose();
  }
}

Future<_OfflineGrid> _showGrid(
  WidgetTester t, {
  TargetPlatform platform = TargetPlatform.android,
  Size size = const Size(390, 740),
  bool reduceMotion = false,
  FocusNode? queryControl,
  List<MultimediaItem>? initialResults,
}) async {
  final priorFallback = artworkFallbackEnabled.value;
  final priorPlatform = debugDefaultTargetPlatformOverride;
  artworkFallbackEnabled.value = false; // Blank posters stay local.
  debugDefaultTargetPlatformOverride = platform;
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(() {
    artworkFallbackEnabled.value = priorFallback;
    debugDefaultTargetPlatformOverride = priorPlatform;
    t.view.reset();
  });

  final grid = _OfflineGrid(initialResults: initialResults);
  addTearDown(grid.dispose);
  await t.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: reduceMotion
            ? (context, navigator) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: navigator!,
              )
            : null,
        home: Scaffold(
          body: CatalogDirection(
            child: CustomScrollView(
              slivers: [
                if (queryControl != null)
                  SliverToBoxAdapter(child: TextField(focusNode: queryControl)),
                ValueListenableBuilder<FocusNode?>(
                  valueListenable: grid.entryNode,
                  builder: (context, entryNode, _) =>
                      ValueListenableBuilder<List<MultimediaItem>>(
                        valueListenable: grid.items,
                        builder: (context, results, _) => SearchResultSection(
                          providerName: 'اختبار محلي',
                          providerId: 'offline-grid',
                          results: results,
                          isLoadingMore: false,
                          firstCardFocusNode: entryNode,
                        ),
                      ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  return grid;
}

FocusNode _cardNode(WidgetTester t, MultimediaItem item) {
  final card = find.byKey(ValueKey(item.url));
  final focus = find.descendant(of: card, matching: find.byType(Focus));
  return t.widget<Focus>(focus.first).focusNode!;
}

Future<FocusNode> _focusSecond(WidgetTester t, _OfflineGrid grid) async {
  grid.firstCard.requestFocus();
  await t.pumpAndSettle();
  expect(_cardNode(t, _first).hasPrimaryFocus, isTrue);
  await t.sendKeyEvent(LogicalKeyboardKey.tab);
  await t.pumpAndSettle();
  final focused = _cardNode(t, _second);
  expect(focused.hasPrimaryFocus, isTrue);
  return focused;
}

Future<int> _unrelatedMoves(
  WidgetTester t,
  _CountingResults results,
  MultimediaItem a,
  MultimediaItem b,
) async {
  _cardNode(t, a).requestFocus();
  await t.pumpAndSettle();
  final before = results.firstReads;
  for (var i = 0; i < 12; i++) {
    final target = _cardNode(t, i.isEven ? b : a);
    target.requestFocus();
    await t.pumpAndSettle();
    expect(target.hasPrimaryFocus, isTrue);
  }
  return results.firstReads - before;
}

void main() {
  testWidgets('Search entry only checks unrelated focus changes while pinned', (
    t,
  ) async {
    final initial = _CountingResults([_first, _second, _third, _fourth]);
    final grid = await _showGrid(
      t,
      platform: TargetPlatform.linux,
      size: const Size(1280, 820),
      reduceMotion: true,
      initialResults: initial,
    );
    final replacement = FocusNode(debugLabel: 'replacement Search entry');
    final outside = FocusNode(debugLabel: 'outside Search route');
    addTearDown(replacement.dispose);
    addTearDown(outside.dispose);

    final steady = await _unrelatedMoves(t, initial, _second, _third);
    expect(steady, _observeOnlyPinned ? 0 : 12);

    // Reorder while focused: the active title keeps the entry node, then the
    // first real loss of focus hands the entry back to the new first result.
    grid.firstCard.requestFocus();
    await t.pumpAndSettle();
    expect(_cardNode(t, _first).hasPrimaryFocus, isTrue);
    final moved = _CountingResults([_second, _first, _third, _fourth]);
    grid.items.value = moved;
    await t.pumpAndSettle();
    expect(_cardNode(t, _first), same(grid.firstCard));
    expect(grid.firstCard.hasPrimaryFocus, isTrue);
    _cardNode(t, _third).requestFocus();
    await t.pumpAndSettle();
    expect(_cardNode(t, _second), same(grid.firstCard));
    final afterBlur = await _unrelatedMoves(t, moved, _first, _third);
    expect(afterBlur, _observeOnlyPinned ? 0 : 12);
    grid.firstCard.requestFocus();
    await t.pumpAndSettle();
    expect(_cardNode(t, _second).hasPrimaryFocus, isTrue);

    // Pin again, then replace the host's entry node while it is pinned.
    final movedAgain = _CountingResults([_third, _second, _first, _fourth]);
    grid.items.value = movedAgain;
    await t.pumpAndSettle();
    expect(_cardNode(t, _second), same(grid.firstCard));
    grid.entryNode.value = replacement;
    await t.pumpAndSettle();
    expect(_cardNode(t, _third), same(replacement));
    final afterReplace = await _unrelatedMoves(t, movedAgain, _first, _second);
    expect(afterReplace, _observeOnlyPinned ? 0 : 12);
    replacement.requestFocus();
    await t.pumpAndSettle();
    expect(_cardNode(t, _third).hasPrimaryFocus, isTrue);

    // Disposal must remove even an actively pinned listener.
    final finalOrder = _CountingResults([_first, _third, _second, _fourth]);
    grid.items.value = finalOrder;
    await t.pumpAndSettle();
    expect(_cardNode(t, _third), same(replacement));
    await t.pumpWidget(
      MaterialApp(home: Focus(focusNode: outside, child: const SizedBox())),
    );
    await t.pumpAndSettle();
    final afterDispose = finalOrder.firstReads;
    outside.requestFocus();
    await t.pumpAndSettle();
    expect(outside.hasPrimaryFocus, isTrue);
    expect(finalOrder.firstReads, afterDispose);
    expect(t.takeException(), isNull);
    debugPrint(
      'SEARCH_ENTRY_FIRST_READS steady=$steady after_blur=$afterBlur '
      'after_replace=$afterReplace',
    );
  });

  testWidgets('A pinned entry resets when an opaque route takes focus', (t) async {
    final grid = await _showGrid(
      t,
      platform: TargetPlatform.linux,
      size: const Size(1280, 820),
      reduceMotion: true,
    );
    final routeFocus = FocusNode(debugLabel: 'covering route control');
    addTearDown(routeFocus.dispose);
    grid.firstCard.requestFocus();
    await t.pumpAndSettle();
    grid.items.value = [_second, _first, _third, _fourth];
    await t.pumpAndSettle();
    expect(_cardNode(t, _first), same(grid.firstCard));
    final navigator = Navigator.of(t.element(find.byType(SearchResultSection)));
    unawaited(navigator.push<void>(
      PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => Focus(
          focusNode: routeFocus,
          autofocus: true,
          child: const ColoredBox(color: Colors.black),
        ),
      ),
    ));
    await t.pumpAndSettle();
    routeFocus.requestFocus();
    await t.pumpAndSettle();
    expect(routeFocus.hasPrimaryFocus, isTrue);
    expect(grid.firstCard.hasFocus, isFalse);
    navigator.pop();
    await t.pumpAndSettle();
    grid.firstCard.requestFocus();
    await t.pumpAndSettle();
    expect(_cardNode(t, _second).hasPrimaryFocus, isTrue);
    expect(_cardNode(t, _first).hasPrimaryFocus, isFalse);
    expect(t.takeException(), isNull);
  });

  for (final (layout, size) in [
    ('desktop grid', const Size(1280, 820)),
    ('upright rail', const Size(820, 1200)),
  ]) {
    testWidgets('Search result focus: The focused first result keeps focus when reordered '
        'in the $layout with reduced motion', (t) async {
      final grid = await _showGrid(
        t,
        platform: TargetPlatform.linux,
        size: size,
        reduceMotion: true,
      );
      final original = find.byKey(ValueKey(_first.url));
      final replacement = find.byKey(ValueKey(_second.url));
      expect(MediaQuery.disableAnimationsOf(t.element(original)), isTrue);
      grid.firstCard.requestFocus();
      await t.pumpAndSettle();
      expect(_cardNode(t, _first).hasPrimaryFocus, isTrue);
      final before = t.getCenter(original);

      grid.items.value = [_second, _first, _third, _fourth];
      await t.pumpAndSettle();
      expect(original.hitTestable(), findsOneWidget);
      expect(replacement.hitTestable(), findsOneWidget);
      expect(t.getCenter(original), isNot(before));
      final originalFocused = _cardNode(t, _first).hasPrimaryFocus;
      final replacementFocused = _cardNode(t, _second).hasPrimaryFocus;
      debugPrint(
        'First result reordered ($layout RTL, reduced motion): '
        'stillFocused=$originalFocused, '
        'newFirstFocused=$replacementFocused',
      );
      expect(originalFocused, isTrue);
      expect(replacementFocused, isFalse);

      grid.firstCard.unfocus();
      await t.pumpAndSettle();
      // Search's Arrow Down requests this entry node after query focus.
      grid.firstCard.requestFocus();
      await t.pumpAndSettle();
      expect(_cardNode(t, _second).hasPrimaryFocus, isTrue);
      expect(_cardNode(t, _first).hasPrimaryFocus, isFalse);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'Search result focus: Removing a relocated focused entry falls back to '
    'the first remaining title',
    (t) async {
      final grid = await _showGrid(
        t,
        platform: TargetPlatform.linux,
        size: const Size(1280, 820),
      );
      grid.firstCard.requestFocus();
      await t.pumpAndSettle();
      grid.items.value = [_second, _first, _third, _fourth];
      await t.pumpAndSettle();
      expect(_cardNode(t, _first).hasPrimaryFocus, isTrue);

      grid.items.value = [_third, _second, _fourth];
      await t.pumpAndSettle();
      expect(find.byKey(ValueKey(_first.url)), findsNothing);
      expect(_cardNode(t, _third).hasPrimaryFocus, isTrue);
      expect(_cardNode(t, _second).hasPrimaryFocus, isFalse);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Search result focus: Explicit query focus wins over removal fallback',
    (t) async {
      final queryControl = FocusNode(debugLabel: 'synthetic Search editor');
      addTearDown(queryControl.dispose);
      final grid = await _showGrid(
        t,
        platform: TargetPlatform.linux,
        size: const Size(1280, 820),
        queryControl: queryControl,
      );
      grid.firstCard.requestFocus();
      await t.pumpAndSettle();
      expect(_cardNode(t, _first).hasPrimaryFocus, isTrue);
      expect(queryControl.enclosingScope, same(grid.firstCard.enclosingScope));

      grid.items.value = [_third, _second, _fourth];
      // Simulate an explicit request to edit the query during the same
      // results frame that removes the focused card.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        queryControl.requestFocus();
      });
      await t.pumpAndSettle();
      final newFirstFocused = _cardNode(t, _third).hasPrimaryFocus;
      debugPrint(
        'Same-route focus on removal: queryFocused=${queryControl.hasPrimaryFocus}, '
        'newFirstFocused=$newFirstFocused',
      );
      expect(queryControl.hasPrimaryFocus, isTrue);
      expect(newFirstFocused, isFalse);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Search result focus: The same visible card keeps focus when reordered',
    (t) async {
      final grid = await _showGrid(t);
      final active = await _focusSecond(t, grid);
      final before = t.getCenter(find.byKey(ValueKey(_second.url)));
      grid.items.value = [_first, _third, _second, _fourth];
      await t.pumpAndSettle();
      final after = t.getCenter(find.byKey(ValueKey(_second.url)));
      final current = _cardNode(t, _second);
      debugPrint(
        'Search result reorder: before=${before.dx} after=${after.dx} '
        'sameNode=${identical(active, current)} focused=${current.hasPrimaryFocus}',
      );
      expect(after.dx, lessThan(before.dx));
      expect(current, same(active));
      expect(current.hasPrimaryFocus, isTrue);
    },
  );

  testWidgets(
    'Search result focus: Appending results leaves the focused card in place',
    (t) async {
      final grid = await _showGrid(t);
      final active = await _focusSecond(t, grid);
      grid.items.value = [...grid.items.value, _append];
      await t.pumpAndSettle();
      expect(find.byKey(ValueKey(_append.url)), findsOneWidget);
      expect(_cardNode(t, _second), same(active));
      expect(active.hasPrimaryFocus, isTrue);
    },
  );

  testWidgets('Search result focus: A removed card cannot stay focused', (
    t,
  ) async {
    final grid = await _showGrid(t);
    final active = await _focusSecond(t, grid);
    grid.items.value = [_first, _third, _fourth];
    await t.pumpAndSettle();
    expect(find.byKey(ValueKey(_second.url)), findsNothing);
    expect(FocusManager.instance.primaryFocus, isNot(same(active)));
    expect(_cardNode(t, _first), same(grid.firstCard));
  });
}
