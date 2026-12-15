import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/widgets/provider_search_filter_dialog.dart';
import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
// Keep the app's Material compatibility types in these route tests.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/test_fonts.dart';
import 'filter_route_scenario.dart';

const cap = ValueKey('capture-filter');
const choices = [
  ...filterCategories,
  ProviderSearchFilterCategory(
    value: 'animation',
    label: 'رسوم متحركة',
    icon: Icons.brush,
  ),
  ProviderSearchFilterCategory(
    value: 'person',
    label: 'الأشخاص',
    icon: Icons.people,
  ),
  ProviderSearchFilterCategory(value: 'all', label: 'الكل', icon: Icons.apps),
  ProviderSearchFilterCategory(
    value: 'actors',
    label: 'الممثلون',
    icon: Icons.face,
  ),
];
final years = [for (var i = 2026; i > 2006; i--) '$i'];
Future<void> surface(
  WidgetTester t, {
  double scale = 1,
  ProviderSearchFilterOptions? options,
  ProviderSearchFilters? filter,
  bool categories = false,
  bool shippingDomains = false,
  Size size = const Size(360, 780),
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.runAsync(() async {
    await TestFonts.loadFamily(AppTheme.appFontFamily, [
      for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold'])
        'assets/fonts/readex_pro/ReadexPro-$w.ttf',
    ]);
    await TestFonts.loadFamily('MaterialIcons', [
      TestFonts.materialFont('MaterialIcons-Regular.otf'),
    ]);
  });
  final theme = AppTheme.createDarkTheme(null);
  await t.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: theme,
      builder: (c, child) => MediaQuery(
        data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: RepaintBoundary(
        key: cap,
        child: Builder(
          builder: (context) => ProviderSearchFilterDialog(
            asSheet: true,
            options:
                options ??
                ProviderSearchFilterOptions(
                  years: years,
                  types: const ['فيلم', 'مسلسل'],
                  genres: const ['غموض', 'خيال'],
                ),
            initialValue:
                filter ?? const ProviderSearchFilters(years: {'2026'}),
            categories: !categories
                ? const []
                : shippingDomains
                ? [
                    for (final domain in SearchDomain.values)
                      ProviderSearchFilterCategory(
                        value: domain.name,
                        label: searchDomainLabel(context, domain),
                        icon: searchDomainIcon(domain),
                      ),
                  ]
                : choices,
            category: categories ? 'anime' : null,
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

Finder key(String key) => find.byKey(ValueKey(key));
RenderParagraph para(WidgetTester t, Finder text) =>
    t.renderObject<RenderParagraph>(
      find.descendant(of: text, matching: find.byType(RichText)).first,
    );

void main() {
  testWidgets(
    '101 pending category cannot commit stale filters, then commits the real result',
    verifyFilterRoute,
  );
  testWidgets(
    '102 failed options offer retry without dismissing the modal or losing the draft',
    (t) async {
      var reads = 0;
      ProviderSearchFilters? result;
      await openFilterRoute(
        t,
        options: const ProviderSearchFilterOptions(genres: ['غموض']),
        initial: const ProviderSearchFilters(genres: {'غموض'}),
        load: (_) async {
          if (++reads == 1) throw StateError('offline fixture');
          return const ProviderSearchFilterOptions(genres: ['غموض', 'خيال']);
        },
        onReturn: (_, r) => result = r,
      );
      await t.tap(key('filterCategory-manga'));
      await t.pumpAndSettle();
      debugPrint(
        'DISC102 retries=${key('filterRetry').evaluate().length} misleadingEmpty=${find.text('لا توجد فلاتر لهذا القسم').evaluate().length}',
      );
      expect(find.text('لا توجد فلاتر لهذا القسم'), findsNothing);
      expect(t.widget<FilledButton>(key('filterApply')).onPressed, isNull);
      await t.tap(key('filterRetry'));
      await t.pumpAndSettle();
      await t.tap(key('filterApply'));
      await t.pumpAndSettle();
      expect(reads, 2);
      expect(result?.genres, {'غموض'});
    },
  );
  testWidgets(
    '103 a hidden anime season cannot disable Apply in a category without seasons',
    (t) async {
      ProviderSearchFilters? result;
      await openFilterRoute(
        t,
        options: const ProviderSearchFilterOptions(
          seasons: ['شتاء'],
          years: ['2024'],
        ),
        initial: const ProviderSearchFilters(seasons: {'شتاء'}),
        load: (_) async => const ProviderSearchFilterOptions(genres: ['رعب']),
        onReturn: (_, r) => result = r,
      );
      expect(t.widget<FilledButton>(key('filterApply')).onPressed, isNull);
      await t.tap(key('filterCategory-manga'));
      await t.pumpAndSettle();
      final allowed =
          t.widget<FilledButton>(key('filterApply')).onPressed != null;
      debugPrint('DISC103 mangaCanApply=$allowed');
      expect(allowed, isTrue);
      await t.tap(key('filterApply'));
      await t.pumpAndSettle();
      expect(result?.seasons, isEmpty);
    },
  );
  testWidgets(
    '104 a single-year provider does not advertise multiple year selection',
    (t) async {
      await surface(
        t,
        options: ProviderSearchFilterOptions(
          years: years,
          singleSelection: true,
        ),
      );
      final yearCard = key('filterCard-year');
      final multi = find.descendant(of: yearCard, matching: find.text('متعدد'));
      debugPrint('DISC104 multipleBadge=${multi.evaluate().length}');
      expect(multi, findsNothing);
      await t.tap(key('filterChip-2025'));
      await t.pump();
      expect(find.text('تطبيق (1)'), findsOneWidget);
    },
  );
  testWidgets(
    '105 selected and cleared search filters expose their state to screen readers',
    (t) async {
      await surface(
        t,
        options: const ProviderSearchFilterOptions(genres: ['غموض', 'خيال']),
        filter: const ProviderSearchFilters(genres: {'غموض'}),
      );
      final chip = key('filterChip-غموض');
      // Address the labelled accessibility node, not its decorative Material.
      final label = find.descendant(of: chip, matching: find.text('غموض'));
      final data = t.getSemantics(label).getSemanticsData();
      final selected = data.flagsCollection;
      expect(data.label, 'غموض');
      expect(data.hasAction(ui.SemanticsAction.tap), isTrue);
      debugPrint(
        'DISC105 selected=${selected.isSelected} button=${selected.isButton}',
      );
      expect(selected.isSelected, ui.Tristate.isTrue);
      expect(selected.isButton, isTrue);
      await t.tap(chip);
      await t.pump();
      expect(
        t.getSemantics(label).getSemanticsData().flagsCollection.isSelected,
        ui.Tristate.isFalse,
      );
    },
  );
  testWidgets(
    '106 large Arabic category text keeps the requested physical scale',
    (t) async {
      await surface(t, scale: 2, categories: true);
      final render = para(t, find.text('رسوم متحركة'));
      final scale = render.getTransformTo(null).getMaxScaleOnAxis();
      // This is a planar transform; the z scale stays 1 under a FittedBox.
      final effective = render.getTransformTo(null).entry(0, 0);
      debugPrint(
        'DISC106 effectiveLabelScale=$effective fullTransformScale=$scale',
      );
      expect(effective, closeTo(1, .01));
    },
  );
  testWidgets(
    '107 large Arabic title and active count do not clip or intersect Reset',
    (t) async {
      await surface(t, scale: 2, categories: true);
      final title = find.text('فلاتر البحث');
      final label = para(t, title);
      final collision = t
          .getRect(title)
          .overlaps(t.getRect(key('filterReset')));
      debugPrint(
        'DISC107 titleTruncated=${label.didExceedMaxLines} resetOverlap=$collision',
      );
      expect(label.didExceedMaxLines, isFalse);
      expect(collision, isFalse);
      expect(find.text('تطبيق (1)'), findsOneWidget);
    },
  );
  testWidgets(
    '108 four-digit release years stay legible on a narrow phone at 200 percent',
    (t) async {
      await surface(
        t,
        scale: 2,
        options: ProviderSearchFilterOptions(years: years),
      );
      final year = para(t, find.text('2026'));
      final scaled = year.getTransformTo(null).entry(0, 0);
      debugPrint(
        'DISC108 yearWidth=${year.size.width} truncated=${year.didExceedMaxLines} transform=$scaled',
      );
      expect(year.didExceedMaxLines, isFalse);
      expect(scaled, closeTo(1, .01));
    },
  );
  testWidgets(
    '109 filter hit targets are at least 48dp high for touch without changing selection',
    (t) async {
      await surface(
        t,
        options: const ProviderSearchFilterOptions(genres: ['غموض', 'خيال']),
        filter: const ProviderSearchFilters(),
      );
      final chip = key('filterChip-غموض');
      final rect = t.getRect(chip);
      debugPrint('DISC109 chipHeight=${rect.height}');
      expect(rect.height, greaterThanOrEqualTo(48));
      await t.tapAt(Offset(rect.center.dx, rect.bottom - 1));
      await t.pump();
      expect(find.text('تطبيق (1)'), findsOneWidget);
    },
  );
  testWidgets('large Arabic filters match the reviewed 360x780 Linux render', (
    t,
  ) async {
    await surface(t, scale: 2, categories: true, shippingDomains: true);
    final heading = find.text('فلاتر البحث');
    final ink = t.renderObject<RenderParagraph>(heading).text.style?.color;
    expect(ink, Theme.of(t.element(heading)).colorScheme.onSurface);
    await expectLater(
      find.byKey(cap),
      matchesGoldenFile('goldens/filters_ar_large.png'),
    );
  }, skip: !Platform.isLinux);
}
