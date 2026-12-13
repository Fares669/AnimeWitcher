import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_comments_screen.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/download_launcher.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_card.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/player/presentation/widgets/episode_watch_page.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderOpacity;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/arabic_surface_capture.dart';
import '../../../../support/memory_storage_service.dart';

class _Storage extends MemoryStorageService {
  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      settings[key] as T? ?? defaultValue;

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    settings[key] = value;
  }

  @override
  List<Map<String, dynamic>> getWatchHistory() => const [];

  @override
  int getEpisodePosition(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;

  @override
  int getEpisodeDuration(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;
}

class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => [];
}

class _Files extends DownloadedFiles {
  @override
  Map<String, File?> build() => {};

  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {}
}

class _History extends WatchHistory {
  @override
  List<HistoryItem> build() => [];
}

class _DownloadLauncher extends DownloadLauncher {
  _DownloadLauncher(super.ref);

  Episode? single;
  List<Episode>? batch;

  @override
  Future<void> launch(
    BuildContext context,
    MultimediaItem item, {
    String? episodeUrl,
    Episode? episode,
  }) async {
    single = episode;
  }

  @override
  Future<void> launchBatch(
    BuildContext context,
    MultimediaItem item,
    List<Episode> selectedEpisodes,
  ) async {
    batch = selectedEpisodes;
  }
}

class _RouteObserver extends NavigatorObserver {
  Route<dynamic>? lastPushed;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    lastPushed = route;
  }
}

/// Real episode cards and catalogue, but no network or renderer.
class _MotionDetails extends DetailsController {
  @override
  DetailsState build(String itemUrl) => const DetailsState();

  int opens = 0;
  Object? inPlaceOrigin;

  @override
  Future<void> handlePlayPress(
    BuildContext context,
    MultimediaItem details, {
    Episode? specificEpisode,
    String? overrideUrl,
  }) async {
    opens++;
    // A real source may resolve asynchronously after tapping the row.
    await Future<void>.value();
    if (!context.mounted) return;
    final page = CardFlight.route<void>(
      builder: (_) => EpisodeWatchPage(
        item: details,
        episodes: details.episodes!,
        current: specificEpisode!,
        expanded: false,
        player: const ColoredBox(
          key: ValueKey('motion-video'),
          color: Color(0xff171625),
          child: Center(
            child: Icon(
              Icons.play_arrow_rounded,
              size: 50,
              color: Colors.white,
            ),
          ),
        ),
        onPlay: (_) => inPlaceOrigin = CardFlight.take() ?? 'in-place',
      ),
    );
    await Navigator.of(context).push(page);
  }
}

