import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/home/presentation/widgets/provider_search_filter_dialog.dart';
import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/features/search/presentation/search_provider.dart';
import 'package:animewitcher/features/search/presentation/search_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/memory_storage_service.dart';
import '../../../home/presentation/discovery/phone_render.dart';

const _options = ProviderSearchFilterOptions(
  years: ['2024', '2025'],
  seasons: ['شتاء', 'صيف'],
  genres: ['مغامرات'],
);

final class _Anime extends WitanimeProvider {
  _Anime()
    : super(
        (uri, {cancelToken}) async =>
            throw StateError('Unexpected transport call'),
      );
  final options = Completer<ProviderSearchFilterOptions>();
  int loads = 0;
  final calls = <ProviderSearchFilters>[];
  @override
  Future<ProviderSearchFilterOptions> getSearchFilterOptions() {
    loads++;
    return loads == 1 ? options.future : Future.value(_options);
  }

  @override
  Future<ProviderMediaPage> searchPage(
    String query,
    ProviderSearchFilters filters, {
    int offset = 0,
    int limit = 30,
    CancelToken? cancelToken,
  }) async {
    calls.add(filters);
    return ProviderMediaPage(
      items: [
        for (var i = 0; i < 36; i++)
          MultimediaItem(
            title: 'رحلة الربيع $i',
            url: '/fixture/$i',
            posterUrl: '',
            provider: 'local',
          ),
      ],
      nextOffset: 36,
      hasMore: false,
    );
  }
}

class _Extensions extends ExtensionManager {
  _Extensions(this.anime);
  final _Anime anime;
  @override
  List<AnimeWitcherProvider> build() => [anime];
}

