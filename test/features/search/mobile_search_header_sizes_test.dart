import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/features/search/presentation/widgets/phone_suggestion_box.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_action_buttons.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_glass_surface.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_result_section.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show BackdropFilterLayer, debugOnProfilePaint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

class _HeaderResults extends PagedSearchNotifier {
  @override
  SearchAggregateState build() => const SearchAggregateState(isLoading: true);

  void show(SearchAggregateState next) => state = next;
}

/// The phone's search bar is a field and a sort/filter group sharing one line,
/// and the group rides in an `AppBar` slot rather than beside the field in a
/// row. That slot hands its child a tight height, and a `SizedBox` cannot be
/// smaller than what it is given — which is how the group came to stand at the
/// toolbar's own 56 next to a shorter field.
void main() {
  for (final width in [390.0, 768.0]) {
    testWidgets('sort feedback leaves the editor paint idle at $width', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 844);
      addTearDown(tester.view.reset);
      final results = _HeaderResults();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(MemoryStorageService()),
            searchPagedResultsProvider.overrideWith(() => results),
            activeProviderProvider.overrideWithValue(null),
            deviceProfileProvider.overrideWith(
              (_) async => const DeviceProfile(),
            ),
          ],
          child: const MaterialApp(
            locale: Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: SearchScreen(),
          ),
        ),
      );
      results.show(const SearchAggregateState());
      await tester.pumpAndSettle();
      final glyph = find.byKey(const ValueKey('animated-sort-glyph'));
      double opacity() => tester
          .widget<FadeTransition>(
            find.descendant(of: glyph, matching: find.byType(FadeTransition)),
          )
          .opacity
          .value;
      final editor = tester.renderObject(find.byType(TextField));
      await tester.tap(glyph);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 38));
      final before = opacity();
      final previous = debugOnProfilePaint;
      var editorPainted = false;
      try {
        debugOnProfilePaint = (node) {
          if (node == editor) editorPainted = true;
          previous?.call(node);
        };
        await tester.pump(const Duration(milliseconds: 16));
      } finally {
        debugOnProfilePaint = previous;
      }
      expect(opacity(), inExclusiveRange(0, before));
      expect(editorPainted, isFalse);
      await tester.pumpAndSettle();
      expect(find.byType(BlurredMenuPanel), findsOneWidget);
      await tester.tapAt(const Offset(4, 400));
      await tester.pumpAndSettle();
      expect(find.byType(BlurredMenuPanel), findsNothing);
      expect(opacity(), 1);
    });
  }

  test('mobile search glass uses the same 34pt trailing coordinate as details', () {
    final source = File(
      'lib/features/search/presentation/search_screen.dart',
    ).readAsStringSync();

    expect(source, contains('titleSpacing: 12'));
    expect(source, contains('const SizedBox(width: 22)'));
    expect(12 + 22, 34);
  });

  testWidgets(
    'phone header follows restored results, previews and safe areas',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
      tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
      addTearDown(tester.view.reset);
      final oldFallback = artworkFallbackEnabled.value;
      artworkFallbackEnabled.value = false;
      addTearDown(() => artworkFallbackEnabled.value = oldFallback);
      final provider = _HeaderResults();
      const query = 'result';
      final visible = ValueNotifier(true);
      addTearDown(visible.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(MemoryStorageService()),
            searchPagedResultsProvider.overrideWith(() => provider),
            activeProviderProvider.overrideWithValue(null),
            deviceProfileProvider.overrideWith(
              (_) async => const DeviceProfile(),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: ValueListenableBuilder<bool>(
              valueListenable: visible,
              child: const SearchScreen(key: PageStorageKey('search')),
              builder: (_, show, child) =>
                  show ? child! : const SizedBox.shrink(),
            ),
          ),
        ),
      );
      final field = find.byType(TextField);
      final section = find.byType(SearchResultSection);
      final first = find.byKey(const ValueKey('/result/0'));
      final header = find.byType(AppProgressiveHeaderBackdrop);
      bool blurred() =>
          tester.layers.whereType<BackdropFilterLayer>().isNotEmpty;
      ScrollPosition position() => tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!
          .position;
      expect(header, findsOneWidget);
      expect(find.byType(AnimeCatalogShimmer), findsOneWidget);
      expect(blurred(), isFalse);
      provider.show(const SearchAggregateState());
      await tester.pumpAndSettle();
      expect(blurred(), isFalse);
      await tester.enterText(field, query);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      provider.show(
        SearchAggregateState(
          results: [
            ProviderSearchResult(
              providerId: 'offline',
              providerName: 'offline',
              results: [
                for (var i = 0; i < 30; i++)
                  MultimediaItem(
                    title: 'Result $i',
                    url: '/result/$i',
                    posterUrl: '',
                  ),
              ],
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(blurred(), isFalse);
      final grid = tester.widget(section);
      final card = tester.widget(first);
      final before = tester.getRect(first);
      tester.view.padding = const FakeViewPadding(top: 47);
      await tester.pump();
      expect(tester.widget(section), same(grid));
      expect(tester.widget(first), same(card));
      tester.view.viewPadding = const FakeViewPadding(top: 59, bottom: 34);
      tester.view.padding = const FakeViewPadding(top: 59, bottom: 34);
      await tester.pump();
      expect(tester.getRect(first).top, closeTo(before.top + 12, 0.01));
      expect(
        tester.getRect(first).top,
        greaterThan(tester.getRect(header).bottom),
      );

      position().jumpTo(80);
      await tester.pump();
      expect(blurred(), isTrue);
      visible.value = false;
      await tester.pump();
      visible.value = true;
      await tester.pump();
      expect(section, findsOneWidget);
      expect(position().pixels, 80);
      expect(blurred(), isTrue);
      position().jumpTo(0);
      await tester.pump();
      expect(blurred(), isFalse);
      await tester.enterText(field, 'title');
      await tester.pump();
      expect(find.byType(PhoneSuggestionBox), findsOneWidget);
      expect(blurred(), isTrue, reason: 'the raised preview casts a shadow');
      await tester.enterText(field, query);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.byType(PhoneSuggestionBox), findsNothing);
      expect(blurred(), isFalse);
      tester.view.physicalSize = const Size(1024, 800);
      await tester.pumpAndSettle();
      expect(header, findsOneWidget);
      expect(
        blurred(),
        isTrue,
        reason: 'wide headers still use the full backdrop',
      );
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('characters immediately give the missing sort width to search', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    var showSort = true;
    late StateSetter update;
    final fieldKey = UniqueKey();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return Row(
                children: [
                  Expanded(
                    child: SearchGlassSurface(
                      key: fieldKey,
                      child: const TextField(),
                    ),
                  ),
                  SearchActionButtons(
                    showSort: showSort,
                    sortValue: 'default',
                    sortItems: const <AppleNativeMenuItem>[
                      AppleNativeMenuItem(value: 'default', label: 'Default'),
                    ],
                    onSortSelected: (_) {},
                    onFilterPressed: () {},
                    sortTooltip: 'Sort',
                    filterTooltip: 'Filters',
                    sortIcon: Icons.swap_vert_rounded,
                    sortSystemImage: 'arrow.up.arrow.down',
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();

    final regular = tester.getRect(find.byKey(fieldKey)).width;
    update(() => showSort = false);
    await tester.pump();
    final characters = tester.getRect(find.byKey(fieldKey)).width;

    expect(characters, greaterThan(regular + 30));
  });

  testWidgets('the button group keeps its height inside an AppBar slot', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final fieldKey = UniqueKey();

    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            appBar: AppBar(
              automaticallyImplyLeading: false,
              titleSpacing: 12,
              centerTitle: true,
              leadingWidth:
                  SearchActionButtons.groupWidthForHeight(
                    SearchGlassSurface.height,
                  ) +
                  10,
              leading: Padding(
                padding: const EdgeInsets.only(right: 10),
                child: SearchActionButtons(
                  sortValue: 'default',
                  sortItems: const <AppleNativeMenuItem>[
                    AppleNativeMenuItem(value: 'default', label: 'Default'),
                  ],
                  onSortSelected: (_) {},
                  onFilterPressed: () {},
                  sortTooltip: 'Sort',
                  filterTooltip: 'Filters',
                  sortIcon: Icons.swap_vert_rounded,
                  sortSystemImage: 'arrow.up.arrow.down',
                ),
              ),
              title: SearchGlassSurface(
                key: fieldKey,
                child: const TextField(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final field = tester.getRect(find.byKey(fieldKey));
    final group = tester.getRect(
      find.byKey(const ValueKey('search-action-capsule')),
    );

    expect(group.height, 42);
    expect(field.height, group.height);
    // On one line, centred against each other rather than one standing taller.
    expect(field.center.dy, closeTo(group.center.dy, 0.5));
    // Match the library's visible search/filter row exactly.
    expect(group.height, 42);
  });
}
