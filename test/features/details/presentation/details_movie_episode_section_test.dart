import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/providers/episode_sort_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_browse.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_search.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/download_launcher.dart';
import 'package:animewitcher/features/details/presentation/details_screen.dart';
import 'package:animewitcher/features/details/presentation/widgets/anime_information_section.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_hero_actions.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_desktop_hero.dart';
import 'package:animewitcher/features/details/presentation/widgets/cinematic_anime_details_hero.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_rotating_arrow.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_poster_grid.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_extra_tabs.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_layout_widgets.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_card.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_view_mode.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_action_chip.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_comments_screen.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/library_media_kind.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/features/library/presentation/library_state.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/list_row_reveal.dart';
import 'package:animewitcher/shared/widgets/paged_rail.dart';
import 'package:animewitcher/shared/widgets/shimmer_placeholder.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:octo_image/octo_image.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:animewitcher/shared/widgets/thumbnail_error_placeholder.dart';
import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as package_file;
import 'package:file/local.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/item_provider_resolution.dart';
import 'package:animewitcher/core/extensions/providers/animewitcher_native_provider.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_card.dart';
import 'package:animewitcher/features/news/presentation/news_list_screen.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../../support/haptic_probe.dart';
import '../../../support/retained_row_slide.dart';
import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';
import '../../../support/settle_loading_layout.dart';

CachedNetworkImageProvider _episodeArtworkSource(OctoImage widget) {
  final image=widget.image;
  return (image is ResizeImage ? image.imageProvider : image) as CachedNetworkImageProvider;
}
int? _episodeArtworkWidth(OctoImage widget) {
  final image=widget.image;
  return image is ResizeImage ? image.width : null;
}

EpisodeViewMode _episodeView(WidgetTester tester) =>
    ProviderScope.containerOf(
      tester.element(find.byType(EpisodeViewModeToggle)),
    ).read(episodeViewModeProvider);

final class _DiskLayoutStorage extends _Storage {
  _DiskLayoutStorage(this.box, this.ioZone);

  final Box<String> box;
  final Zone ioZone;
  Future<void>? lastLayoutWrite;

  @override
  String? getString(String key) => key == EpisodeViewModeNotifier.storageKey
      ? box.get(key)
      : super.getString(key);

  @override
  Future<void> setString(String key, String? value) {
    if (key != EpisodeViewModeNotifier.storageKey) {
      return super.setString(key, value);
    }
    // Hive uses real file IO, not the widget test's simulated event loop.
    final write = ioZone.run<Future<void>>(
      () => value == null ? box.delete(key) : box.put(key, value),
    );
    lastLayoutWrite = write;
    return write;
  }
}

final class _Storage extends MemoryStorageService {
  int playPosition = 0;
  int playPositionReads = 0;
  int playDurationReads = 0;

  @override
  Future<Map<String, Map<String, dynamic>>> getAllDownloadMetadata() async =>
      const <String, Map<String, dynamic>>{};

  @override
  String? getString(String key) => settings[key] as String?;

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    settings[key] = value;
  }

  @override
  int getPosition(String url) => 0;

  @override
  List<Map<String, dynamic>> getWatchHistory() =>
      const <Map<String, dynamic>>[];

  @override
  int getEpisodePosition(
    String epUrl, {
    String? mainUrl,
    int? season,
    int? episode,
  }) {
    playPositionReads++;
    return playPosition;
  }

  @override
  int getEpisodeDuration(
    String epUrl, {
    String? mainUrl,
    int? season,
    int? episode,
  }) {
    playDurationReads++;
    return playPosition == 0 ? 0 : 90000;
  }
}

final class _EmptyLibrary extends Library {
  @override
  LibraryState build() =>
      const LibraryEmpty(LibraryCategory.favorite, LibraryMediaKind.anime);

  @override
  bool isFavorite(String url, {String? providerId}) => false;

  @override
  LibraryCategory? itemCategory(
    String url, {
    String? providerId,
    bool manga = false,
  }) => null;
}

final class _TargetPositionStorage extends _Storage {
  _TargetPositionStorage(this.targetUrl);

  final String targetUrl;
  int targetReads = 0;

  @override
  int getEpisodePosition(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) {
    if (url == targetUrl) targetReads++;
    return super.getEpisodePosition(
      url,
      mainUrl: mainUrl,
      season: season,
      episode: episode,
    );
  }
}

final class _EmptyDownloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const <DownloadItem>[];
}

final class _BatchLauncher extends DownloadLauncher {
  _BatchLauncher(super.ref);

  final batches = <List<Episode>>[];

  @override
  Future<void> launchBatch(
    BuildContext context,
    MultimediaItem item,
    List<Episode> selectedEpisodes,
  ) async {
    batches.add(List<Episode>.of(selectedEpisodes));
  }
}

final class _RouteObserver extends NavigatorObserver {
  Route<dynamic>? pushed;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushed = route;
  }
}

final class _ReadyDetailsController extends DetailsController {
  _ReadyDetailsController(this.item);

  final MultimediaItem item;

  @override
  DetailsState build(String itemUrl) => DetailsState(
    details: AsyncData<MultimediaItem?>(item),
    episodes: AsyncData<List<Episode>>(item.episodes ?? const <Episode>[]),
    cast: const AsyncData<List<Actor>>(<Actor>[]),
    trailers: const AsyncData<List<Trailer>>(<Trailer>[]),
    related: const AsyncData<List<MultimediaItem>>(<MultimediaItem>[]),
    recommendations: const AsyncData<List<MultimediaItem>>(<MultimediaItem>[]),
    seasonMap: <int, List<Episode>>{1: item.episodes ?? const <Episode>[]},
    item: item,
    isMovie: item.contentType == MultimediaContentType.movie,
    basicDetailsResolved: true,
    nextAiringResolved: true,
  );

  @override
  Future<void> loadDetails(
    MultimediaItem item, {
    bool autoPlay = false,
  }) async {}

  @override
  Future<void> loadEpisodesOnDemand({bool forceReload = false}) async {}
}

final class _RecordingDetailsController extends _ReadyDetailsController {
  _RecordingDetailsController(super.item);

  final plays = <Episode?>[];

  @override
  Future<void> handlePlayPress(
    BuildContext context,
    MultimediaItem details, {
    Episode? specificEpisode,
    String? overrideUrl,
  }) async {
    plays.add(specificEpisode);
  }
}

final class _ProjectionDownloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const [];
  void publish(List<DownloadItem> items) => state = AsyncData(items);
}

final class _CountedDownloads extends ListBase<DownloadItem> {
  _CountedDownloads(this.items);
  final List<DownloadItem> items;
  int reads = 0;

  @override
  int get length => items.length;
  @override
  set length(int length) =>
      throw UnsupportedError('immutable Downloads fixture');
  @override
  DownloadItem operator [](int index) {
    reads++;
    return items[index];
  }

  @override
  void operator []=(int index, DownloadItem value) =>
      throw UnsupportedError('immutable Downloads fixture');
}

final class _ProjectionFiles extends DownloadedFiles {
  @override
  Map<String, File?> build() => {};
  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {}
}

final class _ProjectionHistory extends WatchHistory {
  @override
  List<HistoryItem> build() => const [];
  void publish(HistoryItem item) => state = [item];
}

final class _ProjectionSort extends EpisodeSortAscendingNotifier {
  @override
  bool build() => true;
  @override
  void setAscending(bool value) => state = value;
}

final class _ProjectionWatch extends Fake implements EpisodeWatchRepository {
  final watched = <String>{};
  @override
  bool isWatched(String mainUrl, Episode episode) =>
      watched.contains(episode.url);
  @override
  bool? getExplicitState(String mainUrl, Episode episode) =>
      watched.contains(episode.url) ? true : null;
}

final class _ProjectionDetails extends _ReadyDetailsController {
  _ProjectionDetails(super.item);
  @override
  DetailsState build(String itemUrl) =>
      super.build(itemUrl).copyWith(selectedDubStatus: DubStatus.subbed);
  void publish(List<Episode> episodes) => state = state.copyWith(
    episodes: AsyncData(episodes),
    seasonMap: {1: episodes},
  );

  void publishArtwork(MultimediaItem item) {
    state = state.copyWith(item: item, details: AsyncData(item));
  }
}

final class _PendingEpisodeDetails extends _ReadyDetailsController {
  _PendingEpisodeDetails(super.item);

  final response = Completer<List<Episode>>();
  var requests = 0;

  @override
  DetailsState build(String itemUrl) => super
      .build(itemUrl)
      .copyWith(episodes: const AsyncLoading<List<Episode>>());

  @override
  Future<void> loadEpisodesOnDemand({bool forceReload = false}) async {
    requests++;
    final episodes = await response.future;
    state = state.copyWith(
      episodes: AsyncData(episodes),
      seasonMap: {1: episodes},
    );
  }
}

final class _ListTrackDetails extends _PendingEpisodeDetails {
  _ListTrackDetails(super.item);

  final plays = <Episode?>[];

  @override
  Future<void> handlePlayPress(
    BuildContext context,
    MultimediaItem details, {
    Episode? specificEpisode,
    String? overrideUrl,
  }) async {
    plays.add(specificEpisode);
  }
}

final class _ListTrackDownloads extends DownloadLauncher {
  _ListTrackDownloads(super.ref);

  final launches = <(MultimediaItem, String?, Episode?)>[];

  @override
  Future<void> launch(
    BuildContext context,
    MultimediaItem item, {
    String? episodeUrl,
    Episode? episode,
  }) async {
    launches.add((item, episodeUrl, episode));
  }
}

MultimediaItem _projectionItem() => MultimediaItem(
  title: 'مختبر الحلقات',
  url: 'https://example.test/episode-projection',
  posterUrl: '',
  contentType: MultimediaContentType.anime,
  episodes: [
    for (var i = 0; i <= 104; i++) ...[
      Episode(
        name: i == 0
            ? 'الحلقة الخاصة'
            : i == 104
            ? 'Magic Café'
            : 'البداية $i',
        serverName: i == 0 ? 'الفيلم' : 'الحلقة $i',
        url: 'https://example.test/sub/$i',
        season: 1,
        episode: i,
        dubStatus: DubStatus.subbed,
      ),
      if (i % 20 == 0)
        Episode(
          name: 'مدبلج وحلقة $i',
          url: 'https://example.test/dub/$i',
          season: 1,
          episode: i,
          dubStatus: DubStatus.dubbed,
        ),
    ],
  ],
);

List<int> _shownProjection(WidgetTester tester) {
  final grid = find.byType(SliverEpisodeCardGrid);
  if (grid.evaluate().isNotEmpty) {
    // The handset sliver only mounts the rows within reach of its viewport.
    // Check the order it passes to the lazy builder, then interact with a
    // real visible card below to assert selection wiring.
    EpisodeCard card(Widget child) => switch (child) {
      FadeTransition(child: final inner) => card(inner!),
      ListRowReveal(child: final inner) => card(inner!),
      final EpisodeCard episodeCard => episodeCard,
      _ => throw StateError('Unexpected Details row widget'),
    };
    final deck = tester.widget<SliverEpisodeCardGrid>(grid);
    final context = tester.element(grid);
    return [
      for (var i = 0; i < deck.itemCount; i++)
        card(deck.itemBuilder(context, i)).episode.episode,
    ];
  }
  return tester
      .widgetList<EpisodeCard>(find.byType(EpisodeCard))
      .map((card) => card.episode.episode)
      .toList();
}

Finder _projectionKey(String value) => find.byKey(ValueKey(value));

Finder _projectionScrollView() => find
    .descendant(
      of: find.byKey(const PageStorageKey<String>('desktop-details-info-tab')),
      matching: find.byType(Scrollable),
    )
    .first;

Future<void> _positionProjection(
  WidgetTester tester,
  Finder target, {
  bool pending = false,
}) async {
  expect(target, findsOneWidget);
  if (target.hitTestable().evaluate().isEmpty) {
    // The actual Details chrome floats above the scroll view. Aligning at
    // zero puts the control behind it instead of making it tappable.
    await Scrollable.ensureVisible(tester.element(target), alignment: 0.35);
    if (pending) {
      await settleLoadingLayout(tester);
    } else {
      await tester.pumpAndSettle();
    }
  }
  expect(target.hitTestable(), findsOneWidget);
}

Future<void> _tapProjection(
  WidgetTester tester,
  Finder button, {
  bool pending = false,
}) async {
  await _positionProjection(tester, button, pending: pending);
  await tester.tap(button.hitTestable());
  if (pending) {
    await settleLoadingLayout(tester);
  } else {
    await tester.pumpAndSettle();
  }
}

final class _StableProgressDetails extends _ReadyDetailsController {
  _StableProgressDetails(super.item);

  @override
  DetailsState build(String itemUrl) =>
      super.build(itemUrl).copyWith(targetEpisode: item.episodes!.first);
}

final class _ExtraProjectionDetails extends _ReadyDetailsController {
  _ExtraProjectionDetails(super.item, this.related, this.similar);

  final List<MultimediaItem> related, similar;

  @override
  DetailsState build(String itemUrl) => super
      .build(itemUrl)
      .copyWith(
        related: AsyncData(related),
        recommendations: AsyncData(similar),
      );

  void publishTitle(String title, {List<String>? tags}) {
    final updated = item.copyWith(title: title, tags: tags);
    state = state.copyWith(item: updated, details: AsyncData(updated));
  }

  void publishRelated(List<MultimediaItem> rows) =>
      state = state.copyWith(related: AsyncData(rows));
}

final class _DeferredExtraTabsDetails extends _ReadyDetailsController {
  _DeferredExtraTabsDetails(super.item);

  final requests = <String>[];

  @override
  Future<void> loadRecommendationsIfNeeded() async => requests.add('similar');

  @override
  Future<void> loadRelatedIfNeeded() async => requests.add('related');

  @override
  Future<void> loadCastIfNeeded() async => requests.add('cast');

  void publish(DetailsState Function(DetailsState) update) {
    state = update(state);
  }
}

final class _OfflineTitleNewsAccount extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

final class _ReadyTitleNewsDetails extends _ReadyDetailsController {
  _ReadyTitleNewsDetails(super.item);
  @override
  AnimeLibraryRead? prepareAnimePageRead(MultimediaItem item) => null;
}

final class _TitleNewsCall {
  _TitleNewsCall(this.id, this.offset);

  final String id;
  final int offset;
  final response = Completer<ProviderNewsPage>();

  List<String> finish(
    String edition,
    int next, {
    int count = 10,
    bool more = true,
  }) {
    final titles = [
      for (var index = 0; index < count; index++) '$edition $index',
    ];
    response.complete(
      ProviderNewsPage(
        items: [
          for (var index = 0; index < count; index++)
            NewsItem(
              id: '$edition-$index',
              animeId: id,
              title: titles[index],
              imageUrl: '',
            ),
        ],
        nextOffset: next,
        hasMore: more,
      ),
    );
    return titles;
  }

  void fail() =>
      response.completeError(StateError('offline same-title fixture'));
}

final class _TitleNewsProvider extends AnimeWitcherNativeProvider {
  _TitleNewsProvider(Dio dio, _Storage storage)
    : super(dio, SettingsRepository(storage));

  final calls = <_TitleNewsCall>[];

  @override
  Future<ProviderNewsPage> getAnimeNewsPage(String animeId, {int offset = 0}) {
    final call = _TitleNewsCall(animeId, offset);
    calls.add(call);
    if (calls.length == 1) {
      call.finish('أخبار البداية', 10);
    } else if (calls.length == 2) {
      call.finish('أخبار التوسعة', 20);
    }
    return call.response.future;
  }

  // The actual ready Details page also mounts the adjacent franchise bar.
  @override
  Future<RelatedAnimePage> getRelatedPage(
    String url, {
    bool includeAll = false,
  }) async => const RelatedAnimePage(items: <MultimediaItem>[]);

  List<int> get offsets => [for (final call in calls) call.offset];
}

enum _TitleNewsRace {
  refreshedThenLateSuccess,
  refreshedThenLateFailure,
  failedRefresh,
  appendFirst,
  dispose,
  overlappingLateSuccess,
  overlappingLateFailure;

  bool get startsWhileOldHeld =>
      this == overlappingLateSuccess || this == overlappingLateFailure;
}

final _titleNewsRoute = find.byType(NewsListScreen);
Finder _titleNewsList() =>
    find.descendant(of: _titleNewsRoute, matching: find.byType(ListView));

Future<void> _titleNewsPumps(WidgetTester tester, [int count = 10]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

ScrollPosition _titleNewsPosition(WidgetTester tester) =>
    tester.widget<ListView>(_titleNewsList()).controller!.position;

List<Widget> _titleNewsChildren(WidgetTester tester) {
  final list = _titleNewsList();
  final context = tester.element(list);
  final children =
      tester.widget<ListView>(list).childrenDelegate
          as SliverChildBuilderDelegate;
  return [
    for (var index = 0; index < children.childCount!; index++)
      if (children.builder(context, index) case final Widget child) child,
  ];
}

List<String> _allTitleNews(WidgetTester tester) => [
  for (final child in _titleNewsChildren(tester))
    if (child case NewsCard(:final item)) item.title,
];

bool _titleNewsShowsAppendProgress(WidgetTester tester) =>
    switch (_titleNewsChildren(tester).last) {
      Padding(child: Center(child: CircularProgressIndicator())) => true,
      _ => false,
    };

void _expectTitleNewsPayload(WidgetTester tester, List<String> titles) {
  String expectedId(String title) {
    final separator = title.lastIndexOf(' ');
    return title.replaceRange(separator, separator + 1, '-');
  }

  expect(
    [
      for (final child in _titleNewsChildren(tester))
        if (child case NewsCard(:final item))
          (item.id, item.animeId, item.title, item.imageUrl),
    ],
    [
      for (final title in titles)
        (expectedId(title), 'title-news-fixture', title, ''),
    ],
  );
}

Future<void> _testTitleNewsOverlappingAppend(
  WidgetTester tester,
  _TitleNewsRace race,
  _TitleNewsProvider news,
  _TitleNewsCall older,
  _TitleNewsCall refreshed,
) async {
  final fresh = refreshed.finish('نتائج التحديث', 10);
  await _titleNewsPumps(tester);
  _expectTitleNewsPayload(tester, fresh);
  expect(news.offsets, [0, 10, 20, 0]);
  expect(older.response.isCompleted, isFalse);
  expect(_titleNewsShowsAppendProgress(tester), isFalse);

  final scroll = _titleNewsPosition(tester);
  scroll.jumpTo(scroll.maxScrollExtent);
  await _titleNewsPumps(tester, 3);
  expect(news.offsets, [0, 10, 20, 0, 10]);
  expect(older.response.isCompleted, isFalse);
  final newer = news.calls.last;
  expect(newer.response.isCompleted, isFalse);
  expect(_titleNewsShowsAppendProgress(tester), isTrue);
  // The spinner changes the sliver extent after the jump. Let its ordinary
  // ballistic correction settle with both requests still deliberately held.
  for (
    var sample = 0;
    sample < 30 && (scroll.isScrollingNotifier.value || scroll.outOfRange);
    sample++
  ) {
    await _titleNewsPumps(tester, 1);
  }
  expect(scroll.isScrollingNotifier.value, isFalse);
  expect(scroll.outOfRange, isFalse);
  expect(older.response.isCompleted, isFalse);
  expect(newer.response.isCompleted, isFalse);
  expect(news.offsets, [0, 10, 20, 0, 10]);
  expect(_titleNewsShowsAppendProgress(tester), isTrue);
  final scrollBeforeOld = (scroll.pixels, scroll.maxScrollExtent);

  if (race == _TitleNewsRace.overlappingLateFailure) {
    older.fail();
  } else {
    older.finish('صفحة من المؤشر السابق', 30, count: 3);
  }
  await _titleNewsPumps(tester, 3);
  expect(newer.response.isCompleted, isFalse);
  expect(_titleNewsPosition(tester), same(scroll));
  expect((scroll.pixels, scroll.maxScrollExtent), scrollBeforeOld);
  expect(_titleNewsShowsAppendProgress(tester), isTrue);
  _expectTitleNewsPayload(tester, fresh);

  // Both ends of the scroll range are real triggers. Neither can start a
  // duplicate while the current append still owns the loading slot.
  scroll.jumpTo(0);
  scroll.jumpTo(scroll.maxScrollExtent);
  await _titleNewsPumps(tester, 2);
  expect(news.offsets, [0, 10, 20, 0, 10]);
  expect(_titleNewsShowsAppendProgress(tester), isTrue);
  scroll.jumpTo(0);
  final next = newer.finish('الصفحة الجديدة', 20, count: 3);
  await tester.pumpAndSettle();
  _expectTitleNewsPayload(tester, [...fresh, ...next]);
  expect(_titleNewsShowsAppendProgress(tester), isFalse);

  scroll.jumpTo(scroll.maxScrollExtent);
  await _titleNewsPumps(tester, 3);
  expect(news.offsets, [0, 10, 20, 0, 10, 20]);
  expect(news.calls.last, isNot(same(older)));
  final last = news.calls.last.finish('استمرار', 30, count: 1, more: false);
  await tester.pumpAndSettle();
  final titles = [...fresh, ...next, ...last];
  _expectTitleNewsPayload(tester, titles);
  expect(_titleNewsShowsAppendProgress(tester), isFalse);
  expect(news.offsets, [0, 10, 20, 0, 10, 20]);
  debugPrintSynchronously(
    'AW_TITLE_NEWS_OVERLAP case=${race.name} old_held_at_fresh=true '
    'append_owner_preserved=true scroll_preserved=true '
    'offsets=${news.offsets.join(',')} shown=${titles.length}',
  );
  debugPrintSynchronously(
    'AW_TITLE_NEWS_OVERLAP_TITLES case=${race.name} ${titles.join('|')}',
  );
}

class _MeasuredEpisodeFile implements package_file.File {
  _MeasuredEpisodeFile(this.delegate, this.encodedLength);
  final package_file.File delegate;
  final int encodedLength;
  int reads=0;
  int bytes=0;
  @override String get path => delegate.path;
  @override package_file.FileSystem get fileSystem => delegate.fileSystem;
  @override Future<Uint8List> readAsBytes() async {
    reads++;
    final data=await delegate.readAsBytes();
    bytes+=data.length;
    return data;
  }
  @override dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
class _EpisodeDiskCache extends BaseCacheManager with ImageCacheManager {
  final files=<String,_MeasuredEpisodeFile>{};
  final held=<String,Completer<void>>{};
  final requests=<({String url,String? key,Map<String,String>? headers,bool progress})>[];
  final fileEvents=<String,int>{};
  @override Stream<FileResponse> getFileStream(String url,{String? key,Map<String,String>? headers,bool withProgress=false}) async* {
    requests.add((url:url,key:key,headers:headers,progress:withProgress));
    final file=files[url];
    if(file==null) throw StateError('Unexpected image URL: $url');
    final gate=held[url];
    if(gate!=null) {
      await gate.future;
      if(withProgress) yield DownloadProgress(url,file.encodedLength,128);
    }
    fileEvents.update(url,(v)=>v+1,ifAbsent:()=>1);
    yield FileInfo(file,gate==null?FileSource.Cache:FileSource.Online,DateTime(2099),url);
  }
  @override dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
Uint8List _episodeFixtureJpeg(int seed) {
  const width=960,height=540;
  final source=Uint8List(width*height*4);
  var state=seed;
  for(var i=0;i<source.length;i+=4) {
    state=(state*1664525+1013904223)&0xffffffff;
    source[i]=state>>24; source[i+1]=state>>16; source[i+2]=state>>8; source[i+3]=255;
  }
  return img.encodeJpg(img.Image.fromBytes(width:width,height:height,bytes:source.buffer,order:img.ChannelOrder.rgba),quality:93);
}
Future<void> _waitEpisodeFixture(WidgetTester tester,bool Function() ready) async {
  for(var i=0;i<180&&!ready();i++) {
    await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:8)));
    await tester.pump(const Duration(milliseconds:20));
  }
  expect(ready(),isTrue,reason:'episode cache-file fixture did not settle');
}
Future<Uint8List> _episodeRgba(ui.Image image) async=>Uint8List.sublistView((await image.toByteData(format:ui.ImageByteFormat.rawRgba))!);

