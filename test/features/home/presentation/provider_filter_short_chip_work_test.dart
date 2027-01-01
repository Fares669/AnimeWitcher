import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/widgets/provider_search_filter_dialog.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _stock = bool.fromEnvironment('SHORT_FILTER_CHIPS_BASELINE');
const _frame = ValueKey('short-filter-chips-work-frame');
const _hiddenGenre = 'تصنيف مؤجل';
const _hiddenType = 'نوع غير معروض';
const _pinnedTag = 'وسم 30';
const _pinnedYear = '2010';
const _status = 'مكتمل';
const _type = 'مسلسل';
const _categories = [
  ProviderSearchFilterCategory(value: 'anime', label: 'الأنمي', icon: Icons.movie),
  ProviderSearchFilterCategory(value: 'manga', label: 'المانجا', icon: Icons.book),
];

Finder _key(String value) => find.byKey(ValueKey(value));
Finder _chip(String value) => _key('filterChip-$value');
Finder _label(String value) => find.descendant(of: _chip(value), matching: find.byType(Text));
Finder get _list => _key('filterCards');
Finder get _apply => _key('filterApply');

Map<String, Element> _mountedPills() => {
  for (final element in find.byWidgetPredicate(
    (widget) => widget is Material &&
      widget.key is ValueKey<String> &&
      (widget.key! as ValueKey<String>).value.startsWith('filterChip-'),
    skipOffstage: false,
  ).evaluate())
    (element.widget.key! as ValueKey<String>).value.substring(11): element,
};

bool _selected(WidgetTester t, String value) {
  final label = _label(value);
  expect(label, findsOneWidget);
  final data = t.getSemantics(label).getSemanticsData();
  expect(data.flagsCollection.isButton, isTrue);
  expect(data.hasAction(ui.SemanticsAction.tap), isTrue);
  return data.flagsCollection.isSelected == ui.Tristate.isTrue;
}

class _Mount {
  final genres = [for (var i = 1; i <= 18; i++) 'تصنيف $i'];
  late final options = ProviderSearchFilterOptions(
    statuses: const ['مكتمل', 'مستمر', 'قادم'],
    types: const ['مسلسل', 'فيلم', 'خاص'],
    seasons: const ['شتاء', 'ربيع', 'صيف', 'خريف'],
    years: [for (var year = 2026; year >= 2010; year--) '$year'],
    genres: genres,
    tags: [for (var i = 1; i <= 30; i++) 'وسم $i'],
  );
  final pendingManga = Completer<ProviderSearchFilterOptions>();
  final categoryLoads = <String>[];
  ProviderSearchFilters? result;
  String? appliedCategory;

  Future<void> open(WidgetTester t, {bool categories = false}) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    final previousHighlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    t.view.physicalSize = const Size(900, 1300);
    t.view.devicePixelRatio = 1;
    addTearDown(() {
      t.view.reset();
      debugDefaultTargetPlatformOverride = previousPlatform;
      FocusManager.instance.highlightStrategy = previousHighlight;
    });
    await t.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.android),
      builder: (context, child) => RepaintBoundary(
        key: _frame,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(navigationMode: NavigationMode.traditional),
          child: child!,
        ),
      ),
      home: Scaffold(body: Center(child: Builder(builder: (context) => TextButton(
        onPressed: () async {
          result = await showProviderSearchFilterSheet(
            context: context,
            builder: (_) => ProviderSearchFilterDialog(
              asSheet: true,
              options: options,
              // Unknown committed values are private draft choices, not visible
              // selections until the category actually offers those values.
              initialValue: const ProviderSearchFilters(
                genres: {_hiddenGenre},
                types: {_hiddenType},
                tags: {_pinnedTag},
                years: {_pinnedYear},
                sort: 'year_desc',
              ),
              categories: categories ? _categories : const [],
              category: categories ? 'anime' : null,
              optionsFor: (category) {
                categoryLoads.add(category);
                return pendingManga.future;
              },
              onCategoryApplied: (category) => appliedCategory = category,
            ),
          );
        },
        child: const Text('فتح الفلاتر'),
      )))),
    ));
    await t.tap(find.text('فتح الفلاتر'));
    await t.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byType(ProviderSearchFilterDialog), findsOneWidget);
    expect(Directionality.of(t.element(_list)), TextDirection.rtl);
    expect(find.text('تطبيق (2)'), findsOneWidget);
    expect(_chip(_pinnedTag), findsOneWidget);
    expect(_chip(_pinnedYear), findsOneWidget);
    expect(_chip(_hiddenGenre), findsNothing);
    expect(_chip(_hiddenType), findsNothing);
  }
}

