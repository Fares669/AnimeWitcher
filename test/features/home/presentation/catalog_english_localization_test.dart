import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/features/home/presentation/widgets/latest_manga_chapters_section.dart';
import 'package:animewitcher/features/home/presentation/widgets/provider_search_filter_dialog.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_action_buttons.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/glass_dialog.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'filter route switches language with the original selected value',
    (tester) async {
      tester.view.physicalSize = const Size(600, 930);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final language = ValueNotifier(const Locale('ar'));
      addTearDown(language.dispose);
      ProviderSearchFilters? applied;
      await tester.pumpWidget(
        ValueListenableBuilder<Locale>(
          valueListenable: language,
          builder: (_, locale, _) => MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, navigator) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.6)),
              child: navigator!,
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () async {
                    applied = await showGlassDialog<ProviderSearchFilters>(
                      context: context,
                      builder: (_) => const ProviderSearchFilterDialog(
                        initialValue: ProviderSearchFilters(),
                        options: ProviderSearchFilterOptions(
                          types: ['فيلم'],
                          seasons: ['الربيع'],
                          sources: ['لايت نوفل غير معروف'],
                        ),
                      ),
                    );
                  },
                  child: const Text('Open filter route'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open filter route'));
      await tester.pumpAndSettle();
      expect(find.text('فلاتر البحث'), findsOneWidget);
      expect(find.text('فيلم'), findsOneWidget);
      expect(find.text('الربيع'), findsOneWidget);
      expect(find.text('لايت نوفل غير معروف'), findsOneWidget);

      language.value = const Locale('en');
      await tester.pumpAndSettle();
      expect(find.text('Search filters'), findsOneWidget);
      expect(find.text('Movie'), findsOneWidget);
      expect(find.text('Spring'), findsOneWidget);
      expect(find.text('Source'), findsOneWidget);
      expect(find.text('لايت نوفل غير معروف'), findsOneWidget);
      expect(find.text('فيلم'), findsNothing);
      final chip = find.byKey(const ValueKey<String>('filterChip-فيلم'));
      expect(chip, findsOneWidget);
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(find.text('Apply (1)'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey<String>('filterApply')));
      await tester.pumpAndSettle();
      expect(applied?.types, equals({'فيلم'}));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Search clear button exposes English tooltip and busy semantics',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final focus = FocusNode();
        addTearDown(focus.dispose);
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Center(
                child: SearchFieldClearButton(
                  focusNode: focus,
                  searching: true,
                  onPressed: () {},
                ),
              ),
            ),
          ),
        );
        expect(find.byTooltip('Clear'), findsOneWidget);
        expect(find.byTooltip('مسح'), findsNothing);
        final live = find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.liveRegion == true &&
              widget.properties.value == 'Searching',
        );
        expect(live, findsOneWidget);
        expect(tester.getSemantics(live).value, 'Searching');
      } finally {
        semantics.dispose();
      }
    },
  );

  test('latest chapter relative time has English singular and plural', () {
    final now = DateTime.utc(2026, 12, 18);
    String en(Duration duration) => mangaChapterReleaseTime(
      now.subtract(duration),
      now: now,
      english: true,
    );
    expect(en(Duration.zero), 'Just now');
    expect(en(const Duration(minutes: 1)), '1 minute ago');
    expect(en(const Duration(hours: 2)), '2 hours ago');
    expect(en(const Duration(days: 30)), '1 month ago');
    expect(en(const Duration(days: 720)), '2 years ago');
    expect(
      mangaChapterReleaseTime(now.subtract(const Duration(hours: 2)), now: now),
      'منذ ساعتين',
    );
  });

  testWidgets('English chapter badge leaves a provider title untouched', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: LatestMangaChapterCard(
            entry: MangaLatestChapter(
              manga: MultimediaItem(
                title: 'اسم المصدر',
                url: 'manga://sample',
                posterUrl: '',
                contentType: MultimediaContentType.manga,
              ),
              chapter: MangaChapter(
                id: '2.5',
                mangaId: 'sample',
                url: 'chapter://2.5',
                name: 'تكملة القصة',
                number: 2.5,
              ),
            ),
            heroTag: 'fixture-chapter',
            onTap: () {},
          ),
        ),
      ),
    );
    final card = tester.widget<MultimediaCard>(find.byType(MultimediaCard));
    expect(card.title, 'اسم المصدر');
    expect(card.episodeBadge, 'Chapter 2.5 · تكملة القصة');
    expect(tester.takeException(), isNull);
  });
}
