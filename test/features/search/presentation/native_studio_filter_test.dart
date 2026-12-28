import 'dart:convert';
import 'dart:ui' show Tristate;

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/widgets/provider_search_filter_dialog.dart';
import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/native_details_warmup.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';

const _preview = ['A-1 Pictures', 'Madhouse', 'J.C.Staff', 'Bones', 'MAPPA'];
const _laterPick = 'Wit Studio';
const _studioCardKey = ValueKey<String>('filterCard-studio');
const _moreKey = ValueKey<String>('filter-studio-more');
const _filterList = ValueKey<String>('filterCards');
const _boundary = ValueKey<String>('nativeStudioCapture');

class _Fixture {
  _Fixture({this.pages = 1}) {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (option, handler) {
          final path = option.uri.path;
          if (path.endsWith('/Settings/constants')) {
            configurationReads++;
            handler.resolve(
              Response<dynamic>(
                requestOptions: option,
                statusCode: 200,
                data: const {
                  'fields': {
                    'search_settings': {
                      'mapValue': {
                        'fields': {
                          'app_id_v3': {'stringValue': 'STUDIOFIXTURE'},
                          'api_key': {'stringValue': 'fixture-search'},
                          'browse_api_key': {'stringValue': 'fixture-browse'},
                          'is_search_active': {'booleanValue': true},
                        },
                      },
                    },
                  },
                },
              ),
            );
            return;
          }

          if (path.endsWith('/query') && option.uri.host.contains('algolia')) {
            final data = option.data as Map<String, dynamic>;
            final params = Uri.splitQueryString(data['params'] as String);
            requests.add((path: path, params: params));
            final filtered = (params['filters'] ?? '').contains(
              'details.studio:',
            );
            handler.resolve(
              Response<dynamic>(
                requestOptions: option,
                statusCode: 200,
                data: {
                  'hits': [
                    {
                      'objectID': filtered ? 'studio-title' : 'general-title',
                      'name': filtered
                          ? 'Studio fixture result'
                          : 'General fixture',
                      'type': 'مسلسل',
                      'tags': ['اكشن'],
                    },
                  ],
                  'nbPages': pages,
                },
              ),
            );
            return;
          }

          handler.reject(
            DioException(
              requestOptions: option,
              error: 'Unexpected request: $path',
            ),
          );
        },
      ),
    );
    provider = AnimeWitcherNativeProvider(dio, SettingsRepository(storage));
  }

  final int pages;
  final dio = Dio();
  final storage = MemoryStorageService();
  final requests = <({String path, Map<String, String> params})>[];
  late final AnimeWitcherNativeProvider provider;
  int configurationReads = 0;
}

class _Extensions extends ExtensionManager {
  _Extensions(this.provider);
  final AnimeWitcherNativeProvider provider;

  @override
  List<AnimeWitcherProvider> build() => [provider];
}

Finder _chip(String name) => find.byKey(ValueKey('filterChip-$name'));

List<String> _studioNames() => find
    .descendant(
      of: find.byKey(_studioCardKey),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Material &&
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith('filterChip-'),
      ),
    )
    .evaluate()
    .map(
      (element) =>
          (element.widget.key! as ValueKey<String>).value.substring(11),
    )
    .toList();

Future<void> _settle(WidgetTester tester) async {
  // The Search filter spinner can animate behind the sheet until it closes.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 550));
  await tester.pump();
}

Future<void> _reveal(
  WidgetTester tester,
  Finder target, {
  double alignment = 0.30,
}) async {
  if (target.evaluate().isEmpty) {
    final scroll = find.descendant(
      of: find.byKey(_filterList),
      matching: find.byType(Scrollable),
    );
    // Collapsing the long group can leave the viewport after the card.
    tester.state<ScrollableState>(scroll).position.jumpTo(0);
    await _settle(tester);
    if (target.evaluate().isEmpty) {
      await tester.scrollUntilVisible(target, 135, scrollable: scroll);
    }
  }
  await Scrollable.ensureVisible(tester.element(target), alignment: alignment);
  await _settle(tester);
  expect(target.hitTestable(), findsOneWidget);
}

