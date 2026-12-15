import 'dart:ui' show BoxHeightStyle;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/window_controls_inset.dart';
import 'package:animewitcher/features/more/presentation/alphabetical_anime_catalog.dart';
import 'package:animewitcher/features/more/presentation/broadcast_schedule_screen.dart';
import 'package:animewitcher/features/more/presentation/more_sidebar_shell.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/underline_segment_tabs.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../home/presentation/discovery/phone_render.dart';

class _LocalCatalog extends Fake implements AnimeWitcherProvider {
  int scheduleReads = 0;
  int alphabeticalReads = 0;
  static const _empty = ProviderMediaPage(
    items: [],
    nextOffset: 0,
    hasMore: false,
  );

  @override
  String get packageName => animeWitcherNativeProviderId;

  @override
  bool get supportsBroadcastSchedule => true;

  @override
  bool get hasSearch => true;

  @override
  int get searchPageSize => 30;

  @override
  Future<ProviderMediaPage> getBroadcastSchedulePage(
    String day, {
    int offset = 0,
    int limit = 30,
    bool refresh = false,
    CancelToken? cancelToken,
  }) async {
    scheduleReads++;
    return _empty;
  }

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    alphabeticalReads++;
    return _empty;
  }
}

class _Registry extends ExtensionManager {
  _Registry(this.catalog);
  final _LocalCatalog catalog;

  @override
  List<AnimeWitcherProvider> build() => [catalog];
}

class _Revision extends AccountDataRevision {
  @override
  int build() => 0;
}

const _open = 'Open local catalog';
const _presented = ValueKey('catalog-chrome-presented');

