import 'dart:convert';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/catalog_label.dart';
import 'package:animewitcher/core/utils/responsive_breakpoints.dart';
import 'package:animewitcher/features/home/presentation/view_all_screen.dart';
import 'package:animewitcher/features/home/presentation/widgets/media_horizontal_list.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:animewitcher/shared/widgets/paged_rail.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride, debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _frame = ValueKey('desktop-viewport-work-frame');
const _title = 'مختارات';

List<double> _rect(Rect rect) => [
  rect.left,
  rect.top,
  rect.width,
  rect.height,
];

Future<String> _pixels(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_frame),
  );
  return (await tester.runAsync(() async {
    final picture = await boundary.toImage(pixelRatio: 1).timeout(
      const Duration(seconds: 5),
    );
    try {
      final data = (await picture.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return sha256
          .convert(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          )
          .toString();
    } finally {
      picture.dispose();
    }
  }))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final readex = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      readex.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await readex.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  testWidgets('real Linux desktop shelf keeps viewport geometry through scroll and resize', (
    tester,
  ) async {
    final oldPlatform = debugDefaultTargetPlatformOverride;
    final oldFallback = artworkFallbackEnabled.value;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    artworkFallbackEnabled.value = false;
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.reset();
      debugDefaultTargetPlatformOverride = oldPlatform;
      artworkFallbackEnabled.value = oldFallback;
    });

    final items = List<MultimediaItem>.unmodifiable([
      for (var index = 0; index < 30; index++)
        MultimediaItem(
          title: 'اختيار $index',
          url: '/fixture/viewport/$index',
          posterUrl: '',
          contentType: MultimediaContentType.anime,
          provider: 'fixture',
          year: 2024,
        ),
    ]);
    final locale = ValueNotifier(const Locale('ar'));
    final brightness = ValueNotifier(Brightness.dark);
    final opened = <MultimediaItem>[];
    addTearDown(locale.dispose);
    addTearDown(brightness.dispose);

    final trace = <Map<String, Object?>>[];
    final seen = <int>{};

    await tester.pumpWidget(
      ProviderScope(
        child: ValueListenableBuilder<Locale>(
          valueListenable: locale,
          builder: (_, language, _) =>
              ValueListenableBuilder<Brightness>(
                valueListenable: brightness,
                builder: (_, currentBrightness, _) => MaterialApp(
                  debugShowCheckedModeBanner: false,
                  locale: language,
                  localizationsDelegates: AppLocalizations.localizationsDelegates,
                  supportedLocales: AppLocalizations.supportedLocales,
                  theme: ThemeData(
                    brightness: currentBrightness,
                    fontFamily: AppTheme.appFontFamily,
                    platform: TargetPlatform.linux,
                  ),
                  // No moving backdrop or fallback network request; the real
                  // ready-card layout and scroll mechanics remain unchanged.
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      disableAnimations: true,
                    ),
                    child: child!,
                  ),
                  home: Scaffold(
                    body: Align(
                      alignment: Alignment.topCenter,
                      child: RepaintBoundary(
                        key: _frame,
                        child: MediaHorizontalList(
                          title: _title,
                          mediaList: items,
                          category: ViewAllCategory.providerContent,
                          heroTagPrefix: 'viewport-work',
                          forcePortrait: true,
                          cardTiming: MultimediaCardTiming.catalog,
                          showViewAll: false,
                          onTap: opened.add,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
        ),
      ),
    );

    Future<void> settle() async {
      await tester.pumpAndSettle(
        const Duration(milliseconds: 16),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 3),
      );
    }

    final rail = find.byType(PagedRail);
    Finder card(int index) => find.byKey(ValueKey('$_title-rail-$index'));

    ScrollPosition position() => tester.state<ScrollableState>(
      find.descendant(of: rail, matching: find.byType(Scrollable)),
    ).position;

    Future<List<int>> capture(String phase) async {
      final visible = <int>[];
      final cards = <Object>[];
      for (var index = 0; index < items.length; index++) {
        final target = card(index).hitTestable();
        if (target.evaluate().isEmpty) continue;
        visible.add(index);
        seen.add(index);
        cards.add([index, ..._rect(tester.getRect(target))]);
      }
      expect(visible, isNotEmpty);
      final scroll = position();
      trace.add({
        'phase': phase,
        'cards': cards,
        'rail': _rect(tester.getRect(rail)),
        'pixels': scroll.pixels,
        'max': scroll.maxScrollExtent,
        'axis': scroll.axisDirection.name,
        'frame': await _pixels(tester),
      });
      return visible;
    }

    await settle();
    final first = await capture('1280-head');
    expect(first, containsAll([0, 1]));
    expect(tester.getCenter(card(0)).dx, greaterThan(tester.getCenter(card(1)).dx));

    // Sweep the real lazy rail through its full 30-card inventory, using
    // less than a viewport's width per jump so every card becomes visible.
    for (var step = 1; step <= 8; step++) {
      final scroll = position();
      scroll.jumpTo(scroll.maxScrollExtent * step / 8);
      await settle();
      final visible = await capture('1280-scroll-$step');
      if (step == 8) expect(visible, contains(29));
    }
    expect(seen.length, greaterThanOrEqualTo(28));

    tester.view.physicalSize = const Size(1600, 720);
    await settle();
    final wide = await capture('1600-resize');
    expect(wide, isNotEmpty);

    tester.view.physicalSize = const Size(1280, 720);
    await settle();
    await capture('1280-resize-back');

    locale.value = const Locale('en');
    brightness.value = Brightness.light;
    await settle();
    final english = await capture('1280-en-light');
    final target = english[english.length ~/ 2];
    await tester.tap(card(target).hitTestable());
    await settle();
    expect(opened, [items[target]]);
    trace.add({'opened': target});

    debugPrintSynchronously('C47_VIEWPORT_TRACE ${jsonEncode(trace)}');
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('viewport reference follows nested and changing exact widths', (
    tester,
  ) async {
    final widths = ValueNotifier<List<double>>([
      1280, 1280, 1600, 1280, 31, 0, double.infinity, double.nan, 1280,
    ]);
    addTearDown(widths.dispose);
    final results = <int>[];
    Widget query(double width) => MediaQuery(
      data: MediaQueryData(size: Size(width, 720)),
      child: Builder(
        builder: (context) {
          results.add(
            ResponsiveBreakpoints.desktopLandscapeColumnsForViewport(context),
          );
          return const SizedBox.shrink();
        },
      ),
    );
    List<int> expected(Iterable<double> values) => [
      for (final width in values)
        ResponsiveBreakpoints.desktopLandscapeColumnsFor(
          width - 2 * ResponsiveBreakpoints.desktopReferenceHorizontalPadding,
          spacing: ResponsiveBreakpoints.desktopReferenceSpacing,
        ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder<List<double>>(
          valueListenable: widths,
          builder: (_, values, _) => Column(
            children: [for (final width in values) query(width)],
          ),
        ),
      ),
    );
    expect(results, expected(widths.value));
    results.clear();
    widths.value = [
      1920, 1280.0000001, 1280, 1600, 1600, -1, 4096, 1280, 1280,
    ];
    await tester.pump();
    expect(results, expected(widths.value));

    // The child-configuration identity alone must not hide a real inherited
    // width change, even after another viewport replaced the cache entry.
    final size = ValueNotifier(const Size(1280, 720));
    addTearDown(size.dispose);
    final fixedLeaf = Builder(
      builder: (context) {
        results.add(
          ResponsiveBreakpoints.desktopLandscapeColumnsForViewport(context),
        );
        return const SizedBox.shrink();
      },
    );
    results.clear();
    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder<Size>(
          valueListenable: size,
          child: fixedLeaf,
          builder: (_, current, child) => MediaQuery(
            data: MediaQueryData(size: current),
            child: child!,
          ),
        ),
      ),
    );
    expect(results, expected([1280]));
    size.value = const Size(1600, 720);
    await tester.pump();
    expect(results, expected([1280, 1600]));
    size.value = const Size(1280, 720);
    await tester.pump();
    expect(results, expected([1280, 1600, 1280]));

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
