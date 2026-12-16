import 'dart:async';

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/widgets/provider_search_filter_dialog.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'phone_render.dart';
import 'filter_route_scenario.dart';

const _options = ProviderSearchFilterOptions(genres: ['رحلات', 'خيال']);
const _note =
    'الكل يبحث في كل الأقسام معًا. اختر أنمي أو انميشن أو مانجا لتصفية قسم منها.';
Finder _by(String key) => find.byKey(ValueKey(key));

Future<void> _open(
  WidgetTester t, {
  Size size = const Size(360, 760),
  double scale = 1,
  bool reduceMotion = false,
  ProviderSearchFilterOptions options = _options,
  ProviderSearchFilters initial = const ProviderSearchFilters(),
  List<ProviderSearchFilterCategory> categories = filterCategories,
  ValueChanged<String>? applied,
  ValueChanged<ProviderSearchFilters?>? onReturn,
  Future<ProviderSearchFilterOptions> Function(String)? load,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await useDiscoveryFonts(t);
  await t.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: AppTheme.createDarkTheme(null)
          .copyWith(platform: TargetPlatform.iOS),
      builder: (context, navigator) => RepaintBoundary(
        key: phoneRegion,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            disableAnimations: reduceMotion,
          ),
          child: navigator!,
        ),
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              final result = await showProviderSearchFilterSheet(
                context: context,
                builder: (_) => ProviderSearchFilterDialog(
                  asSheet: true,
                  options: options,
                  initialValue: initial,
                  categories: categories,
                  category: categories.first.value,
                  optionsFor: load,
                  onCategoryApplied: applied,
                ),
              );
              onReturn?.call(result);
            },
            child: const Text('فتح'),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('فتح'));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('a synchronous options failure can retry the same category', (
    t,
  ) async {
    var calls = 0;
    await _open(
      t,
      load: (_) {
        if (++calls == 1) throw StateError('unavailable category');
        return Future.value(
          const ProviderSearchFilterOptions(types: ['مانهوا']),
        );
      },
    );
    await t.tap(_by('filterCategory-manga'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    await t.tap(_by('filterRetry'));
    await t.pumpAndSettle();
    expect(find.text('مانهوا'), findsOneWidget);
    expect(calls, 2);
  });

  testWidgets('same-frame category and apply cannot send previous choices', (
    t,
  ) async {
    final held = Completer<ProviderSearchFilterOptions>();
    final sent = <String>[];
    await _open(t, load: (_) => held.future, applied: sent.add);
    await t.tap(_by('filterCategory-manga'));
    await t.tap(_by('filterApply'));
    await t.pump();
    expect(sent, isEmpty);
    held.complete(const ProviderSearchFilterOptions(types: ['مانهوا']));
    await t.pumpAndSettle();
    await t.tap(_by('filterApply'));
    await t.pumpAndSettle();
    expect(sent, ['manga']);
  });

  testWidgets('season validation applies before a scheduled rebuild', (
    t,
  ) async {
    ProviderSearchFilters? result;
    await _open(
      t,
      options: const ProviderSearchFilterOptions(
        seasons: ['شتاء'],
        years: ['2024'],
      ),
      onReturn: (v) => result = v,
    );
    await t.tap(_by('filterChip-شتاء'));
    await t.tap(_by('filterApply'));
    await t.pumpAndSettle();
    expect(result, isNull);
    await t.tap(_by('filterChip-2024'));
    await t.pumpAndSettle();
    await t.tap(_by('filterApply'));
    await t.pumpAndSettle();
    expect(result?.years, {'2024'});
    expect(result?.seasons, {'شتاء'});
  });

  testWidgets('two quick applies return only one filter result', (t) async {
    final sent = <String>[];
    await _open(t, applied: sent.add);
    final target = t.getCenter(_by('filterApply'));
    await t.tapAt(target);
    await t.tapAt(target);
    await t.pumpAndSettle();
    expect(sent, ['anime']);
    expect(find.text('فتح'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('a long empty-category explanation scrolls on a short phone', (
    t,
  ) async {
    await _open(
      t,
      options: const ProviderSearchFilterOptions(),
      size: const Size(568, 320),
      scale: 2,
      categories: const [
        ProviderSearchFilterCategory(
          value: 'all',
          label: 'الكل',
          icon: Icons.apps,
          noFiltersNote: _note,
        ),
        ...filterCategories,
      ],
    );
    expect(t.takeException(), isNull);
    final text = find.text(_note);
    await Scrollable.ensureVisible(t.element(text), alignment: 1);
    await t.pumpAndSettle();
    expect(
      t.getBottomLeft(text).dy,
      lessThan(t.getTopLeft(_by('filterApply')).dy),
    );
    expect(_by('filterApply').hitTestable(), findsOneWidget);
  });

  testWidgets('each category is tall enough for a direct thumb tap', (t) async {
    await _open(t);
    final button = _by('filterCategory-manga');
    final box = t.getRect(button);
    debugPrint('category height: ${box.height}');
    expect(box.height, greaterThanOrEqualTo(44));
    await t.tapAt(Offset(box.center.dx, box.bottom - 1));
    await t.pumpAndSettle();
    expect(find.text('لا توجد فلاتر لهذا القسم'), findsOneWidget);
  });

  testWidgets(
    'large Arabic studio names remain distinguishable before selecting',
    (t) async {
      const prefix = 'استوديو الإنتاج والرسوم المتحركة';
      const name = '$prefix في طوكيو';
      const sibling = '$prefix في أوساكا';
      ProviderSearchFilters? result;
      await _open(
        t,
        size: const Size(320, 680),
        scale: 1.75,
        options: const ProviderSearchFilterOptions(studios: [name, sibling]),
        onReturn: (v) => result = v,
      );
      // Neither oversized label can fit the one-row preview; the expanded
      // list must still expose the entire names, including their suffixes.
      final more = _by('filter-studio-more');
      expect(find.text(name), findsNothing);
      expect(find.text(sibling), findsNothing);
      expect(more.hitTestable(), findsOneWidget);
      await t.tap(more);
      await t.pumpAndSettle();
      await captureDiscovery(t, 'filter-studios');
      for (final text in [name, sibling]) {
        final para = t.renderObject<RenderParagraph>(find.text(text));
        expect(para.didExceedMaxLines, isFalse, reason: text);
      }
      await t.tap(find.text(sibling));
      await t.pumpAndSettle();
      await t.tap(_by('filterApply'));
      await t.pumpAndSettle();
      expect(result?.studios, {sibling});
    },
  );

  testWidgets(
    'year disclosure reaches its complete extent immediately with motion off',
    (t) async {
      await _open(
        t,
        reduceMotion: true,
        options: ProviderSearchFilterOptions(
          years: [for (int i = 0; i < 15; i++) '${2026 - i}'],
        ),
      );
      final years = _by('filterCard-year');
      await t.tap(find.text('عرض المزيد'));
      await t.pump();
      final first = t.getSize(years).height;
      await t.pumpAndSettle();
      final settled = t.getSize(years).height;
      debugPrint('release year height: $first -> $settled');
      expect(first, settled);
    },
  );

  testWidgets('expanding a studio list does not expand unrelated categories', (
    t,
  ) async {
    final studios = [for (int i = 0; i < 20; i++) 'Studio $i'];
    await _open(
      t,
      options: ProviderSearchFilterOptions(studios: studios),
      load: (_) async =>
          ProviderSearchFilterOptions(studios: studios.reversed.toList()),
    );
    await t.tap(_by('filter-studio-more'));
    await t.pumpAndSettle();
    expect(find.text('Studio 19'), findsOneWidget);
    await t.tap(_by('filterCategory-manga'));
    await t.pumpAndSettle();
    expect(find.text('Studio 0'), findsNothing);
    expect(find.text('Studio 19'), findsOneWidget);
    await t.tap(_by('filterCategory-anime'));
    await t.pumpAndSettle();
    expect(find.text('Studio 19'), findsOneWidget);
  });

  testWidgets('large Apply label and count fit their button', (t) async {
    await _open(
      t,
      scale: 3,
      initial: const ProviderSearchFilters(genres: {'رحلات', 'خيال'}),
      size: const Size(390, 844),
    );
    final box = t.getRect(_by('filterApply'));
    final text = find.text('تطبيق (2)');
    final p = t.renderObject<RenderParagraph>(text);
    final boxes = p.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: p.text.toPlainText().length),
    );
    final ink = boxes
        .map((b) => b.toRect().shift(p.localToGlobal(Offset.zero)))
        .reduce((a, b) => a.expandToInclude(b));
    debugPrint('apply box=$box ink=$ink');
    expect(box.contains(ink.topLeft), isTrue);
    expect(box.contains(ink.bottomRight - const Offset(.01, .01)), isTrue);
  });
}
