import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/download_v2/download_artwork_store_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/download_persistence_worker.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/home/presentation/widgets/continue_watching_card.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/widgets/completed_download_episode_card.dart';
import 'package:animewitcher/features/library/presentation/widgets/downloads_tab.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'manga_image_fixtures.dart';

class _FoundationPaths extends PathProviderPlatform {
  _FoundationPaths(this.root);
  final String root;
  String get support => '$root/Library/Application Support';

  @override
  Future<String?> getApplicationSupportPath() async {
    // Match path_provider_foundation's ensure-directory step, even when
    // Application Support already exists.
    await Directory(support).create(recursive: true);
    return support;
  }

  @override
  Future<String?> getApplicationDocumentsPath() async => root;
  @override
  Future<String?> getTemporaryPath() async => root;
}

class _Downloads extends DownloadsNotifier {
  _Downloads(this.row);
  final DownloadItem row;
  @override
  Future<List<DownloadItem>> build() async => [row];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'warm online session keeps artwork and opens a download before DNS recovers',
    (t) async {
      final root = Directory.systemTemp.createTempSync('aw-open-dns-');
      final paths = _FoundationPaths(root.path);
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = paths;
      final app = StorageService();
      final storedDirectory = '${paths.support}/anime4k_shaders';
      final show = MultimediaItem(
        title: 'Offline show',
        url: 'anime://saved',
        posterUrl: 'https://saved.invalid/poster.png',
        contentType: MultimediaContentType.anime,
      );
      final ep = Episode(
        name: 'Saved episode',
        episode: 1,
        url: 'episode://1',
        posterUrl: 'https://saved.invalid/episode.png',
      );
      final id = logicalDownloadIdFor(
        animeId: show.url,
        episodeKey: ep.url,
        variantKey: 'original',
      );
      final taskId = taskIdForGeneration(id, 1);
      final clip = [
        ...ascii.encode('YUV4MPEG2 W4 H4 F2:1 Ip A1:1 C420jpeg\nFRAME\n'),
        ...List<int>.filled(16, 80),
        ...List<int>.filled(8, 128),
      ];
      final video = File('${root.path}/saved.y4m')..writeAsBytesSync(clip);
      final row = DownloadItem(
        task: DownloadTaskPresentation(
          taskId: taskId,
          url: 'https://saved.invalid/video.mp4',
        ),
        status: TaskStatus.complete,
        progress: 1,
        item: show,
        episode: ep,
        timestamp: 1,
        logicalId: id.value,
        artworkMetadataVerified: true,
        trackingUrl: ep.url,
        destinationPath: video.path,
      );
      final store = HiveLogicalDownloadStoreV2();
      final owned = <String>{};
      late DownloadPersistenceWorker worker;
      await t.runAsync(() async {
        await app.init();
        configureOfflineArtworkReads();
        await app.setPlayerSetting(
          'player_anime4k_shader_dir',
          '/old-container/Library/Application Support/anime4k_shaders',
        );
        worker = await DownloadPersistenceWorker.application();
        await HiveLogicalDownloadStoreV2(worker: worker).put(
          LogicalDownloadRecordV2(
            schemaVersion: kLogicalDownloadSchemaVersionV2,
            logicalId: id,
            mediaId: show.url,
            unitKey: ep.url,
            variantKey: 'original',
            generation: 1,
            taskId: taskId,
            intent: DownloadUserIntent.active,
            destinationPath: 'saved.y4m',
            sourceDescriptor: const {},
            expectedBytes: clip.length,
            updatedAtMillis: 1,
            completedAtMillis: 1,
          ),
        );
        final art = DownloadArtworkStoreV2(
          cachedFileForUrl: (_) async => null,
          fetchBytes: (_) async => tinyMangaPng,
        );
        for (final kind in DownloadArtworkKindV2.values) {
          final file = await art.ensure(
            logicalId: id.value,
            kind: kind,
            url: show.posterUrl,
          );
          owned.add(file!.path);
        }
        await posterCacheManager.putFile(
          show.posterUrl,
          tinyMangaPng,
          fileExtension: 'png',
        );
        await CachedNetworkImageProvider.defaultCacheManager.putFile(
          ep.posterUrl!,
          tinyMangaPng,
          fileExtension: 'png',
        );
      });
      final container = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(app),
          logicalDownloadStoreV2Provider.overrideWithValue(store),
          downloadsProvider.overrideWith(() => _Downloads(row)),
          downloadProgressProvider.overrideWithValue(const {}),
        ],
      );
      final opened = <PlayerRouteExtra>[];
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => Scaffold(
              body: Column(
                children: [
                  SizedBox(
                    width: 110,
                    height: 155,
                    child: FallbackPosterImage(
                      imageUrl: show.posterUrl,
                      malId: null,
                      queueStaticPosterDecode: true,
                      placeholder: (_) => const SizedBox.shrink(),
                      errorWidget: (_) => const SizedBox.shrink(),
                    ),
                  ),
                  SizedBox(
                    width: 280,
                    height: 190,
                    child: ContinueWatchingCard(
                      historyItem: HistoryItem(
                        item: show,
                        position: 10,
                        duration: 100,
                        timestamp: 1,
                        lastEpisodeUrl: ep.url,
                        episode: ep.episode,
                        episodePosterUrl: ep.posterUrl,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          GoRoute(
            path: '/downloads',
            builder: (_, _) => const Scaffold(body: DownloadsTab()),
          ),
          GoRoute(
            path: '/player',
            name: 'player',
            builder: (_, state) {
              opened.add(state.extra! as PlayerRouteExtra);
              return const Scaffold(body: Text('Offline player'));
            },
          ),
        ],
      );
      final lookups = <Future<Object?>>[];
      var controlDone = false;
      Future<void> spin([int cycles = 18]) async {
        for (var i = 0; i < cycles; i++) {
          await t.pump(const Duration(milliseconds: 35));
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
      }

      int images() => t
          .widgetList<RawImage>(find.byType(RawImage))
          .where((w) => w.image != null)
          .length;
      try {
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(
              theme: ThemeData(platform: TargetPlatform.iOS),
              routerConfig: router,
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
            ),
          ),
        );
        await spin();
        expect(images(), 2, reason: 'online warmup');
        router.go('/downloads');
        await spin();
        imageCache.clear();
        imageCache.clearLiveImages();
        await t.runAsync(() async {
          for (var i = 0; i < 32; i++) {
            lookups.add(
              InternetAddress.lookup('offline-play-$i.invalid')
                  .then<Object?>((_) => null, onError: (Object _) => null),
            );
          }
          await Future<void>.delayed(const Duration(milliseconds: 300));
          final check = video.exists().whenComplete(() => controlDone = true);
          await expectLater(
            check.timeout(const Duration(milliseconds: 250)),
            throwsA(isA<TimeoutException>()),
          );
        });
        router.go('/');
        await spin(32);
        final home = images();
        router.go('/downloads');
        await spin();
        await t.tap(find.text('المكتملة').hitTestable());
        await spin();
        await t.tap(find.text(show.title).hitTestable());
        await spin(32);
        final downloaded = images();
        final paths = <String>{};
        for (final widget in t.widgetList<Image>(find.byType(Image))) {
          final provider = widget.image;
          final image = provider is ResizeImage
              ? provider.imageProvider
              : provider;
          if (image is FileImage) paths.add(image.file.path);
        }
        final card = find.byType(CompletedDownloadEpisodeCard);
        expect(card, findsOneWidget);
        await t.tap(card);
        await spin(46);
        final pushed = opened.isNotEmpty;
        stdout.writeln(
          'WHILE OFFLINE home=$home downloads=$downloaded opened=$pushed',
        );
        expect(
          controlDone,
          isFalse,
          reason: 'The underlying DNS queue must still be blocked',
        );
        expect([home, downloaded, pushed], [2, 2, true]);
        expect(
          paths,
          unorderedEquals(owned),
          reason:
              'Use the two private download files, not cached remote copies',
        );
        expect(opened.last.videoUrl, video.uri.toString());
        expect(opened.last.progressUrl, ep.url);
        expect(opened.last.sourceResolution, isNull);
        expect(video.existsSync(), isTrue);
        await t.runAsync(() => Future.wait(lookups));
        await spin(6);
        expect(
          app.getPlayerSetting<String>('player_anime4k_shader_dir'),
          storedDirectory,
        );
        router.pop();
        await spin();
        await t.tap(card);
        await spin();
        expect(opened.last.videoUrl, video.uri.toString());
        expect(find.text('Offline player'), findsOneWidget);
        stdout.writeln('PASS: offline downloaded playback and cached art');
      } finally {
        await t.pumpWidget(const SizedBox.shrink());
        router.dispose();
        container.dispose();
        await t.runAsync(() async {
          await Future.wait(lookups);
          await posterCacheManager.dispose();
          await CachedNetworkImageProvider.defaultCacheManager.dispose();
          await worker.close();
        });
        var closed = false;
        unawaited(Hive.close().then((_) => closed = true));
        for (var i = 0; i < 100 && !closed; i++) {
          await spin(1);
        }
        expect(closed, isTrue, reason: 'Hive teardown');
        await t.pump(const Duration(seconds: 15));
        PathProviderPlatform.instance = previous;
        root.deleteSync(recursive: true);
      }
    },
  );
}
