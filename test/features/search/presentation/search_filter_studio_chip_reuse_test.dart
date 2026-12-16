import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/witanime_filter_values.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _LocalWitanime extends WitanimeProvider {
  _LocalWitanime()
    : super((uri, {cancelToken}) async {
        throw StateError('Unexpected catalog network: $uri');
      });

  int optionsReads = 0;
  final requests = <List<String>>[];

  @override
  Future<ProviderSearchFilterOptions> getSearchFilterOptions() {
    optionsReads++;
    return super.getSearchFilterOptions();
  }

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    requests.add(filters.studios.toList());
    return const ProviderMediaPage(items: [], nextOffset: 0, hasMore: false);
  }
}

class _Extensions extends ExtensionManager {
  _Extensions(this.anime);
  final _LocalWitanime anime;

  @override
  List<AnimeWitcherProvider> build() => [anime];
}

final _rasterBoundary = GlobalKey();
const _studioKey = ValueKey<String>('filterCard-studio');
const _moreKey = ValueKey<String>('filter-studio-more');
const _cardsKey = ValueKey<String>('filterCards');

Finder _chip(String label) => find.byKey(ValueKey<String>('filterChip-$label'));

Future<String> _raster(WidgetTester tester) async {
  final boundary =
      _rasterBoundary.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return sha256.convert(bytes.buffer.asUint8List()).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

Future<void> _finishDialogFrame(WidgetTester tester) async {
  // Search intentionally keeps its filter-action progress spinner alive
  // underneath the modal until it closes, so pumpAndSettle never finishes.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump();
}

void main() {
  for (final size in [const Size(390, 820), const Size(1120, 820)]) {
    testWidgets(
      'Search changes only the selected expanded Witanime studio pills at ${size.width.toInt()}',
      (tester) async {
        final oldPlatform = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(() {
          tester.view.reset();
          debugDefaultTargetPlatformOverride = oldPlatform;
        });
        final semantics = tester.ensureSemantics();
        var semanticsDisposed = false;
        void disposeSemantics() {
          if (!semanticsDisposed) {
            semanticsDisposed = true;
            semantics.dispose();
          }
        }

        addTearDown(disposeSemantics);
        final theme = ValueNotifier(Brightness.light);
        final anime = _LocalWitanime();
        final container = ProviderContainer(
          overrides: [
            activeProviderProvider.overrideWithValue(anime),
            extensionManagerProvider.overrideWith(() => _Extensions(anime)),
            storageServiceProvider.overrideWithValue(MemoryStorageService()),
            deviceProfileProvider.overrideWith(
              (_) async => const DeviceProfile(),
            ),
          ],
        );
        addTearDown(container.dispose);
        addTearDown(theme.dispose);
        await tester.pumpWidget(
          RepaintBoundary(
            key: _rasterBoundary,
            child: UncontrolledProviderScope(
              container: container,
              child: ValueListenableBuilder<Brightness>(
                valueListenable: theme,
                builder: (context, value, child) => MaterialApp(
                  theme: ThemeData(brightness: value),
                  locale: const Locale('ar'),
                  localizationsDelegates:
                      AppLocalizations.localizationsDelegates,
                  supportedLocales: AppLocalizations.supportedLocales,
                  home: child,
                ),
                child: const SearchScreen(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final initialRequests = [...anime.requests];
        // The Search entry point awaits the provider before opening. The
        // motion must not rebuild the same cards to deliver that same value.
        final statusCard = find.byKey(
          const ValueKey<String>('filterCard-status'),
        );
        final builds = <Element, int>{};
        final previousBuild = debugOnRebuildDirtyWidget;
        try {
          debugOnRebuildDirtyWidget = (element, builtOnce) {
            if (element.widget.key == const ValueKey('filterCard-status')) {
              builds.update(element, (count) => count + 1, ifAbsent: () => 1);
            }
            previousBuild?.call(element, builtOnce);
          };
          await tester.tap(find.byTooltip('الفلاتر'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 16));
          await tester.pump(const Duration(milliseconds: 16));
        } finally {
          debugOnRebuildDirtyWidget = previousBuild;
        }
        expect(builds, {tester.element(statusCard): 1});
        if (size.shortestSide < 600) {
          final title = find.text('فلاتر البحث');
          final paragraph = tester.renderObject<RenderParagraph>(title);
          final top = tester.getTopLeft(title).dy;
          final previousPaint = debugOnProfilePaint;
          var titlePaints = 0;
          try {
            debugOnProfilePaint = (object) {
              if (identical(object, paragraph)) titlePaints++;
              previousPaint?.call(object);
            };
            await tester.pump(const Duration(milliseconds: 16));
          } finally {
            debugOnProfilePaint = previousPaint;
          }
          expect(tester.getTopLeft(title).dy, lessThan(top));
          expect(titlePaints, 0, reason: 'Moving the sheet reuses its paint.');
        }
        await _finishDialogFrame(tester);
        expect(anime.optionsReads, 1);

        final list = find.byKey(_cardsKey);
        final scroller = find
            .descendant(of: list, matching: find.byType(Scrollable))
            .first;
        final expand = find.byKey(_moreKey);
        await tester.scrollUntilVisible(expand, 240, scrollable: scroller);
        await _finishDialogFrame(tester);
        expect(
          find.descendant(of: expand, matching: find.text('عرض المزيد')),
          findsOneWidget,
        );
        await tester.tap(expand);
        await _finishDialogFrame(tester);

        final studio = find.byKey(_studioKey);
        final offered = witanimeStudioValues.keys.toList();
        expect(offered.length, 282);
        final pills = find.descendant(
          of: studio,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Material &&
                widget.key is ValueKey<String> &&
                (widget.key! as ValueKey<String>).value.startsWith(
                  'filterChip-',
                ),
          ),
        );
        List<Material> inventory() =>
            tester.widgetList<Material>(pills).toList();
        List<String> keys(List<Material> values) => [
          for (final pill in values)
            (pill.key! as ValueKey<String>).value.substring(
              'filterChip-'.length,
            ),
        ];
        final first = offered.first;
        final second = offered[1];
        await tester.ensureVisible(_chip(first));
        await tester.ensureVisible(_chip(second));
        await _finishDialogFrame(tester);
        expect(_chip(first).hitTestable(), findsOneWidget);
        expect(_chip(second).hitTestable(), findsOneWidget);
        final position = tester.state<ScrollableState>(scroller).position;
        final pixels = position.pixels;
        expect(pixels, greaterThan(0));
        final initialPalette = Theme.of(tester.element(_chip(first)))
            .colorScheme;
        final activeFill = initialPalette.primary.withValues(alpha: 0.18);
        final inactiveFill = initialPalette.surfaceContainerHighest;
        var previous = inventory();
        expect(keys(previous), offered);
        var changed = 0;
        final expectedByTap = <int>[];

        for (var i = 0; i < 8; i++) {
          final selected = i.isEven ? first : second;
          final other = i.isEven ? second : first;
          await tester.tap(_chip(selected));
          await _finishDialogFrame(tester);
          final current = inventory();
          expect(keys(current), offered);
          var replaced = 0;
          for (var j = 0; j < current.length; j++) {
            if (!identical(previous[j], current[j])) replaced++;
          }
          previous = current;
          changed += replaced;
          expectedByTap.add(replaced);
          expect(tester.widget<Material>(_chip(selected)).color, activeFill);
          expect(tester.widget<Material>(_chip(other)).color, inactiveFill);
          expect(
            tester.state<ScrollableState>(scroller).position,
            same(position),
          );
          expect(position.pixels, pixels);
          expect(find.text('تطبيق (1)'), findsOneWidget);
          expect(anime.requests, initialRequests);
        }
        final lightPixels = await _raster(tester);
        final target = _chip(first);
        final targetLabel = find.descendant(
          of: target,
          matching: find.text(first),
        );
        final data = tester.getSemantics(targetLabel).getSemanticsData();
        expect(data.label, contains(first));
        expect(data.hasAction(ui.SemanticsAction.tap), isTrue);

        // The same selectable pill remains keyboard-reachable on the wide
        // dialog. A theme change must refresh its paint without changing order.
        if (size.width > 600) {
          final node = Focus.of(tester.element(targetLabel));
          node.requestFocus();
          await _finishDialogFrame(tester);
          expect(node.hasFocus, isTrue);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await _finishDialogFrame(tester);
          expect(node.hasFocus, isTrue);
          expect(tester.widget<Material>(target).color, activeFill);
        }
        theme.value = Brightness.dark;
        await _finishDialogFrame(tester);
        expect(keys(inventory()), offered);
        final finalChoice = size.width > 600 ? first : second;
        final painted = _chip(finalChoice);
        final darkPalette = Theme.of(tester.element(painted)).colorScheme;
        expect(darkPalette.brightness, Brightness.dark);
        expect(
          tester.widget<Material>(painted).color,
          darkPalette.primary.withValues(alpha: 0.18),
        );
        final darkPixels = await _raster(tester);
        expect(darkPixels, isNot(lightPixels));
        await tester.tap(find.byKey(const ValueKey<String>('filterApply')));
        await tester.pumpAndSettle();
        expect(container.read(searchProviderFiltersProvider).studios, {
          finalChoice,
        });
        expect(anime.requests, [
          ...initialRequests,
          [finalChoice],
        ]);
        expect(anime.optionsReads, 1);
        expect(tester.takeException(), isNull);
        print(
          'STUDIO_PILLS width=${size.width.toInt()} offered=${offered.length} '
          'changes=$changed counts=${expectedByTap.join(",")}',
        );
        print(
          'STUDIO_RASTERS width=${size.width.toInt()} '
          'light=$lightPixels dark=$darkPixels',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        // Flutter verifies that semantics handles are closed before test
        // teardowns run. Keep this handle alive for all behavior checks.
        disposeSemantics();
        if (Platform.environment['AW_STUDIO_STOCK'] == '1') {
          expect(changed, offered.length * 8);
        } else {
          expect(expectedByTap, [1, 2, 2, 2, 2, 2, 2, 2]);
        }
      },
    );
  }
}
