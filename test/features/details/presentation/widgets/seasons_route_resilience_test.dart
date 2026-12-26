import 'dart:async';

import 'package:animewitcher/core/account/animewitcher_comment_models.dart'
    show animeWitcherNativeProviderId;
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/item_provider_resolution.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/services/anilist_franchise_service.dart';
import 'package:animewitcher/core/services/anizip_service.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/anilist_synopsis.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_seasons_bar.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/memory_storage_service.dart';
import '../../../home/presentation/discovery/phone_render.dart';

MultimediaItem _show(
  int id, {
  String? title,
  String? url,
  String? relation,
  bool local = false,
  int? year,
  int? listing,
}) => MultimediaItem(
  title: title ?? 'رحلة الربيع $id',
  url: url ?? (local ? 'catalog/$id' : 'anilist-mal:$id'),
  posterUrl: '',
  year: year,
  catalogType: 'مسلسل',
  provider: local ? animeWitcherNativeProviderId : null,
  relationType: relation,
  syncData: {
    'malId': '$id',
    'anilistFormat': 'TV',
    'anilistId': '${listing ?? id}',
  },
);

class _Graph implements AniListFranchiseService {
  _Graph(this.related);
  final List<MultimediaItem> related;
  final calls = <int>[];
  @override
  Future<String?> fetchEnglishSynopsis(
    AniListSynopsisLookup lookup, {
    required CancelToken cancelToken,
  }) async => null;

  @override
  Future<AniListFranchiseNode?> fetchByMalId(int malId) async {
    calls.add(malId);
    return AniListFranchiseNode(
      item: _show(malId),
      related: malId == 1 ? related : const [],
    );
  }
}