Future<_LocalCatalog> _show(
  WidgetTester tester, {
  required Widget screen,
  required bool english,
  required bool dark,
  required double scale,
  required bool embedded,
}) async {
  final oldPlatform = debugDefaultTargetPlatformOverride;
  final oldInset = debugWindowControlsInsetOverride;
  debugDefaultTargetPlatformOverride = embedded
      ? TargetPlatform.linux
      : TargetPlatform.android;
  debugWindowControlsInsetOverride = 0;
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = embedded
      ? const Size(840, 720)
      : const Size(320, 680);
  tester.view.padding = const FakeViewPadding(top: 28);
  addTearDown(() {
    debugDefaultTargetPlatformOverride = oldPlatform;
    debugWindowControlsInsetOverride = oldInset;
    tester.view.reset();
  });
  await useDiscoveryFonts(tester);
  final catalog = _LocalCatalog();
  await tester.pumpWidget(
    RepaintBoundary(
      key: phoneRegion,
      child: ProviderScope(
        overrides: [
          activeProviderProvider.overrideWithValue(catalog),
          extensionManagerProvider.overrideWith(() => _Registry(catalog)),
          accountDataRevisionProvider.overrideWith(_Revision.new),
        ],
        child: MaterialApp(
          locale: Locale(english ? 'en' : 'ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: dark
              ? AppTheme.createDarkTheme(null)
              : AppTheme.createLightTheme(null),
          debugShowCheckedModeBanner: false,
          builder: (context, navigator) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: navigator!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => KeyedSubtree(
                        key: _presented,
                        child: embedded
                            ? Row(
                                children: [
                                  const SizedBox(
                                    width: 272,
                                    child: ColoredBox(color: Colors.black12),
                                  ),
                                  Expanded(child: MorePaneScope(child: screen)),
                                ],
                              )
                            : screen,
                      ),
                    ),
                  ),
                  child: const Text(_open),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text(_open));
  await tester.pumpAndSettle();
  return catalog;
}

double _contrast(Color foreground, Color background) {
  final fade = foreground.computeLuminance();
  final surface = background.computeLuminance();
  return fade > surface
      ? (fade + .05) / (surface + .05)
      : (surface + .05) / (fade + .05);
}

void main() {
  for (final (english, embedded, dark, scale) in [
    (false, false, false, 1.0),
    (true, false, true, 1.0),
    (false, false, true, 3.2),
    (true, false, false, 3.2),
    (false, true, true, 2.0),
    (true, true, false, 2.0),
  ]) {
    for (final schedule in [false, true]) {
      final feature = schedule ? 'Broadcast' : 'Alphabetical';
      final locale = english ? 'English' : 'Arabic';
      final layout = embedded ? 'More pane' : 'pushed';
      testWidgets('Catalog chrome: $feature $locale $layout at ${scale}x', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        try {
          final catalog = await _show(
            tester,
            screen: schedule
                ? const BroadcastScheduleScreen()
                : const AlphabeticalAnimeCatalog(),
            english: english,
            dark: dark,
            scale: scale,
            embedded: embedded,
          );
          final direction = english ? TextDirection.ltr : TextDirection.rtl;
          final expected = schedule
              ? (english ? 'Episode schedule' : 'جدول البث')
              : (english ? 'Anime catalog' : 'قائمة الأنمي');
          final heading = find.text(expected);
          final back = find.byType(AppBackButton);
          final bar = find.byType(AppBar);
          final routeContext = tester.element(find.byKey(_presented));
          expect(Directionality.of(routeContext), direction);
          expect(Navigator.of(routeContext).canPop(), isTrue);
          final maybeHeading = heading.evaluate().isNotEmpty
              ? heading
              : find.text('جدول البث');
          final paragraph = tester.renderObject<RenderParagraph>(maybeHeading);
          final target = tester.getRect(maybeHeading);
          final chrome = tester.getRect(bar);
          final backRect = embedded ? null : tester.getRect(back);
          final style = tester.widget<Text>(maybeHeading).style!;
          final theme = Theme.of(routeContext);
          debugPrint(
            '$feature $locale $layout ${scale}x: title=${tester.widget<Text>(maybeHeading).data} '
            '${paragraph.textDirection.name}, toolbar=${chrome.height}, '
            'titleRect=$target, elided=${paragraph.didExceedMaxLines}, '
            'back=$backRect, '
            'contrast=${_contrast(style.color!, theme.scaffoldBackgroundColor).toStringAsFixed(2)}',
          );
          await captureDiscovery(
            tester,
            'catalog-chrome-${schedule ? 'broadcast' : 'alphabetical'}-'
            '${english ? 'en' : 'ar'}-${embedded ? 'pane' : 'phone'}-${(scale * 10).round()}',
          );
          expect(heading, findsOneWidget);
          expect(paragraph.textDirection, direction);
          expect(paragraph.textScaler.scale(20), closeTo(20 * scale, .01));
          expect(paragraph.didExceedMaxLines, isFalse);
          expect(style.fontFamily, AppTheme.appFontFamily);
          expect(style.fontSize, theme.appBarTheme.titleTextStyle?.fontSize);
          expect(style.fontWeight, FontWeight.bold);
          expect(style.color, theme.colorScheme.onSurface);
          expect(
            _contrast(style.color!, theme.scaffoldBackgroundColor),
            greaterThanOrEqualTo(4.5),
          );
          expect(tester.getSemantics(heading).flagsCollection.isHeader, isTrue);
          expect(target.center.dx, closeTo(chrome.center.dx, 1));
          expect(target.top, greaterThanOrEqualTo(chrome.top));
          expect(target.bottom, lessThanOrEqualTo(chrome.bottom));
          expect(target.top, greaterThanOrEqualTo(28));
          final boxes = paragraph.getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: expected.length),
            boxHeightStyle: BoxHeightStyle.max,
          );
          expect(boxes, isNotEmpty);
          final ink = boxes
              .map((box) {
                final rect = box.toRect();
                return Rect.fromPoints(
                  paragraph.localToGlobal(rect.topLeft),
                  paragraph.localToGlobal(rect.bottomRight),
                );
              })
              .reduce((a, b) => a.expandToInclude(b));
          expect(ink.top, greaterThanOrEqualTo(chrome.top));
          expect(ink.bottom, lessThanOrEqualTo(chrome.bottom));
          if (scale == 1) expect(chrome.height, 56 + 28);
          if (schedule) {
            expect(
              tester.getTopLeft(find.byType(TabBar)).dy,
              greaterThanOrEqualTo(chrome.bottom),
            );
          }
          if (embedded) {
            expect(back, findsNothing);
          } else {
            expect(back.hitTestable(), findsOneWidget);
            expect(backRect!.left, lessThan(10));
            expect(backRect.width, greaterThanOrEqualTo(46));
            expect(backRect.height, greaterThanOrEqualTo(46));
            expect(backRect.overlaps(target), isFalse);
            final arrow = find.byIcon(Icons.arrow_back_ios_new_rounded);
            expect(arrow, findsOneWidget);
            expect(Directionality.of(tester.element(arrow)), TextDirection.ltr);
            final label = MaterialLocalizations.of(routeContext)
                .backButtonTooltip;
            expect(find.byTooltip(label), findsOneWidget);
            await tester.tap(back);
            await tester.pumpAndSettle();
            expect(find.byKey(_presented), findsNothing);
            expect(find.text(_open).hitTestable(), findsOneWidget);
          }
          expect(catalog.scheduleReads, schedule ? 1 : 0);
          expect(catalog.alphabeticalReads, schedule ? 0 : 1);
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      });
    }
  }

  for (final dark in [false, true]) {
    final themeName = dark ? 'dark' : 'light';
    testWidgets('Catalog chrome: Broadcast $themeName selected day contrast', (
      tester,
    ) async {
      final catalog = await _show(
        tester,
        screen: const BroadcastScheduleScreen(),
        english: false,
        dark: dark,
        scale: 1,
        embedded: false,
      );
      final tabBar = find.byType(TabBar);
      final tabs = tester.widget<TabBar>(tabBar);
      final selected = tabs.tabs[tabs.controller!.index] as FilterStyleTab;
      final paragraph = tester.renderObject<RenderParagraph>(
        find.text(selected.label),
      );
      final theme = Theme.of(tester.element(tabBar));
      final color = paragraph.text.style!.color!;
      final contrast = _contrast(color, theme.scaffoldBackgroundColor);
      debugPrint(
        'Broadcast $themeName active day: ink=$color, '
        'underline=${tabs.indicatorColor}, contrast=${contrast.toStringAsFixed(2)}',
      );
      expect(color, tabs.labelColor);
      expect(tabs.indicatorColor, color);
      expect(contrast, greaterThanOrEqualTo(4.5));
      if (dark) expect(color, theme.colorScheme.primary);
      expect(tabs.unselectedLabelColor, theme.colorScheme.onSurfaceVariant);
      expect(catalog.scheduleReads, 1);
      expect(tester.takeException(), isNull);
    });
  }
}
