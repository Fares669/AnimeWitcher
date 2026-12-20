import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_action_buttons.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_header_bar.dart';
import 'package:animewitcher/core/utils/localized_text.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final class _IdleSearchNotifier extends PagedSearchNotifier {
  @override
  SearchAggregateState build() => const SearchAggregateState();
}

Widget _headerActions(
  BuildContext context, {
  bool showSort = true,
  int filterCount = 0,
  String? systemImage,
}) => SearchActionButtons(
  sortValue: 'favorites',
  sortItems: [
    AppleNativeMenuItem(
      value: 'favorites',
      label: 'Favorites',
      systemImage: systemImage,
    ),
  ],
  onSortSelected: (_) {},
  onFilterPressed: () {},
  sortTooltip: 'Sort',
  filterTooltip: appText(context, english: 'Filters', arabic: 'الفلاتر'),
  sortIcon: Icons.star_rounded,
  sortSystemImage: 'star.fill',
  showSort: showSort,
  filterCount: filterCount,
  tintColor: Theme.of(context).colorScheme.primary,
);

void main() {
  testWidgets('iOS puts the search actions where every platform does', (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (_) async => null,
    );
    await tester.binding.setSurfaceSize(const Size(428, 300));

    final controller = TextEditingController();
    final searchFocus = FocusNode();
    final clearFocus = FocusNode();
    Future<Rect> actionsOn(TargetPlatform platform) async {
      debugDefaultTargetPlatformOverride = platform;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            searchPagedResultsProvider.overrideWith(_IdleSearchNotifier.new),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(428, 300),
                padding: EdgeInsets.only(right: 59),
              ),
              child: Scaffold(
                body: SearchHeaderBar(
                  textController: controller,
                  searchFocusNode: searchFocus,
                  clearButtonFocusNode: clearFocus,
                  onSubmitted: (_) {},
                  onChanged: (_) {},
                  actions: (context) =>
                      _headerActions(context, systemImage: 'star.fill'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      return tester.getRect(
        find.byKey(const ValueKey('search-action-capsule')),
      );
    }

    try {
      // The native glass header iOS once lined up with is retired: iOS lays
      // the bar out as every other platform does.
      final ios = await actionsOn(TargetPlatform.iOS);
      final android = await actionsOn(TargetPlatform.android);
      expect(ios, android);
    } finally {
      controller.dispose();
      searchFocus.dispose();
      clearFocus.dispose();
      debugDefaultTargetPlatformOverride = null;
      await tester.binding.setSurfaceSize(null);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        null,
      );
    }
  });

  testWidgets(
    'character search header keeps only the filter action, which picks the category',
    (tester) async {
      final controller = TextEditingController();
      final searchFocus = FocusNode();
      final clearFocus = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(searchFocus.dispose);
      addTearDown(clearFocus.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            searchPagedResultsProvider.overrideWith(_IdleSearchNotifier.new),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SearchHeaderBar(
                textController: controller,
                searchFocusNode: searchFocus,
                clearButtonFocusNode: clearFocus,
                onSubmitted: (_) {},
                onChanged: (_) {},
                actions: (context) =>
                    _headerActions(context, showSort: false, filterCount: 2),
              ),
            ),
          ),
        ),
      );

      await tester.pump();

      expect(find.byTooltip('Search domain'), findsNothing);
      expect(find.byTooltip('Sort'), findsNothing);
      expect(find.byTooltip('الفلاتر'), findsOneWidget);
    },
  );

  testWidgets('search field matches the library pill geometry in Arabic', (
    tester,
  ) async {
    final controller = TextEditingController();
    final searchFocus = FocusNode();
    final clearFocus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(searchFocus.dispose);
    addTearDown(clearFocus.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          searchPagedResultsProvider.overrideWith(_IdleSearchNotifier.new),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SearchHeaderBar(
              textController: controller,
              searchFocusNode: searchFocus,
              clearButtonFocusNode: clearFocus,
              onSubmitted: (_) {},
              onChanged: (_) {},
              actions: (context) => _headerActions(context, showSort: false),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final fieldFinder = find.byType(TextField);
    final field = tester.widget<TextField>(fieldFinder);
    expect(field.textDirection, TextDirection.rtl);
    expect(Directionality.of(tester.element(fieldFinder)), TextDirection.rtl);
    expect(tester.getSize(fieldFinder).height, 42);
    expect(field.style, isNull);

    final decoration = field.decoration!;
    expect(decoration.filled, isTrue);
    expect(decoration.contentPadding, EdgeInsets.zero);
    expect(decoration.hintStyle, isNull);
    expect((decoration.prefixIcon! as Icon).size, 20);
    final border = decoration.border! as OutlineInputBorder;
    expect(border.borderRadius.topLeft.x, 99);
    expect(border.borderSide, BorderSide.none);
  });

  testWidgets('Arabic search hint follows the selected search domain', (
    tester,
  ) async {
    final controller = TextEditingController();
    final searchFocus = FocusNode();
    final clearFocus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(searchFocus.dispose);
    addTearDown(clearFocus.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          searchPagedResultsProvider.overrideWith(_IdleSearchNotifier.new),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SearchHeaderBar(
              textController: controller,
              searchFocusNode: searchFocus,
              clearButtonFocusNode: clearFocus,
              onSubmitted: (_) {},
              onChanged: (_) {},
              actions: _headerActions,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SearchHeaderBar)),
    );
    for (final entry in <(SearchDomain, String)>[
      (SearchDomain.anime, 'ابحث عن انمي'),
      (SearchDomain.manga, 'ابحث عن مانجا'),
      (SearchDomain.all, 'ابحث عن الكل'),
      (SearchDomain.animation, 'ابحث عن انميشن'),
      (SearchDomain.characters, 'ابحث عن شخصيات'),
    ]) {
      container.read(searchDomainProvider.notifier).set(entry.$1);
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byType(TextField)).decoration?.hintText,
        entry.$2,
      );
    }
  });

  testWidgets('character search expands into the missing sort space', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(500, 300));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final controller = TextEditingController();
    final searchFocus = FocusNode();
    final clearFocus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(searchFocus.dispose);
    addTearDown(clearFocus.dispose);

    Future<double> searchWidth({required bool showSort}) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            searchPagedResultsProvider.overrideWith(_IdleSearchNotifier.new),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SearchHeaderBar(
                textController: controller,
                searchFocusNode: searchFocus,
                clearButtonFocusNode: clearFocus,
                onSubmitted: (_) {},
                onChanged: (_) {},
                actions: (context) =>
                    _headerActions(context, showSort: showSort),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      return tester.getRect(find.byType(TextField)).width;
    }

    final regular = await searchWidth(showSort: true);
    final characters = await searchWidth(showSort: false);

    expect(characters, greaterThan(regular + 30));
  });
}