void _expectOneStudioRow(WidgetTester tester, List<String> names) {
  final studioCard = tester.getRect(find.byKey(_studioCardKey));
  Rect? previous;
  for (final name in names) {
    final chip = _chip(name);
    final rect = tester.getRect(chip);
    expect(rect.left, greaterThanOrEqualTo(studioCard.left));
    expect(rect.right, lessThanOrEqualTo(studioCard.right));
    expect(rect.height, greaterThanOrEqualTo(48));
    if (previous != null) {
      expect(rect.top, closeTo(previous.top, 0.01));
      expect(rect.right, lessThan(previous.left), reason: 'RTL order');
    }
    final label = find.descendant(of: chip, matching: find.text(name));
    final paragraph = tester.renderObject<RenderParagraph>(label);
    final boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: name.length),
    );
    expect(boxes, isNotEmpty);
    expect(boxes.map((box) => box.top).toSet(), hasLength(1));
    expect(paragraph.didExceedMaxLines, isFalse);
    previous = rect;
  }
}

Future<ProviderContainer> _pumpSearch(
  WidgetTester tester,
  _Fixture fixture, {
  Size size = const Size(428, 926),
  double scale = 1,
  bool accessibleSpacing = false,
  Set<String> selected = const {},
}) async {
  final previous = debugDefaultTargetPlatformOverride;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.reset();
    debugDefaultTargetPlatformOverride = previous;
  });
  addTearDown(fixture.dio.close);
  final native = fixture.provider;
  final container = ProviderContainer(
    overrides: [
      activeProviderProvider.overrideWithValue(native),
      extensionManagerProvider.overrideWith(() => _Extensions(native)),
      storageServiceProvider.overrideWithValue(fixture.storage),
      deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      // The studio chip geometry/filter assertions do not exercise Details
      // metadata. Keep that independent background read inert here; the
      // search handoff and warmup integration fixtures cover its real transport.
      nativeDetailsWarmupCoordinatorProvider.overrideWith((ref) {
        final coordinator = NativeDetailsWarmupCoordinator(
          prefetch: (_) async {},
          isReady: (_) => true,
        );
        ref.onDispose(coordinator.dispose);
        return coordinator;
      }),
    ],
  );
  addTearDown(container.dispose);
  await tester.runAsync(loadArabicSurfaceFonts);
  container.read(searchDomainProvider.notifier).set(SearchDomain.anime);
  container
      .read(searchProviderFiltersProvider.notifier)
      .set(ProviderSearchFilters(sort: 'name_desc', studios: selected));
  await tester.pumpWidget(
    RepaintBoundary(
      key: _boundary,
      child: UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(
                  textScaler: TextScaler.linear(scale),
                  boldText: accessibleSpacing,
                )
                .applyTextStyleOverrides(
                  lineHeightScaleFactorOverride: null,
                  letterSpacingOverride: accessibleSpacing ? 0.60 : null,
                  wordSpacingOverride: accessibleSpacing ? 1.0 : null,
                  paragraphSpacingOverride: null,
                ),
            child: child!,
          ),
          home: const SearchScreen(),
        ),
      ),
    ),
  );
  await _settle(tester);
  return container;
}