class _Route {
  final anime = _Anime();
  final nav = GlobalKey<NavigatorState>();
  final active = ValueNotifier(true);
  late final ProviderContainer container;
  ProviderSearchFilters get current =>
      container.read(searchProviderFiltersProvider);
  Future<void> start(
    WidgetTester t, {
    ProviderSearchFilters? filters,
    double scale = 1,
  }) async {
    final fallback = artworkFallbackEnabled.value;
    artworkFallbackEnabled.value = false;
    final oldPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(() {
      t.view.reset();
      active.dispose();
      debugDefaultTargetPlatformOverride = oldPlatform;
      artworkFallbackEnabled.value = fallback;
    });
    await useDiscoveryFonts(t);
    container = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWithValue(anime),
        extensionManagerProvider.overrideWith(() => _Extensions(anime)),
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      ],
    );
    addTearDown(container.dispose);
    if (filters != null) {
      container.read(searchProviderFiltersProvider.notifier).set(filters);
    }
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          navigatorKey: nav,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createDarkTheme(null),
          debugShowCheckedModeBanner: false,
          builder: (context, navigator) => RepaintBoundary(
            key: phoneRegion,
            child: MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: navigator!,
            ),
          ),
          home: ValueListenableBuilder(
            valueListenable: active,
            builder: (context, visible, child) =>
                TickerMode(enabled: visible, child: child!),
            child: const SearchScreen(),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> begin(WidgetTester t) async {
    await t.tap(find.byTooltip('الفلاتر').hitTestable());
    await t.pump();
    expect(anime.loads, 1);
  }

  Future<void> cover(WidgetTester t) async {
    unawaited(
      nav.currentState!.push<void>(
        MaterialPageRoute(
          builder: (_) => const Scaffold(body: Text('الصفحة الجديدة')),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    await t.pump();
    expect(find.text('الصفحة الجديدة'), findsOneWidget);
  }

  Future<void> finish(WidgetTester t, {bool fail = false}) async {
    if (fail) {
      anime.options.completeError(StateError('offline boundary'));
    } else {
      anime.options.complete(_options);
    }
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    await t.pump();
  }
}

void main() {
  testWidgets(
    'a slow search sheet cannot cover a newer page when options arrive',
    (t) async {
      final route = _Route();
      await route.start(t);
      await route.begin(t);
      await route.cover(t);
      await route.finish(t);
      expect(find.byType(ProviderSearchFilterDialog), findsNothing);
      expect(
        ModalRoute.of(t.element(find.text('الصفحة الجديدة')))!.isCurrent,
        isTrue,
      );
      route.nav.currentState!.pop();
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('الفلاتر'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(find.byType(ProviderSearchFilterDialog), findsOneWidget);
      expect(route.anime.loads, 2);
    },
  );
  testWidgets(
    'a failed options request cannot show a Search retry on a newer route',
    (t) async {
      final route = _Route();
      await route.start(t);
      await route.begin(t);
      await route.cover(t);
      await route.finish(t, fail: true);
      expect(find.byType(SnackBarAction), findsNothing);
      expect(find.text('الصفحة الجديدة'), findsOneWidget);
    },
  );
  testWidgets(
    'filter responses for a parked tab do not interrupt the active tab',
    (t) async {
      final route = _Route();
      await route.start(t);
      await route.begin(t);
      route.active.value = false;
      await t.pump();
      await route.finish(t);
      expect(find.byType(ProviderSearchFilterDialog), findsNothing);
      route.active.value = true;
      await t.pumpAndSettle();
      expect(find.byTooltip('الفلاتر').hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    'a late response does not restore filters for a domain the user left',
    (t) async {
      final route = _Route();
      await route.start(t);
      await route.begin(t);
      route.container
          .read(searchDomainProvider.notifier)
          .set(SearchDomain.manga);
      await t.pump();
      await route.finish(t);
      expect(find.byType(ProviderSearchFilterDialog), findsNothing);
      expect(route.container.read(searchDomainProvider), SearchDomain.manga);
    },
  );
  testWidgets(
    'removing the final year does not submit an invalid season-only filter',
    (t) async {
      final route = _Route();
      await route.start(
        t,
        filters: const ProviderSearchFilters(
          years: {'2025'},
          seasons: {'شتاء'},
          genres: {'مغامرات'},
        ),
      );
      await t.tap(find.byTooltip('إزالة الفلتر: 2025'));
      await t.pumpAndSettle();
      expect(route.current.years, isEmpty);
      expect(route.current.seasons, isEmpty);
      expect(route.current.genres, {'مغامرات'});
      expect(route.anime.calls.last.seasons, isEmpty);
    },
  );
  testWidgets('the season still applies while a second selected year remains', (
    t,
  ) async {
    final route = _Route();
    await route.start(
      t,
      filters: const ProviderSearchFilters(
        years: {'2025', '2024'},
        seasons: {'صيف'},
      ),
    );
    await t.tap(find.byTooltip('إزالة الفلتر: 2025'));
    await t.pumpAndSettle();
    expect(route.current.years, {'2024'});
    expect(route.current.seasons, {'صيف'});
  });
  testWidgets(
    'the edge of the filter remove target is usable without removing its neighbor',
    (t) async {
      final route = _Route();
      await route.start(
        t,
        filters: const ProviderSearchFilters(years: {'2025', '2024'}),
      );
      final remove = find.byTooltip('إزالة الفلتر: 2025');
      final box = t.getRect(remove);
      debugPrint('remove year button=${box.size}');
      expect(box.shortestSide, greaterThanOrEqualTo(44));
      await t.tapAt(Offset(box.center.dx, box.bottom - 1));
      await t.pumpAndSettle();
      expect(route.current.years, {'2024'});
    },
  );
  testWidgets(
    'an abbreviated applied studio can be read without pressing its remove button',
    (t) async {
      const studio = 'استوديو الإنتاج والرسوم المتحركة في مدينة طوكيو';
      final route = _Route();
      await route.start(
        t,
        filters: const ProviderSearchFilters(studios: {studio}),
      );
      await t.longPress(find.text(studio));
      await t.pump(const Duration(milliseconds: 260));
      expect(find.byTooltip(studio), findsOneWidget);
      expect(
        find.text(studio, findRichText: true).evaluate().length,
        greaterThan(1),
      );
      expect(route.current.studios, {studio});
    },
  );
}
