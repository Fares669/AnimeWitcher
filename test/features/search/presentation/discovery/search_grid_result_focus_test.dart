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

class _OfflineGrid {
  final items = ValueNotifier<List<MultimediaItem>>([
    _first,
    _second,
    _third,
    _fourth,
  ]);
  final firstCard = FocusNode(debugLabel: 'synthetic Search first card');

  void dispose() {
    items.dispose();
    firstCard.dispose();
  }
}

Future<_OfflineGrid> _showGrid(
  WidgetTester t, {
  TargetPlatform platform = TargetPlatform.android,
  Size size = const Size(390, 740),
  bool reduceMotion = false,
  FocusNode? queryControl,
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

  final grid = _OfflineGrid();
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
                ValueListenableBuilder<List<MultimediaItem>>(
                  valueListenable: grid.items,
                  builder: (context, results, _) => SearchResultSection(
                    providerName: 'اختبار محلي',
                    providerId: 'offline-grid',
                    results: results,
                    isLoadingMore: false,
                    firstCardFocusNode: grid.firstCard,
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

void main() {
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
