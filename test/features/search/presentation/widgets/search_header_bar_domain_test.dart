import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_action_buttons.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_header_bar.dart';
import 'package:animewitcher/core/utils/localized_text.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:animewitcher/shared/widgets/app_search_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final class _IdleSearchNotifier extends PagedSearchNotifier {
  @override
  SearchAggregateState build() => const SearchAggregateState();

  void publishLoading(bool loading) => state = state.copyWith(isLoading: loading);
}

final class _IdleSuggestionController extends SearchSuggestionController {
  @override
  SearchSuggestionState build() => const SearchSuggestionState();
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
  for (final useProjection in [false, true]) {
    testWidgets(
      'search toolbar chrome ignores same-direction typing and IME changes '
      '(projected text=$useProjection)',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(428, 300));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final controller = TextEditingController(text: 'ع');
        final replacement = TextEditingController(text: 'New editor');
        final displayText = ValueNotifier(controller.text);
        final replacementText = ValueNotifier(replacement.text);
        void mirror() => displayText.value = controller.text;
        void mirrorReplacement() => replacementText.value = replacement.text;
        controller.addListener(mirror);
        replacement.addListener(mirrorReplacement);
        final source = ValueNotifier(false);
        final searchFocus = FocusNode();
        final clearFocus = FocusNode();
        final changes = <String>[];
        final search = _IdleSearchNotifier();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          controller.removeListener(mirror);
          replacement.removeListener(mirrorReplacement);
          controller.dispose();
          replacement.dispose();
          displayText.dispose();
          replacementText.dispose();
          source.dispose();
          searchFocus.dispose();
          clearFocus.dispose();
        });
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              searchPagedResultsProvider.overrideWith(() => search),
              searchSuggestionControllerProvider.overrideWith(
                _IdleSuggestionController.new,
              ),
            ],
            child: MaterialApp(
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  disableAnimations: useProjection,
                  reduceMotion: useProjection,
                ),
                child: child!,
              ),
              home: Scaffold(
                body: ValueListenableBuilder<bool>(
                  valueListenable: source,
                  builder: (context, replaced, _) => SearchHeaderBar(
                    textController: replaced ? replacement : controller,
                    displayText: !useProjection
                        ? null
                        : replaced
                        ? replacementText
                        : displayText,
                    searchFocusNode: searchFocus,
                    clearButtonFocusNode: clearFocus,
                    onSubmitted: (_) {},
                    onChanged: changes.add,
                    actions: _headerActions,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final field = find.byType(TextField);
        final chrome = find.byType(AppSearchField);
        final clear = find.byTooltip('مسح');
        await tester.tap(field);
        await tester.pumpAndSettle();
        expect(searchFocus.hasPrimaryFocus, isTrue);
        expect(clear, findsOneWidget);
        expect(tester.widget<TextField>(field).textDirection, TextDirection.rtl);
        final bounds = tester.getRect(field);
        changes.clear();

        Future<void> input(
          String text, {
          int? selection,
          bool composing = false,
        }) async {
          final value = TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: selection ?? text.length),
            composing: composing
                ? TextRange(start: 0, end: text.length)
                : TextRange.empty,
          );
          tester.testTextInput.updateEditingValue(value);
          await tester.pump();
          final active = tester.widget<TextField>(field).controller!;
          expect(active.value, value);
          expect(searchFocus.hasPrimaryFocus, isTrue);
          expect(tester.getRect(field), bounds);
        }

        var builds = 0;
        final previous = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previous?.call(element, builtOnce);
          if (element.widget is AppSearchField) builds++;
        };
        const baseline = bool.fromEnvironment('SEARCH_EDITOR_CHROME_BASELINE');
        try {
          // Native editing events, not direct replacement of the outer
          // toolbar. Every input remains a visible, nonempty RTL draft.
          const typingFrames = 20;
          for (var i = 1; i <= typingFrames; i++) {
            await input('ع${List.filled(i, 'ر').join()}');
            expect(
              tester.widget<TextField>(field).textDirection,
              TextDirection.rtl,
            );
            expect(clear, findsOneWidget);
          }
          final typingBuilds = builds;
          expect(changes, hasLength(typingFrames));

          // A real IME transition and caret movements, without changing
          // the draft text or invoking the onChanged callback again.
          builds = 0;
          final current = controller.text;
          const imeFrames = 8;
          for (var i = 1; i <= imeFrames; i++) {
            await input(current, selection: i * 2, composing: true);
          }
          final imeBuilds = builds;
          expect(changes, hasLength(typingFrames));
          debugPrint(
            'SEARCH_EDITOR_CHROME projected=$useProjection '
            'typing_builds=$typingBuilds ime_builds=$imeBuilds '
            'typing_frames=$typingFrames ime_frames=$imeFrames',
          );
          expect(typingBuilds, baseline ? typingFrames : 0);
          expect(imeBuilds, baseline && !useProjection ? imeFrames : 0);

          builds = 0;
          await input('Japanese title');
          expect(tester.widget<TextField>(field).textDirection, TextDirection.ltr);
          expect(builds, 1);
          builds = 0;
          await input('123');
          // Neutral-only text follows the Arabic locale.
          expect(tester.widget<TextField>(field).textDirection, TextDirection.rtl);
          expect(builds, 1);

          // Loading and domain changes are handled by the outer builder
          // and must still update the same nonempty editor.
          search.publishLoading(true);
          await tester.pump();
          expect(find.byType(CircularProgressIndicator), findsOneWidget);
          expect(clear, findsOneWidget);
          search.publishLoading(false);
          await tester.pump();
          expect(find.byType(CircularProgressIndicator), findsNothing);
          final container = ProviderScope.containerOf(tester.element(chrome));
          container.read(searchDomainProvider.notifier).set(SearchDomain.manga);
          await tester.pump();
          expect(
            tester.widget<TextField>(field).decoration?.hintText,
            'ابحث عن مانجا',
          );

          source.value = true;
          await tester.pump();
          expect(tester.widget<TextField>(field).controller, same(replacement));
          expect(tester.widget<TextField>(field).textDirection, TextDirection.ltr);
          builds = 0;
          // Neither the old controller nor its projected notifier owns the
          // current field after replacement.
          controller.clear();
          await tester.pump();
          expect(builds, 0);
          expect(tester.widget<TextField>(field).controller!.text, 'New editor');
          expect(clear, findsOneWidget);

          await tester.tap(clear);
          await tester.pump();
          expect(replacement.text, isEmpty);
          expect(clear, findsNothing);
          expect(searchFocus.hasPrimaryFocus, isTrue);
          expect(tester.widget<TextField>(field).textDirection, TextDirection.rtl);
        } finally {
          debugOnRebuildDirtyWidget = previous;
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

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
