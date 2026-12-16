import 'dart:collection';

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/features/home/presentation/widgets/provider_search_filter_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final class _ContainsCountedTags extends ListBase<String> {
  final values = [for (var index = 0; index < 342; index++) 'tag$index'];
  int containsCalls = 0;

  @override
  int get length => values.length;

  @override
  set length(int value) => throw UnsupportedError('read-only tags');

  @override
  String operator [](int index) => values[index];

  @override
  void operator []=(int index, String value) =>
      throw UnsupportedError('read-only tags');

  @override
  bool contains(Object? element) {
    containsCalls++;
    return values.contains(element);
  }
}

Future<void> openTags(
  WidgetTester tester, {
  ProviderSearchFilterOptions options = const ProviderSearchFilterOptions(
    tags: ['بطل مضاد', 'سفر عبر الزمن'],
  ),
  ProviderSearchFilters initial = const ProviderSearchFilters(),
  ValueChanged<ProviderSearchFilters?>? onResult,
  bool withManga = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              final value = await showDialog<ProviderSearchFilters>(
                context: context,
                builder: (_) => ProviderSearchFilterDialog(
                  options: options,
                  initialValue: initial,
                  categories: withManga
                      ? const [
                          ProviderSearchFilterCategory(
                            value: 'anime',
                            label: 'Anime',
                            icon: Icons.movie,
                          ),
                          ProviderSearchFilterCategory(
                            value: 'manga',
                            label: 'Manga',
                            icon: Icons.book,
                          ),
                        ]
                      : const [],
                  category: withManga ? 'anime' : null,
                  optionsFor: (_) async =>
                      const ProviderSearchFilterOptions(genres: ['أكشن']),
                ),
              );
              onResult?.call(value);
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'other filter chips reuse expanded tag membership for the count',
    (tester) async {
      final tags = _ContainsCountedTags();
      ProviderSearchFilters? result;
      await openTags(
        tester,
        options: ProviderSearchFilterOptions(
          tags: tags,
          genres: const ['أكشن'],
        ),
        initial: const ProviderSearchFilters(tags: {'tag2', 'tag341'}),
        onResult: (value) => result = value,
      );
      final more = find.byKey(const ValueKey('filter-tags-more'));
      await tester.ensureVisible(more);
      await tester.tap(more);
      await tester.pumpAndSettle();
      final genre = find.byKey(const ValueKey('filterChip-أكشن')).first;
      await tester.ensureVisible(genre);
      tags.containsCalls = 0;
      await tester.tap(genre);
      await tester.pumpAndSettle();
      debugPrint('NAV0710 expanded_tags_contains_calls=${tags.containsCalls}');
      expect(tags.containsCalls, 0);
      expect(find.text('تطبيق (3)'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('filterApply')));
      await tester.pumpAndSettle();
      expect(result?.tags, {'tag2', 'tag341'});
      expect(result?.genres, {'أكشن'});
    },
  );

  testWidgets(
    'expanded filter tags avoid redundant selected membership scans',
    (tester) async {
      final tags = _ContainsCountedTags();
      ProviderSearchFilters? result;
      await openTags(
        tester,
        options: ProviderSearchFilterOptions(tags: tags),
        initial: const ProviderSearchFilters(tags: {'tag2', 'tag341'}),
        onResult: (value) => result = value,
      );
      expect(find.byKey(const ValueKey('filterChip-tag341')), findsOneWidget);
      expect(find.byKey(const ValueKey('filterChip-tag100')), findsNothing);
      final more = find.byKey(const ValueKey('filter-tags-more'));
      await tester.ensureVisible(more);
      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('filterChip-tag100')), findsOneWidget);
      final chip = find.byKey(const ValueKey('filterChip-tag0'));
      await tester.ensureVisible(chip);
      tags.containsCalls = 0;
      await tester.tap(chip);
      await tester.pumpAndSettle();
      debugPrint('NAV0686 expanded_tag_membership_scans=${tags.containsCalls}');
      // The expanded chip list and Apply count share the same projection.
      expect(tags.containsCalls, 0);
      expect(find.text('تطبيق (3)'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('filterApply')));
      await tester.pumpAndSettle();
      expect(result?.tags, {'tag0', 'tag2', 'tag341'});
    },
  );

  testWidgets('static filter options do not rebuild after a chip frame', (
    tester,
  ) async {
    await openTags(tester);
    final apply = find.byKey(const ValueKey('filterApply'));
    final chip = find.byKey(const ValueKey('filterChip-بطل مضاد'));
    await tester.tap(chip);
    await tester.pump();
    expect(find.text('تطبيق (1)'), findsOneWidget);
    final tappedFrame = tester.widget<FilledButton>(apply);
    await tester.pump();
    final rebuilt = !identical(tester.widget<FilledButton>(apply), tappedFrame);
    // ignore: avoid_print
    print('NAV0682 idle_apply_rebuilt=$rebuilt');
    expect(rebuilt, isFalse);
    expect(find.text('تطبيق (1)'), findsOneWidget);
  });

  testWidgets('tags apply independently from genres and preserve sorting', (
    tester,
  ) async {
    ProviderSearchFilters? result;
    await openTags(
      tester,
      initial: const ProviderSearchFilters(sort: 'year_desc'),
      onResult: (value) => result = value,
    );
    expect(find.byKey(const ValueKey('filterCard-tags')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('filterChip-بطل مضاد')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('filterApply')));
    await tester.pumpAndSettle();
    expect(result?.tags, {'بطل مضاد'});
    expect(result?.genres, isEmpty);
    expect(result?.sort, 'year_desc');
  });
  testWidgets('reset clears tag selection', (tester) async {
    ProviderSearchFilters? result;
    await openTags(
      tester,
      initial: const ProviderSearchFilters(tags: {'بطل مضاد'}),
      onResult: (value) => result = value,
    );
    await tester.tap(find.byKey(const ValueKey('filterReset')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('filterApply')));
    await tester.pumpAndSettle();
    expect(result?.tags, isEmpty);
    expect(result?.count, 0);
  });
  testWidgets(
    'Anime tags are dropped when the manga category does not offer them',
    (tester) async {
      ProviderSearchFilters? result;
      await openTags(
        tester,
        withManga: true,
        options: const ProviderSearchFilterOptions(
          tags: ['بطل مضاد'],
          genres: ['أكشن'],
        ),
        initial: const ProviderSearchFilters(
          tags: {'بطل مضاد'},
          genres: {'أكشن'},
        ),
        onResult: (value) => result = value,
      );
      await tester.tap(find.byKey(const ValueKey('filterCategory-manga')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('filterCard-tags')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('filterApply')));
      await tester.pumpAndSettle();
      expect(result?.tags, isEmpty);
      expect(result?.genres, {'أكشن'});
    },
  );
  testWidgets(
    'large tag sets start bounded while keeping a previous selection visible',
    (tester) async {
      await openTags(
        tester,
        options: ProviderSearchFilterOptions(
          tags: [for (var i = 0; i < 342; i++) 'tag$i'],
        ),
        initial: const ProviderSearchFilters(tags: {'tag341'}),
      );
      expect(find.byKey(const ValueKey('filterChip-tag341')), findsOneWidget);
      expect(find.byKey(const ValueKey('filterChip-tag100')), findsNothing);
      final more = find.byKey(const ValueKey('filter-tags-more'));
      await tester.ensureVisible(more);
      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('filterChip-tag100')), findsOneWidget);
    },
  );
  testWidgets('AnimeWitcher filters require a year with a season', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<ProviderSearchFilters>(
                context: context,
                builder: (_) => const ProviderSearchFilterDialog(
                  options: ProviderSearchFilterOptions(
                    seasons: ['شتاء'],
                    years: ['2026'],
                  ),
                  initialValue: ProviderSearchFilters(),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('filterChip-شتاء')));
    await tester.pumpAndSettle();
    final button = tester.widget<FilledButton>(
      find.byKey(const ValueKey('filterApply')),
    );
    expect(button.onPressed, isNull);
    expect(find.text('اختر سنة مع الموسم'), findsOneWidget);
  });
  testWidgets(
    'studio, source, and version keep their existing expandable filters',
    (tester) async {
      ProviderSearchFilters? result;
      await openTags(
        tester,
        options: ProviderSearchFilterOptions(
          studios: [for (var i = 0; i < 20; i++) 'Studio $i'],
          sources: [for (var i = 0; i < 12; i++) 'Source $i'],
          versions: const ['مترجم', 'مدبلج', 'مترجم ومدبلج'],
        ),
        initial: const ProviderSearchFilters(studios: {'Studio 19'}),
        onResult: (value) => result = value,
      );

      expect(find.byType(DropdownButton<String>), findsNothing);
      expect(find.byKey(const ValueKey('filterCard-studio')), findsOneWidget);
      expect(find.byKey(const ValueKey('filterCard-source')), findsOneWidget);
      final scroller = find
          .descendant(
            of: find.byKey(const ValueKey('filterCards')),
            matching: find.byType(Scrollable),
          )
          .first;
      Future<void> reveal(Finder target) async {
        if (target.evaluate().isEmpty) {
          await tester.scrollUntilVisible(target, 160, scrollable: scroller);
        }
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
      }

      // The selected chip fits; the rest stay behind "عرض المزيد".
      expect(
        find.byKey(const ValueKey('filterChip-Studio 19')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('filterChip-Studio 12')), findsNothing);
      expect(find.byKey(const ValueKey('filterChip-Source 11')), findsNothing);

      final moreStudios = find.byKey(const ValueKey('filter-studio-more'));
      await reveal(moreStudios);
      expect(
        find.descendant(of: moreStudios, matching: find.text('عرض المزيد')),
        findsOneWidget,
      );
      await tester.tap(moreStudios);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('filterChip-Studio 12')),
        findsOneWidget,
      );

      final moreSources = find.byKey(const ValueKey('filter-source-more'));
      await reveal(moreSources);
      expect(
        find.descendant(of: moreSources, matching: find.text('عرض الكل')),
        findsOneWidget,
      );
      await tester.tap(moreSources);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('filterChip-Source 11')),
        findsOneWidget,
      );

      await reveal(find.byKey(const ValueKey('filterChip-Source 11')));
      await tester.tap(find.byKey(const ValueKey('filterChip-Source 11')));
      await reveal(find.byKey(const ValueKey('filterChip-مدبلج')));
      expect(find.byKey(const ValueKey('filterCard-version')), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('filterChip-مدبلج')).hitTestable(),
      );
      await tester.tap(find.byKey(const ValueKey('filterApply')));
      await tester.pumpAndSettle();

      expect(result?.studios, {'Studio 19'});
      expect(result?.sources, {'Source 11'});
      expect(result?.versions, {'مدبلج'});
    },
  );

  testWidgets('even a short studio list can overflow by label width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const wide = 'A studio with a really exceptionally long name';
    const short = 'Short';
    ProviderSearchFilters? result;
    await openTags(
      tester,
      options: const ProviderSearchFilterOptions(studios: [wide, short]),
      onResult: (value) => result = value,
    );
    final more = find.byKey(const ValueKey('filter-studio-more'));
    final wideChip = find.byKey(const ValueKey('filterChip-$wide'));
    expect(wideChip, findsNothing);
    expect(find.byKey(const ValueKey('filterChip-$short')), findsOneWidget);
    expect(more.hitTestable(), findsOneWidget);
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(wideChip.hitTestable(), findsOneWidget);
    expect(
      find.descendant(of: more, matching: find.text('عرض أقل')),
      findsOneWidget,
    );
    await tester.tap(wideChip);
    await tester.pumpAndSettle();
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(wideChip, findsNothing);
    expect(find.text('تطبيق (1)'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('filterApply')));
    await tester.pumpAndSettle();
    expect(result?.studios, {wide});
    expect(tester.takeException(), isNull);
  });
}