class _Catalog implements AnimeWitcherNativeProvider {
  _Catalog(this.items);
  final Map<int, MultimediaItem> items;
  @override
  Future<Map<int, MultimediaItem>> resolveCatalogAnimeByMalIds(
    Iterable<int> rawIds,
  ) async => {
    for (final id in rawIds)
      if (items[id] != null) id: items[id]!,
  };
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Art implements ArtworkFallbackService {
  @override
  String? cachedAnimeResolution(int malId, {required bool preferBanner}) => '';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Labels implements AniZipService {
  final calls = <int>[];
  Future<AniZipMapping?> Function(int)? reply;
  @override
  Future<AniZipMapping?> fetchSeasonMapping(int aniListId) {
    calls.add(aniListId);
    return reply?.call(aniListId) ?? Future.value();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Journey {
  _Journey({List<MultimediaItem>? related, Map<int, MultimediaItem>? resolved})
    : graph = _Graph(related ?? [_show(2, relation: 'SEQUEL')]),
      catalog = _Catalog(resolved ?? {2: _show(2, local: true, year: 2025)});
  final _Graph graph;
  final _Catalog catalog;
  final labels = _Labels();
  final opened = <MultimediaItem>[];
  final current = ValueNotifier(_show(1, local: true, year: 2023));
  Future<void> start(
    WidgetTester t, {
    double scale = 1,
    SeasonsBarStyle style = SeasonsBarStyle.cards,
  }) async {
    t.view.physicalSize = const Size(428, 840);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    addTearDown(current.dispose);
    final store = MemoryStorageService()
      ..settings[SeasonsBarStyleNotifier.storageKey] = style.name;
    await useDiscoveryFonts(t);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          itemSourceProvider(animeWitcherNativeProviderId)
              .overrideWithValue(catalog),
          storageServiceProvider.overrideWithValue(store),
          aniListFranchiseServiceProvider.overrideWithValue(graph),
          seasonsBarAniZipProvider.overrideWithValue(labels),
          artworkFallbackServiceProvider.overrideWithValue(_Art()),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createDarkTheme(null)
              .copyWith(platform: TargetPlatform.iOS),
          builder: (context, navigator) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: navigator!,
          ),
          home: Scaffold(
            body: SafeArea(
              child: RepaintBoundary(
                key: phoneRegion,
                child: ValueListenableBuilder(
                  valueListenable: current,
                  builder: (context, item, _) => DetailsSeasonsBar(
                    itemUrl: item.url,
                    current: item,
                    onOpen: opened.add,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }
}

void main() {
  testWidgets(
    'one unavailable season mapping preserves links and other mapped seasons',
    (t) async {
      final journey = _Journey();
      journey.labels.reply = (id) async {
        if (id == 1) throw StateError('unavailable optional metadata');
        return const AniZipMapping(seasonNumber: 7);
      };
      await journey.start(t);
      expect(find.text('الموسم 1'), findsOneWidget);
      await t.tap(find.text('الموسم 7'));
      expect(journey.opened.single.url, 'catalog/2');
    },
  );
  testWidgets('catalog aliases cannot route from a season to itself', (
    t,
  ) async {
    final journey = _Journey(
      resolved: {2: _show(2, local: true, url: 'catalog/1')},
    );
    await journey.start(t);
    expect(find.byType(Scrollable), findsNothing);
    expect(journey.labels.calls, isEmpty);
  });
  testWidgets('empty links stay out without hiding the next playable season', (
    t,
  ) async {
    final journey = _Journey(
      related: [
        _show(2, relation: 'SEQUEL', year: 2021),
        _show(3, relation: 'SEQUEL', year: 2022),
      ],
      resolved: {
        2: _show(2, local: true, url: '  '),
        3: _show(3, local: true),
      },
    );
    await journey.start(t);
    expect(find.text('الموسم 2'), findsNothing);
    await t.tap(find.text('الموسم 3'));
    expect(journey.opened.single.url, 'catalog/3');
  });
  testWidgets(
    'slow metadata for an unlisted sequel cannot delay playable cards',
    (t) async {
      final journey = _Journey(
        related: [
          _show(2, relation: 'SEQUEL', year: 2021),
          _show(3, relation: 'SEQUEL', year: 2022),
        ],
      );
      final never = Completer<AniZipMapping?>();
      journey.labels.reply = (id) => id == 3 ? never.future : Future.value();
      await journey.start(t);
      debugPrint(
        'metadata for visible and unresolved seasons: ${journey.labels.calls}',
      );
      expect(find.text('الموسم 2').hitTestable(), findsOneWidget);
      expect(journey.labels.calls, [1, 2]);
      never.complete();
      await t.pumpAndSettle();
    },
  );
  testWidgets(
    'a revised title on the same page updates the current card without a graph refetch',
    (t) async {
      final journey = _Journey();
      await journey.start(t);
      expect(find.byTooltip('رحلة الربيع 1'), findsOneWidget);
      journey.current.value = _show(
        1,
        local: true,
        title: 'عنوان الحلقة المحدّث',
        year: 2024,
      );
      await t.pumpAndSettle();
      expect(find.byTooltip('عنوان الحلقة المحدّث'), findsOneWidget);
      expect(find.textContaining('2024'), findsOneWidget);
      expect(journey.graph.calls, [1, 2]);
    },
  );
  testWidgets(
    'large Arabic season cards preserve the identifying part number',
    (t) async {
      final journey = _Journey(
        related: [
          _show(2, relation: 'SEQUEL', title: 'Spring Season 2 Part 3'),
        ],
      );
      await journey.start(t, scale: 2);
      await captureDiscovery(t, 'season-card');
      final label = find.text('الموسم 2 - الجزء 3');
      final p = t.renderObject<RenderParagraph>(label);
      expect(p.didExceedMaxLines, isFalse);
      expect(
        t.getTopLeft(label).dy,
        greaterThanOrEqualTo(t.getTopLeft(find.byType(DetailsSeasonsBar)).dy),
      );
      await t.ensureVisible(label);
      await t.pumpAndSettle();
      await t.tap(label);
      expect(journey.opened.single.url, 'catalog/2');
    },
  );
  testWidgets(
    'a season is announced once with the card year and a usable tap action',
    (t) async {
      final journey = _Journey();
      await journey.start(t);
      final node = t.getSemantics(find.text('الموسم 2'));
      debugPrint(
        'season announcement: ${node.label}, tooltip=${node.getSemanticsData().tooltip}',
      );
      expect('الموسم 2'.allMatches(node.label).length, 1);
      expect(node.label, contains('2025'));
      expect(node.getSemanticsData().tooltip, isEmpty);
      await t.tap(find.text('الموسم 2'));
      expect(journey.opened.single.url, 'catalog/2');
    },
  );
  testWidgets('the selected pill does not reopen its own route', (t) async {
    final journey = _Journey();
    await journey.start(t, style: SeasonsBarStyle.pills);
    await t.tap(find.text('الموسم 1'));
    expect(journey.opened, isEmpty);
    await t.tap(find.text('الموسم 2'));
    expect(journey.opened.single.url, 'catalog/2');
  });
  testWidgets('known seasons remain usable through a metadata timeout', (
    t,
  ) async {
    final journey = _Journey();
    final pending = Completer<AniZipMapping?>();
    journey.labels.reply = (id) => pending.future;
    await journey.start(t);
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    await t.tap(find.text('الموسم 2'));
    expect(journey.opened.single.url, 'catalog/2');
    pending.complete(const AniZipMapping(seasonNumber: 22));
    await t.pumpAndSettle();
    expect(find.text('الموسم 22'), findsNothing);
  });
  testWidgets(
    'switching shows while metadata is delayed never leaks the previous seasons',
    (t) async {
      final journey = _Journey();
      final pending = Completer<AniZipMapping?>();
      journey.labels.reply = (id) => pending.future;
      await journey.start(t);
      journey.current.value = _show(9, local: true);
      await t.pumpAndSettle();
      pending.complete(const AniZipMapping(seasonNumber: 3));
      await t.pumpAndSettle();
      expect(find.byType(Scrollable), findsNothing);
      expect(journey.graph.calls.last, 9);
    },
  );
}
