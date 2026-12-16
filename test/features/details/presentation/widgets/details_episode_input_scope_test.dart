import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_layout_widgets.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_card.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/memory_storage_service.dart';

class _Store extends MemoryStorageService {
  @override
  List<Map<String, dynamic>> getWatchHistory() => [];
  @override
  int getPosition(String url) => 0;
  @override
  int getEpisodePosition(
    String epUrl, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;
  @override
  int getEpisodeDuration(
    String epUrl, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;
}

class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => [];
}

class _History extends WatchHistory {
  @override
  List<HistoryItem> build() => [];
}

class _Files extends DownloadedFiles {
  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {}
}

class _Details extends DetailsController {
  _Details(this.item);
  final MultimediaItem item;

  @override
  DetailsState build(String itemUrl) => DetailsState(
    details: AsyncData(item),
    episodes: AsyncData(item.episodes!),
    item: item,
    seasonMap: {1: item.episodes!},
  );

  void publishArtwork(MultimediaItem item) {
    state = state.copyWith(item: item, details: AsyncData(item));
  }
}

void main() {
  for (final desktop in [false, true]) {
    testWidgets(
      'unrelated selection does not rebuild ${desktop ? 'desktop' : 'handset'} episode list',
      (tester) async {
        tester.view.physicalSize = desktop
            ? const Size(1140, 900)
            : const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final episodes = [
          Episode(
            name: 'أول أحداث',
            url: 'ep://sub',
            episode: 1,
            season: 1,
            dubStatus: DubStatus.subbed,
          ),
          Episode(
            name: 'الأحداث الثانية',
            url: 'ep://dub',
            episode: 2,
            season: 1,
            dubStatus: DubStatus.dubbed,
          ),
        ];
        final item = MultimediaItem(
          title: 'Anime',
          url: 'series',
          posterUrl: '',
          episodes: episodes,
        );
        final details = _Details(item);
        final container = ProviderContainer(
          overrides: [
            storageServiceProvider.overrideWithValue(_Store()),
            downloadsProvider.overrideWith(_Downloads.new),
            watchHistoryProvider.overrideWith(_History.new),
            downloadedFilesProvider.overrideWith(_Files.new),
            detailsControllerProvider(item.url).overrideWith(() => details),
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
                body: desktop
                    ? SingleChildScrollView(
                        child: DetailsDesktopEpisodeColumn(
                          parentItem: item,
                          itemUrl: item.url,
                          isMovie: false,
                        ),
                      )
                    : CustomScrollView(
                        slivers: [
                          SliverDetailsEpisodeList(
                            parentItem: item,
                            itemUrl: item.url,
                            isMovie: false,
                          ),
                        ],
                      ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(EpisodeCard), findsNWidgets(2));
        var builds = 0;
        debugOnRebuildDirtyWidget = (element, _) {
          if (element.widget is DetailsDesktopEpisodeColumn ||
              element.widget is SliverDetailsEpisodeList)
            builds++;
        };
        addTearDown(() => debugOnRebuildDirtyWidget = null);
        details.toggleEpisodeSelection(episodes.first);
        await tester.pumpAndSettle();
        details.toggleEpisodeSelection(episodes.last);
        await tester.pumpAndSettle();
        details.clearEpisodeSelection();
        await tester.pumpAndSettle();
        const baseline = bool.fromEnvironment('AW_EPISODE_LIST_INPUT_BASELINE');
        debugPrint('METRIC episode_list_rebuilds=$builds desktop=$desktop');
        expect(builds, baseline ? 3 : 0);

        builds = 0;
        final updated = item.copyWith(bannerUrl: 'new-banner.jpg');
        expect(
          updated,
          item,
          reason: 'Item equality does not cover all supplied details',
        );
        details.publishArtwork(updated);
        await tester.pumpAndSettle();
        expect(
          builds,
          0,
          reason: 'Page artwork is passed in via parentItem, not list inputs',
        );
        details.setDubStatus(DubStatus.dubbed);
        await tester.pumpAndSettle();
        expect(find.byType(EpisodeCard), findsOneWidget);
        expect(
          tester.widget<EpisodeCard>(find.byType(EpisodeCard)).episode,
          same(episodes.last),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
}