Future<String> _pixels(WidgetTester t) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  return (await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      return sha256.convert(bytes.buffer.asUint8List(
        bytes.offsetInBytes, bytes.lengthInBytes,
      )).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

String _geometry(WidgetTester t, Iterable<String> values) {
  final keys = values.toList()..sort();
  return sha256.convert(utf8.encode([
    for (final value in keys)
      '$value:${t.getRect(_chip(value))}',
  ].join('|'))).toString();
}

class _Trace {
  _Trace(WidgetTester t) : pills = _mountedPills() {
    final viewport = t.getRect(_list);
    // Measure the actual short-group chips mounted in one roomy filter
    // viewport, not an assumed option count or virtual scroll population.
    expect(pills.length, greaterThanOrEqualTo(55));
    for (final value in pills.keys) {
      expect(viewport.contains(t.getRect(_chip(value)).center), isTrue, reason: value);
      inks[value] = t.element(find.descendant(of: _chip(value), matching: find.byType(InkWell)));
    }
  }

  final Map<String, Element> pills;
  final inks = <String, Element>{};
  final samples = <(int, int, int)>[];

  Future<void> tap(WidgetTester t, String target) async {
    final targetPill = pills[target]!;
    final targetInk = inks[target]!;
    final focus = Focus.of(t.element(_label(target)));
    expect(focus.context!.findAncestorWidgetOfExactType<Material>()?.key, targetPill.widget.key);
    focus.requestFocus();
    await t.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, same(focus));

    int materialBuilds = 0, siblingInkBuilds = 0, targetInkBuilds = 0;
    final materials = pills.values.toSet();
    final inkElements = inks.values.toSet();
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      if (materials.contains(element)) materialBuilds++;
      if (identical(element, targetInk)) {
        // The admitted tap legitimately changes this ripple/focus state.
        targetInkBuilds++;
      } else if (inkElements.contains(element)) {
        siblingInkBuilds++;
      }
    };
    try {
      await t.tap(_chip(target).hitTestable());
      await t.pumpAndSettle();
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    samples.add((materialBuilds, siblingInkBuilds, targetInkBuilds));
    expect(_mountedPills(), pills);
    expect(materialBuilds, _stock ? pills.length : 1);
    expect(siblingInkBuilds, _stock ? pills.length - 1 : 0);
    expect(targetInkBuilds, greaterThanOrEqualTo(1));
    expect(FocusManager.instance.primaryFocus, same(focus));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final readex = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      readex.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await readex.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  testWidgets('short filter groups retain unchanged sibling pills on real selection taps', (t) async {
    final semantics = t.ensureSemantics();
    try {
      final h = _Mount();
      await h.open(t);
      final trace = _Trace(t);
      final route = ModalRoute.of(t.element(_list));
      final listElement = t.element(_list);
      expect(_selected(t, _pinnedTag), isTrue);
      expect(_selected(t, _pinnedYear), isTrue);
      final frames = <String>[await _pixels(t)];
      final geometry = <String>[_geometry(t, trace.pills.keys)];
      const targets = ['تصنيف 1', 'وسم 1', _status, 'تصنيف 1', 'وسم 2', _type, 'وسم 1', _status];
      const counts = [3, 4, 5, 4, 5, 6, 5, 4];
      final chosen = <String>{_pinnedYear, _pinnedTag};
      for (var i = 0; i < targets.length; i++) {
        final target = targets[i];
        await trace.tap(t, target);
        if (!chosen.remove(target)) chosen.add(target);
        expect(_selected(t, target), chosen.contains(target));
        expect(_selected(t, _pinnedTag), isTrue);
        expect(_selected(t, _pinnedYear), isTrue);
        expect(find.text('تطبيق (${counts[i]})'), findsOneWidget);
        expect(t.widget<FilledButton>(_apply).onPressed, isNotNull);
        expect(t.element(_list), same(listElement));
        expect(ModalRoute.of(t.element(_list)), same(route));
        frames.add(await _pixels(t));
        geometry.add(_geometry(t, trace.pills.keys));
      }
      debugPrint('SHORT_FILTER_CHIP_WORK mounted=${trace.pills.length} material/siblingInk/targetInk=${trace.samples}');
      debugPrint('SHORT_FILTER_CHIP_FRAMES ${frames.join(",")}');
      debugPrint('SHORT_FILTER_CHIP_GEOMETRY ${geometry.join(",")}');
      await t.tap(_apply);
      await t.pumpAndSettle();
      expect(h.result?.years, {_pinnedYear});
      expect(h.result?.tags, {_pinnedTag, 'وسم 2'});
      expect(h.result?.types, {_type});
      expect(h.result?.statuses, isEmpty);
      expect(h.result?.genres, isEmpty);
      expect(h.result?.sort, 'year_desc');
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('short filter snapshots refresh mutable options, latest drafts, category and column changes', (t) async {
    final semantics = t.ensureSemantics();
    try {
      final h = _Mount();
      await h.open(t, categories: true);
      final frames = <String>[];
      expect(_selected(t, _pinnedTag), isTrue);
      expect(_selected(t, _pinnedYear), isTrue);

      // A previously unoffered selection becomes an offered displayed value
      // through the same List object. An unrelated normal tap must pick it up.
      final original = h.genres.first;
      h.genres[0] = _hiddenGenre;
      await t.tap(_chip(_status));
      await t.pumpAndSettle();
      expect(_chip(original), findsNothing);
      expect(_selected(t, _hiddenGenre), isTrue);
      expect(find.text('تطبيق (4)'), findsOneWidget);
      frames.add(await _pixels(t));
      await t.tap(_chip(_hiddenGenre));
      await t.pumpAndSettle();
      expect(_selected(t, _hiddenGenre), isFalse);
      expect(find.text('تطبيق (3)'), findsOneWidget);

      // The reset replaces the private draft's sets. A visually unchanged
      // nonselected pill may be retained; its next tap must update the new set.
      final unchangedType = t.widget<Material>(_chip(_type));
      await t.tap(_key('filterReset'));
      await t.pumpAndSettle();
      expect(find.text('تطبيق'), findsOneWidget);
      expect(_selected(t, _type), isFalse);
      expect(t.widget<Material>(_chip(_type)), _stock ? isNot(same(unchangedType)) : same(unchangedType));
      await t.tap(_chip(_type));
      await t.pumpAndSettle();
      expect(_selected(t, _type), isTrue);
      expect(find.text('تطبيق (1)'), findsOneWidget);
      frames.add(await _pixels(t));

      await t.tap(_key('filterCategory-manga'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 16));
      expect(h.categoryLoads, ['manga']);
      expect(t.widget<FilledButton>(_apply).onPressed, isNull);
      expect(_chip(_type), findsNothing);
      h.pendingManga.complete(const ProviderSearchFilterOptions(
        genres: [_hiddenGenre, 'فئة مانجا'],
      ));
      await t.pumpAndSettle();
      expect(_selected(t, _hiddenGenre), isTrue);
      expect(find.text('تطبيق (1)'), findsOneWidget);
      await t.tap(_chip('فئة مانجا'));
      await t.pumpAndSettle();
      expect(find.text('تطبيق (2)'), findsOneWidget);
      frames.add(await _pixels(t));
      await t.tap(_key('filterCategory-anime'));
      await t.pumpAndSettle();
      expect(_chip('فئة مانجا'), findsNothing);
      expect(_selected(t, _type), isTrue);
      expect(_selected(t, _hiddenGenre), isFalse);
      expect(find.text('تطبيق (1)'), findsOneWidget);

      expect(_chip('2020'), findsOneWidget);
      t.view.physicalSize = const Size(390, 1300);
      await t.pumpAndSettle();
      expect(_chip('2022'), findsOneWidget);
      expect(_chip('2020'), findsNothing);
      expect(_selected(t, _type), isTrue);
      final yearMore = find.descendant(of: _key('filterCard-year'), matching: find.byType(TextButton));
      await t.ensureVisible(yearMore);
      await t.tap(yearMore.hitTestable());
      await t.pumpAndSettle();
      await t.ensureVisible(_chip(_pinnedYear));
      await t.tap(_chip(_pinnedYear).hitTestable());
      await t.pumpAndSettle();
      expect(_selected(t, _pinnedYear), isTrue);
      await t.ensureVisible(yearMore);
      await t.tap(yearMore.hitTestable());
      await t.pumpAndSettle();
      expect(_chip(_pinnedYear), findsOneWidget);
      await t.ensureVisible(_chip(_pinnedYear));
      await t.pumpAndSettle();
      expect(_selected(t, _pinnedYear), isTrue);
      expect(_chip('2020'), findsNothing);
      expect(find.text('تطبيق (2)'), findsOneWidget);
      frames.add(await _pixels(t));
      debugPrint('SHORT_FILTER_CHIP_EDGE_FRAMES ${frames.join(",")}');

      await t.tap(_apply);
      await t.pumpAndSettle();
      expect(h.appliedCategory, 'anime');
      expect(h.result?.years, {_pinnedYear});
      expect(h.result?.types, {_type});
      expect(h.result?.genres, isEmpty);
      expect(h.result?.tags, isEmpty);
      expect(h.result?.sort, 'year_desc');
      expect(h.categoryLoads, ['manga']);
    } finally {
      semantics.dispose();
    }
  });
}