void main() {
  testWidgets('episode motion: only the tapped card grows and returns in RTL', (
    tester,
  ) async {
    await tester.runAsync(loadArabicSurfaceFonts);
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final list = [
      for (final (number, name) in [
        (1, 'البداية'),
        (2, 'الرحلة'),
        (3, 'العودة'),
      ])
        Episode(episode: number, name: name, url: 'series|ep-$number'),
    ];
    final item = MultimediaItem(
      title: 'مدينة النجوم',
      url: 'show://series',
      posterUrl: '',
      episodes: list,
    );
    late _MotionDetails launcher;
    const capture = ValueKey('card-motion-screen');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          downloadsProvider.overrideWith(_Downloads.new),
          downloadedFilesProvider.overrideWith(_Files.new),
          watchHistoryProvider.overrideWith(_History.new),
          detailsControllerProvider.overrideWith2(
            (_) => launcher = _MotionDetails(),
          ),
        ],
        child: RepaintBoundary(
          key: capture,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette)
                .copyWith(platform: TargetPlatform.iOS),
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              appBar: AppBar(title: Text(item.title)),
              body: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  for (final ep in list)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: EpisodeCard(
                        key: ValueKey(ep.url),
                        episode: ep,
                        parentItem: item,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final selected = find.byKey(ValueKey(list[1].url));
    final origin = tester.getRect(selected);
    final clipFinder = find.byKey(const ValueKey('card-flight-clip'));
    Rect flightRect() {
      final clip = tester.widget<ClipRRect>(clipFinder);
      return clip.clipper!.getClip(tester.getSize(clipFinder)).outerRect;
    }

    double sourceOpacity(Episode episode) {
      final anchor = find.descendant(
        of: find.byKey(ValueKey(episode.url)),
        matching: find.byType(CardFlightSource),
      );
      return tester.renderObject<RenderOpacity>(anchor).opacity;
    }

    expect(sourceOpacity(list[1]), 1);
    await captureArabicSurface(tester, capture, '01-episode-list');
    await tester.tap(selected);
    await tester.idle();
    await tester.pump();
    expect(launcher.opens, 1);
    // Flutter measures the new route offstage before the first painted tick.
    await tester.pump();
    expect(clipFinder, findsOneWidget);
    expect(flightRect(), origin);
    const videoKey = ValueKey('motion-video');
    final video = tester.element(find.byKey(videoKey));
    await tester.pump(const Duration(milliseconds: 150));
    final opening = flightRect();
    final lift = find.byKey(const ValueKey('card-flight-lift'));
    final liftedOpacity = tester.renderObject<RenderOpacity>(lift).opacity;
    expect(liftedOpacity, inExclusiveRange(0, 1));
    expect(sourceOpacity(list[1]), 0);
    expect(sourceOpacity(list.first), 1);
    expect(sourceOpacity(list.last), 1);
    expect(opening.width, greaterThan(origin.width));
    expect(opening.height, greaterThan(origin.height));
    expect(opening.height, lessThan(874));
    await captureArabicSurface(tester, capture, '02-episode-enter');
    await tester.pumpAndSettle();
    expect(tester.element(find.byKey(videoKey)), same(video));
    await captureArabicSurface(tester, capture, '03-episode-open');
    await tester.tap(find.byKey(ValueKey(episodeSelectionKey(list.first))));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(launcher.inPlaceOrigin, 'in-place');
    expect(launcher.opens, 1);
    Navigator.of(video).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 125));
    expect(flightRect().left, closeTo(opening.left, .02));
    expect(flightRect().bottom, closeTo(opening.bottom, .02));
    expect(sourceOpacity(list[1]), 0);
    expect(
      tester.renderObject<RenderOpacity>(lift).opacity,
      closeTo(liftedOpacity, .005),
    );
    expect(sourceOpacity(list.first), 1);
    await captureArabicSurface(tester, capture, '04-episode-return');
    await tester.pumpAndSettle();
    expect(tester.getRect(selected), origin);
    expect(sourceOpacity(list[1]), 1);
    expect(clipFinder, findsNothing);
    expect(lift, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the status band follows the raw inset on portrait phones only', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    const statuses = [
      (TargetPlatform.iOS, Size(402, 874), false, true),
      (TargetPlatform.android, Size(402, 874), false, true),
      (TargetPlatform.iOS, Size(874, 402), false, false),
      (TargetPlatform.iOS, Size(768, 1024), false, false),
      (TargetPlatform.linux, Size(402, 874), false, false),
      (TargetPlatform.iOS, Size(402, 874), true, false),
    ];
    const band = ValueKey('watch-player-status-band');
    const video = ValueKey('watch-player-test-video');
    final theme = AppTheme.createPaletteTheme(AppTheme.oceanPalette);
    final item = MultimediaItem(title: 'Anime', url: 'anime', posterUrl: '');

    try {
      for (final (platform, size, expanded, hasBand) in statuses) {
        debugDefaultTargetPlatformOverride = platform;
        tester.view.physicalSize = size;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [storageServiceProvider.overrideWithValue(_Storage())],
            child: MaterialApp(
              theme: theme,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              home: MediaQuery(
                data: MediaQueryData(
                  size: size,
                  viewPadding: const EdgeInsets.only(top: 47),
                ),
                child: EpisodeWatchPage(
                  item: item,
                  episodes: const [],
                  current: null,
                  expanded: expanded,
                  player: const ColoredBox(key: video, color: Colors.white),
                  onPlay: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final status = find.byKey(band);
        expect(status, hasBand ? findsOneWidget : findsNothing);
        expect(tester.getTopLeft(find.byKey(video)).dy, hasBand ? 47 : 0);
        if (hasBand) {
          expect(tester.getSize(status), Size(size.width, 47));
          final color = tester.widget<ColoredBox>(
            find.descendant(of: status, matching: find.byType(ColoredBox)),
          );
          expect(color.color, theme.scaffoldBackgroundColor);
        }
      }
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('the watch page keeps its player while selecting and expanding', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // Two variants can use the same watch URL and must still have distinct
    // selection targets and a single current row.
    final first = Episode(
      episode: 1,
      name: 'بداية',
      url: 'anime|episode-1',
      dubStatus: DubStatus.subbed,
    );
    final dubbed = first.copyWith(
      name: 'بداية مدبلجة',
      dubStatus: DubStatus.dubbed,
    );
    final next = Episode(
      episode: 2,
      season: 2,
      name: 'الرحلة',
      url: 'anime|episode-2',
    );
    final episodes = [first, dubbed, next];
    final item = MultimediaItem(
      title: 'مدينة النجوم',
      url: 'https://animewitcher.com/watch/anime',
      provider: 'AnimeWitcher',
      posterUrl: '',
      episodes: episodes,
    );
    late _DownloadLauncher download;
    final observer = _RouteObserver();
    final expanded = ValueNotifier(false);
    final active = ValueNotifier((first, first.dubStatus));
    addTearDown(expanded.dispose);
    addTearDown(active.dispose);
    const playerKey = ValueKey('player-surface');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_Storage()),
          downloadsProvider.overrideWith(_Downloads.new),
          downloadedFilesProvider.overrideWith(_Files.new),
          watchHistoryProvider.overrideWith(_History.new),
          downloadLauncherProvider.overrideWith(
            (ref) => download = _DownloadLauncher(ref),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
          navigatorObservers: [observer],
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ListenableBuilder(
            listenable: Listenable.merge([expanded, active]),
            builder: (_, _) => EpisodeWatchPage(
              item: item,
              episodes: episodes,
              current: active.value.$1,
              expanded: expanded.value,
              onPlay: (episode) => active.value = (episode, episode.dubStatus),
              player: const ColoredBox(key: playerKey, color: Colors.black),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Finder row(Episode episode) =>
        find.byKey(ValueKey(episodeSelectionKey(episode)));

    expect(find.text('مدينة النجوم'), findsOneWidget);
    expect(find.text('حلقة 1: بداية'), findsOneWidget);
    expect(tester.widget<EpisodeCard>(row(first)).isCurrent, isTrue);
    expect(tester.widget<EpisodeCard>(row(dubbed)).isCurrent, isFalse);

    final sort = find.byKey(const ValueKey('watch-episode-sort-toggle'));
    final episodesHeading = find.text('الحلقات');
    expect(
      tester.getCenter(sort).dx,
      lessThan(tester.getCenter(episodesHeading).dx),
    );
    final surfaceBeforeSort = tester.element(find.byKey(playerKey));
    final ref = ProviderScope.containerOf(tester.element(sort));
    final details = detailsControllerProvider(detailsControllerKey(item));
    expect(ref.read(details).isAscending, isTrue);
    expect(
      tester.widgetList<EpisodeCard>(find.byType(EpisodeCard)).first.episode,
      same(first),
    );
    await tester.tap(sort);
    await tester.pumpAndSettle();
    expect(
      tester.widgetList<EpisodeCard>(find.byType(EpisodeCard)).first.episode,
      same(next),
    );
    expect(tester.widget<EpisodeCard>(row(first)).isCurrent, isTrue);
    expect(tester.element(find.byKey(playerKey)), same(surfaceBeforeSort));
    expect(ref.read(details).isAscending, isFalse);
    await tester.tap(sort);
    await tester.pumpAndSettle();
    expect(ref.read(details).isAscending, isTrue);

    final heading = find.byKey(const ValueKey('watch-episode-heading'));
    final downloadButton = find.descendant(
      of: heading,
      matching: find.byTooltip('تنزيل الحلقة'),
    );
    final commentsButton = find.descendant(
      of: heading,
      matching: find.byTooltip('تعليقات الحلقة'),
    );
    final animeName = tester.getRect(find.text('مدينة النجوم'));
    final downloadRect = tester.getRect(downloadButton);
    final commentsRect = tester.getRect(commentsButton);
    expect(downloadRect.center.dy, closeTo(animeName.center.dy, 0.5));
    expect(downloadRect.right, lessThan(animeName.right));
    expect(commentsRect.center.dx, closeTo(downloadRect.center.dx, 0.5));
    expect(commentsRect.top, greaterThanOrEqualTo(downloadRect.bottom));
    expect(
      find.descendant(of: heading, matching: find.text('تنزيل')),
      findsNothing,
    );
    expect(
      find.descendant(of: heading, matching: find.text('تعليقات الحلقة')),
      findsNothing,
    );
    await tester.tap(downloadButton);
    expect(download.single, same(first));

    await tester.tap(commentsButton);
    final commentsRoute = observer.lastPushed! as MaterialPageRoute<void>;
    final comments = commentsRoute.builder(
      tester.element(commentsButton),
    ) as AnimeWitcherCommentsScreen;
    expect(
      comments.target.collectionPath,
      'anime_list/anime/episodes/episode-1/comments',
    );
    commentsRoute.navigator!.removeRoute(commentsRoute);
    await tester.pumpAndSettle();

    await tester.tapAt(tester.getRect(row(dubbed)).center);
    await tester.pumpAndSettle();
    expect(find.text('حلقة 1: بداية مدبلجة'), findsOneWidget);
    expect(tester.widget<EpisodeCard>(row(first)).isCurrent, isFalse);
    expect(tester.widget<EpisodeCard>(row(dubbed)).isCurrent, isTrue);

    final surface = tester.element(find.byKey(playerKey));
    final inlineHeight = tester.getSize(find.byKey(playerKey)).height;
    await tester.longPress(row(first));
    await tester.pumpAndSettle();
    Finder episodeScroll() => find
        .descendant(
          of: find.byType(CustomScrollView),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      row(next),
      120,
      scrollable: episodeScroll(),
    );
    await tester.pumpAndSettle();
    await tester.tap(row(next));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('batch-download-episodes')));
    expect(download.batch, [first, next]);
    expect(active.value.$1, same(dubbed));

    expanded.value = true;
    await tester.pumpAndSettle();
    expect(find.byType(EpisodeCard), findsNothing);
    expect(tester.element(find.byKey(playerKey)), same(surface));
    expect(
      tester.getSize(find.byKey(playerKey)).height,
      greaterThan(inlineHeight),
    );
    expanded.value = false;
    await tester.pumpAndSettle();
    expect(tester.element(find.byKey(playerKey)), same(surface));
    await tester.scrollUntilVisible(
      row(next),
      120,
      scrollable: episodeScroll(),
    );
    expect(tester.widget<EpisodeCard>(row(next)).selection?.selected, isTrue);
    await tester.scrollUntilVisible(
      row(first),
      -120,
      scrollable: episodeScroll(),
    );
    expect(tester.widget<EpisodeCard>(row(first)).selection?.selected, isTrue);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