class _EpisodeCopyPaths extends PathProviderPlatform {
  _EpisodeCopyPaths(this.root);
  final String root;
  @override Future<String?> getTemporaryPath() async=>root;
  @override Future<String?> getApplicationSupportPath() async=>root;
}

void main() {
  Directory? episodeDefaultCacheRoot;
  tearDownAll(() => episodeDefaultCacheRoot?.deleteSync(recursive: true));

  testWidgets(
    'cinematic setting switches the live Details route without losing episode intent',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      // The first test to touch either singleton artwork cache determines its
      // disk directory. Initialize both under the same suite-lifetime path
      // as the later disk tests, outside the fake timer zone.
      final cacheRoot = episodeDefaultCacheRoot ??= Directory.systemTemp
          .createTempSync('episode-default-cache-root-');
      final oldPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _EpisodeCopyPaths(cacheRoot.path);
      const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
      const secureChannel = MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      );
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        pathChannel,
        (_) async => cacheRoot.path,
      );
      messenger.setMockMethodCallHandler(secureChannel, (_) async => null);
      addTearDown(() {
        messenger.setMockMethodCallHandler(pathChannel, null);
        messenger.setMockMethodCallHandler(secureChannel, null);
        PathProviderPlatform.instance = oldPaths;
      });
      await tester.runAsync(() async {
        await posterCacheManager.getFileFromCache('cinematic-route-init');
        await CachedNetworkImageProvider.defaultCacheManager.getFileFromCache(
          'cinematic-route-init',
        );
      });
      final oldQuality = highQualityArtwork.value;
      highQualityArtwork.value = false;
      addTearDown(() => highQualityArtwork.value = oldQuality);
      await tester.runAsync(loadArabicSurfaceFonts);
      const cover = 'https://cinematic.test/portrait.jpg';
      const logo = 'https://cinematic.test/logo.png';
      const legacyLogo = 'https://cinematic.test/legacy-logo.png';
      final image = (await tester.runAsync(() async {
        final bytes = await rootBundle.load('assets/images/anime4k_sample.jpg');
        final codec = await ui.instantiateImageCodec(
          bytes.buffer.asUint8List(),
        );
        try {
          return (await codec.getNextFrame()).image;
        } finally {
          codec.dispose();
        }
      }))!;
      final coverKey = await ResizeImage.resizeIfNeeded(
        390,
        null,
        CachedNetworkImageProvider(cover, cacheManager: posterCacheManager),
      ).obtainKey(ImageConfiguration.empty);
      imageCache.putIfAbsent(
        coverKey,
        () => OneFrameImageStreamCompleter(
          SynchronousFuture(ImageInfo(image: image.clone())),
        ),
      );
      final logoRecorder = ui.PictureRecorder();
      final canvas = ui.Canvas(logoRecorder);
      final layout = TextPainter(
        text: const TextSpan(
          text: 'THE SEA',
          style: TextStyle(
            color: Colors.white,
            fontSize: 45,
            fontFamily: AppTheme.appFontFamily,
            fontWeight: FontWeight.w800,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      layout.paint(canvas, Offset.zero);
      layout.dispose();
      final picture = logoRecorder.endRecording();
      final logoImage = picture.toImageSync(320, 80);
      picture.dispose();
      // The title decode is exactly the production's 350 * .82 width,
      // multiplied by 1.25 for logo headroom. It lives in the same cache.
      for (final url in [logo, legacyLogo]) {
        final key = await ResizeImage(
          CachedNetworkImageProvider(url),
          width: 359,
          height: 98,
          policy: ResizeImagePolicy.fit,
        ).obtainKey(ImageConfiguration.empty);
        imageCache.putIfAbsent(
          key,
          () => OneFrameImageStreamCompleter(
            SynchronousFuture(ImageInfo(image: logoImage.clone())),
          ),
        );
        addTearDown(() => imageCache.evict(key));
      }
      final legacyKey = await ResizeImage.resizeIfNeeded(
        null,
        70,
        QueuedPosterImageProvider.defaultCacheDisk(legacyLogo),
      ).obtainKey(ImageConfiguration.empty);
      imageCache.putIfAbsent(
        legacyKey,
        () => OneFrameImageStreamCompleter(
          SynchronousFuture(ImageInfo(image: logoImage.clone())),
        ),
      );
      addTearDown(() => imageCache.evict(legacyKey));
      image.dispose();
      logoImage.dispose();
      addTearDown(() => imageCache.evict(coverKey));
      const boundary = ValueKey('cinematic-route-capture');
      final item = MultimediaItem(
        title: 'رحلة إلى البحر',
        url: 'https://example.test/cinematic-episodes',
        posterUrl: '',
        logoUrl: legacyLogo,
        description: 'تبدأ رحلة جديدة إلى البحر، حيث يبحث الأصدقاء عن أسرار الجزيرة الغامضة ويتعلمون الصبر والشجاعة.',
        contentType: MultimediaContentType.anime,
        year: 2027,
        catalogType: 'مسلسل',
        syncData: const {
          'awState': 'مستمر',
          'awYear': '2027',
          'awType': 'مسلسل',
        },
        score: 8.3,
      );
      final controller = _PendingEpisodeDetails(item);
      var logoRequests = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(_Storage()),
            detailsControllerProvider(item.url).overrideWith(() => controller),
            libraryProvider.overrideWith(_EmptyLibrary.new),
            episodeWatchRepositoryProvider.overrideWithValue(
              _ProjectionWatch(),
            ),
            episodeSortAscendingProvider.overrideWith(_ProjectionSort.new),
            logicalDownloadStoreV2Provider.overrideWithValue(
              InMemoryLogicalDownloadStoreV2(),
            ),
            downloadsProvider.overrideWith(_EmptyDownloads.new),
            downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
            animeHeroArtworkProvider.overrideWith((_, _) {
              logoRequests++;
              return (logoUrl: logo, bannerUrl: null);
            }),
            animeCinematicImageProvider.overrideWith((_, _) => cover),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette)
                .copyWith(platform: TargetPlatform.iOS),
            builder: (_, child) =>
                RepaintBoundary(key: boundary, child: child!),
            home: DetailsScreen(item: item),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(DetailsDesktopHero), findsOneWidget);
      expect(find.byType(CinematicAnimeDetailsHero), findsNothing);
      expect(controller.requests, 0);
      expect(logoRequests, 0);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(DetailsScreen)),
        listen: false,
      );
      final settings = container.read(generalSettingsProvider.notifier);
      await settings.setCinematicAnimeDetails(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(CinematicAnimeDetailsHero), findsOneWidget);
      expect(find.byType(DetailsDesktopHero), findsNothing);
      expect(controller.requests, 1);
      expect(logoRequests, 1);
      controller.response.complete(const <Episode>[]);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey(logo)), findsOneWidget);
      expect(
        find.byKey(const ValueKey('cinematic-anime-logo')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey(legacyLogo)), findsNothing);
      final more = find.byKey(const ValueKey('cinematic-anime-more'));
      expect(more.hitTestable(), findsOneWidget);
      await captureArabicSurface(
        tester,
        boundary,
        'cinematic-anime-details-ar',
      );
      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('cinematic-anime-overview')),
        findsOneWidget,
      );
      await captureArabicSurface(
        tester,
        boundary,
        'cinematic-anime-overview-ar',
      );
      await tester.tap(
        find.byKey(const ValueKey('cinematic-anime-overview-close')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(CinematicAnimeDetailsHero), findsOneWidget);
      bool expanded() => tester
          .widget<DetailsRotatingArrow>(
            find.descendant(
              of: find.byKey(const ValueKey('details-episodes-toggle')),
              matching: find.byType(DetailsRotatingArrow),
            ),
          )
          .flipped;
      expect(expanded(), isTrue);
      await settings.setCinematicAnimeDetails(false);
      await tester.pumpAndSettle();
      expect(find.byType(DetailsDesktopHero), findsOneWidget);
      expect(expanded(), isFalse);
      await settings.setCinematicAnimeDetails(true);
      await tester.pumpAndSettle();
      expect(expanded(), isTrue);
      expect(controller.requests, 1);
      final toggle = find.byKey(const ValueKey('details-episodes-toggle'));
      await Scrollable.ensureVisible(tester.element(toggle));
      await tester.pumpAndSettle();
      await tester.tap(toggle.hitTestable());
      await tester.pumpAndSettle();
      expect(expanded(), isFalse);
      await settings.setCinematicAnimeDetails(false);
      await tester.pumpAndSettle();
      expect(expanded(), isFalse);
      await settings.setCinematicAnimeDetails(true);
      await tester.pumpAndSettle();
      expect(expanded(), isFalse);
      expect(controller.requests, 1);
      expect(tester.takeException(), isNull);
    },
  );

  for(final platform in [TargetPlatform.android,TargetPlatform.iOS,TargetPlatform.windows]) {
    testWidgets('episode disk buffer parity and actual encoded reads ($platform)',(tester) async {
      const stock=bool.fromEnvironment('STOCK_EPISODE_DISK_COPY');
      final native=!stock&&platform!=TargetPlatform.windows;
      const still='https://episode-copy.fixture.invalid/still.jpg';
      const banner='https://episode-copy.fixture.invalid/banner.jpg';
      const replacement='https://episode-copy.fixture.invalid/replacement.jpg';
      const broken='https://episode-copy.fixture.invalid/broken.jpg';
      const badBanner='https://episode-copy.fixture.invalid/bad-banner.jpg';
      final encoded=<String,Uint8List>{still:_episodeFixtureJpeg(71),banner:_episodeFixtureJpeg(72),replacement:_episodeFixtureJpeg(73),broken:Uint8List.fromList([1,2,3]),badBanner:Uint8List.fromList([4,5,6])};
      final directory=Directory.systemTemp.createTempSync('episode-disk-buffer-');
      final oldPaths=PathProviderPlatform.instance;
      final managerRoot = episodeDefaultCacheRoot ??= Directory.systemTemp.createTempSync('episode-default-cache-root-');
      PathProviderPlatform.instance=_EpisodeCopyPaths(managerRoot.path);
      final previousManager=(await tester.runAsync(()async {
        final manager=CachedNetworkImageProvider.defaultCacheManager;
        try {await manager.getFileFromCache('episode-disk-init');}catch(_){}
        return manager;
      }))!;
      final cache=_EpisodeDiskCache();
      CachedNetworkImageProvider.defaultCacheManager=cache;
      final oldQuality=highQualityArtwork.value;
      highQualityArtwork.value=false;
      tester.view.physicalSize=const Size(860,1600);
      tester.view.devicePixelRatio=2;
      imageCache..clear()..clearLiveImages();
      addTearDown((){
        imageCache..clear()..clearLiveImages();
        CachedNetworkImageProvider.defaultCacheManager=previousManager;
        PathProviderPlatform.instance=oldPaths;
        highQualityArtwork.value=oldQuality;
        tester.view.reset();
        directory.deleteSync(recursive:true);
      });
      for(final entry in encoded.entries) {
        final file=const LocalFileSystem().file('${directory.path}/${Uri.parse(entry.key).pathSegments.last}')..writeAsBytesSync(entry.value);
        cache.files[entry.key]=_MeasuredEpisodeFile(file,entry.value.length);
      }
      final heldStill=cache.held[still]=Completer<void>();
      final heldReplacement=cache.held[replacement]=Completer<void>();
      final item=MultimediaItem(title:'Fixture',url:'https://episode-copy.fixture.invalid/title',posterUrl:'',bannerUrl:banner);
      final provider=detailsControllerProvider(item.url);
      final container=ProviderContainer(overrides:[storageServiceProvider.overrideWithValue(_Storage()),downloadsProvider.overrideWith(_EmptyDownloads.new),logicalDownloadStoreV2Provider.overrideWithValue(InMemoryLogicalDownloadStoreV2()),provider.overrideWith(()=>_ReadyDetailsController(item))]);
      addTearDown(container.dispose);
      final visual=ValueNotifier<({String? still,String banner,bool vertical})>((still:still,banner:banner,vertical:false));
      addTearDown(visual.dispose);
      Future<void> mount() => tester.pumpWidget(
        UncontrolledProviderScope(container:container,child:MaterialApp(
          locale:const Locale('ar'),localizationsDelegates:AppLocalizations.localizationsDelegates,
          supportedLocales:AppLocalizations.supportedLocales,home:Scaffold(
            body:SingleChildScrollView(child:ValueListenableBuilder<({String? still,String banner,bool vertical})>(
              valueListenable:visual,builder:(_,state,__)=>Column(children:[
                for(var i=0;i<2;i++) EpisodeCard(key:ValueKey('episode-disk-$i'),
                    episode:Episode(name:'Fixture $i',url:'episode://disk-$i',episode:i+1,posterUrl:state.still),
                    parentItem:item.copyWith(bannerUrl:state.banner),width:360,plain:true,vertical:state.vertical)
              ]),
            )),
          ),
        )),
      );
      Finder row(int i)=>find.byKey(ValueKey('episode-disk-$i'));
      Finder art(int i)=>find.descendant(of:row(i),matching:find.byType(OctoImage));
      OctoImage current()=>tester.widget<OctoImage>(art(0));
      List<ui.Image> frames(int i)=>tester.widgetList<RawImage>(find.descendant(of:row(i),matching:find.byWidgetPredicate((w)=>w is RawImage&&w.image!=null))).map((raw)=>raw.image!).toList();
      int requestCount(String url)=>cache.requests.where((r)=>r.url==url).length;
      Future<void> verifyPixels(String url,{bool full=false}) async {
        final shown=frames(0).first;
        expect(frames(1).first.isCloneOf(shown),isTrue,reason:'two same-width rows share the real decoded frame');
        final artWidget=current();
        final budget=_episodeArtworkWidth(artWidget);
        expect(_episodeArtworkSource(artWidget).url,url);
        expect(budget,artworkDisplayDecodeWidth(paintedWidth:tester.getSize(art(0)).width,devicePixelRatio:tester.view.devicePixelRatio,highQuality:highQualityArtwork.value,sizeHighQualityToDisplay:true,bucketStandardDecode:true));
        expect(budget==null,full);
        expect(_episodeArtworkSource(artWidget) is QueuedPosterImageProvider,native&&!full);
        final stockKey=await ResizeImage.resizeIfNeeded(budget,null,CachedNetworkImageProvider(url)).obtainKey(ImageConfiguration.empty);
        final actualKey=await artWidget.image.obtainKey(ImageConfiguration.empty);
        expect(actualKey,stockKey);
        expect(actualKey.hashCode,stockKey.hashCode);
        expect(artWidget.fit,BoxFit.cover);
        expect(artWidget.filterQuality,FilterQuality.medium);
        expect(artWidget.gaplessPlayback,isTrue);
        expect(artWidget.fadeInDuration,Duration.zero);
        expect(artWidget.fadeOutDuration,Duration.zero);
        final result=(await tester.runAsync(()async {
          final codec=await ui.instantiateImageCodec(encoded[url]!,targetWidth:budget,allowUpscaling:false);
          final reference=(await codec.getNextFrame()).image;
          try {
            final actual=await _episodeRgba(shown);
            final old=await _episodeRgba(reference);
            return (equal:listEquals(actual,old),width:reference.width,height:reference.height,hash:sha256.convert(actual).toString());
          }finally {reference.dispose();codec.dispose();}
        }))!;
        expect((shown.width,shown.height),(result.width,result.height));
        expect(result.equal,isTrue,reason:'exact stock codec RGBA');
        final file=cache.files[url]!;
        debugPrintSynchronously('EPISODE_DISK_COPY platform=${platform.name} url=$url full=$full reads=${file.reads} bytes=${file.bytes} rgba=${result.hash} decoded=${shown.width}x${shown.height}');
      }
      await mount();
      await _waitEpisodeFixture(tester,()=>requestCount(still)==1);
      final originalWidget=current();
      final budget=_episodeArtworkWidth(originalWidget)!;
      final stockImage=ResizeImage.resizeIfNeeded(budget,null,const CachedNetworkImageProvider(still));
      final other=stockImage.resolve(ImageConfiguration.empty);
      expect(other.completer,same(originalWidget.image.resolve(ImageConfiguration.empty).completer));
      final progress=<int>[];
      final listener=ImageStreamListener((info,_)=>info.dispose(),onChunk:(chunk)=>progress.add(chunk.cumulativeBytesLoaded));
      other.addListener(listener);
      try {
        heldStill.complete();
        await _waitEpisodeFixture(tester,()=>frames(0).isNotEmpty&&frames(1).isNotEmpty);
        expect(progress,[128]);
        await tester.pumpAndSettle();
        await verifyPixels(still);
        expect(requestCount(still),1);
        expect(cache.files[still]!.reads,native?0:1);
        expect(cache.files[still]!.bytes,native?0:encoded[still]!.length);
      } finally {other.removeListener(listener);}

      Future<void> switchValid({required String? nextStill,required String nextBanner,required String expected,Completer<void>? gate}) async {
        final old=frames(0).first.clone();
        try {
          visual.value=(still:nextStill,banner:nextBanner,vertical:false);
          await tester.pump();
          if(gate!=null) {
            await _waitEpisodeFixture(tester,()=>requestCount(expected)==1);
            expect(frames(0).any((image)=>image.isCloneOf(old)),isTrue,reason:'old still actually remains while replacement is held');
            gate.complete();
          }
          await _waitEpisodeFixture(tester,()=>frames(0).any((image)=>!image.isCloneOf(old))&&frames(1).any((image)=>!image.isCloneOf(old)));
          await tester.pumpAndSettle();
          await verifyPixels(expected);
          expect(requestCount(expected),1);
          expect(cache.files[expected]!.reads,native?0:1);
          expect(cache.files[expected]!.bytes,native?0:encoded[expected]!.length);
        }finally{old.dispose();}
      }
      await switchValid(nextStill:null,nextBanner:banner,expected:banner);
      await switchValid(nextStill:replacement,nextBanner:banner,expected:replacement,gate:heldReplacement);
      visual.value=(still:broken,banner:banner,vertical:false);
      await tester.pump();
      final badKey=(await current().image.obtainKey(ImageConfiguration.empty)) as Object;
      await _waitEpisodeFixture(tester,()=>cache.fileEvents[broken]==1&&!imageCache.statusForKey(badKey).pending&&frames(0).isEmpty&&frames(1).isEmpty);
      await tester.pumpAndSettle();
      expect(find.descendant(of:row(0),matching:find.byType(ThumbnailErrorPlaceholder)),findsNothing);
      expect(current().errorBuilder!(tester.element(art(0)),StateError('fixture'),null),isA<ColoredBox>());
      expect(requestCount(banner),1);
      visual.value=(still:null,banner:badBanner,vertical:false);
      await tester.pump();
      await _waitEpisodeFixture(tester,()=>find.descendant(of:row(0),matching:find.byType(ThumbnailErrorPlaceholder)).evaluate().isNotEmpty);
      expect(requestCount(badBanner),1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      final badFile=cache.files[badBanner]!;
      encoded[badBanner]=_episodeFixtureJpeg(74);
      badFile.delegate.writeAsBytesSync(encoded[badBanner]!);
      cache.files[badBanner]=_MeasuredEpisodeFile(badFile.delegate,encoded[badBanner]!.length);
      await mount();
      await _waitEpisodeFixture(tester,()=>frames(0).isNotEmpty&&frames(1).isNotEmpty);
      await verifyPixels(badBanner);
      expect(requestCount(badBanner),2);
      final priorReads=cache.files[replacement]!.reads;
      final priorBytes=cache.files[replacement]!.bytes;
      tester.view.devicePixelRatio=7;
      tester.view.physicalSize=const Size(2800,2100);
      highQualityArtwork.value=true;
      final priorFrame=frames(0).first.clone();
      try {
        visual.value=(still:replacement,banner:banner,vertical:true);
        await tester.pump();
        expect(_episodeArtworkWidth(current()),isNull);
        await _waitEpisodeFixture(tester,()=>frames(0).any((image)=>!image.isCloneOf(priorFrame))&&frames(1).any((image)=>!image.isCloneOf(priorFrame)));
        await tester.pumpAndSettle();
        await verifyPixels(replacement,full:true);
      }finally{priorFrame.dispose();}
      expect(requestCount(replacement),2);
      expect(cache.files[replacement]!.reads-priorReads,1);
      expect(cache.files[replacement]!.bytes-priorBytes,encoded[replacement]!.length);
      expect(cache.requests.every((r)=>r.progress&&r.headers==null&&r.key==null),isTrue,reason:'same default-cache contract and progress demand');
      expect(tester.takeException(),isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds:11));
    },variant:TargetPlatformVariant.only(platform),timeout:const Timeout(Duration(seconds:60)));
  }


  Directory? episodeArtworkCache;
  tearDownAll(() => episodeArtworkCache?.deleteSync(recursive: true));

  for (final (surface, size, locale) in const [
    ('phone', Size(430, 860), Locale('ar')),
    ('compact Arabic phone', Size(360, 800), Locale('ar')),
    ('compact English phone', Size(360, 800), Locale('en')),
    ('desktop', Size(1120, 960), Locale('ar')),
  ]) {
    testWidgets('episode loading rows on $surface', (tester) async {
      final wide = surface == 'desktop';
      final phoneReference = surface == 'phone';
      final english = locale.languageCode == 'en';
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.0;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final cache = episodeArtworkCache ??= Directory.systemTemp.createTempSync(
        'episode-loading-artwork-',
      );
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      const secure = MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      );
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(paths, (_) async => cache.path);
      messenger.setMockMethodCallHandler(secure, (_) async => null);
      addTearDown(() {
        messenger.setMockMethodCallHandler(paths, null);
        messenger.setMockMethodCallHandler(secure, null);
      });
      await tester.runAsync(loadArabicSurfaceFonts);
      const banner = 'https://example.test/loading-episode-banner.jpg';
      final image = (await tester.runAsync(() async {
        final bytes = await rootBundle.load('assets/images/anime4k_sample.jpg');
        final codec = await ui.instantiateImageCodec(
          bytes.buffer.asUint8List(),
        );
        try {
          return (await codec.getNextFrame()).image;
        } finally {
          codec.dispose();
        }
      }))!;
      for (final width in <int?>[null, 192, 576, 1408]) {
        final key = await ResizeImage.resizeIfNeeded(
          width,
          null,
          const CachedNetworkImageProvider(banner),
        ).obtainKey(ImageConfiguration.empty);
        imageCache.putIfAbsent(
          key,
          () => OneFrameImageStreamCompleter(
            SynchronousFuture(ImageInfo(image: image.clone())),
          ),
        );
        addTearDown(() => imageCache.evict(key));
      }
      image.dispose();
      const boundary = ValueKey('episode-loading-capture');
      final item = MultimediaItem(
        title: 'رحلة إلى البحر',
        url: 'https://example.test/loading-episodes',
        posterUrl: '',
        bannerUrl: banner,
        description: 'تبدأ رحلة جديدة إلى البحر.',
        contentType: MultimediaContentType.anime,
      );
      final controller = _PendingEpisodeDetails(item);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(_Storage()),
            detailsControllerProvider(item.url).overrideWith(() => controller),
            libraryProvider.overrideWith(_EmptyLibrary.new),
            episodeWatchRepositoryProvider.overrideWithValue(
              _ProjectionWatch(),
            ),
            episodeSortAscendingProvider.overrideWith(_ProjectionSort.new),
            logicalDownloadStoreV2Provider.overrideWithValue(
              InMemoryLogicalDownloadStoreV2(),
            ),
            downloadsProvider.overrideWith(_EmptyDownloads.new),
            downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
          ],
          child: MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette)
                .copyWith(platform: TargetPlatform.iOS),
            builder: (_, child) =>
                RepaintBoundary(key: boundary, child: child!),
            home: DetailsScreen(item: item),
          ),
        ),
      );

      await tester.pumpAndSettle();
      expect(controller.requests, 0);
      final toggle = _projectionKey('details-episodes-toggle');
      await Scrollable.ensureVisible(tester.element(toggle), alignment: 0.18);
      await tester.pumpAndSettle();
      await _positionProjection(tester, toggle);
      await tester.tap(toggle.hitTestable());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(controller.requests, 1);
      final filters = find.byType(EpisodeBrowseBar);
      final all = _projectionKey('episode-filter-all');
      final unwatched = _projectionKey('episode-filter-unwatched');
      final downloaded = _projectionKey('episode-filter-downloaded');
      List<double> filterRows() => [
        for (final finder in [all, unwatched, downloaded])
          tester.getCenter(finder).dy,
      ];
      final sort = _projectionKey('episode-sort-toggle');
      final search = find.byTooltip(
        english ? 'Find an episode' : 'ابحث عن حلقة',
      );
      expect(filters, findsOneWidget);
      expect(search.hitTestable(), findsOneWidget);
      expect(unwatched.hitTestable(), findsOneWidget);
      expect(downloaded.hitTestable(), findsOneWidget);
      expect(sort.hitTestable(), findsOneWidget);
      final closedRows = filterRows();
      expect(_projectionKey('episode-range-menu'), findsNothing);
      await captureArabicSurface(tester, boundary, 'episode-loading-$surface');
      final rows = _projectionKey('details-episode-loading-rows');
      expect(find.text('يتم تحميل الحلقات…'), findsNothing);
      expect(rows, findsOneWidget);
      if (wide) {
        expect(tester.widget<Column>(rows).children, hasLength(10));
      } else {
        expect(tester.widget<SliverEpisodeCardGrid>(rows).itemCount, 10);
      }
      final placeholders = find.descendant(
        of: rows,
        matching: find.byType(EpisodeLoadingRow),
      );
      expect(
        find.descendant(
          of: placeholders.first,
          matching: find.byType(ShimmerPlaceholder),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: rows,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Text ||
                widget is CachedNetworkImage ||
                widget is OctoImage ||
                widget is Image ||
                widget is InkWell,
          ),
        ),
        findsNothing,
      );

      await _tapProjection(tester, unwatched, pending: true);
      expect(tester.widget<FilterChip>(unwatched).selected, isTrue);
      await _tapProjection(tester, sort, pending: true);
      // The focused caret may tick alongside the pending skeleton. Advance
      // the finite search reveal explicitly rather than settling either loop.
      await _positionProjection(tester, search, pending: true);
      await tester.tap(search.hitTestable());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final field = find.byType(TextField);
      final searchState = tester.state(find.byType(EpisodeSearchButton));
      final focus = tester.widget<TextField>(field).focusNode;
      await tester.enterText(field, '١');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(focus!.hasFocus, isTrue);
      expect(rows, findsOneWidget);
      for (final control in [all, unwatched, downloaded, sort]) {
        expect(control.hitTestable(), findsOneWidget);
      }
      final editing = tester.widget<TextField>(field).controller!;
      final pendingValue = editing.value;
      final pendingRows = filterRows();
      final pendingToolbar = tester.getRect(filters);
      final pendingListTop = tester.getTopLeft(placeholders.first).dy;
      if (phoneReference) {
        await captureArabicSurface(
          tester,
          boundary,
          'episode-loading-search-phone',
        );
      }

      final episode = Episode(
        name: 'البداية',
        serverName: 'الحلقة 1',
        url: 'episode://loading-episodes/1',
        season: 1,
        episode: 1,
      );
      final newer = episode.copyWith(
        episode: 11,
        serverName: 'الحلقة 11',
        url: 'episode://loading-episodes/11',
      );
      controller.response.complete([
        episode,
        episode.copyWith(
          episode: 2,
          serverName: 'الحلقة 2',
          url: 'episode://loading-episodes/2',
        ),
        newer,
      ]);
      await tester.pumpAndSettle();
      expect(rows, findsNothing);
      expect(tester.state(find.byType(EpisodeSearchButton)), same(searchState));
      expect(tester.widget<TextField>(field).controller, same(editing));
      expect(editing.value, pendingValue);
      expect(editing.text, '١');
      expect(tester.widget<TextField>(field).focusNode, same(focus));
      expect(focus.hasFocus, isTrue);
      expect(tester.widget<FilterChip>(unwatched).selected, isTrue);
      expect(_shownProjection(tester), [11, 1]);
      final readyRows = filterRows();
      final readyToolbar = tester.getRect(filters);
      final readyListTop = tester
          .getTopLeft(find.byKey(ValueKey(newer.url)))
          .dy;
      if (phoneReference) {
        await captureArabicSurface(
          tester,
          boundary,
          'episodes-ready-search-phone',
        );
      }
      await _tapProjection(tester, find.byTooltip(english ? 'Clear' : 'مسح'));
      expect(search, findsOneWidget);
      expect(_shownProjection(tester), [11, 2, 1]);
      final first = find.byKey(ValueKey(newer.url));
      await _positionProjection(tester, first);
      expect(first.hitTestable(), findsOneWidget);
      expect(find.byType(DetailsHeroPlayPill), findsNothing);
      expect(
        tester.getTopLeft(first).dy - tester.getBottomLeft(filters).dy,
        lessThan(45),
      );
      await captureArabicSurface(tester, boundary, 'episodes-ready-$surface');
      expect(downloaded.hitTestable(), findsOneWidget);
      expect(controller.requests, 1);
      if (phoneReference) {
        debugPrint(
          'C25 phone filters: closed=$closedRows pending=$pendingRows '
          'ready=$readyRows; first card y=$pendingListTop->$readyListTop',
        );
        expect(closedRows.last, closeTo(closedRows.first, 1));
        for (final y in pendingRows.skip(1)) {
          expect(
            y,
            closeTo(pendingRows.first, 1),
            reason: 'Opening Search must not split the three filter chips.',
          );
        }
        expect(readyRows, pendingRows);
        expect(readyToolbar, pendingToolbar);
        expect(readyListTop, closeTo(pendingListTop, 1));
      }
    });
  }

  Future<
    ({MultimediaItem first, MultimediaItem second, NavigatorState navigation})
  >
  prepareNestedDetails(WidgetTester t, {required bool wide}) async {
    t.view.physicalSize = wide ? const Size(1360, 1050) : const Size(430, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    addTearDown(resetEpisodeBrowse);
    addTearDown(() => episodeSearchQuery.value = '');
    final first = _projectionItem();
    final second = first.copyWith(
      title: 'المسلسل الثاني',
      url: 'https://example.test/series-two',
      episodes: [
        for (final episode in first.episodes!)
          episode.copyWith(url: '${episode.url}-other'),
      ],
    );
    final navKey = GlobalKey<NavigatorState>();
    final watch = _ProjectionWatch();
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(_Storage()),
        for (final item in [first, second])
          detailsControllerProvider(item.url)
              .overrideWith(() => _ProjectionDetails(item)),
        libraryProvider.overrideWith(_EmptyLibrary.new),
        watchHistoryProvider.overrideWith(_ProjectionHistory.new),
        episodeWatchRepositoryProvider.overrideWithValue(watch),
        logicalDownloadStoreV2Provider.overrideWithValue(
          InMemoryLogicalDownloadStoreV2(),
        ),
        downloadsProvider.overrideWith(_EmptyDownloads.new),
        downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
        episodeSortAscendingProvider.overrideWith(_ProjectionSort.new),
      ],
    );
    addTearDown(container.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          navigatorKey: navKey,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData.dark().copyWith(platform: TargetPlatform.iOS),
          home: DetailsScreen(item: first),
        ),
      ),
    );
    await t.pumpAndSettle();
    await _tapProjection(t, _projectionKey('details-episodes-toggle').first);
    return (first: first, second: second, navigation: navKey.currentState!);
  }

  for (final wide in [false, true]) {
    testWidgets(
      '${wide ? 'desktop' : 'phone'} episode cards receive newer Details artwork',
      (tester) async {
        final mount = await prepareNestedDetails(tester, wide: wide);
        final item = mount.first;
        final before = tester.widget<EpisodeCard>(
          find.byType(EpisodeCard).first,
        );
        final card = find.byWidgetPredicate(
          (widget) => widget is EpisodeCard && widget.episode == before.episode,
        );
        expect(before.parentItem.bannerUrl ?? '', isEmpty);
        const bannerUrl = 'https://example.test/episodes-new-banner.jpg';
        final updated = item.copyWith(bannerUrl: bannerUrl);
        expect(updated, item, reason: 'Artwork is not part of item equality');

        final container = ProviderScope.containerOf(
          tester.element(find.byType(DetailsScreen)),
          listen: false,
        );
        final controller = container.read(
          detailsControllerProvider(item.url).notifier,
        ) as _ProjectionDetails;
        controller.publishArtwork(updated);
        await tester.pumpAndSettle();

        expect(tester.widget<EpisodeCard>(card).episode, same(before.episode));
        expect(
          tester.widget<EpisodeCard>(card).parentItem.bannerUrl,
          bannerUrl,
        );
        final thumbnail = find.descendant(
          of: card,
          matching: find.byType(OctoImage),
        );
        expect(
          _episodeArtworkSource(tester.widget<OctoImage>(thumbnail)).url,
          bannerUrl,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  Future<void> coverDetails(
    WidgetTester t, {
    required NavigatorState nav,
    required MultimediaItem withTitle,
  }) async {
    unawaited(
      nav.push<void>(
        MaterialPageRoute(builder: (_) => DetailsScreen(item: withTitle)),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('C411 stacked anime keeps the first route episode search', (
    t,
  ) async {
    final mount = await prepareNestedDetails(t, wide: false);
    expect(_projectionKey('episode-range-menu'), findsNothing);
    await _tapProjection(t, find.byTooltip('ابحث عن حلقة').first);
    await t.enterText(find.byType(TextField).first, '١٠');
    await t.pumpAndSettle();
    expect(_shownProjection(t), [10, 100, 101, 102, 103, 104]);
    await coverDetails(t, nav: mount.navigation, withTitle: mount.second);
    expect(find.text('المسلسل الثاني'), findsWidgets);
    mount.navigation.pop();
    await t.pumpAndSettle();
    expect(_shownProjection(t), [10, 100, 101, 102, 103, 104]);
  });

  testWidgets(
    'C412 opening another anime does not clear unwatched selection underneath',
    (t) async {
      final mount = await prepareNestedDetails(t, wide: false);
      await _tapProjection(t, _projectionKey('episode-filter-unwatched').first);
      expect(
        t
            .widget<FilterChip>(
              _projectionKey('episode-filter-unwatched').first,
            )
            .selected,
        isTrue,
      );
      await coverDetails(t, nav: mount.navigation, withTitle: mount.second);
      mount.navigation.pop();
      await t.pumpAndSettle();
      expect(
        t
            .widget<FilterChip>(
              _projectionKey('episode-filter-unwatched').first,
            )
            .selected,
        isTrue,
      );
    },
  );

  testWidgets(
    'C413 desktop search text and matching rows survive a nested title',
    (t) async {
      final mount = await prepareNestedDetails(t, wide: true);
      await _tapProjection(t, find.byTooltip('ابحث عن حلقة').first);
      final field = find.byType(TextField).last;
      await t.enterText(field, 'Café');
      await t.pumpAndSettle();
      expect(_shownProjection(t), [104]);
      await coverDetails(t, nav: mount.navigation, withTitle: mount.second);
      mount.navigation.pop();
      await t.pumpAndSettle();
      expect(_shownProjection(t), [104]);
      expect(t.widget<TextField>(field).controller!.text, 'Café');
    },
  );

  Future<Finder> openEpisodeSearch(WidgetTester t, {bool wide = false}) async {
    await prepareNestedDetails(t, wide: wide);
    await _tapProjection(t, find.byTooltip('ابحث عن حلقة').first);
    return find.byType(TextField).first;
  }

  testWidgets(
    'Episode drawer: a copied Arabic episode label finds the numbered row',
    (t) async {
      final field = await openEpisodeSearch(t);
      await t.enterText(field, 'الحلقة');
      await t.pumpAndSettle();
      expect(_shownProjection(t), [0]);
      await t.enterText(field, 'الحلقة ١٢');
      await t.pumpAndSettle();
      expect(_shownProjection(t), [12]);
      expect(t.widget<TextField>(field).controller!.text, 'الحلقة ١٢');
    },
  );

  testWidgets(
    'Episode drawer: abbreviated episode notation is distinguished from a title',
    (t) async {
      final field = await openEpisodeSearch(t, wide: true);
      await t.enterText(field, 'EP. ۸۷');
      await t.pumpAndSettle();
      expect(_shownProjection(t), [87]);
      await t.enterText(field, 'EP. ۸۷ في اليابان');
      await t.pumpAndSettle();
      expect(_shownProjection(t), isEmpty);
    },
  );

  testWidgets(
    'Episode drawer: a fullwidth copied number reaches the real episode',
    (t) async {
      final field = await openEpisodeSearch(t);
      await t.enterText(field, '４２');
      await t.pumpAndSettle();
      expect(_shownProjection(t), [42]);
    },
  );

  testWidgets(
    'Episode drawer: invisible direction marks cannot turn a number into a title search',
    (t) async {
      final field = await openEpisodeSearch(t);
      await t.enterText(field, '\u2067\u200F١٧\u2069');
      await t.pumpAndSettle();
      expect(_shownProjection(t), [17]);
    },
  );

  testWidgets(
    'Episode drawer: diacritics and stretched letters do not hide an Arabic special',
    (t) async {
      final field = await openEpisodeSearch(t);
      await t.enterText(field, 'الحَلقـة الخَاصّة');
      await t.pumpAndSettle();
      expect(_shownProjection(t), [0]);
    },
  );

  testWidgets(
    'Episode drawer: informal Arabic endings match an official episode subtitle',
    (t) async {
      final field = await openEpisodeSearch(t);
      await t.enterText(field, 'البدايه ٨٢');
      await t.pumpAndSettle();
      expect(_shownProjection(t), [82]);
    },
  );

  testWidgets(
    'Episode drawer: pasted spacing in a subtitle finds the matching episode',
    (t) async {
      await prepareNestedDetails(t, wide: false);
      await _tapProjection(t, find.byTooltip('ابحث عن حلقة').first);
      await t.enterText(find.byType(TextField).first, 'Magic\u00A0  Café');
      await t.pumpAndSettle();
      expect(_shownProjection(t), [104]);
    },
  );

  testWidgets(
    'Episode drawer: a thumb can open the circular search control near its edge',
    (t) async {
      await prepareNestedDetails(t, wide: false);
      final open = find.byTooltip('ابحث عن حلقة').first;
      await _positionProjection(t, open);
      final rect = t.getRect(open);
      debugPrint('episode search button: ${rect.size}');
      expect(rect.shortestSide, greaterThanOrEqualTo(44));
      await t.tapAt(Offset(rect.center.dx, rect.bottom - 2));
      await t.pumpAndSettle();
      expect(find.byType(TextField).first.hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'Episode drawer: the clear control is reachable on the actual focused field',
    (t) async {
      final field = await openEpisodeSearch(t);
      await t.enterText(field, '٨٧');
      await t.pumpAndSettle();
      expect(_shownProjection(t), [87]);
      final clear = find.byTooltip('مسح').first;
      await _positionProjection(t, clear);
      final rect = t.getRect(clear);
      debugPrint('episode clear icon: ${rect.size}');
      expect(rect.shortestSide, greaterThanOrEqualTo(44));
      await t.tapAt(Offset(rect.center.dx, rect.bottom - 2));
      await t.pumpAndSettle();
      expect(find.byTooltip('ابحث عن حلقة'), findsOneWidget);
      expect(_shownProjection(t).length, greaterThan(1));
    },
  );

  testWidgets(
    'Episode drawer: submitting an empty-looking paste returns the compact button',
    (t) async {
      final field = await openEpisodeSearch(t);
      await t.enterText(field, '  \u200f ');
      await t.pumpAndSettle();
      await t.testTextInput.receiveAction(TextInputAction.search);
      await t.pumpAndSettle();
      expect(find.byTooltip('ابحث عن حلقة'), findsOneWidget);
      expect(_shownProjection(t).length, greaterThan(1));
    },
  );

  testWidgets(
    'Episode drawer: Escape dismisses a desktop search without closing Details',
    (t) async {
      final field = await openEpisodeSearch(t, wide: true);
      await t.enterText(field, '٨١');
      await t.pumpAndSettle();
      expect(_shownProjection(t), [81]);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.byTooltip('ابحث عن حلقة'), findsOneWidget);
      expect(_shownProjection(t).length, greaterThan(1));
      expect(find.byType(DetailsScreen), findsOneWidget);
    },
  );

  testWidgets(
    'Episode drawer: an empty result is announced after typing a missing title',
    (t) async {
      final field = await openEpisodeSearch(t);
      await t.enterText(field, 'مدينة جديدة');
      await t.pumpAndSettle();
      final empty = find.text('لا توجد حلقة تطابق "مدينة جديدة"');
      expect(empty, findsOneWidget);
      expect(t.getSemantics(empty), isSemantics(isLiveRegion: true));
    },
  );

  testWidgets(
    'Episode drawer: the title input follows Latin punctuation and returns to RTL',
    (t) async {
      final field = await openEpisodeSearch(t, wide: true);
      final editable = find.descendant(
        of: field,
        matching: find.byType(EditableText),
      );
      await t.enterText(field, 'Magic Café!');
      await t.pumpAndSettle();
      expect(t.widget<EditableText>(editable).textDirection, TextDirection.ltr);
      await t.enterText(field, 'البداية!');
      await t.pumpAndSettle();
      expect(t.widget<EditableText>(editable).textDirection, TextDirection.rtl);
    },
  );

  testWidgets('C414 phone episode drawer can search by the Arabic title text', (
    t,
  ) async {
    await prepareNestedDetails(t, wide: false);
    await _tapProjection(t, find.byTooltip('ابحث عن حلقة').first);
    final field = find.byType(TextField).first;
    expect(t.widget<TextField>(field).keyboardType, TextInputType.text);
    await t.enterText(field, 'الحلقة الخاصة');
    await t.pumpAndSettle();
    expect(_shownProjection(t), [0]);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'C415 phone search empty reason and clear restore the full list',
    (t) async {
      await prepareNestedDetails(t, wide: false);
      final initial = _shownProjection(t);
      expect(initial, hasLength(105));
      await _tapProjection(t, find.byTooltip('ابحث عن حلقة').first);
      await t.enterText(find.byType(TextField).first, 'لا يوجد تطابق');
      await t.pumpAndSettle();
      expect(_shownProjection(t), isEmpty);
      expect(find.textContaining('لا توجد حلقة تطابق'), findsOneWidget);
      await _tapProjection(t, find.byTooltip('مسح').first);
      expect(_shownProjection(t), initial);
    },
  );

  const stock = bool.fromEnvironment('AW_DETAILS_TITLE_NEWS_STOCK');
  for (final race in _TitleNewsRace.values) {
    if (stock && race.startsWhileOldHeld) continue;
    testWidgets('Details title News cursor race: ${race.name}', (tester) async {
      tester.view
        ..physicalSize = const Size(390, 844)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final storage = _Storage();
      final unexpected = <String>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              unexpected.add(options.path);
              handler.reject(DioException(requestOptions: options));
            },
          ),
        );
      addTearDown(() => dio.close(force: true));
      final news = _TitleNewsProvider(dio, storage);
      final account = AnimeWitcherAccountService(
        storage: storage,
        secureStorage: SecureTokenStorage(storage),
        firestore: FirestoreRestClient(dio: dio),
      );
      final item = MultimediaItem(
        title: 'عنوان الاختبار',
        provider: animeWitcherNativeProviderId,
        posterUrl: '',
        contentType: MultimediaContentType.anime,
        url: 'https://animewitcher.com/watch/title-news-fixture',
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            detailsControllerProvider(item.url)
                .overrideWith(() => _ReadyTitleNewsDetails(item)),
            itemSourceProvider(animeWitcherNativeProviderId)
                .overrideWithValue(news),
            animeWitcherAccountServiceProvider.overrideWithValue(account),
            animeWitcherAccountControllerProvider.overrideWith(
              _OfflineTitleNewsAccount.new,
            ),
            libraryProvider.overrideWith(_EmptyLibrary.new),
            watchHistoryProvider.overrideWith(_ProjectionHistory.new),
            episodeWatchRepositoryProvider.overrideWithValue(
              _ProjectionWatch(),
            ),
            logicalDownloadStoreV2Provider.overrideWithValue(
              InMemoryLogicalDownloadStoreV2(),
            ),
            downloadsProvider.overrideWith(_EmptyDownloads.new),
            downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
            episodeSortAscendingProvider.overrideWith(_ProjectionSort.new),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData.dark(),
            home: DetailsScreen(item: item),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final all = find.text('عرض الكل');
      if (all.evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          all,
          330,
          scrollable: _projectionScrollView(),
          maxScrolls: 15,
        );
      }
      await _tapProjection(tester, all);
      expect(find.text('أخبار عنوان الاختبار'), findsOneWidget);
      expect(_titleNewsRoute, findsOneWidget);
      expect(news.offsets, [0, 10]);
      final seed = _allTitleNews(tester);
      expect(seed, [
        for (var i = 0; i < 10; i++) 'أخبار البداية $i',
        for (var i = 0; i < 10; i++) 'أخبار التوسعة $i',
      ]);

      var scroll = _titleNewsPosition(tester);
      scroll.jumpTo(scroll.maxScrollExtent);
      await _titleNewsPumps(tester, 2);
      expect(news.offsets, [0, 10, 20]);
      final older = news.calls.last;
      scroll.jumpTo(0);
      await _titleNewsPumps(tester, 2);
      await tester.dragFrom(const Offset(195, 170), const Offset(0, 360));
      await _titleNewsPumps(tester);
      expect(find.byType(RefreshProgressIndicator), findsOneWidget);
      expect(news.offsets, [0, 10, 20, 0]);
      final refreshed = news.calls.last;

      if (race.startsWhileOldHeld) {
        await _testTitleNewsOverlappingAppend(
          tester,
          race,
          news,
          older,
          refreshed,
        );
      } else if (race == _TitleNewsRace.dispose) {
        await tester.tap(
          find
              .descendant(
                of: _titleNewsRoute,
                matching: find.byType(AppBackButton),
              )
              .hitTestable(),
        );
        await _titleNewsPumps(tester);
        expect(_titleNewsRoute, findsNothing);
        refreshed.finish('مغلق تحديث', 10);
        older.finish('مغلق قديم', 30);
        await tester.pumpAndSettle();
        expect(find.byType(DetailsScreen), findsOneWidget);
        expect(news.offsets, [0, 10, 20, 0]);
        debugPrintSynchronously(
          'AW_TITLE_NEWS_DISPOSE stock=$stock offsets=${news.offsets.join(',')} '
          'visible_route=${_titleNewsRoute.evaluate().isNotEmpty}',
        );
      } else {
        const staleEdition = 'صفحة من المؤشر السابق';
        const newEdition = 'نتائج التحديث';
        List<String> stale = const [];
        List<String> fresh = const [];
        if (race == _TitleNewsRace.appendFirst) {
          stale = older.finish(staleEdition, 30, count: 3);
          await _titleNewsPumps(tester);
          expect(_allTitleNews(tester), [...seed, ...stale]);
          fresh = refreshed.finish(newEdition, 10);
        } else if (race == _TitleNewsRace.failedRefresh) {
          refreshed.fail();
          await _titleNewsPumps(tester);
          expect(_allTitleNews(tester), seed);
          stale = older.finish(staleEdition, 30, count: 3);
        } else {
          fresh = refreshed.finish(newEdition, 10);
          await _titleNewsPumps(tester);
          expect(_allTitleNews(tester), fresh);
          if (race == _TitleNewsRace.refreshedThenLateFailure) {
            older.fail();
          } else {
            stale = older.finish(staleEdition, 30, count: 3);
          }
        }
        await tester.pumpAndSettle();

        final expectedBeforeNext = switch (race) {
          _TitleNewsRace.failedRefresh => [...seed, ...stale],
          _TitleNewsRace.refreshedThenLateSuccess when stock => [
            ...fresh,
            ...stale,
          ],
          _ => fresh,
        };
        expect(_allTitleNews(tester), expectedBeforeNext);
        scroll = _titleNewsPosition(tester);
        if (scroll.pixels != 0) scroll.jumpTo(0);
        scroll.jumpTo(scroll.maxScrollExtent);
        await _titleNewsPumps(tester);

        final expectedNext = switch (race) {
          _TitleNewsRace.failedRefresh => 30,
          _TitleNewsRace.refreshedThenLateSuccess when stock => 30,
          _TitleNewsRace.refreshedThenLateFailure when stock => null,
          _ => 10,
        };
        expect(news.offsets, [
          0,
          10,
          20,
          0,
          if (expectedNext != null) expectedNext,
        ]);
        final shown = _allTitleNews(tester);
        final actualNext = news.offsets.length > 4 ? news.offsets.last : null;
        final staleCount = shown
            .where((title) => title.startsWith(staleEdition))
            .length;
        debugPrintSynchronously(
          'AW_TITLE_NEWS_CURSOR case=${race.name} stock=$stock '
          'next=${actualNext ?? 'none'} shown=${shown.length} stale=$staleCount',
        );
        debugPrintSynchronously(
          'AW_TITLE_NEWS_TITLES case=${race.name} ${shown.join('|')}',
        );
        if (expectedNext != null) {
          final terminal = news.calls.last.finish(
            'استمرار',
            expectedNext + 10,
            count: 1,
            more: false,
          );
          await tester.pumpAndSettle();
          expect(_allTitleNews(tester), [...expectedBeforeNext, ...terminal]);
        }
      }
      expect(news.calls.map((call) => call.id).toSet(), {'title-news-fixture'});
      expect(unexpected, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }
  for (final wide in [false, true]) {
    testWidgets(
      'Deferred Details tabs isolate hero rebuilds on ${wide ? 'desktop' : 'phone'}',
      (tester) async {
        await tester.binding.setSurfaceSize(Size(wide ? 1360 : 430, 1300));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final projection = _projectionItem();
        final item = projection.copyWith(
          provider: 'fixture.extension',
          episodes: projection.episodes!.take(2).toList(),
          tags: const ['Fantasy', 'Action'],
        );
        final details = _DeferredExtraTabsDetails(item);
        final container = ProviderContainer(
          overrides: [
            storageServiceProvider.overrideWithValue(_Storage()),
            detailsControllerProvider(item.url).overrideWith(() => details),
            libraryProvider.overrideWith(_EmptyLibrary.new),
            watchHistoryProvider.overrideWith(_ProjectionHistory.new),
            episodeWatchRepositoryProvider.overrideWithValue(
              _ProjectionWatch(),
            ),
            logicalDownloadStoreV2Provider.overrideWithValue(
              InMemoryLogicalDownloadStoreV2(),
            ),
            downloadsProvider.overrideWith(_EmptyDownloads.new),
            downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
            episodeSortAscendingProvider.overrideWith(_ProjectionSort.new),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('ar'),
              theme: ThemeData.dark(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: DetailsScreen(item: item),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final tabsFinder = find.byType(DetailsExtraTabs, skipOffstage: false);
        final heroFinder = find.byType(DetailsDesktopHero, skipOffstage: false);
        DetailsExtraTabs tabs() => tester.widget<DetailsExtraTabs>(tabsFinder);
        DetailsDesktopHero hero() =>
            tester.widget<DetailsDesktopHero>(heroFinder);
        await _positionProjection(
          tester,
          find.descendant(
            of: tabsFinder,
            matching: find.text(animeWitcherSimilarTabLabel),
          ),
        );
        await tester.pumpAndSettle();
        expect(details.requests, ['similar']);
        final originalTabState = tester.state(tabsFinder);
        final num headerWidth = tester.getSize(heroFinder).width;

        final common = MultimediaItem(
          url: 'https://extras.test/common',
          title: 'عنوان مشترك',
          posterUrl: '',
        );
        final similar = MultimediaItem(
          url: 'https://extras.test/similar',
          title: 'عنوان مشابه',
          posterUrl: '',
        );
        final actor = Actor(name: 'شخصية الاختبار', role: 'MAIN');
        var heroReplacements = 0;
        var footerReplacements = 0;
        Future<void> publish(DetailsState Function(DetailsState) update) async {
          final previousHero = hero();
          final previousTabs = tabs();
          details.publish(update);
          await tester.pump(const Duration(milliseconds: 16));
          if (!identical(hero(), previousHero)) heroReplacements++;
          if (!identical(tabs(), previousTabs)) footerReplacements++;
          expect(tester.state(tabsFinder), same(originalTabState));
          expect(tester.getSize(heroFinder).width, headerWidth);
          expect(tester.takeException(), isNull);
        }

        await publish(
          (state) => state.copyWith(recommendations: const AsyncLoading()),
        );
        expect(tabs().similar.isLoading, isTrue);
        await publish(
          (state) => state.copyWith(
            recommendations: AsyncError(
              StateError('fixture offline'),
              StackTrace.empty,
            ),
          ),
        );
        expect(tabs().similar.hasError, isTrue);
        await _tapProjection(tester, find.text('إعادة المحاولة'));
        expect(details.requests, ['similar', 'similar']);
        await publish(
          (state) =>
              state.copyWith(recommendations: AsyncData([common, similar])),
        );
        expect(tabs().similar.value, [common, similar]);
        await publish((state) => state.copyWith(similarHasMore: true));
        expect(tabs().similarHasMore, isTrue);

        await _tapProjection(tester, find.text(animeWitcherRelatedTabLabel));
        expect(details.requests, ['similar', 'similar', 'related']);
        await publish((state) => state.copyWith(related: const AsyncLoading()));
        expect(tabs().related.isLoading, isTrue);
        await publish((state) => state.copyWith(related: AsyncData([common])));
        expect(
          tabs().related.value!.map((work) => work.url),
          unorderedEquals([common.url, item.url]),
        );
        expect(tabs().similar.value, [similar]);
        DetailsPosterGrid visibleGrid(String prefix) =>
            tester.widget<DetailsPosterGrid>(
              find.byWidgetPredicate(
                (widget) =>
                    widget is DetailsPosterGrid && widget.keyPrefix == prefix,
              ),
            );
        expect(
          visibleGrid('related').items.map((work) => work.url),
          unorderedEquals([common.url, item.url]),
        );
        await publish((state) => state.copyWith(relatedHasMore: true));
        expect(tabs().relatedHasMore, isTrue);

        await _tapProjection(tester, find.text(animeWitcherCharactersTabLabel));
        expect(details.requests, ['similar', 'similar', 'related', 'cast']);
        await publish((state) => state.copyWith(cast: const AsyncLoading()));
        expect(tabs().cast.isLoading, isTrue);
        await publish((state) => state.copyWith(cast: AsyncData([actor])));
        expect(tabs().cast.value, [actor]);
        expect(find.text(actor.name), findsWidgets);
        await _tapProjection(tester, find.text(animeWitcherSimilarTabLabel));
        expect(visibleGrid('similar').items, [similar]);
        expect(details.requests, ['similar', 'similar', 'related', 'cast']);

        var previousHero = hero();
        expect(find.byTooltip('العرض الدعائي'), findsNothing);
        details.publish(
          (state) => state.copyWith(
            trailers: AsyncData([Trailer(url: 'https://extras.test/trailer')]),
          ),
        );
        await tester.pumpAndSettle();
        expect(hero(), isNot(same(previousHero)));
        expect(find.byTooltip('العرض الدعائي'), findsOneWidget);

        previousHero = hero();
        final updated = item.copyWith(title: 'عنوان محدث');
        details.publish(
          (state) => state.copyWith(item: updated, details: AsyncData(updated)),
        );
        await tester.pumpAndSettle();
        expect(hero(), isNot(same(previousHero)));
        expect(hero().displayItem.title, updated.title);
        expect(tester.state(tabsFinder), same(originalTabState));
        expect(tester.takeException(), isNull);

        const stock = bool.fromEnvironment('AW_DETAILS09_STOCK');
        print(
          'DETAILS09_HERO ${wide ? 'desktop' : 'phone'} '
          'hero=$heroReplacements footer=$footerReplacements',
        );
        print(
          'DETAILS09_PARITY ${wide ? 'desktop' : 'phone'} '
          'requests=${details.requests.join(',')} width=$headerWidth '
          'title=${hero().displayItem.title} cast=${tabs().cast.value!.single.name} '
          'similar=${tabs().similar.value!.single.title} '
          'related=${tabs().related.value!.map((work) => work.title).join('|')}',
        );
        expect(heroReplacements, stock ? 9 : 0);
        expect(footerReplacements, 9);
      },
    );
  }

  testWidgets(
    'adjacent Anime range switches reuse proven distinct catalog URLs',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 950));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(resetEpisodeBrowse);
      addTearDown(() => episodeSearchQuery.value = '');
      const count = 1600;
      final catalog = [
        for (var i = 1; i <= count; i++)
          Episode(
            name: 'Episode $i',
            url: '/episode/$i',
            season: 1,
            episode: i,
            dubStatus: DubStatus.subbed,
          ),
      ];
      final item = MultimediaItem(
        title: 'Anime',
        url: '/range-proof',
        posterUrl: '',
        provider: 'fixture.extension',
        contentType: MultimediaContentType.anime,
        episodes: catalog,
      );
      final details = _ProjectionDetails(item);
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          detailsControllerProvider(item.url).overrideWith(() => details),
          libraryProvider.overrideWith(_EmptyLibrary.new),
          watchHistoryProvider.overrideWith(_ProjectionHistory.new),
          episodeWatchRepositoryProvider.overrideWithValue(_ProjectionWatch()),
          logicalDownloadStoreV2Provider.overrideWithValue(
            InMemoryLogicalDownloadStoreV2(),
          ),
          downloadsProvider.overrideWith(_EmptyDownloads.new),
          downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
          episodeSortAscendingProvider.overrideWith(_ProjectionSort.new),
        ],
      );
      addTearDown(container.dispose);
      episodeRangeIndex.value = 0;
      episodeSearchQuery.value = '99';
      final print = debugPrint;
      var urls = 0;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message == 'DETAILS0218_RANGE_URL') urls++;
      };
      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('ar'),
              theme: ThemeData.dark(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: SingleChildScrollView(
                  child: DetailsDesktopEpisodeColumn(
                    parentItem: item,
                    itemUrl: item.url,
                    isMovie: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(_shownProjection(tester), [99]);
        final cold = urls;
        urls = 0;
        for (var group = 1; group <= 8; group++) {
          final chosen = group * 100 + 61;
          episodeRangeIndex.value = group;
          episodeSearchQuery.value = '$chosen';
          await tester.pumpAndSettle();
          expect(_shownProjection(tester), [chosen]);
        }
        if (const bool.fromEnvironment('AW_CYCLE0218_INSTRUMENTED')) {
          const stock = bool.fromEnvironment('AW_CYCLE0218_STOCK');
          expect(cold, stock ? 1700 : 1600);
          expect(urls, stock ? 13600 : 0);
          print(
            'DETAILS0218 range URL checks cold=$cold, eight warm switches=$urls',
          );
        }
      } finally {
        debugPrint = print;
      }
      final withAlias = [
        ...catalog.take(count - 1),
        catalog.last.copyWith(url: catalog.first.url),
      ];
      details.publish(withAlias);
      episodeRangeIndex.value = 0;
      episodeSearchQuery.value = '1600';
      await tester.pumpAndSettle();
      expect(_shownProjection(tester), [1600]);
    },
  );

  testWidgets(
    'Details hero only normalizes genres when their snapshot changes',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final tags = [
        'أكشن / خيال',
        'أكشن، دراما',
        'Action',
        'action',
        for (var i = 1; i <= 8; i++) 'Genre $i | Other $i',
      ];
      final item = _projectionItem().copyWith(
        provider: 'fixture.extension',
        tags: tags,
      );
      final details = _ExtraProjectionDetails(item, const [], const []);
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          detailsControllerProvider(item.url).overrideWith(() => details),
          libraryProvider.overrideWith(_EmptyLibrary.new),
          watchHistoryProvider.overrideWith(_ProjectionHistory.new),
          episodeWatchRepositoryProvider.overrideWithValue(_ProjectionWatch()),
          logicalDownloadStoreV2Provider.overrideWithValue(
            InMemoryLogicalDownloadStoreV2(),
          ),
          downloadsProvider.overrideWith(_EmptyDownloads.new),
          downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
          episodeSortAscendingProvider.overrideWith(_ProjectionSort.new),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('ar'),
            theme: ThemeData.dark(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: DetailsScreen(item: item),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('أكشن'), findsOneWidget);
      expect(find.text('Action'), findsOneWidget);
      expect(find.text('action'), findsNothing);
      final print = debugPrint;
      var tagReads = 0;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message == 'DETAILS0217_RAW_TAG') tagReads++;
      };
      try {
        for (var i = 0; i < 8; i++) {
          details.publishTitle('New heading $i');
          await tester.pumpAndSettle();
        }
      } finally {
        debugPrint = print;
      }
      if (const bool.fromEnvironment('AW_CYCLE0217_INSTRUMENTED')) {
        const stock = bool.fromEnvironment('AW_CYCLE0217_STOCK');
        expect(tagReads, stock ? tags.length * 8 : 0);
        debugPrint('DETAILS0217 unchanged genre tokenizations=$tagReads');
      }
      details.publishTitle('Revised genres', tags: const ['Short / Adventure']);
      await tester.pumpAndSettle();
      expect(find.text('أكشن'), findsNothing);
      expect(find.text('Adventure'), findsOneWidget);
    },
  );

  testWidgets('Anime episode prefix edits reuse the previous exact matches', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 950));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(resetEpisodeBrowse);
    addTearDown(() => episodeSearchQuery.value = '');
    episodeSearchQuery.value = '١٢';
    const count = 1600;
    final item = MultimediaItem(
      title: 'Search fixture',
      url: '/long-catalog-search',
      posterUrl: '',
      provider: 'fixture.extension',
      contentType: MultimediaContentType.anime,
      episodes: [
        for (var n = 1; n <= count; n++)
          Episode(
            name: n == 1500 ? 'Special Finale' : 'Episode $n',
            url: '/episode/$n',
            season: 1,
            episode: n,
            dubStatus: DubStatus.subbed,
          ),
      ],
    );
    final details = _ProjectionDetails(item);
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(_Storage()),
        detailsControllerProvider(item.url).overrideWith(() => details),
        libraryProvider.overrideWith(_EmptyLibrary.new),
        watchHistoryProvider.overrideWith(_ProjectionHistory.new),
        episodeWatchRepositoryProvider.overrideWithValue(_ProjectionWatch()),
        logicalDownloadStoreV2Provider.overrideWithValue(
          InMemoryLogicalDownloadStoreV2(),
        ),
        downloadsProvider.overrideWith(_EmptyDownloads.new),
        downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
        episodeSortAscendingProvider.overrideWith(_ProjectionSort.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('ar'),
          theme: ThemeData.dark(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: DetailsDesktopEpisodeColumn(
                parentItem: item,
                itemUrl: item.url,
                isMovie: false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(_shownProjection(tester).first, 12);
    final original = debugPrint;
    var matches = 0;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message == 'DETAILS0238_SEARCH_CHECK') matches++;
    };
    addTearDown(() => debugPrint = original);

    Future<void> query(String text, List<int> visible) async {
      episodeSearchQuery.value = text;
      await tester.pumpAndSettle();
      expect(_shownProjection(tester), visible);
    }

    final hits123 = [123, for (var n = 1230; n <= 1239; n++) n];
    await query('١٢٣', hits123);
    await query('١٢٣٤', [1234]);
    await query('1234', [1234]);
    final before = matches;
    debugPrint = original;
    if (const bool.fromEnvironment('AW_CYCLE0238_INSTRUMENTED')) {
      const stock = bool.fromEnvironment('AW_CYCLE0238_STOCK');
      debugPrint('DETAILS0238 three actual search edits checks=$before');
      expect(before, stock ? count * 3 : 122);
    }
    await query('١٢٣', hits123);
    await query('finale', [1500]);
  });

  for (final width in [1280.0, 730.0]) {
    testWidgets('RTL episode typing preserves the browse controls at $width', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(Size(width, 950));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(resetEpisodeBrowse);
      addTearDown(() => episodeSearchQuery.value = '');
      resetEpisodeBrowse();
      episodeSearchQuery.value = '';

      final item = _projectionItem();
      final target = item.episodes!.first;
      final storage = _TargetPositionStorage(target.url);
      final history = _ProjectionHistory();
      final watch = _ProjectionWatch()
        ..watched.add('https://example.test/sub/102');
      final details = _StableProgressDetails(item);
      final provider = detailsControllerProvider(item.url);
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          provider.overrideWith(() => details),
          libraryProvider.overrideWith(_EmptyLibrary.new),
          watchHistoryProvider.overrideWith(() => history),
          episodeWatchRepositoryProvider.overrideWithValue(watch),
          logicalDownloadStoreV2Provider.overrideWithValue(
            InMemoryLogicalDownloadStoreV2(),
          ),
          downloadsProvider.overrideWith(_EmptyDownloads.new),
          downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
          episodeSortAscendingProvider.overrideWith(_ProjectionSort.new),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('ar'),
            theme: ThemeData.dark(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(
                child: DetailsDesktopEpisodeColumn(
                  parentItem: item,
                  itemUrl: item.url,
                  isMovie: false,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final pill = find.byType(DetailsHeroPlayPill);
      final browse = find.byType(EpisodeBrowseBar);
      expect(pill, findsNothing);
      expect(Directionality.of(tester.element(browse)), TextDirection.rtl);
      await tester.tap(find.byTooltip('ابحث عن حلقة'));
      await tester.pumpAndSettle();
      final text = find.byType(TextField);
      expect(text, findsOneWidget);
      await tester.enterText(text, '١٢');
      await tester.pumpAndSettle();
      expect(_shownProjection(tester), [12]);
      final focus = tester.widget<TextField>(text).focusNode;
      expect(focus?.hasFocus, isTrue);
      final browseRect = tester.getRect(browse);

      final oldHook = debugOnRebuildDirtyWidget;
      var browseBuilds = 0;
      storage.targetReads = 0;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        oldHook?.call(element, builtOnce);
        if (element.widget is EpisodeBrowseBar) browseBuilds++;
      };
      final edits = <(String, List<int>)>[
        ('٢١', [21]),
        ('١٠٤', [104]),
        ('٩٨', [98]),
        ('٧٧٧', []),
        ('١٠٢', [102]),
      ];
      try {
        for (final (query, rows) in edits) {
          await tester.enterText(text, query);
          await tester.pumpAndSettle();
          expect(episodeSearchQuery.value, query);
          expect(_shownProjection(tester), rows);
          expect(tester.widget<TextField>(text).focusNode, same(focus));
          expect(focus?.hasFocus, isTrue);
          expect(tester.getRect(browse), browseRect);
        }
      } finally {
        debugOnRebuildDirtyWidget = oldHook;
      }

      debugPrint(
        'DETAILS_EPISODE_TOOLBAR width=${width.toInt()} '
        'edits=${edits.length} resume_reads=${storage.targetReads} '
        'browse_builds=$browseBuilds browse=$browseRect',
      );
      const stock = bool.fromEnvironment('AW_DETAILS_EPISODE_TOOLBAR_STOCK');
      final expected = stock ? edits.length : 0;
      expect(storage.targetReads, expected);
      expect(browseBuilds, expected);

      // A history update must not bring the series play button back.
      storage.playPosition = 45000;
      history.publish(
        HistoryItem(item: item, position: 45000, duration: 90000, timestamp: 1),
      );
      await tester.pumpAndSettle();
      expect(container.read(provider).targetEpisode, same(target));
      expect(pill, findsNothing);
      expect(_shownProjection(tester), [102]);

      await tester.tap(_projectionKey('episode-range-menu'));
      await tester.pumpAndSettle();
      await tester.tap(_projectionKey('episode-range-1'));
      await tester.pumpAndSettle();
      expect(episodeRangeIndex.value, 1);
      expect(_shownProjection(tester), [102]);
      await tester.tap(_projectionKey('episode-filter-unwatched'));
      await tester.pumpAndSettle();
      expect(_shownProjection(tester), isEmpty);
      await tester.tap(_projectionKey('episode-filter-all'));
      await tester.pumpAndSettle();
      expect(_shownProjection(tester), [102]);

      await tester.tap(find.byTooltip('مسح'));
      await tester.pumpAndSettle();
      expect(text, findsNothing);
      expect(episodeSearchQuery.value, isEmpty);
      final beforeSort = _shownProjection(tester);
      expect(beforeSort.length, greaterThan(1));
      await tester.tap(_projectionKey('episode-sort-toggle'));
      await tester.pumpAndSettle();
      expect(_shownProjection(tester), beforeSort.reversed.toList());
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'a large episode list classifies and filters language in one pass',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 950));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(resetEpisodeBrowse);
      addTearDown(() => episodeSearchQuery.value = '');
      episodeRangeIndex.value = 0;
      episodeSearchQuery.value = '1';
      const count = 1600;
      final item = MultimediaItem(
        title: 'Anime',
        url: '/long-language',
        posterUrl: '',
        provider: 'fixture.extension',
        contentType: MultimediaContentType.anime,
        episodes: [
          for (var i = 1; i <= count; i++)
            Episode(
              name: 'Episode $i',
              url: '/episode/$i',
              season: 1,
              episode: i,
              dubStatus: i == count ? DubStatus.dubbed : DubStatus.subbed,
            ),
        ],
      );
      final details = _ProjectionDetails(item);
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          detailsControllerProvider(item.url).overrideWith(() => details),
          libraryProvider.overrideWith(_EmptyLibrary.new),
          watchHistoryProvider.overrideWith(_ProjectionHistory.new),
          episodeWatchRepositoryProvider.overrideWithValue(_ProjectionWatch()),
          logicalDownloadStoreV2Provider.overrideWithValue(
            InMemoryLogicalDownloadStoreV2(),
          ),
          downloadsProvider.overrideWith(_EmptyDownloads.new),
          downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
          episodeSortAscendingProvider.overrideWith(_ProjectionSort.new),
        ],
      );
      addTearDown(container.dispose);
      final print = debugPrint;
      var reads = 0;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message == 'DETAILS0214_DUB_READ') reads++;
      };
      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('ar'),
              theme: ThemeData.dark(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: SingleChildScrollView(
                  child: DetailsDesktopEpisodeColumn(
                    parentItem: item,
                    itemUrl: item.url,
                    isMovie: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      } finally {
        debugPrint = print;
      }
      expect(_shownProjection(tester), [
        1,
        for (var n = 10; n <= 19; n++) n,
        100,
      ]);
      expect(find.text('دبلجة'), findsOneWidget);
      if (const bool.fromEnvironment('AW_CYCLE0214_INSTRUMENTED')) {
        const stock = bool.fromEnvironment('AW_CYCLE0214_STOCK');
        expect(reads, stock ? count * 2 + 1 : count);
        debugPrint('DETAILS0214 dub status reads=$reads');
      }
      episodeSearchQuery.value = '';
      await tester.pumpAndSettle();
      final initial = _shownProjection(tester);
      expect(initial, isNotEmpty);
      expect(initial.first, 1);
      expect(initial, isNot(contains(count)));
      details.setDubStatus(DubStatus.dubbed);
      await tester.pumpAndSettle();
      expect(_shownProjection(tester), [count]);
    },
  );

  testWidgets(
    'Details reuses unchanged extra-tab identities on header updates',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final item = _projectionItem().copyWith(provider: 'fixture.extension');
      MultimediaItem extra(String url) => MultimediaItem(
        title: url,
        url: 'https://extras.test/$url',
        posterUrl: '',
      );
      final shared = extra('both');
      final fallback = MultimediaItem(
        url: '',
        title: 'Label',
        posterUrl: '',
        provider: 'url:odd',
        contentType: MultimediaContentType.anime,
      );
      final rawCollision = MultimediaItem(
        url: 'odd|label||anime',
        title: 'Legacy collision',
        posterUrl: '',
      );
      final related = [
        shared,
        fallback,
        for (var i = 0; i < 238; i++) extra('relation-$i'),
      ];
      final similar = [
        shared,
        rawCollision,
        for (var i = 0; i < 238; i++) extra('similar-$i'),
      ];
      final details = _ExtraProjectionDetails(item, related, similar);
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          detailsControllerProvider(item.url).overrideWith(() => details),
          libraryProvider.overrideWith(_EmptyLibrary.new),
          watchHistoryProvider.overrideWith(_ProjectionHistory.new),
          episodeWatchRepositoryProvider.overrideWithValue(_ProjectionWatch()),
          logicalDownloadStoreV2Provider.overrideWithValue(
            InMemoryLogicalDownloadStoreV2(),
          ),
          downloadsProvider.overrideWith(_EmptyDownloads.new),
          downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
          episodeSortAscendingProvider.overrideWith(_ProjectionSort.new),
        ],
      );
      addTearDown(container.dispose);
      var urlKeyCopies = 0;
      final previousDebugPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) {
        if (message == 'DETAILS0236_EXTRA_URL_KEY') urlKeyCopies++;
      };
      addTearDown(() => debugPrint = previousDebugPrint);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('ar'),
            theme: ThemeData.dark(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: DetailsScreen(item: item),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final finder = find.byType(DetailsExtraTabs, skipOffstage: false);
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      final original = tester.widget<DetailsExtraTabs>(finder);
      final originalRelated = original.related.value!;
      expect(originalRelated, contains(same(shared)));
      expect(originalRelated, isNot(contains(fallback)));
      expect(
        originalRelated.where((work) => work.url == item.url),
        hasLength(1),
      );
      expect(original.similar.value!.contains(shared), isFalse);
      expect(original.similar.value!.contains(rawCollision), isFalse);
      debugPrint = previousDebugPrint;
      if (const bool.fromEnvironment('AW_CYCLE0236_INSTRUMENTED')) {
        const stock = bool.fromEnvironment('AW_CYCLE0236_STOCK');
        debugPrint(
          'DETAILS0236 cold extra-tab prefixed URL keys=$urlKeyCopies',
        );
        expect(urlKeyCopies, stock ? 479 : 0);
      }
      var identities = 0;
      final print = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message == 'DETAILS0209_MEDIA_IDENTITY') identities++;
      };
      try {
        for (var i = 1; i <= 8; i++) {
          details.publishTitle('Heading $i');
          await tester.pumpAndSettle();
        }
      } finally {
        debugPrint = print;
      }
      final current = tester.widget<DetailsExtraTabs>(finder);
      const stock = bool.fromEnvironment('AW_CYCLE0209_STOCK');
      expect(identical(original.similar, current.similar), !stock);
      expect(current.related.value!, same(originalRelated));
      expect(current.similar.value!.length, 238);
      if (const bool.fromEnvironment('AW_CYCLE0209_INSTRUMENTED')) {
        expect(identities, stock ? 480 * 8 : 0);
        debugPrint('DETAILS0209 unchanged media identities=$identities');
      }
      details.publishRelated(related.skip(1).toList());
      await tester.pumpAndSettle();
      final latest = tester.widget<DetailsExtraTabs>(finder);
      expect(latest.related.value!.contains(shared), isFalse);
      expect(latest.similar.value!.first, same(shared));
    },
  );

  testWidgets('Details play controls update when the target row is unchanged', (
    tester,
  ) async {
    final item = _projectionItem();
    final storage = _Storage();
    final controller = _StableProgressDetails(item);
    final history = _ProjectionHistory();
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        detailsControllerProvider(item.url).overrideWith(() => controller),
        watchHistoryProvider.overrideWith(() => history),
      ],
    );
    addTearDown(container.dispose);
    final provider = detailsControllerProvider(item.url);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              children: [
                DetailsHeroPlayPill(
                  item: item,
                  details: item,
                  itemUrl: item.url,
                ),
                DetailsActionButtons(
                  item: item,
                  details: item,
                  itemUrl: item.url,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('تشغيل'), findsNWidgets(2));
    final prior = container.read(provider);
    storage.playPositionReads = 0;
    storage.playDurationReads = 0;
    for (var update = 1; update <= 8; update++) {
      history.publish(
        HistoryItem(item: item, position: 0, duration: 0, timestamp: update),
      );
      await tester.pump();
      expect(find.textContaining('تشغيل'), findsNWidgets(2));
      expect(find.byType(LinearProgressIndicator), findsNothing);
    }
    print(
      'DETAILS0227 history position=${storage.playPositionReads}, duration=${storage.playDurationReads}',
    );
    const stock = bool.fromEnvironment('AW_CYCLE0227_STOCK');
    expect(storage.playPositionReads, stock ? 24 : 16);
    expect(storage.playDurationReads, stock ? 8 : 0);
    storage.playPosition = 45000;
    history.publish(
      HistoryItem(item: item, position: 45000, duration: 90000, timestamp: 1),
    );
    await tester.pumpAndSettle();
    expect(container.read(provider), same(prior));
    expect(find.textContaining('استئناف'), findsNWidgets(2));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });

  for (final wide in [false, true]) {
    testWidgets(
      'Details isolates other series downloads on ${wide ? 'desktop' : 'phone'}',
      (tester) async {
        tester.view.physicalSize = wide
            ? const Size(1360, 1050)
            : const Size(430, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        addTearDown(resetEpisodeBrowse);
        final item = _projectionItem();
        final downloads = _ProjectionDownloads();
        final foreign = item.copyWith(
          url: 'https://example.test/foreign',
          provider: 'test.other',
        );
        final otherProvider = item.copyWith(provider: 'test.not-native');
        final first = item.episodes!.firstWhere(
          (ep) => ep.episode == 1 && ep.dubStatus == DubStatus.subbed,
        );
        final sameHistoryItem = item.copyWith(provider: 'Local');
        DownloadItem row(
          int i,
          MultimediaItem parent,
          Episode episode,
          TaskStatus status, {
          double progress = 0,
          String? alias,
        }) => DownloadItem(
          task: DownloadTaskPresentation(
            taskId: 'fixture-$i',
            url: 'https://example.test/video.mp4',
            filename: 'fixture.mp4',
          ),
          item: parent,
          episode: episode,
          trackingUrl: alias ?? episode.url,
          timestamp: i,
          status: status,
          progress: progress,
        );

        final foreignRows = [
          for (var i = 0; i < 1500; i++)
            row(
              i,
              foreign,
              first.copyWith(url: 'foreign://$i'),
              TaskStatus.complete,
            ),
        ];
        // The same URL on another provider must never promote its row.
        final wrongProvider = row(
          2001,
          otherProvider,
          first,
          TaskStatus.complete,
        );
        final container = ProviderContainer(
          overrides: [
            storageServiceProvider.overrideWithValue(_Storage()),
            detailsControllerProvider(item.url)
                .overrideWith(() => _ProjectionDetails(item)),
            libraryProvider.overrideWith(_EmptyLibrary.new),
            watchHistoryProvider.overrideWith(_ProjectionHistory.new),
            episodeWatchRepositoryProvider.overrideWithValue(
              _ProjectionWatch(),
            ),
            logicalDownloadStoreV2Provider.overrideWithValue(
              InMemoryLogicalDownloadStoreV2(),
            ),
            downloadsProvider.overrideWith(() => downloads),
            downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
            episodeSortAscendingProvider.overrideWith(_ProjectionSort.new),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: ThemeData.dark(),
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => DetailsScreen(item: item),
                      ),
                    ),
                    child: const Text('Open measured Details'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await container.read(downloadsProvider.future);
        final initial = _CountedDownloads([...foreignRows, wrongProvider]);
        downloads.publish(initial);
        await tester.tap(find.text('Open measured Details'));
        await tester.pumpAndSettle();
        await _tapProjection(tester, _projectionKey('details-episodes-toggle'));
        final firstCard = find.byKey(ValueKey(first.url));
        await _positionProjection(tester, firstCard);
        final visibleCardsBefore = find.byType(EpisodeCard).evaluate().length;
        expect(visibleCardsBefore, greaterThan(1));
        expect(_shownProjection(tester).first, 0);
        expect(
          find.descendant(
            of: firstCard,
            matching: find.byIcon(Icons.delete_outline_rounded),
          ),
          findsNothing,
        );

        var builds = 0;
        debugOnRebuildDirtyWidget = (element, _) {
          if (element.widget is EpisodeCard) builds++;
        };
        addTearDown(() => debugOnRebuildDirtyWidget = null);
        var unrelatedReads = 0;
        for (var tick = 1; tick <= 8; tick++) {
          final snapshot = _CountedDownloads([
            ...foreignRows,
            wrongProvider,
            row(2000, foreign, first, TaskStatus.running, progress: tick / 10),
          ]);
          downloads.publish(snapshot);
          await tester.pump();
          unrelatedReads += snapshot.reads;
        }
        final unrelatedBuilds = builds;
        final initialReads = initial.reads;
        final active = row(2002, item, first, TaskStatus.running, progress: .6);
        downloads.publish([...foreignRows, wrongProvider, active]);
        await tester.pump();
        expect(
          find.descendant(of: firstCard, matching: find.text('60%')),
          findsOneWidget,
        );
        final complete = row(
          2002,
          sameHistoryItem,
          first.copyWith(url: 'legacy://renamed'),
          TaskStatus.complete,
          progress: 1,
          alias: first.url,
        );
        downloads.publish([...foreignRows, wrongProvider, complete]);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: firstCard,
            matching: find.byIcon(Icons.delete_outline_rounded),
          ),
          findsOneWidget,
        );
        expect(find.text('60%'), findsNothing);

        final filters = _projectionKey('episode-filter-downloaded');
        await _tapProjection(tester, filters);
        expect(_shownProjection(tester), [1]);
        downloads.publish([...foreignRows, wrongProvider]);
        await tester.pumpAndSettle();
        expect(_shownProjection(tester), isEmpty);
        await _tapProjection(tester, _projectionKey('episode-filter-all'));

        // A real user scroll, then route-pop, must preserve the catalog.
        final cards = find.byType(EpisodeCard);
        final shownCards = cards.hitTestable();
        if (shownCards.evaluate().isEmpty) {
          await _positionProjection(tester, cards.first);
        }
        List<String> visibleUrls() => tester
            .widgetList<EpisodeCard>(shownCards)
            .map((card) => card.episode.url)
            .toList();
        final cardsBeforeScroll = visibleUrls();
        await tester.drag(shownCards.last, const Offset(0, -520));
        await tester.pumpAndSettle();
        final cardsAfterScroll = visibleUrls();
        expect(cardsBeforeScroll, isNotEmpty);
        expect(cardsAfterScroll, isNotEmpty);
        expect(cardsAfterScroll, isNot(cardsBeforeScroll));
        tester.state<NavigatorState>(find.byType(Navigator)).pop();
        await tester.pumpAndSettle();
        expect(find.text('Open measured Details'), findsOneWidget);
        expect(tester.takeException(), isNull);
        debugOnRebuildDirtyWidget = null;

        // Read each snapshot once, not once per mounted card or alias,
        // and don't relayout these rows when another series progresses.
        expect(initialReads, foreignRows.length + 1);
        expect(unrelatedReads, 8 * (foreignRows.length + 2));
        expect(unrelatedBuilds, 0);
      },
    );
  }

  testWidgets(
    'portrait episode selection keeps its still but quality still updates',
    (tester) async {
      tester.view.physicalSize = const Size(780, 1688);
      tester.view.devicePixelRatio = 2;
      final previousQuality = highQualityArtwork.value;
      highQualityArtwork.value = true;
      addTearDown(tester.view.reset);
      addTearDown(() {
        highQualityArtwork.value = previousQuality;
        imageCache
          ..clear()
          ..clearLiveImages();
      });
      const url = 'https://example.test/episode-stability-still.jpg';
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawColor(const Color(0xff526c86), ui.BlendMode.src);
      final picture = recorder.endRecording();
      final image = picture.toImageSync(96, 54);
      picture.dispose();
      for (final width in [384, 288]) {
        final key = await ResizeImage.resizeIfNeeded(
          width,
          null,
          const CachedNetworkImageProvider(url),
        ).obtainKey(ImageConfiguration.empty);
        imageCache.putIfAbsent(
          key,
          () => OneFrameImageStreamCompleter(
            SynchronousFuture(ImageInfo(image: image.clone())),
          ),
        );
      }
      image.dispose();

      final episode = Episode(
        name: 'Episode 1',
        url: 'episode://stable',
        episode: 1,
        posterUrl: url,
      );
      final item = MultimediaItem(
        title: 'Episode art fixture',
        url: 'https://example.test/episode-stability-title',
        posterUrl: '',
        episodes: [episode],
      );
      final provider = detailsControllerProvider(item.url);
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          downloadsProvider.overrideWith(_EmptyDownloads.new),
          logicalDownloadStoreV2Provider.overrideWithValue(
            InMemoryLogicalDownloadStoreV2(),
          ),
          provider.overrideWith(() => _ReadyDetailsController(item)),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Center(
                child: EpisodeCard(
                  episode: episode,
                  parentItem: item,
                  plain: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final art = find.byType(OctoImage);
      final prior = tester.widget<OctoImage>(art);
      expect(_episodeArtworkWidth(prior), 384);
      final haptics = recordHapticVibrations();
      await tester.longPress(find.byType(EpisodeCard));
      await tester.pumpAndSettle();
      expect(container.read(provider).selectedEpisodeKeys, hasLength(1));
      expect(haptics, [nativeLongPressImpact]);
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
      expect(tester.widget<OctoImage>(art), same(prior));

      highQualityArtwork.value = false;
      await tester.pumpAndSettle();
      expect(_episodeArtworkWidth(tester.widget<OctoImage>(art)), 288);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      // Let the dependency's delayed cache housekeeping finish off-screen.
      await tester.pump(const Duration(seconds: 11));
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  for (final (label, platform, physicalSize, initialVertical, plain) in [
    ('desktop row', TargetPlatform.windows, const Size(2560, 1440), false, false),
    ('handset landscape', TargetPlatform.android, const Size(1688, 780), false, true),
    ('wide Android rail', TargetPlatform.android, const Size(3200, 1800), true, false),
  ]) {
    testWidgets('$label keeps episode artwork through watch updates and rebinds real inputs', (tester) async {
      tester.view.physicalSize = physicalSize;
      tester.view.devicePixelRatio = 2;
      final originalQuality = highQualityArtwork.value;
      highQualityArtwork.value = true;
      addTearDown(tester.view.reset);
      addTearDown(() {
        highQualityArtwork.value = originalQuality;
        imageCache..clear()..clearLiveImages();
      });
      const url = 'https://example.test/episode-wide-stability.jpg';
      const replacement = 'https://example.test/episode-wide-replacement.jpg';
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawColor(const Color(0xff526c86), ui.BlendMode.src);
      final picture = recorder.endRecording();
      final image = picture.toImageSync(96, 54);
      picture.dispose();
      // Exact width buckets for both orientations, DPRs, and quality modes.
      for (final source in [url, replacement]) {
        for (var width = 160; width <= 1024; width += 32) {
          final key = await ResizeImage.resizeIfNeeded(width, null, CachedNetworkImageProvider(source)).obtainKey(ImageConfiguration.empty);
          imageCache.putIfAbsent(key, () => OneFrameImageStreamCompleter(SynchronousFuture(ImageInfo(image: image.clone()))));
        }
      }
      image.dispose();
      final episode = Episode(name: 'Episode 1', url: 'episode://wide-stable', episode: 1, posterUrl: url);
      final item = MultimediaItem(title: 'Episode art fixture', url: 'https://example.test/episode-wide-title', posterUrl: '', episodes: [episode]);
      final provider = detailsControllerProvider(item.url);
      final container = ProviderContainer(overrides: [
        storageServiceProvider.overrideWithValue(_Storage()),
        downloadsProvider.overrideWith(_EmptyDownloads.new),
        logicalDownloadStoreV2Provider.overrideWithValue(InMemoryLogicalDownloadStoreV2()),
        provider.overrideWith(() => _ReadyDetailsController(item)),
      ]);
      addTearDown(container.dispose);
      // Episode identity equality deliberately ignores artwork. Track the actual
      // visible input so URL-only replacement reaches the mounted card.
      final visual = ValueNotifier((posterUrl: url, vertical: initialVertical, placeholder: const Color(0xff344456)));
      addTearDown(visual.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(container: container, child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: Center(child: ValueListenableBuilder<({String posterUrl, bool vertical, Color placeholder})>(
          valueListenable: visual,
          builder: (context, state, _) => Theme(
            data: Theme.of(context).copyWith(colorScheme: Theme.of(context).colorScheme.copyWith(surfaceContainerHighest: state.placeholder)),
            child: EpisodeCard(episode: episode.copyWith(posterUrl: state.posterUrl), parentItem: item, width: 360, plain: plain, vertical: state.vertical),
          ),
        ))),
      )));
      await tester.pumpAndSettle();
      final art = find.byType(OctoImage);
      final raw = find.descendant(of: find.byType(EpisodeCard), matching: find.byType(RawImage)).first;
      OctoImage current() => tester.widget<OctoImage>(art);
      int? actualBudget() => artworkDisplayDecodeWidth(
        paintedWidth: tester.getSize(raw).width,
        devicePixelRatio: tester.view.devicePixelRatio,
        highQuality: highQualityArtwork.value,
        sizeHighQualityToDisplay: true,
        bucketStandardDecode: true,
      );
      final original = current();
      final originalSize = tester.getSize(raw);
      expect(_episodeArtworkWidth(original), actualBudget());
      expect(original.fit, BoxFit.cover);
      var parentBuilds = 0;
      final oldRebuildHook = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        if (element.widget is EpisodeCard) parentBuilds++;
        oldRebuildHook?.call(element, builtOnce);
      };
      try {
        for (var i = 0; i < 8; i++) {
          container.read(episodeWatchRevisionProvider.notifier).bump();
          await tester.pumpAndSettle();
          expect(current(), same(original));
          expect(tester.getSize(raw), originalSize);
        }
        expect(parentBuilds, greaterThanOrEqualTo(8));
      } finally {
        debugOnRebuildDirtyWidget = oldRebuildHook;
      }
      final bodyFocus = tester.widget<Focus>(find.descendant(
        of: find.byType(EpisodeCard),
        matching: find.byWidgetPredicate((w) => w is Focus && w.focusNode?.debugLabel == 'ep_body'),
      )).focusNode!;
      bodyFocus.requestFocus();
      await tester.pumpAndSettle();
      expect(bodyFocus.hasFocus, isTrue);
      expect(_episodeArtworkWidth(current()), actualBudget());
      bodyFocus.unfocus();
      await tester.pumpAndSettle();
      // Selection changes border/focus geometry. Real constraints still own sizing.
      container.read(provider.notifier).toggleEpisodeSelection(episode);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
      expect(_episodeArtworkWidth(current()), actualBudget());
      container.read(provider.notifier).toggleEpisodeSelection(episode);
      await tester.pumpAndSettle();
      final highWidth = _episodeArtworkWidth(current())!;
      highQualityArtwork.value = false;
      await tester.pumpAndSettle();
      expect(_episodeArtworkWidth(current()), actualBudget());
      expect(_episodeArtworkWidth(current()), lessThan(highWidth));
      final standardWidth = _episodeArtworkWidth(current())!;
      tester.view.devicePixelRatio = 1.5;
      await tester.pumpAndSettle();
      expect(_episodeArtworkWidth(current()), actualBudget());
      expect(_episodeArtworkWidth(current()), lessThan(standardWidth));
      final previous = current();
      visual.value = (posterUrl: replacement, vertical: initialVertical, placeholder: visual.value.placeholder);
      await tester.pumpAndSettle();
      expect(tester.widget<EpisodeCard>(find.byType(EpisodeCard)).episode.posterUrl, replacement);
      expect(_episodeArtworkSource(current()).url, replacement);
      expect(current(), isNot(same(previous)));
      expect(_episodeArtworkWidth(current()), actualBudget());
      const newColor = Color(0xff745566);
      final oldThemeImage = current();
      visual.value = (posterUrl: replacement, vertical: initialVertical, placeholder: newColor);
      await tester.pumpAndSettle();
      expect(current(), isNot(same(oldThemeImage)));
      expect((current().placeholderBuilder!(tester.element(art)) as ColoredBox).color, newColor);
      final beforeLayoutWidth = tester.getSize(raw).width;
      visual.value = (posterUrl: replacement, vertical: !initialVertical, placeholder: newColor);
      await tester.pumpAndSettle();
      expect(_episodeArtworkSource(current()).url, replacement);
      expect(_episodeArtworkWidth(current()), actualBudget());
      expect(tester.getSize(raw).width, isNot(beforeLayoutWidth));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 11));
    }, variant: TargetPlatformVariant.only(platform));
  }

  for (final wide in [false, true]) {
    testWidgets(
      'Details episode projection preserves selection, search and filters on '
      '${wide ? 'wide' : 'phone'}',
      (tester) async {
        tester.view.physicalSize = wide
            ? const Size(1360, 1050)
            : const Size(430, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        addTearDown(resetEpisodeBrowse);
        addTearDown(() => episodeSearchQuery.value = '');

        final item = _projectionItem();
        final details = _ProjectionDetails(item);
        final watch = _ProjectionWatch();
        final downloads = _ProjectionDownloads();
        final container = ProviderContainer(
          overrides: [
            storageServiceProvider.overrideWithValue(_Storage()),
            detailsControllerProvider(item.url).overrideWith(() => details),
            libraryProvider.overrideWith(_EmptyLibrary.new),
            watchHistoryProvider.overrideWith(_ProjectionHistory.new),
            episodeWatchRepositoryProvider.overrideWithValue(watch),
            logicalDownloadStoreV2Provider.overrideWithValue(
              InMemoryLogicalDownloadStoreV2(),
            ),
            downloadsProvider.overrideWith(() => downloads),
            downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
            episodeSortAscendingProvider.overrideWith(_ProjectionSort.new),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: ThemeData.dark(),
              home: DetailsScreen(item: item),
            ),
          ),
        );
        await tester.pumpAndSettle();
        double turns(Finder control) => tester
            .widget<RotationTransition>(
              find.descendant(
                of: control,
                matching: find.byType(RotationTransition),
              ),
            )
            .turns
            .value;
        final episodesToggle = _projectionKey('details-episodes-toggle');
        await _positionProjection(tester, episodesToggle);
        expect(turns(episodesToggle), 0);
        await tester.tap(episodesToggle.hitTestable());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(turns(episodesToggle), allOf(greaterThan(0), lessThan(0.5)));
        await expectLocalTogglePaint(tester, episodesToggle, item.title);
        if (!wide) {
          await expectRetainedRowSlide(tester, find.byType(EpisodeCard).first);
        }
        await tester.pumpAndSettle();
        expect(turns(episodesToggle), 0.5);
        expect(_projectionKey('episode-range-menu'), findsNothing);
        await _tapProjection(tester, find.byTooltip('ابحث عن حلقة'));
        await tester.enterText(find.byType(TextField).last, '١٠');
        await tester.pumpAndSettle();
        expect(_shownProjection(tester), [10, 100, 101, 102, 103, 104]);

        final sort = _projectionKey('episode-sort-toggle');
        await _positionProjection(tester, sort);
        expect(turns(sort), 0.5);
        await tester.tap(sort.hitTestable());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(turns(sort), allOf(greaterThan(0), lessThan(0.5)));
        await tester.pumpAndSettle();
        expect(turns(sort), 0);
        expect(_shownProjection(tester), [104, 103, 102, 101, 100, 10]);

        final first = item.episodes!.singleWhere((e) => e.episode == 104);
        final card = find.byKey(ValueKey(first.url));
        await _positionProjection(tester, card);
        await tester.longPress(card.hitTestable());
        await tester.pumpAndSettle();
        expect(
          container
              .read(detailsControllerProvider(item.url))
              .selectedEpisodeKeys,
          isNotEmpty,
        );
        expect(find.text('تم تحديد 1'), findsOneWidget);
        if (!wide && card.evaluate().isEmpty) {
          // The phone lazily mounts rows. The new selection bar reduces the
          // viewport, so scroll as a viewer would with selection still open.
          await tester.scrollUntilVisible(
            card,
            100,
            scrollable: _projectionScrollView(),
            maxScrolls: 8,
          );
          await tester.pumpAndSettle();
        }
        expect(_shownProjection(tester), [104, 103, 102, 101, 100, 10]);
        details.clearEpisodeSelection();
        await tester.pumpAndSettle();

        if (wide) {
          await _tapProjection(
            tester,
            find.byIcon(Icons.grid_view_rounded).last,
          );
          expect(_episodeView(tester), EpisodeViewMode.grid);
          expect(_shownProjection(tester), [104, 103, 102, 101, 100, 10]);
          await tester.enterText(find.byType(TextField).last, 'cAfÉ');
          await tester.pumpAndSettle();
          expect(_shownProjection(tester), [104]);

          final rows = List<Episode>.of(item.episodes!);
          rows[rows.indexOf(first)] = first.copyWith(name: 'Magic ending');
          details.publish(rows);
          await tester.pumpAndSettle();
          expect(_shownProjection(tester), isEmpty);
          await tester.enterText(find.byType(TextField).last, 'ENDING');
          await tester.pumpAndSettle();
          expect(_shownProjection(tester), [104]);
        }

        final unwatchedChip = _projectionKey('episode-filter-unwatched');
        if (!wide && unwatchedChip.evaluate().isEmpty) {
          await tester.scrollUntilVisible(
            unwatchedChip,
            -100,
            scrollable: _projectionScrollView(),
            maxScrolls: 8,
          );
          await tester.pumpAndSettle();
        }
        await _tapProjection(tester, unwatchedChip);
        watch.watched.add(first.url);
        final current = container
            .read(detailsControllerProvider(item.url))
            .seasonMap[1]!;
        details.publish(List<Episode>.of(current));
        container.read(episodeWatchRevisionProvider.notifier).bump();
        await tester.pumpAndSettle();
        expect(
          _shownProjection(tester),
          wide ? isEmpty : [103, 102, 101, 100, 10],
        );

        await _tapProjection(
          tester,
          _projectionKey('episode-filter-downloaded'),
        );
        expect(_shownProjection(tester), isEmpty);
        DownloadItem row(TaskStatus status) => DownloadItem(
          item: item,
          episode: first,
          task: DownloadTaskPresentation(
            taskId: 'fixture-download',
            url: 'https://example.test/video.mp4',
            filename: 'fixture.mp4',
            metaData: first.url,
          ),
          status: status,
          progress: 1,
          timestamp: 0,
        );
        downloads.publish([row(TaskStatus.running)]);
        await tester.pumpAndSettle();
        expect(_shownProjection(tester), isEmpty);
        downloads.publish([row(TaskStatus.complete)]);
        await tester.pumpAndSettle();
        expect(_shownProjection(tester), [104]);

        await _tapProjection(tester, find.byTooltip('مسح'));
        await _tapProjection(tester, _projectionKey('episode-filter-all'));
        final l10n = AppLocalizations.of(
          tester.element(find.byType(DetailsScreen)),
        )!;
        await _tapProjection(tester, find.text(l10n.dub).first);
        expect(_shownProjection(tester), [100, 80, 60, 40, 20, 0]);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'Arabic desktop Details searches all 1200 episodes without a range menu',
    (tester) async {
      tester.view.physicalSize = const Size(1360, 1050);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(resetEpisodeBrowse);
      addTearDown(() => episodeSearchQuery.value = '');

      final item = MultimediaItem(
        title: 'السلسلة الطويلة',
        url: 'https://example.test/long-episode-range',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
        episodes: [
          for (var i = 1; i <= 1200; i++)
            Episode(
              name: 'الأحداث $i',
              url: 'https://example.test/long/$i',
              season: 1,
              episode: i,
              dubStatus: DubStatus.subbed,
            ),
        ],
      );
      final details = _ProjectionDetails(item);
      final watch = _ProjectionWatch();
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          detailsControllerProvider(item.url).overrideWith(() => details),
          libraryProvider.overrideWith(_EmptyLibrary.new),
          watchHistoryProvider.overrideWith(_ProjectionHistory.new),
          episodeWatchRepositoryProvider.overrideWithValue(watch),
          logicalDownloadStoreV2Provider.overrideWithValue(
            InMemoryLogicalDownloadStoreV2(),
          ),
          downloadsProvider.overrideWith(_EmptyDownloads.new),
          downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
          episodeSortAscendingProvider.overrideWith(_ProjectionSort.new),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData.dark(),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => DetailsScreen(item: item),
                    ),
                  ),
                  child: const Text('افتح التفاصيل'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('افتح التفاصيل'));
      await tester.pumpAndSettle();
      await _tapProjection(tester, _projectionKey('details-episodes-toggle'));
      expect(_projectionKey('episode-range-menu'), findsNothing);
      expect(
        tester.widget<EpisodeBrowseBar>(find.byType(EpisodeBrowseBar)).ranges,
        isNull,
      );
      await _tapProjection(tester, find.byIcon(Icons.search_rounded).last);
      final field = find.byType(TextField).last;
      final input = find
          .descendant(of: field, matching: find.byType(EditableText))
          .last;
      expect(tester.widget<EditableText>(input).focusNode.hasFocus, isTrue);

      final shown = <List<int>>[];
      for (final query in ['٨٨', '٨٨٨', '٨٧', '٧٧٧', '٨٩١']) {
        await tester.enterText(field, query);
        await tester.pumpAndSettle();
        shown.add(_shownProjection(tester));
        expect(tester.widget<EditableText>(input).focusNode.hasFocus, isTrue);
      }
      expect(shown, [
        [88, for (var i = 880; i <= 889; i++) i],
        [888],
        [87, for (var i = 870; i <= 879; i++) i],
        [777],
        [891],
      ]);

      await _tapProjection(tester, _projectionKey('episode-filter-unwatched'));
      expect(_shownProjection(tester), [891]);
      await tester.enterText(field, '٨٨٨');
      await tester.pumpAndSettle();
      expect(_shownProjection(tester), [888]);
      await tester.enterText(field, '٨٩١');
      await tester.pumpAndSettle();
      expect(_shownProjection(tester), [891]);
      watch.watched.add('https://example.test/long/891');
      container.read(episodeWatchRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();
      expect(_shownProjection(tester), isEmpty);
      await _tapProjection(tester, _projectionKey('episode-filter-all'));
      expect(_shownProjection(tester), [891]);
      expect(_projectionKey('episode-range-menu'), findsNothing);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(find.text('افتح التفاصيل'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'episode selection bar downloads the selected episodes as a batch',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final item = MultimediaItem(
        title: 'Anime',
        url: 'https://example.test/',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
        episodes: <Episode>[
          Episode(name: 'Episode 1', url: 'episode://1', episode: 1),
          Episode(name: 'Episode 2', url: 'episode://2', episode: 2),
        ],
      );
      late _BatchLauncher launcher;
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          downloadsProvider.overrideWith(_EmptyDownloads.new),
          logicalDownloadStoreV2Provider.overrideWithValue(
            InMemoryLogicalDownloadStoreV2(),
          ),
          libraryProvider.overrideWith(_EmptyLibrary.new),
          detailsControllerProvider(item.url)
              .overrideWith(() => _ReadyDetailsController(item)),
          downloadLauncherProvider.overrideWith((ref) {
            launcher = _BatchLauncher(ref);
            return launcher;
          }),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData.dark(),
            home: DetailsScreen(item: item),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final controller = container.read(
        detailsControllerProvider(item.url).notifier,
      );
      controller.toggleEpisodeSelection(item.episodes!.last);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('batch-download-episodes')),
        findsOneWidget,
      );
      expect(find.text('تنزيل 1 حلقة'), findsOneWidget);

      expect(
        tester
            .getTopLeft(find.byKey(const ValueKey('batch-download-episodes')))
            .dy,
        lessThan(tester.getTopLeft(find.text('تمت مشاهدته')).dy),
      );
      await tester.tap(find.byKey(const ValueKey('batch-download-episodes')));
      await tester.pumpAndSettle();

      expect(launcher.batches, hasLength(1));
      expect(launcher.batches.single.map((episode) => episode.url), [
        'episode://2',
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'episode rail fits comment actions at fractional scale and focus',
    (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.25;
      addTearDown(tester.view.reset);
      final previousQuality = highQualityArtwork.value;
      highQualityArtwork.value = true;
      addTearDown(() => highQualityArtwork.value = previousQuality);
      final episode = Episode(
        name: 'القصة التي بدأت في المدينة الجديدة وما حدث بعدها',
        url: 'anime|rail-episode-1',
        posterUrl: 'https://example.test/rail-episode.jpg',
        episode: 1,
      );
      final item = MultimediaItem(
        title: 'Anime',
        url: 'https://animewitcher.com/watch/rail-layout',
        posterUrl: '',
        provider: animeWitcherNativeProviderId,
        episodes: [episode],
      );
      final storage = _Storage()
        ..settings[EpisodeViewModeNotifier.storageKey] = EpisodeViewMode.rail.name;
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
          downloadsProvider.overrideWith(_EmptyDownloads.new),
          logicalDownloadStoreV2Provider.overrideWithValue(
            InMemoryLogicalDownloadStoreV2(),
          ),
          detailsControllerProvider(item.url)
              .overrideWith(() => _ReadyDetailsController(item)),
        ],
      );
      addTearDown(container.dispose);

      final controller = container.read(
        detailsControllerProvider(item.url).notifier,
      );
      final defaultTheme = ThemeData.dark();
      double? originalHeight;
      for (final (scale, bodySize) in <(double, double?)>[
        (1.0, null),
        (1.0, 32),
        (1.5, null),
        (2.0, null),
      ]) {
        final theme = bodySize == null
            ? defaultTheme
            : defaultTheme.copyWith(
                textTheme: defaultTheme.textTheme.copyWith(
                  bodySmall: defaultTheme.textTheme.bodySmall?.copyWith(
                    fontSize: bodySize,
                  ),
                ),
              );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: theme,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: Scaffold(
                body: SingleChildScrollView(
                  child: DetailsDesktopEpisodeColumn(
                    parentItem: item,
                    itemUrl: item.url,
                    isMovie: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.chat_bubble_outline_rounded), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'text scale $scale');
        final rail = find.byType(PagedRail);
        expect(rail, findsOneWidget);
        double height() => tester.getSize(rail).height;
        final expectedHeight = EpisodeCard.railHeight(
          tester.element(rail),
          width: 300,
        );
        expect(height(), expectedHeight);
        if (bodySize != null) expect(height(), greaterThan(originalHeight!));

        if (originalHeight == null) {
          originalHeight = height();
          var measurements = 0;
          final originalDebugPrint = debugPrint;
          debugPrint = (message, {wrapWidth}) {
            if (message == 'DETAILS0249_RAIL_TEXT_LAYOUT') measurements++;
          };
          try {
            for (var index = 0; index < 8; index++) {
              controller.toggleSort();
              await tester.pumpAndSettle();
              expect(
                storage.settings[episodeSortAscendingSettingKey],
                index.isOdd,
              );
              expect(height(), originalHeight);
            }
            const instrumented = bool.fromEnvironment(
              'AW_CYCLE0249_INSTRUMENTED',
            );
            const stock = bool.fromEnvironment('AW_CYCLE0249_STOCK');
            if (instrumented) {
              originalDebugPrint(
                'DETAILS0249 steady rail TextPainter layouts=$measurements',
              );
              expect(measurements, stock ? 16 : 0);
            }

            measurements = 0;
            await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
              SystemChannels.system.name,
              SystemChannels.system.codec.encodeMessage({
                'type': 'fontsChange',
              }),
              (_) {},
            );
            await tester.pumpAndSettle();
            expect(height(), originalHeight);
            if (instrumented) {
              originalDebugPrint(
                'DETAILS0249 fontsChange rail TextPainter layouts=$measurements',
              );
              if (!stock) expect(measurements, 2);
            }
          } finally {
            debugPrint = originalDebugPrint;
          }
        }
        final thumbnail = find.descendant(
          of: find.byType(EpisodeCard),
          matching: find.byType(OctoImage),
        );
        expect(thumbnail, findsOneWidget);
        final paintedWidth = tester.getSize(thumbnail).width;
        final decodeWidth = _episodeArtworkWidth(tester.widget<OctoImage>(thumbnail));
        expect(paintedWidth, greaterThan(140));
        expect(
          decodeWidth,
          artworkDisplayDecodeWidth(
            paintedWidth: paintedWidth,
            devicePixelRatio: 1.25,
            highQuality: true,
            sizeHighQualityToDisplay: true,
          ),
        );
        final focus = tester
            .widget<Focus>(
              find.byWidgetPredicate(
                (widget) =>
                    widget is Focus &&
                    widget.focusNode?.debugLabel == 'ep_body',
              ),
            )
            .focusNode!;
        focus.requestFocus();
        await tester.pumpAndSettle();
        expect(
          _episodeArtworkWidth(tester.widget<OctoImage>(thumbnail)),
          decodeWidth,
        );
        expect(
          tester.takeException(),
          isNull,
          reason: 'focused at text scale $scale',
        );
        focus.unfocus();
        await tester.pumpAndSettle();
      }
    },
  );

  for (final platform in <TargetPlatform>[
    TargetPlatform.windows,
    TargetPlatform.macOS,
    TargetPlatform.linux,
    TargetPlatform.android,
    TargetPlatform.iOS,
  ]) {
    testWidgets('wide anime poster is restored only on Windows ($platform)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final item = MultimediaItem(
        title: 'Anime',
        url: 'https://example.test/windows-poster',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(_Storage()),
            logicalDownloadStoreV2Provider.overrideWithValue(
              InMemoryLogicalDownloadStoreV2(),
            ),
            libraryProvider.overrideWith(_EmptyLibrary.new),
            detailsControllerProvider(item.url)
                .overrideWith(() => _ReadyDetailsController(item)),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData.dark(),
            home: DetailsScreen(item: item),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('details-hero-poster')),
        platform == TargetPlatform.windows ? findsOneWidget : findsNothing,
      );
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant(<TargetPlatform>{platform}));
  }

  testWidgets('episode selection circle is centered on the thumbnail', (
    tester,
  ) async {
    final episode = Episode(name: 'Episode 1', url: 'episode://1', episode: 1);
    final item = MultimediaItem(
      title: 'Anime',
      url: 'anime://selection',
      posterUrl: '',
      episodes: [episode],
    );
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(_Storage()),
        downloadsProvider.overrideWith(_EmptyDownloads.new),
        logicalDownloadStoreV2Provider.overrideWithValue(
          InMemoryLogicalDownloadStoreV2(),
        ),
        detailsControllerProvider(item.url)
            .overrideWith(() => _ReadyDetailsController(item)),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: EpisodeCard(episode: episode, parentItem: item),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    container
        .read(detailsControllerProvider(item.url).notifier)
        .toggleEpisodeSelection(episode);
    await tester.pumpAndSettle();
    expect(
      tester.getCenter(find.byIcon(Icons.check_circle_rounded)).dy,
      closeTo(tester.getCenter(find.byType(AspectRatio).first).dy, 1),
    );
  });

  testWidgets('episode comments use the anime outline and retain their target', (
    tester,
  ) async {
    final episode = Episode(
      name: 'Episode 1',
      url: 'anime|episode-1',
      episode: 1,
    );
    final item = MultimediaItem(
      title: 'Anime',
      url: 'https://animewitcher.com/watch/anime',
      posterUrl: '',
      provider: animeWitcherNativeProviderId,
      episodes: [episode],
    );
    final observer = _RouteObserver();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          downloadsProvider.overrideWith(_EmptyDownloads.new),
          logicalDownloadStoreV2Provider.overrideWithValue(
            InMemoryLogicalDownloadStoreV2(),
          ),
          detailsControllerProvider(item.url)
              .overrideWith(() => _ReadyDetailsController(item)),
        ],
        child: MaterialApp(
          navigatorObservers: [observer],
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: EpisodeCard(episode: episode, parentItem: item),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final comments = find.byWidgetPredicate(
      (widget) =>
          widget is EpisodeActionChip && widget.tooltip == 'تعليقات الحلقة',
    );
    expect(
      tester.widget<EpisodeActionChip>(comments).icon,
      Icons.chat_bubble_outline_rounded,
    );
    expect(find.byIcon(Icons.forum_outlined), findsNothing);
    expect(find.byIcon(Icons.save_alt_rounded), findsOneWidget);

    await tester.tap(comments);
    final route = observer.pushed! as MaterialPageRoute<void>;
    final screen =
        route.builder(tester.element(comments)) as AnimeWitcherCommentsScreen;
    expect(
      screen.target.collectionPath,
      'anime_list/anime/episodes/episode-1/comments',
    );
    expect(screen.target.isReviews, isFalse);
    // Inspect the pushed destination without starting its network-backed load.
    route.navigator!.removeRoute(route);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  for (final desktop in <bool>[false, true]) {
    testWidgets(
      '${desktop ? 'desktop' : 'phone'} selection preserves the episode-to-information gap',
      (tester) async {
        await tester.binding.setSurfaceSize(Size(desktop ? 1100 : 390, 1800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final item = MultimediaItem(
          title: 'Anime',
          url: 'https://example.test/selection-spacing',
          posterUrl: '',
          contentType: MultimediaContentType.anime,
          duration: 23,
          episodes: <Episode>[
            for (var i = 1; i <= 4; i++)
              Episode(name: 'Episode $i', url: 'episode://$i', episode: i),
          ],
        );
        final container = ProviderContainer(
          overrides: [
            storageServiceProvider.overrideWithValue(_Storage()),
            downloadsProvider.overrideWith(_EmptyDownloads.new),
            logicalDownloadStoreV2Provider.overrideWithValue(
              InMemoryLogicalDownloadStoreV2(),
            ),
            detailsControllerProvider(item.url)
                .overrideWith(() => _ReadyDetailsController(item)),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: ThemeData.dark(),
              home: Consumer(
                builder: (context, ref, _) {
                  final selected = ref.watch(
                    detailsControllerProvider(
                      item.url,
                    ).select((state) => state.selectedEpisodeKeys.isNotEmpty),
                  );
                  return Scaffold(
                    bottomNavigationBar: selected
                        ? const SizedBox(height: 112)
                        : null,
                    body: CustomScrollView(
                      slivers: <Widget>[
                        if (desktop)
                          SliverToBoxAdapter(
                            child: DetailsDesktopEpisodeColumn(
                              parentItem: item,
                              itemUrl: item.url,
                              isMovie: false,
                            ),
                          )
                        else
                          SliverDetailsEpisodeList(
                            parentItem: item,
                            itemUrl: item.url,
                            isMovie: false,
                          ),
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.only(top: 32),
                            child: AnimeInformationSection(item: item),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        void expectNormalGap() {
          expect(find.byType(EpisodeCard), findsNWidgets(4));
          final episodeBottom = tester.getBottomLeft(
            find.byType(EpisodeCard).last,
          );
          final informationTop = tester.getTopLeft(
            find.byType(AnimeInformationSection),
          );
          expect(informationTop.dy - episodeBottom.dy, closeTo(32, 0.01));
          expect(tester.takeException(), isNull);
        }

        expectNormalGap();
        final controller = container.read(
          detailsControllerProvider(item.url).notifier,
        );
        controller.toggleEpisodeSelection(item.episodes!.first);
        await tester.pumpAndSettle();
        expectNormalGap();
        controller.selectAllEpisodes();
        await tester.pumpAndSettle();
        expectNormalGap();
        controller.clearEpisodeSelection();
        await tester.pumpAndSettle();
        expectNormalGap();
      },
    );
  }

  testWidgets('movie plays from its row without a second Play button', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(590, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final movie = MultimediaItem(
      title: 'Movie',
      url: 'https://example.test/movie',
      posterUrl: '',
      contentType: MultimediaContentType.movie,
      episodes: <Episode>[
        Episode(name: 'Movie', url: 'episode://movie', episode: 1),
      ],
    );
    final observer = _RouteObserver();
    final controller = _RecordingDetailsController(movie);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          logicalDownloadStoreV2Provider.overrideWithValue(
            InMemoryLogicalDownloadStoreV2(),
          ),
          libraryProvider.overrideWith(_EmptyLibrary.new),
          detailsControllerProvider(movie.url).overrideWith(() => controller),
        ],
        child: MaterialApp(
          navigatorObservers: [observer],
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData.dark(),
          home: DetailsScreen(item: movie),
        ),
      ),
    );
    await tester.pump();

    final heroButtons = tester.widgetList<DetailsHeroIconButton>(
      find.byType(DetailsHeroIconButton),
    );
    expect(
      heroButtons.any(
        (button) => button.icon == Icons.chat_bubble_outline_rounded,
      ),
      isTrue,
    );
    expect(
      heroButtons.any((button) => button.icon == Icons.rate_review_outlined),
      isFalse,
    );

    expect(find.byType(DetailsHeroPlayPill), findsNothing);

    await tester.tap(
      find.byWidgetPredicate(
        (widget) =>
            widget is DetailsHeroIconButton &&
            widget.icon == Icons.chat_bubble_outline_rounded,
      ),
    );
    final route = observer.pushed! as MaterialPageRoute<void>;
    final comments = route.builder(
      tester.element(find.byType(DetailsScreen)),
    ) as AnimeWitcherCommentsScreen;
    expect(comments.target.collectionPath, 'anime_list/movie/comments');
    route.navigator!.removeRoute(route);
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey<String>('details-episodes-toggle')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    expect(
      find.byKey(const ValueKey<String>('details-episodes-reveal')),
      findsOneWidget,
    );
    final fade = tester.widget<FadeTransition>(
      find.byKey(const ValueKey<String>('details-episodes-reveal')),
    );
    expect(fade.opacity.value, greaterThan(0));
    expect(fade.opacity.value, lessThan(1));

    await tester.pumpAndSettle();
    expect(find.byType(DetailsHeroPlayPill), findsNothing);
    expect(find.text('تشغيل'), findsNothing);
    expect(find.byType(EpisodeBrowseBar), findsOneWidget);
    final episode = movie.episodes!.single;
    await _tapProjection(tester, find.byKey(ValueKey(episode.url)));
    expect(controller.plays, [same(episode)]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('episode controls consume the same reveal animation as rows', (
    tester,
  ) async {
    final movie = MultimediaItem(
      title: 'Movie',
      url: 'https://example.test/movie-controls',
      posterUrl: '',
      contentType: MultimediaContentType.movie,
      episodes: <Episode>[
        Episode(name: 'Movie', url: 'episode://movie-controls', episode: 1),
      ],
    );
    const reveal = AlwaysStoppedAnimation<double>(0.4);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          logicalDownloadStoreV2Provider.overrideWithValue(
            InMemoryLogicalDownloadStoreV2(),
          ),
          detailsControllerProvider(movie.url)
              .overrideWith(() => _ReadyDetailsController(movie)),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData.dark(),
          home: Scaffold(
            body: CustomScrollView(
              slivers: <Widget>[
                SliverDetailsEpisodeList(
                  parentItem: movie,
                  itemUrl: movie.url,
                  isMovie: false,
                  transition: reveal,
                  transitionOffset: const Offset(0, -0.045),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final controlsReveal = find.byKey(
      const ValueKey<String>('details-episode-controls-reveal'),
    );
    expect(controlsReveal, findsOneWidget);
    expect(tester.widget<FadeTransition>(controlsReveal).opacity.value, 0.4);
    expect(
      find.descendant(
        of: controlsReveal,
        matching: find.byKey(const ValueKey<String>('episode-filter-all')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: controlsReveal,
        matching: find.byType(DetailsHeroPlayPill),
      ),
      findsNothing,
    );
    final rowReveal = find.ancestor(
      of: find.byType(EpisodeCard),
      matching: find.byType(FadeTransition),
    );
    expect(tester.widget<FadeTransition>(rowReveal.first).opacity.value, 0.4);
  });

  testWidgets(
    'each desktop episode layout survives reopening a real Hive settings box',
    (tester) async {
      final tablet =
          defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android;
      tester.view
        ..physicalSize = tablet ? const Size(1180, 820) : const Size(1360, 960)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(resetEpisodeBrowse);
      addTearDown(() => episodeSearchQuery.value = '');
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('aw-episode-view-mode-'),
      ))!;
      const boxName = 'desktop_episode_view_restart';
      addTearDown(() async {
        if (Hive.isBoxOpen(boxName)) await Hive.box<String>(boxName).close();
        await dir.delete(recursive: true);
      });

      final item = MultimediaItem(
        title: 'رحلة إلى البحر',
        url: 'https://example.test/episodes-layout-restart',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
      );
      final episodes = [
        for (var n = 1; n <= 6; n++)
          Episode(name: 'الحلقة $n', url: 'episodes|restart$n', episode: n),
      ];
      final view = find.byType(EpisodeViewModeToggle);

      void expectGeometry(Finder rows, EpisodeViewMode mode) {
        expect(rows.evaluate().length, greaterThan(1));
        final first = tester.getRect(rows.first);
        final second = tester.getRect(rows.at(1));
        if (mode == EpisodeViewMode.list) {
          expect(second.top, greaterThan(first.bottom));
        } else {
          expect(second.top, closeTo(first.top, .01));
          expect(second.left, lessThan(first.left));
        }
        if (mode == EpisodeViewMode.rail) expect(first.width, closeTo(300, .01));
        if (mode == EpisodeViewMode.grid) {
          expect(first.width, isNot(closeTo(300, .01)));
        }
      }

      for (final (mode, next) in [
        (EpisodeViewMode.list, EpisodeViewMode.grid),
        (EpisodeViewMode.grid, EpisodeViewMode.rail),
        (EpisodeViewMode.rail, EpisodeViewMode.list),
        (EpisodeViewMode.list, null),
      ]) {
        final (box, ioZone) = (await tester.runAsync(() async {
          final box = await Hive.openBox<String>(
            boxName,
            path: dir.path,
          ).timeout(const Duration(seconds: 5));
          return (box, Zone.current);
        }))!;
        final storage = _DiskLayoutStorage(box, ioZone);
        final controller = _PendingEpisodeDetails(item);
        final container = ProviderContainer(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            detailsControllerProvider(item.url).overrideWith(() => controller),
            libraryProvider.overrideWith(_EmptyLibrary.new),
            logicalDownloadStoreV2Provider.overrideWithValue(
              InMemoryLogicalDownloadStoreV2(),
            ),
            downloadsProvider.overrideWith(_EmptyDownloads.new),
            downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
          ],
        );
        try {
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp(
                locale: const Locale('ar'),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
                home: DetailsScreen(item: item),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final toggle = _projectionKey('details-episodes-toggle');
          await tester.ensureVisible(toggle);
          await tester.pumpAndSettle();
          await tester.tap(toggle);
          await tester.pump();
          // Before settling the tab transition or resolving the catalog, the
          // very first placeholder reads the saved layout from the new store.
          expect(_episodeView(tester), mode);
          expectGeometry(find.byType(EpisodeLoadingRow), mode);

          controller.response.complete(episodes);
          await tester.pumpAndSettle();
          expectGeometry(find.byType(EpisodeCard), mode);
          expect(controller.requests, 1);

          if (next != null) {
            final icon = switch (next) {
              EpisodeViewMode.list => Icons.view_list_rounded,
              EpisodeViewMode.rail => Icons.view_carousel_rounded,
              EpisodeViewMode.grid => Icons.grid_view_rounded,
            };
            await _tapProjection(
              tester,
              find.descendant(of: view, matching: find.byIcon(icon)),
            );
            expect(_episodeView(tester), next);
            await tester.runAsync(
              () => storage.lastLayoutWrite!.timeout(const Duration(seconds: 5)),
            );
            expect(box.get(EpisodeViewModeNotifier.storageKey), next.name);
          }
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          container.dispose();
          await tester.runAsync(
            () => box.close().timeout(const Duration(seconds: 5)),
          );
        }
      }
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.macOS,
      TargetPlatform.linux,
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  for (final (width, language) in [
    (1120.0, 'ar'),
    (1360.0, 'ar'),
    (1360.0, 'en'),
  ]) {
    testWidgets('wide Details List groups episode actions ($width $language)', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 960);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final cache = episodeArtworkCache ??= Directory.systemTemp.createTempSync(
        'episode-loading-artwork-',
      );
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      const secure = MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      );
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(paths, (_) async => cache.path);
      messenger.setMockMethodCallHandler(secure, (_) async => null);
      addTearDown(() {
        messenger.setMockMethodCallHandler(paths, null);
        messenger.setMockMethodCallHandler(secure, null);
      });
      await tester.runAsync(loadArabicSurfaceFonts);

      // Real episode artwork from a bundled sample; no fixture makes a remote
      // image request or downloads video bytes.
      const banner = 'https://example.test/episode-list-track.jpg';
      final image = (await tester.runAsync(() async {
        final bytes = await rootBundle.load('assets/images/anime4k_sample.jpg');
        final codec = await ui.instantiateImageCodec(
          bytes.buffer.asUint8List(),
        );
        try {
          return (await codec.getNextFrame()).image;
        } finally {
          codec.dispose();
        }
      }))!;
      for (final width in <int?>[null, 192, 576, 1408]) {
        final key = await ResizeImage.resizeIfNeeded(
          width,
          null,
          const CachedNetworkImageProvider(banner),
        ).obtainKey(ImageConfiguration.empty);
        imageCache.putIfAbsent(
          key,
          () => OneFrameImageStreamCompleter(
            SynchronousFuture(ImageInfo(image: image.clone())),
          ),
        );
        addTearDown(() => imageCache.evict(key));
      }
      image.dispose();
      final english = language == 'en';
      final item = MultimediaItem(
        title: english ? 'A voyage to the sea' : 'رحلة إلى البحر',
        url: 'https://example.test/episode-list-track',
        posterUrl: '',
        bannerUrl: banner,
        description: english
            ? 'A new journey begins.'
            : 'تبدأ رحلة جديدة إلى البحر.',
        contentType: MultimediaContentType.anime,
      );
      final episodes = [
        for (final (number, ar, en) in [
          (1, 'الرحيل', 'Departure'),
          (2, 'جسر المدينة', 'The city bridge'),
          (3, 'بعد العاصفة', 'After the storm'),
        ])
          Episode(
            name: english ? en : ar,
            serverName: 'الحلقة $number',
            url: 'episode://list-track/$number',
            season: 1,
            episode: number,
          ),
      ];
      final controller = _ListTrackDetails(item);
      late _ListTrackDownloads downloads;
      final surface = GlobalKey();
      const entry = ValueKey('open-episode-list-track');
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (context, _) => Scaffold(
              body: TextButton(
                key: entry,
                onPressed: () => item.openDetails(context),
                child: Text(item.title),
              ),
            ),
          ),
          GoRoute(
            path: '/details',
            builder: (context, state) =>
                DetailsRoute($extra: state.extra as DetailsRouteExtra?)
                    .build(context, state),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(_Storage()),
            detailsControllerProvider(item.url).overrideWith(() => controller),
            libraryProvider.overrideWith(_EmptyLibrary.new),
            episodeWatchRepositoryProvider.overrideWithValue(
              _ProjectionWatch(),
            ),
            episodeSortAscendingProvider.overrideWith(_ProjectionSort.new),
            logicalDownloadStoreV2Provider.overrideWithValue(
              InMemoryLogicalDownloadStoreV2(),
            ),
            downloadsProvider.overrideWith(_EmptyDownloads.new),
            downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
            downloadLauncherProvider.overrideWith(
              (ref) => downloads = _ListTrackDownloads(ref),
            ),
          ],
          child: RepaintBoundary(
            key: surface,
            child: MaterialApp.router(
              routerConfig: router,
              debugShowCheckedModeBanner: false,
              locale: Locale(language),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette)
                  .copyWith(platform: TargetPlatform.linux),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(entry));
      await tester.pumpAndSettle();
      final details = find.byType(DetailsScreen);
      expect(details, findsOneWidget);
      expect(controller.requests, 0);
      final screen = tester.state(details);
      final section = _projectionKey('details-episodes-toggle');
      await Scrollable.ensureVisible(tester.element(section), alignment: .15);
      await tester.pumpAndSettle();
      await _tapProjection(tester, section, pending: true);
      expect(controller.requests, 1);
      expect(_episodeView(tester), EpisodeViewMode.list);

      final pending = find.byType(EpisodeLoadingRow).first;
      final shimmer = find.descendant(
        of: pending,
        matching: find.byType(ShimmerPlaceholder),
      );
      final pendingSurface = tester.getRect(shimmer);
      final pendingCard = tester.getRect(pending);
      final rtl =
          Directionality.of(tester.element(pending)) == TextDirection.rtl;
      expect(rtl, !english);
      const actionInset = EpisodeActionChip.defaultSize / 2;
      final pendingAction = Offset(
        rtl
            ? pendingSurface.left + actionInset
            : pendingSurface.right - actionInset,
        pendingSurface.top + actionInset,
      );
      final shape = tester.widget<ShimmerPlaceholder>(shimmer).shapeBorder;
      expect(
        shape.getOuterPath(pendingSurface).contains(pendingAction),
        isTrue,
      );
      expect(find.byType(EpisodeActionChip), findsNothing);
      final shots = 'desktop-episode-track-${width.toInt()}-$language';
      await captureArabicSurface(tester, surface, '$shots-skeleton');

      controller.response.complete(episodes);
      await tester.pumpAndSettle();
      expect(find.byType(EpisodeLoadingRow), findsNothing);
      final cards = find.byType(EpisodeCard);
      expect(cards, findsNWidgets(3));
      Finder inRow(Finder card, Finder item) =>
          find.descendant(of: card, matching: item);
      Finder download(Finder card) => inRow(
        card,
        find.byTooltip(english ? 'Download episode' : 'تنزيل الحلقة'),
      );
      Finder title(Finder card) {
        final number = tester.widget<EpisodeCard>(card).episode.episode;
        return inRow(
          card,
          find.text(english ? 'Episode $number' : 'الحلقة $number'),
        );
      }

      final firstHit = tester.getRect(download(cards.first));
      final firstTitle = tester.getRect(title(cards.first));
      final gap = rtl
          ? firstTitle.left - firstHit.right
          : firstHit.left - firstTitle.right;
      await captureArabicSurface(tester, surface, '$shots-ready');
      debugPrint(
        'C38_EPISODE_TRACK $width $language direction=${rtl ? 'rtl' : 'ltr'} '
        'gap=${gap.toStringAsFixed(1)} title=${firstTitle.center.dx.toStringAsFixed(1)} '
        'download=${firstHit.center.dx.toStringAsFixed(1)} pending=${pendingAction.dx.toStringAsFixed(1)} '
        'rowY=${tester.getTopLeft(cards.first).dy.toStringAsFixed(1)}/${pendingCard.top.toStringAsFixed(1)}',
      );
      expect(
        tester.getSize(cards.first).width,
        closeTo(pendingCard.width, .01),
      );
      expect(tester.getTopLeft(cards.first).dy, closeTo(pendingCard.top, .01));
      expect(firstHit.center.dx, closeTo(pendingAction.dx, .01));
      expect(firstHit.size, const Size.square(EpisodeActionChip.defaultSize));
      expect(gap, greaterThan(0));

      await _tapProjection(tester, _projectionKey('episode-sort-toggle'));
      expect(
        tester.widget<EpisodeCard>(cards.first).episode,
        same(episodes.last),
      );
      final second = find.byKey(ValueKey(episodes[1].url));
      await _tapProjection(tester, download(second));
      final launch = downloads.launches.single;
      expect(launch.$1.url, item.url);
      expect(launch.$2, episodes[1].url);
      expect(launch.$3, same(episodes[1]));
      expect(controller.plays, isEmpty);
      final rowFocus = tester
          .widget<Focus>(
            inRow(
              second,
              find.byWidgetPredicate(
                (widget) =>
                    widget is Focus &&
                    widget.focusNode?.debugLabel == 'ep_body',
              ),
            ),
          )
          .focusNode!;
      rowFocus.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await tester.pumpAndSettle();
      expect(rowFocus.hasPrimaryFocus, isTrue);
      expect(downloads.launches.last.$3, same(episodes[1]));
      expect(controller.plays, isEmpty);
      final secondBox = tester.getRect(second);
      final wholeRowPoint = Offset(
        rtl ? secondBox.left + 12 : secondBox.right - 12,
        secondBox.center.dy,
      );
      await tester.tapAt(wholeRowPoint);
      await tester.pumpAndSettle();
      expect(controller.plays.single, same(episodes[1]));
      expect(downloads.launches, hasLength(2));
      expect(tester.state(details), same(screen));
      expect(controller.requests, 1);
      expect(tester.takeException(), isNull);
      expect(
        gap,
        lessThan(315),
        reason: 'The title and its action should read as one row.',
      );
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  }

  testWidgets(
    'wide Details keeps loading and loaded cards on matching tracks',
    (tester) async {
      tester.view.physicalSize = const Size(1360, 960);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(loadArabicSurfaceFonts);

      const boundary = ValueKey('desktop-episode-layout-capture');
      final item = MultimediaItem(
        title: 'رحلة إلى البحر',
        url: 'https://example.test/desktop-loading-episodes',
        posterUrl: '',
        description: 'تبدأ رحلة جديدة إلى البحر.',
        contentType: MultimediaContentType.anime,
      );
      final controller = _PendingEpisodeDetails(item);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(_Storage()),
            detailsControllerProvider(item.url).overrideWith(() => controller),
            libraryProvider.overrideWith(_EmptyLibrary.new),
            logicalDownloadStoreV2Provider.overrideWithValue(
              InMemoryLogicalDownloadStoreV2(),
            ),
            downloadsProvider.overrideWith(_EmptyDownloads.new),
            downloadedFilesProvider.overrideWith(_ProjectionFiles.new),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette)
                .copyWith(platform: TargetPlatform.linux),
            builder: (_, child) =>
                RepaintBoundary(key: boundary, child: child!),
            home: DetailsScreen(item: item),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final section = _projectionKey('details-episodes-toggle');
      expect(controller.requests, 0);
      await _tapProjection(tester, section, pending: true);

      final rows = _projectionKey('details-episode-loading-rows');
      final placeholders = find.descendant(
        of: rows,
        matching: find.byType(EpisodeLoadingRow),
      );
      final view = find.byType(EpisodeViewModeToggle);
      Future<void> switchMode(EpisodeViewMode mode) async {
        final icon = switch (mode) {
          EpisodeViewMode.list => Icons.view_list_rounded,
          EpisodeViewMode.rail => Icons.view_carousel_rounded,
          EpisodeViewMode.grid => Icons.grid_view_rounded,
        };
        await _tapProjection(
          tester,
          find.descendant(of: view, matching: find.byIcon(icon)),
          pending: placeholders.evaluate().isNotEmpty,
        );
        expect(_episodeView(tester), mode);
      }

      // Set a predictable scroll position for all three real RTL captures.
      await Scrollable.ensureVisible(tester.element(section), alignment: 0.15);
      await settleLoadingLayout(tester);
      expect(placeholders, findsNWidgets(10));
      final list = tester.getRect(placeholders.first);
      expect(
        tester.getTopLeft(placeholders.at(1)).dy,
        greaterThan(list.bottom),
      );
      await captureArabicSurface(tester, boundary, 'desktop-episode-list');

      await switchMode(EpisodeViewMode.rail);
      final rail = tester.getRect(placeholders.first);
      final railSecond = tester.getRect(placeholders.at(1));
      expect(rail.width, 300);
      expect(railSecond.top, closeTo(rail.top, 0.01));
      expect(rail.left - railSecond.right, closeTo(16, 0.01));
      await captureArabicSurface(tester, boundary, 'desktop-episode-rail');

      int countTopRow(Finder cards) {
        final top = tester.getTopLeft(cards.first).dy;
        return [
          for (var index = 0; index < cards.evaluate().length; index++)
            if ((tester.getTopLeft(cards.at(index)).dy - top).abs() < 0.01)
              index,
        ].length;
      }

      await switchMode(EpisodeViewMode.grid);
      expect(countTopRow(placeholders), 4);
      final grid = tester.getRect(placeholders.first);
      expect(grid.width, lessThan(list.width));
      await captureArabicSurface(tester, boundary, 'desktop-episode-grid');

      // Keep the request pending while making the actual desktop window
      // smaller. A grid based on the old width would still have four cards.
      tester.view.physicalSize = const Size(1000, 960);
      await settleLoadingLayout(tester);
      expect(countTopRow(placeholders), 3);
      await captureArabicSurface(
        tester,
        boundary,
        'desktop-episode-grid-narrow',
      );
      final narrowGrid = tester.getRect(placeholders.first);
      expect(controller.requests, 1);

      controller.response.complete([
        for (var index = 1; index <= 12; index++)
          Episode(
            name: 'الحلقة $index',
            url: 'episode://desktop-loading-episodes/$index',
            episode: index,
            season: 1,
          ),
      ]);
      await tester.pumpAndSettle();
      final cards = find.byType(EpisodeCard);
      expect(rows, findsNothing);
      expect(countTopRow(cards), 3);
      expect(tester.getRect(cards.first).left, closeTo(narrowGrid.left, 0.01));
      expect(
        tester.getSize(cards.first).width,
        closeTo(narrowGrid.width, 0.01),
      );

      tester.view.physicalSize = const Size(1360, 960);
      await tester.pumpAndSettle();
      expect(countTopRow(cards), 4);
      expect(tester.getSize(cards.first).width, closeTo(grid.width, 0.01));
      await switchMode(EpisodeViewMode.rail);
      expect(tester.getSize(cards.first).width, closeTo(rail.width, 0.01));
      expect(tester.getSize(cards.first).height, closeTo(rail.height, 0.01));
      await switchMode(EpisodeViewMode.list);
      expect(countTopRow(cards), 1);
      expect(tester.getSize(cards.first).width, closeTo(list.width, 0.01));
      expect(controller.requests, 1);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  for (final (label, type, count) in [
    ('movie', MultimediaContentType.movie, 1),
    ('single-episode anime', MultimediaContentType.anime, 1),
    ('multi-episode anime', MultimediaContentType.anime, 2),
  ]) {
    testWidgets('wide Details plays $label from its episode rows', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1360, 1050));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(resetEpisodeBrowse);
      addTearDown(() => episodeSearchQuery.value = '');
      resetEpisodeBrowse();
      episodeSearchQuery.value = '';

      final item = MultimediaItem(
        title: label,
        url: 'https://example.test/episode-controls/${type.name}/$count',
        posterUrl: '',
        contentType: type,
        episodes: [
          for (var n = 1; n <= count; n++)
            Episode(
              name: 'Episode $n',
              url: 'episode://${type.name}/$count/$n',
              season: 1,
              episode: n,
            ),
        ],
      );
      final controller = _RecordingDetailsController(item);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(_Storage()),
            logicalDownloadStoreV2Provider.overrideWithValue(
              InMemoryLogicalDownloadStoreV2(),
            ),
            libraryProvider.overrideWith(_EmptyLibrary.new),
            detailsControllerProvider(item.url).overrideWith(() => controller),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData.dark(),
            home: DetailsScreen(item: item),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _tapProjection(tester, _projectionKey('details-episodes-toggle'));

      expect(find.byType(DetailsDesktopEpisodeColumn), findsOneWidget);
      expect(find.byType(DetailsHeroPlayPill), findsNothing);
      expect(find.byType(EpisodeBrowseBar), findsOneWidget);
      expect(find.byType(EpisodeCard), findsNWidgets(count));
      for (final episode in item.episodes!) {
        await _tapProjection(tester, find.byKey(ValueKey(episode.url)));
      }
      expect(controller.plays, item.episodes!.map(same));
      expect(tester.takeException(), isNull);
    });
  }
}
