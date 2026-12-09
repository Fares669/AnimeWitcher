import 'dart:async';
import 'dart:collection';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/more/presentation/coming_soon_screen.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryStorage extends StorageService {
  @override
  bool isHighQualityPostersEnabled() => false;

  @override
  bool isEpisodeImagesFromAniZipEnabled() => false;
}

class _HangingProvider extends AnimeWitcherNativeProvider {
  _HangingProvider() : super(Dio(), SettingsRepository(_MemoryStorage()));

  final Completer<ProviderMediaPage> gate = Completer<ProviderMediaPage>();
  int requests = 0;

  @override
  Future<ProviderMediaPage> getUpcomingPage({
    int offset = 0,
    CancelToken? cancelToken,
  }) {
    requests++;
    return gate.future;
  }
}

class _PagedUpcoming extends AnimeWitcherNativeProvider {
  _PagedUpcoming(this.packageName)
    : super(Dio(), SettingsRepository(_MemoryStorage()));
  @override
  final String packageName;
  final offsets = <int>[];
  final requests = <Completer<ProviderMediaPage>>[];

  @override
  Future<ProviderMediaPage> getUpcomingPage({
    int offset = 0,
    CancelToken? cancelToken,
  }) {
    offsets.add(offset);
    final operation = Completer<ProviderMediaPage>();
    requests.add(operation);
    return operation.future;
  }
}

class _UpcomingSelection extends ActiveProvider {
  _UpcomingSelection(this.initial);
  final AnimeWitcherProvider initial;
  @override
  AnimeWitcherProvider? build() => initial;
  void choose(AnimeWitcherProvider value) => state = value;
}

class _CountedUpcoming extends ListBase<MultimediaItem> {
  _CountedUpcoming(this.items);
  final List<MultimediaItem> items;
  int reads = 0;

  @override
  int get length => items.length;
  @override
  set length(int value) => throw UnsupportedError('read-only provider list');
  @override
  MultimediaItem operator [](int index) {
    reads++;
    return items[index];
  }

  @override
  void operator []=(int index, MultimediaItem value) =>
      throw UnsupportedError('read-only provider list');
}

MultimediaItem _upcomingItem(String id) => MultimediaItem(
  title: id,
  url: 'https://fixture.invalid/$id',
  posterUrl: '',
);

void main() {
  testWidgets('Coming Soon does not index a superseded source page', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final retired = _PagedUpcoming('fixture.upcoming.retired');
    final replacement = _PagedUpcoming('fixture.upcoming.replacement');
    final selected = _UpcomingSelection(retired);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [activeProviderProvider.overrideWith(() => selected)],
        child: const MaterialApp(home: ComingSoonScreen()),
      ),
    );
    expect(retired.offsets, [0]);
    retired.requests.first.complete(
      ProviderMediaPage(
        items: [
          for (var index = 0; index < 30; index++)
            _upcomingItem('old-card-$index'),
        ],
        nextOffset: 30,
        hasMore: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('old-card-0'), findsWidgets);
    final scroll = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    scroll.jumpTo(scroll.maxScrollExtent);
    await tester.pump();
    expect(retired.offsets, [0, 30]);
    selected.choose(replacement);
    await tester.pump();
    expect(replacement.offsets, [0]);

    replacement.requests.single.complete(
      ProviderMediaPage(
        items: [_upcomingItem('new-sole-article')],
        nextOffset: 1,
        hasMore: false,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('new-sole-article'), findsWidgets);
    final stale = _CountedUpcoming([
      for (var index = 0; index < 30; index++)
        _upcomingItem('retired-card-$index'),
    ]);
    retired.requests.last.complete(
      ProviderMediaPage(items: stale, nextOffset: 60, hasMore: false),
    );
    await tester.pumpAndSettle();
    expect(find.text('retired-card-0'), findsNothing);
    expect(find.text('new-sole-article'), findsWidgets);
    expect(retired.offsets, [0, 30]);
    expect(replacement.offsets, [0]);
    debugPrint(
      'NAV0749 stale_rows=${stale.reads} old_requests=${retired.offsets.length} new_requests=${replacement.offsets.length}',
    );
    expect(stale.reads, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('coming soon renders its loading state in the first frame', (
    tester,
  ) async {
    final provider = _HangingProvider();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [activeProviderProvider.overrideWithValue(provider)],
        child: const MaterialApp(home: ComingSoonScreen()),
      ),
    );
    final firstFrameShowsLoading = find
        .byType(AnimeCatalogShimmer)
        .evaluate()
        .isNotEmpty;
    final firstFrameShowsEmpty = find
        .text('لا توجد أعمال قادمة حاليًا')
        .evaluate()
        .isNotEmpty;
    debugPrint(
      'NAV0704 first_frame_shimmer=$firstFrameShowsLoading '
      'first_frame_empty=$firstFrameShowsEmpty requests=${provider.requests}',
    );
    expect(firstFrameShowsLoading, isTrue);
    expect(firstFrameShowsEmpty, isFalse);
    expect(provider.requests, 1);
    provider.gate.complete(
      ProviderMediaPage(
        items: [
          MultimediaItem(
            title: 'Upcoming ready',
            url: 'upcoming',
            posterUrl: '',
          ),
        ],
        nextOffset: 1,
        hasMore: false,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Upcoming ready'), findsWidgets);
    expect(find.byType(AnimeCatalogShimmer), findsNothing);
    expect(provider.requests, 1);
  });

  testWidgets(
    'coming soon cards use their own layer without an outer duplicate',
    (tester) async {
      final provider = _HangingProvider();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [activeProviderProvider.overrideWithValue(provider)],
          child: const MaterialApp(home: ComingSoonScreen()),
        ),
      );
      provider.gate.complete(
        ProviderMediaPage(
          items: [
            MultimediaItem(
              title: 'Upcoming fixture',
              url: 'https://fixture.test/upcoming',
              posterUrl: '',
            ),
          ],
          nextOffset: 1,
          hasMore: false,
        ),
      );
      await tester.pumpAndSettle();
      final card = find.byType(MultimediaCard);
      expect(card, findsOneWidget);
      int count = 0;
      RenderObject? layer = tester.renderObject<RenderObject>(card).parent;
      while (layer != null && layer is! RenderSliverGrid) {
        if (layer is RenderRepaintBoundary) count++;
        layer = layer.parent;
      }
      debugPrint('COMING_PROFILE $count outer repaint boundaries per card');
      expect(count, 0);
      expect(layer, isA<RenderSliverGrid>());
      expect(
        find.descendant(of: card, matching: find.byType(RepaintBoundary)),
        findsWidgets,
      );
    },
  );

  testWidgets('coming soon loading posters start below the header', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final provider = _HangingProvider();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [activeProviderProvider.overrideWithValue(provider)],
        child: const MaterialApp(home: ComingSoonScreen()),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byType(AnimeCatalogShimmer), findsOneWidget);
    final context = tester.element(find.byType(ComingSoonScreen));
    final headerTop = appPageHeaderContentTopInset(context);
    final poster = tester.getRect(find.byType(AnimePosterShimmer).first);
    // Like the favorite characters page: the first loading card sits
    // below the header strip, not up behind it.
    expect(poster.top, greaterThanOrEqualTo(headerTop));
    expect(tester.takeException(), isNull);
  });
}