void main() {
  test(
    'native studio choices are local and follow supported domains',
    () async {
      final fixture = _Fixture();
      addTearDown(fixture.dio.close);
      final native = fixture.provider;
      final anime = await searchFilterOptionsFor(
        SearchDomain.anime,
        native,
        native,
      );
      final animation = await searchFilterOptionsFor(
        SearchDomain.animation,
        native,
        native,
      );
      final manga = await searchFilterOptionsFor(
        SearchDomain.manga,
        native,
        native,
      );

      expect(anime.studios.take(5), _preview);
      expect(anime.studios.length, greaterThan(25));
      expect(anime.studios.toSet(), hasLength(anime.studios.length));
      expect(anime.studios, contains(_laterPick));
      expect(
        () => anime.studios.add('Unverified studio'),
        throwsUnsupportedError,
      );
      expect(animation.studios, anime.studios);
      expect(animation.genres, isNot(contains('انميشن')));
      expect(manga.studios, isEmpty);
      expect(fixture.configurationReads, 0);
      expect(fixture.requests, isEmpty);
    },
  );

  test(
    'native studio joins exact server facets, sort and pagination',
    () async {
      final fixture = _Fixture(pages: 3);
      addTearDown(fixture.dio.close);
      const studio = "Brain's Base";
      const filters = ProviderSearchFilters(
        studios: {studio},
        years: {'2026'},
        genres: {'اكشن', 'مغامرات'},
        sort: 'year_desc',
      );
      final first = await fixture.provider.searchPage(
        'hero',
        filters,
        limit: 20,
      );
      final next = await fixture.provider.searchPage(
        'hero',
        filters,
        offset: first.nextOffset,
        limit: 20,
      );
      await fixture.provider.searchAnimationPage('hero', filters, limit: 20);
      final expression =
          'details.year:"2026" AND details.studio:${jsonEncode(studio)} '
          'AND (tags:"اكشن" AND tags:"مغامرات")';

      expect(first.items.single.title, 'Studio fixture result');
      expect(first.hasMore, isTrue);
      expect(next.nextOffset, 40);
      expect(fixture.requests, hasLength(3));
      for (final (index, request) in fixture.requests.indexed) {
        expect(request.path, endsWith('/indexes/series_year_desc/query'));
        expect(request.params['query'], 'hero');
        expect(request.params['page'], index == 1 ? '1' : '0');
        expect(request.params['hitsPerPage'], '20');
        expect(
          request.params['filters'],
          index == 2 ? '$expression AND tags:"انميشن"' : expression,
        );
      }
      expect(fixture.configurationReads, 1);
    },
  );

  testWidgets(
    'Arabic Search opens the studio foldout, keeps late picks and applies the exact studio',
    (tester) async {
      final fixture = _Fixture();
      final semantics = tester.ensureSemantics();
      try {
        final container = await _pumpSearch(tester, fixture);
        final initialRequests = fixture.requests.length;
        await tester.tap(find.byTooltip('الفلاتر'));
        await _settle(tester);
        expect(find.byType(ProviderSearchFilterDialog), findsOneWidget);
        final more = find.byKey(_moreKey);
        final studioCard = find.byKey(_studioCardKey);
        await _reveal(tester, more, alignment: 0.54);
        final year = find.byKey(const ValueKey<String>('filterCard-year'));
        final genres = find.byKey(const ValueKey<String>('filterCard-genres'));
        expect(
          tester.getTopLeft(year).dy,
          lessThan(tester.getTopLeft(studioCard).dy),
        );
        expect(
          tester.getTopLeft(studioCard).dy,
          lessThan(tester.getTopLeft(genres).dy),
        );
        expect(
          Directionality.of(tester.element(studioCard)),
          TextDirection.rtl,
        );
        final compact = _studioNames();
        _expectOneStudioRow(tester, compact);
        expect(compact, _preview.take(4));
        expect(
          find.descendant(of: more, matching: find.text('عرض المزيد')),
          findsOneWidget,
        );
        await captureArabicSurface(
          tester,
          _boundary,
          'catalog-studios-ar-compact',
        );

        await tester.tap(more.hitTestable());
        await _settle(tester);
        expect(_studioNames().length, greaterThan(25));
        final punctuatedName = find.descendant(
          of: _chip('SILVER LINK.'),
          matching: find.text('SILVER LINK.'),
        );
        expect(
          tester.widget<Text>(punctuatedName).textDirection,
          TextDirection.ltr,
        );
        final choose = _chip(_laterPick);
        await _reveal(tester, choose);
        await tester.tap(choose.hitTestable());
        await _settle(tester);
        final label = find.descendant(
          of: choose,
          matching: find.text(_laterPick),
        );
        expect(
          tester
              .getSemantics(label)
              .getSemanticsData()
              .flagsCollection
              .isSelected,
          Tristate.isTrue,
        );
        expect(tester.getSize(choose).height, greaterThanOrEqualTo(48));
        await captureArabicSurface(
          tester,
          _boundary,
          'catalog-studios-ar-expanded',
        );

        await _reveal(tester, more);
        expect(
          find.descendant(of: more, matching: find.text('عرض أقل')),
          findsOneWidget,
        );
        await tester.tap(more.hitTestable());
        await _settle(tester);
        await _reveal(tester, choose);
        final compactSelected = _studioNames();
        expect(compactSelected.last, _laterPick);
        expect(compactSelected.length, lessThanOrEqualTo(_preview.length));
        _expectOneStudioRow(tester, compactSelected);

        expect(fixture.requests, hasLength(initialRequests));
        await tester.tap(find.byKey(const ValueKey<String>('filterApply')));
        await _settle(tester);
        expect(find.byType(ProviderSearchFilterDialog), findsNothing);
        final result = container.read(searchProviderFiltersProvider);
        expect(result.studios, {_laterPick});
        expect(result.sort, 'name_desc');
        expect(fixture.requests, hasLength(initialRequests + 1));
        expect(
          fixture.requests.last.path,
          endsWith('/indexes/series_name_desc/query'),
        );
        expect(
          fixture.requests.last.params['filters'],
          'details.studio:"$_laterPick"',
        );
        final displayed = container.read(searchPagedResultsProvider).results;
        expect(
          displayed
              .expand((source) => source.results)
              .map((item) => item.title),
          ['Studio fixture result'],
        );
        // A single card may paint both its caption and poster fallback title.
        expect(find.text('Studio fixture result'), findsWidgets);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      } finally {
        semantics.dispose();
      }
    },
  );

  for (final (width, scale, spaced) in [
    (320.0, 1.0, false),
    (390.0, 1.0, false),
    (320.0, 2.0, true),
    (390.0, 2.0, true),
    (428.0, 2.0, true),
    (320.0, 3.0, true),
  ]) {
    testWidgets(
      'Arabic studio preview is one row at ${width.toInt()}px ×${scale}',
      (tester) async {
        final fixture = _Fixture();
        final normal = await _pumpSearch(
          tester,
          fixture,
          size: Size(width, 926),
          scale: scale,
          accessibleSpacing: spaced,
        );
        await tester.tap(find.byTooltip('الفلاتر'));
        await _settle(tester);
        final more = find.byKey(_moreKey);
        await _reveal(tester, more);
        final compact = _studioNames();
        expect(compact, isNotEmpty);
        expect(compact, _preview.where(compact.contains));
        _expectOneStudioRow(tester, compact);
        if (width == 320 && scale == 2) {
          await captureArabicSurface(
            tester,
            _boundary,
            'catalog-studios-ar-320-large-type',
          );
        }
        expect(tester.widget<TextButton>(more).onPressed, isNotNull);
        await tester.tap(_chip(compact.first).hitTestable());
        await _settle(tester);
        expect(
          _studioNames(),
          compact,
          reason: 'The heavier selected font may not displace a visible chip',
        );
        _expectOneStudioRow(tester, compact);
        await tester.tap(find.byKey(const ValueKey('filterApply')));
        await _settle(tester);
        expect(normal.read(searchProviderFiltersProvider).studios, {
          compact.first,
        });
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  }

  testWidgets(
    'an over-wide selected studio is still actionable under Show more',
    (tester) async {
      const wide = 'Telecom Animation Film';
      final fixture = _Fixture();
      final container = await _pumpSearch(
        tester,
        fixture,
        size: const Size(320, 926),
        scale: 2,
        accessibleSpacing: true,
        selected: {wide},
      );
      await tester.tap(find.byTooltip('الفلاتر'));
      await _settle(tester);
      final more = find.byKey(_moreKey);
      await _reveal(tester, more);
      final compact = _studioNames();
      expect(compact, isNot(contains(wide)));
      _expectOneStudioRow(tester, compact);
      expect(find.text('تطبيق (1)'), findsOneWidget);
      await tester.tap(more.hitTestable());
      await _settle(tester);
      final selected = _chip(wide);
      await _reveal(tester, selected);
      expect(
        tester.widget<Material>(selected).color,
        Theme.of(tester.element(selected)).colorScheme.primary
            .withValues(alpha: 0.18),
      );
      await tester.tap(selected.hitTestable());
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('filterApply')));
      await _settle(tester);
      expect(container.read(searchProviderFiltersProvider).studios, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
