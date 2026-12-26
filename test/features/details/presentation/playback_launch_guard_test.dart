import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/extensions/providers/witanime_transport.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/providers/episode_sort_provider.dart';

import '../../../support/widget_completion.dart';

import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/playback_launcher.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_action_chip.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/home/presentation/widgets/continue_watching_card.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_screen.dart';
import 'package:animewitcher/features/library/presentation/widgets/downloads_tab.dart';
import 'package:animewitcher/features/library/presentation/widgets/completed_download_episode_card.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/loading_dialog.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:dio/dio.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Settings extends PlayerSettingsNotifier {
  _Settings(this.pending);
  final Future<PlayerSettings> pending;
  @override
  Future<PlayerSettings> build() => pending;
}

class _History extends WatchHistory {
  _History(this.pending);
  final Future<void> pending;
  int calls = 0;
  final opened = <(String?, int?, int?)>[];

  @override
  List<HistoryItem> build() => const [];
  @override
  Future<void> recordOpened(
    MultimediaItem item, {
    String? lastEpisodeUrl,
    int? season,
    int? episode,
    String? episodeTitle,
    String? episodeServerName,
    String? episodeServerNumber,
    String? episodePosterUrl,
  }) {
    calls++;
    opened.add((lastEpisodeUrl, season, episode));
    return pending;
  }
}

class _Files extends DownloadedFiles {
  _Files(
    this.pending, {
    this.requireEpisode = false,
    this.requireArchiveLookup,
  });
  final String? requireArchiveLookup;
  final archiveLookupUrls = <String?>[];
  final bool requireEpisode;
  int sourceLookups = 0;
  final Future<File?> pending;
  int calls = 0;
  @override
  Map<String, File?> build() => const {};
  @override
  Future<File?> resolveFile(
    MultimediaItem item, {
    Episode? episode,
    String? logicalId,
  }) {
    calls++;
    if (requireArchiveLookup != null) {
      archiveLookupUrls.add(episode?.url);
      if (episode?.url != requireArchiveLookup) return Future.value(null);
    }
    if (requireEpisode && episode == null) return Future.value(null);
    return pending;
  }

  @override
  Future<File?> resolveFileForTrackingUrl(
    String trackingUrl, {
    required MultimediaItem item,
    Episode? episode,
  }) {
    return resolveFile(item, episode: episode);
  }
}

class _ResumeArchive extends Fake implements LogicalDownloadStoreV2 {
  final store = InMemoryLogicalDownloadStoreV2();
  Future<List<LogicalDownloadRecordV2>> Function(int read)? onRead;
  int reads = 0;

  @override
  Future<List<LogicalDownloadRecordV2>> all() {
    final read = ++reads;
    return onRead?.call(read) ?? store.all();
  }
}

Future<File> _saveResumeRecord(
  WidgetTester tester,
  _ResumeArchive archive,
  MultimediaItem item,
  Episode episode,
) async {
  final saved = await tester.runAsync(() async {
    final root = await Directory.systemTemp.createTemp('aw-resume-preflight-');
    addTearDown(() => root.delete(recursive: true));
    const bytes = [0, 0, 0, 12, 102, 116, 121, 112, 105, 115, 111, 109];
    final file = await File('${root.path}/episode.mp4').writeAsBytes(bytes);
    final id = logicalDownloadIdFor(
      animeId: item.url,
      episodeKey: episode.url,
      variantKey: 'fixture',
    );
    await archive.store.put(
      LogicalDownloadRecordV2(
        schemaVersion: kLogicalDownloadSchemaVersionV2,
        logicalId: id,
        mediaId: item.url,
        unitKey: episode.url,
        variantKey: 'fixture',
        generation: 1,
        taskId: taskIdForGeneration(id, 1),
        intent: DownloadUserIntent.active,
        destinationPath: file.path,
        sourceDescriptor: {'providerId': item.provider},
        updatedAtMillis: 1,
        expectedBytes: bytes.length,
        completedAtMillis: 1,
      ),
    );
    return file;
  });
  return saved!;
}

class _PlayerPushes extends NavigatorObserver {
  int count = 0;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route.settings.name == 'player') count++;
  }
}

final _item = MultimediaItem(
  title: 'Saved show',
  url: 'show://saved',
  posterUrl: '',
);
Episode _episode(int number) =>
    Episode(name: 'Saved episode', url: 'episode://$number', episode: number);

class _SavedCatalogue extends MultimediaItem {
  _SavedCatalogue()
    : super(
        title: _item.title,
        url: _item.url,
        posterUrl: _item.posterUrl,
        episodes: [_episode(1), _episode(2), _episode(3)],
      );

  int reads = 0;

  @override
  List<Episode>? get episodes {
    reads++;
    return super.episodes;
  }
}

class _Notifications extends NotificationService {
  int errors = 0;
  final messages = <String>[];
  @override
  void showError(
    String message, {
    String? title,
    IconData? icon,
    Duration duration = NotificationService.defaultDuration,
  }) {
    errors++;
    messages.add(message);
  }
}

class _Downloads extends DownloadsNotifier {
  _Downloads(this.rows);
  final Future<List<DownloadItem>> rows;
  final removedIds = <String>[];
  @override
  Future<List<DownloadItem>> build() => rows;
  @override
  Future<void> removeDownload(DownloadItem item) async =>
      removedIds.add(item.id);
}

class _Sort extends EpisodeSortAscendingNotifier {
  @override
  bool build() => true;
}

class _GeneralSettings extends GeneralSettingsNotifier {
  _GeneralSettings(this.auto);
  final bool auto;
  @override
  GeneralSettings build() => GeneralSettings(autoSelectStreamSource: auto);
}

class _Details extends DetailsController {
  @override
  DetailsState build(String itemUrl) => DetailsState(details: AsyncData(_item));
}

class _Extensions extends ExtensionManager {
  _Extensions(this.provider);
  final AnimeWitcherProvider provider;
  @override
  List<AnimeWitcherProvider> build() => [provider];
}

class _Provider extends AnimeWitcherProvider {
  final sources = Completer<List<StreamResult>>();
  final catalog = Completer<List<Episode>>();
  final catalogRequests = <String>[];
  final sourceRequests = <String>[];

  @override
  String get packageName => 'test.playback';
  @override
  String get name => 'Playback test';
  @override
  String get mainUrl => 'https://example.test';
  @override
  String get version => '1';
  @override
  List<String> get languages => const ['ar'];
  @override
  Set<ProviderType> get supportedTypes => const {ProviderType.anime};
  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => const {};
  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async => const [];
  @override
  Future<MultimediaItem> getDetails(String url) async => _item;
  @override
  Future<List<Episode>> getEpisodes(String url) {
    catalogRequests.add(url);
    return catalog.future;
  }

  @override
  Future<List<StreamResult>> loadStreamSources(String url) {
    sourceRequests.add(url);
    return sources.future;
  }
  @override
  Future<List<StreamResult>> loadStreams(String url) async => const [];
}

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root;
  @override
  Future<String?> getTemporaryPath() async => root;
}

class _Harness {
  _Harness({
    Future<PlayerSettings>? settings,
    Future<void>? history,
    Future<File?>? file,
    Widget? home,
    List<DownloadItem>? rows,
    Future<List<DownloadItem>>? pendingRows,
    bool requireEpisode = false,
    String? requireArchiveLookup,
    LogicalDownloadStoreV2? archiveStore,
    AnimeWitcherProvider? provider,
    bool auto = true,
    bool tv = false,
  }) {
    files = _Files(
      file ?? Future.value(File('/tmp/saved.mp4')),
      requireEpisode: requireEpisode,
      requireArchiveLookup: requireArchiveLookup,
    );
    watchHistory = _History(history ?? Future.value());
    container = ProviderContainer(
      overrides: [
        playerSettingsProvider.overrideWith(
          () => _Settings(settings ?? Future.value(const PlayerSettings())),
        ),
        watchHistoryProvider.overrideWith(() => watchHistory),
        notificationServiceProvider.overrideWith((ref) {
          ref.onDispose(notifications.clearToasts);
          return notifications;
        }),
        if (archiveStore == null)
          downloadedFilesProvider.overrideWith(() => files)
        else
          logicalDownloadStoreV2Provider.overrideWithValue(archiveStore),
        detailsControllerProvider(_item.url).overrideWith(_Details.new),
        downloadsProvider.overrideWith(
          () => _Downloads(pendingRows ?? Future.value(rows ?? const [])),
        ),
        if (rows != null) downloadProgressProvider.overrideWithValue(const {}),
        if (rows != null) episodeSortAscendingProvider.overrideWith(_Sort.new),
        if (provider != null) ...[
          activeProviderProvider.overrideWithValue(provider),
          deviceProfileProvider.overrideWithValue(
            AsyncData(DeviceProfile(isTv: tv)),
          ),
          extensionManagerProvider.overrideWith(() => _Extensions(provider)),
          generalSettingsProvider.overrideWith(() => _GeneralSettings(auto)),
        ],
      ],
    );
    router = GoRouter(
      observers: [pushes],
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) {
            origin = context;
            return Scaffold(body: home ?? const Text('Saved downloads'));
          },
        ),
        GoRoute(
          path: '/player',
          name: 'player',
          builder: (context, state) {
            opened = state.extra! as PlayerRouteExtra;
            return const Scaffold(body: Text('Saved player'));
          },
        ),
        GoRoute(
          path: '/other',
          builder: (context, state) => const Scaffold(body: Text('Other page')),
        ),
      ],
    );
  }
  late final ProviderContainer container;
  late final GoRouter router;
  late final _Files files;
  late final _History watchHistory;
  final pushes = _PlayerPushes();
  final notifications = _Notifications();
  late BuildContext origin;
  PlayerRouteExtra? opened;

  Future<void> mount(
    WidgetTester tester, {
    Locale locale = const Locale('ar'),
  }) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          routerConfig: router,
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> play(int episode, {bool direct = true}) => container
      .read(playbackLauncherProvider)
      .play(
        origin,
        direct ? '/tmp/saved$episode.mp4' : _episode(episode).url,
        baseItem: _item,
        episode: _episode(episode),
      );

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    router.dispose();
    container.dispose();
  }
}

class _WitanimeTestTransport implements WitanimeTransport {
  @override
  void close({bool force = false}) {}

  @override
  Future<String> fetchHtml(
    Uri uri, {
    CancelToken? cancelToken,
    String operation = 'catalog',
  }) async => '<main></main>';

  @override
  Future<WitanimeHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
    bool followRedirects = true,
    bool inspectMedia = false,
    CancelToken? cancelToken,
    String operation = 'get',
  }) async {
    if (uri.path == '/watch/sample/2') {
      return const WitanimeHttpResponse(
        statusCode: 200,
        body: '<meta name="csrf-token" content="csrf-1">',
      );
    }
    if (uri.path == '/watch/download-gate/tok-gofile') {
      return const WitanimeHttpResponse(
        statusCode: 302,
        body: '',
        headers: {
          'location': ['https://gofile.io/d/episode2'],
        },
      );
    }
    if (uri.host == 'api.gofile.io' && uri.path == '/contents/episode2') {
      return const WitanimeHttpResponse(
        statusCode: 200,
        body:
            '{"status":"ok","data":{"type":"file","name":"ep2.mp4",'
            '"link":"https://store1.gofile.io/download/file/ep2.mp4"}}',
      );
    }
    return const WitanimeHttpResponse(statusCode: 404, body: '');
  }

  @override
  Future<WitanimeHttpResponse> post(
    Uri uri, {
    Object? body,
    Map<String, String> headers = const {},
    bool followRedirects = true,
    CancelToken? cancelToken,
    String operation = 'post',
  }) async {
    if (uri.path == '/watch/sample/2/sources') {
      return const WitanimeHttpResponse(
        statusCode: 200,
        body:
            '{"players":{"FHD":[{"label":"DirectStream","token":"tok-direct"}]},'
            '"downloads":{"FHD":[{"label":"GoFile","token":"tok-gofile"}]}}',
      );
    }
    if (uri.path == '/watch/download-source/tok-gofile') {
      return const WitanimeHttpResponse(statusCode: 200, body: '{"ok":true}');
    }
    if (uri.host == 'api.gofile.io' && uri.path == '/accounts') {
      return const WitanimeHttpResponse(
        statusCode: 200,
        body: '{"status":"ok","data":{"token":"guest-token"}}',
      );
    }
    return const WitanimeHttpResponse(statusCode: 404, body: '');
  }
}

// Verify the user can tap the actual playback surface, not the callback's
// identity: CardFlight intentionally wraps playback before it opens a route.
Finder _downloadPlaybackSurface(String id) => find
    .descendant(
      of: find.byKey(ValueKey(id)),
      matching: find.byElementPredicate((element) {
        final widget = element.widget;
        return widget is InkWell &&
            widget.onTap != null &&
            element.findAncestorWidgetOfExactType<EpisodeActionChip>() == null;
      }),
    )
    .hitTestable();

void main() {
  testWidgets(
    'Witanime reports unavailable playback without opening the site',
    (tester) async {
      final app = _Harness(
        provider: WitanimeProvider((_, {cancelToken}) async => '<main></main>'),
        file: Future.value(null),
      );
      await app.mount(tester);
      final item = MultimediaItem(
        title: 'Sample',
        url: 'https://witanime.site/anime/sample',
        posterUrl: '',
        provider: WitanimeProvider.id,
      );
      final launcher = app.container.read(playbackLauncherProvider);
      final refused = launcher.play(
        app.origin,
        'https://witanime.site/watch/different/2',
        baseItem: item,
      );
      await tester.pumpAndSettle();
      await refused;
      expect(find.text('فتح الموقع'), findsNothing);
      expect(app.notifications.errors, 1);

      final play = launcher.play(
        app.origin,
        'https://witanime.site/watch/sample/2/?ref=app#top',
        baseItem: item,
      );
      await tester.pumpAndSettle();
      await play;
      expect(find.text('فتح الموقع'), findsNothing);
      expect(app.notifications.errors, 2);
      expect(app.pushes.count, 0);
      expect(app.watchHistory.calls, 0);
      await app.dispose(tester);
    },
  );

  testWidgets('Witanime starts GoFile extraction before the player is ready', (
    tester,
  ) async {
    final transport = _WitanimeTestTransport();
    final provider = WitanimeProvider.withTransport(transport);
    final app = _Harness(
      provider: provider,
      file: Future.value(null),
      auto: false,
      settings: Completer<PlayerSettings>().future,
    );
    await app.mount(tester);
    final item = MultimediaItem(
      title: 'Sample',
      url: 'https://witanime.site/anime/sample',
      posterUrl: '',
      provider: WitanimeProvider.id,
      episodes: [
        Episode(
          name: 'الحلقة 2',
          url: 'https://witanime.site/watch/sample/2',
          episode: 2,
        ),
      ],
    );
    final launcher = app.container.read(playbackLauncherProvider);
    final play = launcher.play(
      app.origin,
      'https://witanime.site/watch/sample/2',
      baseItem: item,
    );
    await tester.pumpAndSettle();
    expect(find.text('DirectStream'), findsOneWidget);
    await tester.tap(find.text('GoFile (download)'));
    await tester.pumpAndSettle();
    expect(app.pushes.count, 1);
    final selected = app.opened!.selectedSource!;
    expect(selected.requiresResolution, isTrue);
    final streams = await app.opened!.sourceResolution!;
    expect(
      streams.single.url,
      'https://store1.gofile.io/download/file/ep2.mp4',
    );
    expect(streams.single.headers?['Cookie'], 'accountToken=guest-token');
    expect(app.watchHistory.calls, 1);
    app.router.pop();
    await tester.pumpAndSettle();
    await play;
    await app.dispose(tester);
  });

  testWidgets(
    'repeated episode launches while settings wait open one player and unlock on pop',
    (tester) async {
      final settings = Completer<PlayerSettings>();
      final app = _Harness(settings: settings.future);
      await app.mount(tester);
      final requests = [
        for (var episode = 1; episode <= 12; episode++) app.play(episode),
      ];
      await tester.pump();
      expect(app.pushes.count, 0);
      settings.complete(const PlayerSettings());
      await tester.pumpAndSettle();
      expect(app.pushes.count, 1);
      expect(app.opened?.episode?.episode, 1);
      app.router.pop();
      await tester.pumpAndSettle();
      await Future.wait(requests);
      final next = app.play(2);
      await tester.pumpAndSettle();
      expect(app.pushes.count, 2);
      app.router.pop();
      await tester.pumpAndSettle();
      await next;
      await app.dispose(tester);
    },
  );

  testWidgets(
    'stalled downloaded-file resolution is single-flight across episode taps',
    (tester) async {
      final file = Completer<File?>();
      final app = _Harness(file: file.future);
      await app.mount(tester);
      final requests = [
        for (var episode = 1; episode <= 12; episode++)
          app.play(episode, direct: false),
      ];
      await tester.pump();
      expect(app.files.calls, 1);
      file.complete(File('/tmp/saved.mp4'));
      await tester.pumpAndSettle();
      expect(app.pushes.count, 1);
      app.router.pop();
      await tester.pumpAndSettle();
      await Future.wait(requests);
      await app.dispose(tester);
    },
  );

  testWidgets(
    'local player opens while optional history recording remains stalled',
    (tester) async {
      final history = Completer<void>();
      final app = _Harness(history: history.future);
      await app.mount(tester);
      final request = app.play(1);
      await tester.pumpAndSettle();
      expect(app.pushes.count, 1);
      expect(app.watchHistory.calls, 1);
      history.complete();
      await tester.pumpAndSettle();
      app.router.pop();
      await tester.pumpAndSettle();
      await request;
      await app.dispose(tester);
    },
  );

  testWidgets(
    'pending launch is dropped when another route covers its origin',
    (tester) async {
      final settings = Completer<PlayerSettings>();
      final app = _Harness(settings: settings.future);
      await app.mount(tester);
      final request = app.play(1);
      unawaited(app.router.push('/other'));
      await tester.pumpAndSettle();
      settings.complete(const PlayerSettings());
      await tester.pumpAndSettle();
      expect(app.pushes.count, 0);
      expect(find.text('Other page'), findsOneWidget);
      app.router.pop();
      await tester.pumpAndSettle();
      await request;
      await app.dispose(tester);
    },
  );
  testWidgets(
    'timed-out local preflight unlocks and cannot push on later completion',
    (tester) async {
      final file = Completer<File?>();
      final app = _Harness(file: file.future);
      await app.mount(tester);
      var completed = false;
      final first = app.play(1, direct: false).then((_) => completed = true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 11));
      expect(completed, isTrue);
      expect(app.notifications.errors, 1);
      expect(app.pushes.count, 0);
      final second = app.play(2);
      await tester.pumpAndSettle();
      expect(app.pushes.count, 1);
      file.complete(File('/tmp/late.mp4'));
      await tester.pumpAndSettle();
      expect(app.pushes.count, 1);
      app.router.pop();
      await tester.pumpAndSettle();
      await Future.wait([first, second]);
      await app.dispose(tester);
    },
  );
  testWidgets(
    'distinct completed taps skip rejected preparation and unlock on Back',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final file = Completer<File?>();
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('aw-launch-ui-'),
      ))!;
      final originalPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      await tester.runAsync(
        () => DefaultCacheManager().getFileFromCache('playback-guard-cache'),
      );
      addTearDown(() async {
        PathProviderPlatform.instance = originalPaths;
        await root.delete(recursive: true);
      });
      final catalogues = [_SavedCatalogue(), _SavedCatalogue()];
      final rows = [
        for (var episode = 1; episode <= 2; episode++)
          DownloadItem(
            task: DownloadTaskPresentation(
              taskId: 'saved-$episode',
              url: 'https://cdn.test/$episode.mp4',
            ),
            status: TaskStatus.complete,
            progress: 1,
            item: catalogues[episode - 1],
            episode: _episode(episode),
            timestamp: episode,
          ),
      ];
      final app = _Harness(
        file: file.future,
        rows: rows,
        home: const DownloadsTab(),
      );
      await app.mount(tester);
      await tester.tap(find.text('المكتملة'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Saved show'));
      await tester.pumpAndSettle();
      final cards = tester
          .widgetList<CompletedDownloadEpisodeCard>(
            find.byType(CompletedDownloadEpisodeCard),
          )
          .toList();
      expect(cards, hasLength(2));
      for (final widget
          in tester
              .widgetList<FutureBuilder<File?>>(
                find.byWidgetPredicate(
                  (widget) => widget is FutureBuilder<File?>,
                ),
              )
              .toList()) {
        if (widget.future != null) {
          await pumpUntilFuture(tester, widget.future!, 'saved artwork lookup');
        }
      }
      final before = catalogues.map((catalogue) => catalogue.reads).toList();
      await tester.tap(_downloadPlaybackSurface(rows.first.id));
      await tester.pump();
      expect(catalogues.first.reads - before.first, 1);
      expect(app.files.calls, 1);
      await tester.tap(_downloadPlaybackSurface(rows.last.id));
      await tester.pump();
      expect(catalogues.last.reads, before.last);
      expect(app.files.calls, 1);
      expect(app.pushes.count, 0);

      file.complete(File('/tmp/saved.mp4'));
      await tester.pumpAndSettle();
      expect(app.pushes.count, 1);
      expect(app.opened?.episode?.episode, 1);
      expect(app.opened?.item.episodes?.map((episode) => episode.episode), [
        1,
        2,
        3,
      ]);

      app.router.pop();
      await tester.pumpAndSettle();
      await tester.tap(_downloadPlaybackSurface(rows.last.id));
      await tester.pumpAndSettle();
      expect(catalogues.last.reads - before.last, 1);
      expect(app.files.calls, 2);
      expect(app.pushes.count, 2);
      expect(app.opened?.episode?.episode, 2);

      app.router.pop();
      await tester.pumpAndSettle();
      await app.dispose(tester);
    },
  );

  testWidgets('throwing download preparation unlocks without a lookup', (
    tester,
  ) async {
    final app = _Harness();
    await app.mount(tester);
    final launcher = app.container.read(playbackLauncherProvider);
    var resolves = 0;
    Future<String?> resolve() async {
      resolves++;
      return '/tmp/saved.mp4';
    }

    await expectLater(
      launcher.playDownloaded(
        app.origin,
        '/tmp/saved.mp4',
        prepareBaseItem: () => throw StateError('Invalid prepared catalogue'),
        resolveUrl: resolve,
      ),
      throwsStateError,
    );
    expect(resolves, 0);
    expect(app.pushes.count, 0);

    final repeat = launcher.playDownloaded(
      app.origin,
      '/tmp/saved.mp4',
      prepareBaseItem: () => _item,
      resolveUrl: resolve,
    );
    await tester.pumpAndSettle();
    expect(resolves, 1);
    expect(app.pushes.count, 1);
    app.router.pop();
    await tester.pumpAndSettle();
    await repeat;
    await app.dispose(tester);
  });

  testWidgets(
    'known downloaded episode keeps its identity when details catalog is absent',
    (tester) async {
      final provider = _Provider();
      final app = _Harness(requireEpisode: true, provider: provider);
      await app.mount(tester);
      final request = app.container
          .read(detailsControllerProvider(_item.url).notifier)
          .handlePlayPress(app.origin, _item, specificEpisode: _episode(2));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(app.pushes.count, 1);
      expect(app.opened?.episode?.episode, 2);
      app.router.pop();
      await tester.pumpAndSettle();
      await request;
      await app.dispose(tester);
    },
  );

  for (final tv in [false, true]) {
    testWidgets(
      'startup server route owns auto lookup only for the episode page (tv=$tv)',
      (tester) async {
        final provider = _Provider();
        final app = _Harness(
          provider: provider,
          file: Future.value(null),
          tv: tv,
        );
        await app.mount(tester);
        final episode = _episode(1);
        final item = _item.copyWith(
          contentType: MultimediaContentType.anime,
          provider: provider.packageName,
          episodes: [episode],
        );
        final request = app.container
            .read(playbackLauncherProvider)
            .play(app.origin, episode.url, baseItem: item, episode: episode);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(app.pushes.count, tv ? 0 : 1);
        expect(find.byType(LoadingDialog), tv ? findsOneWidget : findsNothing);
        provider.sources.complete(const [
          StreamResult(url: 'https://cdn.test/video.mp4', source: 'PD'),
        ]);
        await tester.pumpAndSettle();
        expect(app.pushes.count, 1);
        expect(app.opened?.autoSelectEpisodeSource, !tv);
        expect(app.opened?.selectedSource?.source, tv ? 'PD' : null);
        expect(app.opened?.episode, same(episode));
        expect(
          app.container.read(generalSettingsProvider).autoSelectStreamSource,
          isTrue,
        );
        app.router.pop();
        await tester.pumpAndSettle();
        await request;
        await app.dispose(tester);
      },
    );
  }

  testWidgets(
    'online automatic picker can wait longer than local preflight and restore origin',
    (tester) async {
      final provider = _Provider();
      final app = _Harness(provider: provider, file: Future.value(null));
      await app.mount(tester);
      final request = app.play(1, direct: false);
      await pumpUntil(
        tester,
        () => find.byType(LoadingDialog).evaluate().isNotEmpty,
        'automatic source loading',
      );
      expect(find.byType(LoadingDialog), findsOneWidget);
      await tester.pump(const Duration(seconds: 11));
      provider.sources.complete(const [
        StreamResult(
          url: 'https://cdn.test/video.mp4',
          source: 'PD',
          quality: '1080',
        ),
      ]);
      await tester.pumpAndSettle();
      expect(app.pushes.count, 1);
      app.router.pop();
      await tester.pumpAndSettle();
      await request;
      await app.dispose(tester);
    },
  );

  testWidgets(
    'timed-out explicit download resolver never removes a later missing result',
    (tester) async {
      final file = Completer<String?>();
      final app = _Harness();
      await app.mount(tester);
      var removals = 0;
      final request = app.container
          .read(playbackLauncherProvider)
          .play(
            app.origin,
            'episode://1',
            baseItem: _item,
            episode: _episode(1),
            resolveUrl: () => file.future,
            onMissingFile: () async {
              removals++;
            },
          );
      await tester.pump();
      await tester.pump(const Duration(seconds: 11));
      await request;
      expect(removals, 0);
      file.complete(null);
      await tester.pumpAndSettle();
      expect(removals, 0);
      expect(app.pushes.count, 0);
      await app.dispose(tester);
    },
  );
  testWidgets(
    'manual source picker selection restores current origin before push',
    (tester) async {
      final provider = _Provider();
      provider.sources.complete(const [
        StreamResult(
          url: 'https://cdn.test/video.mp4',
          source: 'PD',
          quality: '1080',
        ),
      ]);
      final app = _Harness(
        provider: provider,
        file: Future.value(null),
        auto: false,
      );
      await app.mount(tester);
      final request = app.play(1, direct: false);
      await pumpUntil(
        tester,
        () => find.text('PD').evaluate().isNotEmpty,
        'manual source row',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('PD'));
      await tester.pumpAndSettle();
      expect(app.pushes.count, 1);
      expect(app.opened?.selectedSource?.source, 'PD');
      app.router.pop();
      await tester.pumpAndSettle();
      await request;
      await app.dispose(tester);
    },
  );

  testWidgets(
    'cancelled source picker releases guard for a later local launch',
    (tester) async {
      final provider = _Provider();
      provider.sources.complete(const [
        StreamResult(url: 'https://cdn.test/video.mp4', source: 'PD'),
      ]);
      final app = _Harness(
        provider: provider,
        file: Future.value(null),
        auto: false,
      );
      await app.mount(tester);
      final first = app.play(1, direct: false);
      await pumpUntil(
        tester,
        () => find.text('PD').evaluate().isNotEmpty,
        'manual source row',
      );
      Navigator.of(app.origin, rootNavigator: true).pop();
      await tester.pumpAndSettle();
      await first;
      expect(app.pushes.count, 0);
      final second = app.play(2);
      await tester.pumpAndSettle();
      expect(app.pushes.count, 1);
      app.router.pop();
      await tester.pumpAndSettle();
      await second;
      await app.dispose(tester);
    },
  );

  testWidgets('failed local preflight releases guard after error', (
    tester,
  ) async {
    final file = Completer<File?>();
    final app = _Harness(file: file.future);
    await app.mount(tester);
    Object? failure;
    final first = app.play(1, direct: false).catchError((Object error) {
      failure = error;
    });
    await tester.pump();
    file.completeError(StateError('local read failed'));
    await tester.pump();
    await first;
    expect(failure, isA<StateError>());
    final second = app.play(2);
    await tester.pumpAndSettle();
    expect(app.pushes.count, 1);
    app.router.pop();
    await tester.pumpAndSettle();
    await second;
    await app.dispose(tester);
  });

  testWidgets(
    'external player fallback retains guard until internal route closes',
    (tester) async {
      final app = _Harness(
        settings: Future.value(
          const PlayerSettings(preferredPlayer: 'unknown-player'),
        ),
      );
      await app.mount(tester);
      final first = app.play(1);
      await tester.pumpAndSettle();
      expect(app.pushes.count, 1);
      await app.play(2);
      expect(app.pushes.count, 1);
      app.router.pop();
      await tester.pumpAndSettle();
      await first;
      final second = app.play(2);
      await tester.pumpAndSettle();
      expect(app.pushes.count, 2);
      app.router.pop();
      await tester.pumpAndSettle();
      await second;
      await app.dispose(tester);
    },
  );
  for (final local in [false, true]) {
    testWidgets(
      'Continue Watching reuses cached season without a duplicate (local=$local)',
      (t) async {
        final provider = _Provider();
        final first = _episode(1)
            .copyWith(season: 1, dubStatus: DubStatus.subbed);
        final second = _episode(2)
            .copyWith(season: 1, dubStatus: DubStatus.subbed);
        final catalog = [first, second];
        final item = _item.copyWith(
          contentType: MultimediaContentType.anime,
          provider: provider.packageName,
          episodes: catalog,
        );
        final history = HistoryItem(
          item: item,
          timestamp: 1,
          position: 15,
          duration: 100,
          lastEpisodeUrl: first.url,
          episode: first.episode,
        );
        final app = _Harness(
          provider: provider,
          file: Future.value(local ? File('/tmp/saved.mp4') : null),
          home: Align(
            alignment: Alignment.topCenter,
            child: ContinueWatchingCard(historyItem: history),
          ),
        );
        provider.sources.complete([
          const StreamResult(url: 'https://video.test/1.mp4', source: 'Test'),
        ]);
        await app.mount(t);
        await t.tap(find.byType(ContinueWatchingCard));
        await t.pumpAndSettle();
        expect(app.pushes.count, 1);
        expect(app.opened!.item.episodes, catalog);
        expect(app.opened!.episode, same(first));
        expect(app.opened!.progressUrl, first.url);
        expect(app.watchHistory.calls, 1);
        app.router.pop();
        await t.pumpAndSettle();
        await app.dispose(t);
      },
    );
  }

  testWidgets(
    'Continue Watching opens after one normalized same-key archive miss',
    (t) async {
      final provider = _Provider();
      final episode = _episode(7).copyWith(season: 2);
      final item = _item.copyWith(
        contentType: MultimediaContentType.anime,
        provider: provider.packageName,
        episodes: [episode.copyWith(url: 'episode://season-1/7', season: 1), episode],
      );
      final bookmark = HistoryItem(
        item: item,
        timestamp: 1,
        position: 42000,
        duration: 1200000,
        lastEpisodeUrl: '  ${episode.url}  ',
        season: episode.season,
        episode: episode.episode,
      );
      final first = Completer<List<LogicalDownloadRecordV2>>();
      final duplicate = Completer<List<LogicalDownloadRecordV2>>();
      final archive = _ResumeArchive();
      final app = _Harness(
        provider: provider,
        archiveStore: archive,
        home: Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            height: 160,
            child: ContinueWatchingCard(historyItem: bookmark),
          ),
        ),
      );
      await app.mount(t);
      final card = find.byType(ContinueWatchingCard);
      final original = t.element(card);
      final baseline = archive.reads;
      archive.onRead = (read) => switch (read - baseline) {
        1 => first.future,
        2 => duplicate.future,
        _ => archive.store.all(),
      };
      try {
        await t.tap(card);
        await t.pump();
        expect(archive.reads - baseline, 1);
        expect(app.pushes.count, 0);
        await t.tap(card);
        await t.pump();
        expect(archive.reads - baseline, 1);

        first.complete(const []);
        await t.pump();
        await t.pump(const Duration(milliseconds: 650));
        debugPrint(
          'RESUME_PREFLIGHT C31 reads=${archive.reads - baseline} '
          'held=${!duplicate.isCompleted} pushes=${app.pushes.count}',
        );
        expect(duplicate.isCompleted, isFalse);
        expect(
          app.pushes.count,
          1,
          reason: 'One completed negative lookup should not wait for a repeat',
        );
        expect(archive.reads - baseline, 1);
        expect(app.opened?.episode, same(episode));
        expect(app.opened?.videoUrl, episode.url);
        expect(app.opened?.progressUrl, episode.url);
        expect(app.opened?.autoSelectEpisodeSource, isTrue);
        final expectedOpen = (episode.url, 2, 7);
        expect(app.watchHistory.opened, [expectedOpen]);

        app.router.pop();
        await t.pumpAndSettle();
        expect(card.hitTestable(), findsOneWidget);
        expect(t.element(card), same(original));
        expect(t.widget<ContinueWatchingCard>(card).historyItem.position, 42000);

        // A failed read is not a cache miss. This user action still produces
        // an error without launching or silently falling back to the network.
        archive.onRead = (_) => Future.error(StateError('archive unavailable'));
        final beforeError = archive.reads;
        await t.tap(card);
        await t.pumpAndSettle();
        expect(archive.reads - beforeError, 1);
        expect(app.pushes.count, 1);
        expect(app.notifications.messages, [
          'تعذّر استئناف المشاهدة. حاول مرة أخرى.',
        ]);
        expect(app.watchHistory.opened, [expectedOpen]);

        // A true later tap must revalidate the now present exact local file,
        // not inherit the previous launch's miss or its failed-read result.
        archive.onRead = null;
        final localFile = await _saveResumeRecord(t, archive, item, episode);
        final beforeRetry = archive.reads;
        await t.tap(card);
        await pumpUntil(t, () => app.pushes.count == 2, 'verified local resume');
        expect(archive.reads - beforeRetry, 1);
        expect(Uri.parse(app.opened!.videoUrl).toFilePath(), localFile.path);
        expect(app.opened?.progressUrl, episode.url);
        expect(app.opened?.episode, same(episode));
        expect(app.opened?.autoSelectEpisodeSource, isFalse);
        expect(app.watchHistory.opened, [expectedOpen, expectedOpen]);
        expect(provider.catalogRequests, isEmpty);
        expect(provider.sourceRequests, isEmpty);
        app.router.pop();
        await t.pumpAndSettle();
      } finally {
        if (!first.isCompleted) first.complete(const []);
        if (!duplicate.isCompleted) duplicate.complete(const []);
        await t.pump();
        await app.dispose(t);
      }
    },
  );

  testWidgets(
    'Continue Watching still probes a catalogue key mapped from a legacy bookmark',
    (t) async {
      final provider = _Provider();
      final episode = _episode(7).copyWith(season: 2);
      provider.catalog.complete([episode.copyWith(season: 1), episode]);
      final item = _item.copyWith(
        contentType: MultimediaContentType.anime,
        provider: provider.packageName,
      );
      final archive = _ResumeArchive();
      final localFile = await _saveResumeRecord(t, archive, item, episode);
      final app = _Harness(
        provider: provider,
        archiveStore: archive,
        home: Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            height: 160,
            child: ContinueWatchingCard(
              historyItem: HistoryItem(
                item: item,
                timestamp: 1,
                position: 42000,
                duration: 1200000,
                lastEpisodeUrl: '  ',
                season: 2,
                episode: 7,
              ),
            ),
          ),
        ),
      );
      try {
        await app.mount(t);
        final baseline = archive.reads;
        await t.tap(find.byType(ContinueWatchingCard));
        await pumpUntil(t, () => app.pushes.count == 1, 'mapped local resume');
        expect(provider.catalogRequests, [item.url]);
        expect(archive.reads - baseline, 1);
        expect(Uri.parse(app.opened!.videoUrl).toFilePath(), localFile.path);
        expect(app.opened?.progressUrl, episode.url);
        expect(app.opened?.episode, same(episode));
        expect(provider.sourceRequests, isEmpty);
        app.router.pop();
        await t.pumpAndSettle();
      } finally {
        await app.dispose(t);
      }
    },
  );

  testWidgets(
    'Continue Watching card opens the same saved episode list as Downloads',
    (tester) async {
      final item = MultimediaItem(
        title: 'Saved show',
        url: 'https://witanime.site/anime/sample',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
        provider: WitanimeProvider.id,
      );
      String episodeUrl(int number) =>
          'https://witanime.site/watch/sample/$number';
      Episode savedEpisode(int number) =>
          _episode(number).copyWith(url: episodeUrl(number));
      final downloadedItem = item.copyWith(tmdbId: 42);
      final history = HistoryItem(
        item: item,
        timestamp: 1,
        position: 25,
        duration: 100,
        lastEpisodeUrl: episodeUrl(2),
        episode: 2,
        season: 1,
      );
      final selected = savedEpisode(2)
          .copyWith(name: 'Local episode 2', season: 1);
      DownloadItem row(
        String id,
        Episode episode, {
        MultimediaItem? work,
        TaskStatus status = TaskStatus.complete,
        DownloadMediaKind mediaKind = DownloadMediaKind.videoEpisode,
      }) => DownloadItem(
        task: DownloadTaskPresentation(taskId: id, url: 'https://cdn.test/$id.mp4'),
        status: status,
        progress: status == TaskStatus.complete ? 1 : .5,
        item: work ?? downloadedItem,
        episode: episode,
        trackingUrl: episode.url,
        mediaKind: mediaKind,
        timestamp: 1,
      );
      final first = savedEpisode(1).copyWith(season: 1);
      final laterSeason = savedEpisode(3).copyWith(season: 2);
      final rows = [
        row(
          'wrong-provider-same-episode',
          selected.copyWith(name: 'Wrong'),
          work: downloadedItem.copyWith(provider: 'other-provider'),
        ),
        row('later-season', laterSeason),
        row('picked', selected),
        row(
          'wrong-provider',
          savedEpisode(4),
          work: downloadedItem.copyWith(provider: 'other-provider'),
        ),
        row(
          'other-show',
          savedEpisode(5),
          work: MultimediaItem(
            title: 'Other',
            url: 'show://other',
            posterUrl: '',
            provider: item.provider,
          ),
        ),
        row('pending', savedEpisode(6), status: TaskStatus.running),
        row(
          'manga',
          savedEpisode(7),
          mediaKind: DownloadMediaKind.mangaChapter,
        ),
        row('first', first),
        row('duplicate', first),
      ];
      var networkCalls = 0;
      final provider = WitanimeProvider((_, {cancelToken}) async {
        networkCalls++;
        throw StateError('Offline launch contacted Witanime');
      });
      final app = _Harness(
        provider: provider,
        rows: rows,
        home: Align(
          alignment: Alignment.topCenter,
          child: ContinueWatchingCard(historyItem: history),
        ),
      );
      await app.mount(tester);
      await tester.tap(find.byType(ContinueWatchingCard));
      await tester.pumpAndSettle();
      expect(app.pushes.count, 1);
      expect(app.files.calls, 1);
      expect(Uri.parse(app.opened!.videoUrl).toFilePath(), '/tmp/saved.mp4');
      expect(networkCalls, 0);
      expect(app.opened?.progressUrl, episodeUrl(2));
      expect(app.opened?.episode?.name, 'Local episode 2');
      expect(app.opened?.item.episodes?.map((e) => e.url), [
        episodeUrl(1),
        episodeUrl(2),
        episodeUrl(3),
      ]);

      app.router.pop();
      await tester.pumpAndSettle();
      await app.dispose(tester);
    },
  );

  testWidgets(
    'a stalled Downloads catalogue does not block the verified local file',
    (tester) async {
      final downloads = Completer<List<DownloadItem>>();
      final app = _Harness(pendingRows: downloads.future);
      await app.mount(tester);
      final history = HistoryItem(
        item: _item,
        timestamp: 1,
        position: 25,
        duration: 100,
        lastEpisodeUrl: 'episode://2',
        episode: 2,
        season: 1,
      );
      final request = app.container
          .read(playbackLauncherProvider)
          .playFromContinueWatching(app.origin, history);
      await tester.pump();
      expect(app.pushes.count, 0);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(app.pushes.count, 1);
      expect(app.opened?.progressUrl, 'episode://2');
      expect(app.opened?.item.episodes?.single.url, 'episode://2');

      downloads.complete(const []);
      app.router.pop();
      await tester.pumpAndSettle();
      await request;
      await app.dispose(tester);
    },
  );

  DownloadItem catalogueRow(String id, MultimediaItem media, Episode ep) =>
      DownloadItem(
        task: DownloadTaskPresentation(taskId: id, url: 'https://cdn.test/$id.mp4'),
        status: TaskStatus.complete,
        progress: 1,
        item: media,
        episode: ep,
        trackingUrl: ep.url,
        timestamp: ep.episode,
      );

  for (final scenario in [
    'no archive projection',
    'stale season first',
    'stale audio edition',
    'exact archived enrichment',
    'legacy bookmark',
  ]) {
    testWidgets('local Resume keeps episode identity with $scenario', (t) async {
      final provider = _Provider();
      final resumed = _episode(7).copyWith(
        name: 'جسر المدينة',
        season: 2,
        dubStatus: DubStatus.dubbed,
      );
      final earlierSeason = resumed.copyWith(
        name: 'عودة القطار',
        season: 1,
        dubStatus: DubStatus.subbed,
      );
      final otherEdition = resumed.copyWith(
        name: 'نسخة مترجمة',
        dubStatus: DubStatus.subbed,
      );
      final richer = resumed.copyWith(name: 'جسر المدينة الطويل');
      final legacy = scenario == 'legacy bookmark';
      final item = _item.copyWith(
        title: 'مدينة النجوم',
        contentType: MultimediaContentType.anime,
        provider: provider.packageName,
        episodes: legacy ? null : [earlierSeason, resumed],
      );
      final rows = switch (scenario) {
        'stale season first' => [
          catalogueRow('earlier-season', item, earlierSeason),
          catalogueRow('exact-enriched', item, richer),
        ],
        'stale audio edition' => [catalogueRow('other-audio', item, otherEdition)],
        'exact archived enrichment' || 'legacy bookmark' => [
          catalogueRow('exact-enriched', item, richer),
        ],
        _ => <DownloadItem>[],
      };
      final expected = switch (scenario) {
        'stale season first' ||
        'exact archived enrichment' ||
        'legacy bookmark' => richer,
        _ => resumed,
      };
      final archive = _ResumeArchive();
      // This fixture has one byte-verified local file for the shared provider
      // key. It judges the route and history metadata, not media provenance.
      final file = await _saveResumeRecord(t, archive, item, resumed);
      final history = HistoryItem(
        item: item,
        timestamp: 1,
        position: 42000,
        duration: 1200000,
        lastEpisodeUrl: resumed.url,
        season: legacy ? null : 2,
        episode: 7,
      );
      final app = _Harness(
        provider: provider,
        archiveStore: archive,
        rows: rows,
        home: Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            height: 160,
            child: ContinueWatchingCard(historyItem: history),
          ),
        ),
      );
      try {
        await app.mount(t);
        final card = find.byType(ContinueWatchingCard);
        final origin = t.element(card);
        final baseline = archive.reads;
        await t.tap(card);
        await pumpUntil(t, () => app.pushes.count == 1, 'positive local resume');
        final extra = app.opened!;
        final episode = extra.episode!;
        final fileMatched = Uri.parse(extra.videoUrl).toFilePath() == file.path;
        debugPrint(
          'C33_LOCAL_RESUME $scenario '
          'fileMatched=$fileMatched progress=${extra.progressUrl} '
          'season=${episode.season} episode=${episode.episode} dub=${episode.dubStatus.name} '
          'history=${app.watchHistory.opened}',
        );
        expect(fileMatched, isTrue);
        expect(extra.progressUrl, resumed.url);
        expect(extra.item.url, item.url);
        expect(archive.reads - baseline, 1);
        expect(provider.catalogRequests, isEmpty);
        expect(provider.sourceRequests, isEmpty);
        expect(app.notifications.errors, 0);
        expect(
          (episode.season, episode.episode, episode.dubStatus, episode.name),
          (2, 7, DubStatus.dubbed, expected.name),
        );
        expect(app.watchHistory.opened, [(resumed.url, 2, 7)]);
        expect(
          extra.item.episodes?.where(
            (row) => row.url == resumed.url &&
                row.season == 2 && row.episode == 7 &&
                row.dubStatus == DubStatus.dubbed,
          ),
          hasLength(1),
        );
        app.router.pop();
        await t.pumpAndSettle();
        expect(card.hitTestable(), findsOneWidget);
        expect(t.element(card), same(origin));
        expect(t.widget<ContinueWatchingCard>(card).historyItem.position, 42000);
      } finally {
        await app.dispose(t);
      }
    });
  }

  Future<_Harness> launchLocalFromHistory(
    WidgetTester t,
    MultimediaItem item,
    Episode episode,
    List<DownloadItem> rows,
  ) async {
    final history = HistoryItem(
      item: item,
      timestamp: 1,
      position: 15,
      duration: 100,
      lastEpisodeUrl: episode.url,
      episode: episode.episode,
      episodeTitle: episode.name,
      season: 1,
    );
    final app = _Harness(
      rows: rows,
      home: Align(
        alignment: Alignment.topCenter,
        child: ContinueWatchingCard(historyItem: history),
      ),
    );
    await app.mount(t);
    await t.tap(find.byType(ContinueWatchingCard));
    await t.pumpAndSettle();
    expect(app.pushes.count, 1);
    expect(app.opened?.progressUrl, episode.url);
    return app;
  }

  Future<void> closeLocalFromHistory(WidgetTester t, _Harness app) async {
    app.router.pop();
    await t.pumpAndSettle();
    await app.dispose(t);
  }

  testWidgets(
    'UI670 local resume keeps a sibling saved before the same work obtained a TMDB ID',
    (t) async {
      final earlier = _item.copyWith(contentType: MultimediaContentType.series);
      final enriched = earlier.copyWith(tmdbId: 256);
      final resumed = _episode(2);
      final app = await launchLocalFromHistory(t, enriched, resumed, [
        catalogueRow('earlier-legacy', earlier, _episode(1)),
        catalogueRow('tracked-enriched', enriched, resumed),
      ]);
      expect(app.opened?.item.episodes?.map((row) => row.url), [
        'episode://1',
        'episode://2',
      ]);
      await closeLocalFromHistory(t, app);
    },
  );

  testWidgets(
    'UI671 a recycled catalogue URL cannot override a conflicting explicit work ID',
    (t) async {
      final right = _item.copyWith(
        contentType: MultimediaContentType.series,
        tmdbId: 200,
        title: 'Identified saved work',
      );
      final other = right.copyWith(
        tmdbId: 400,
        title: 'Other work recycled at same URL',
      );
      final target = _episode(2).copyWith(name: 'Tracked correct episode');
      final app = await launchLocalFromHistory(t, right, target, [
        catalogueRow(
          'unrelated-current',
          other,
          target.copyWith(name: 'Foreign stale episode'),
        ),
        catalogueRow('right-current', right, target),
        catalogueRow('unrelated-sibling', other, _episode(7)),
      ]);
      expect(app.opened?.item.tmdbId, 200);
      expect(app.opened?.episode?.name, target.name);
      expect(app.opened?.item.episodes?.single.url, target.url);
      await closeLocalFromHistory(t, app);
    },
  );

  testWidgets(
    'UI672 an explicit same IMDb identity connects offline siblings across catalogue URL migration',
    (t) async {
      final old = MultimediaItem(
        title: 'Old IMDb URL',
        url: 'show://old-provider-route',
        posterUrl: '',
        contentType: MultimediaContentType.series,
        imdbId: 'tt221331',
      );
      final migrated = old.copyWith(
        title: 'New IMDb URL',
        url: 'show://moved-provider-route',
      );
      final target = _episode(2);
      final app = await launchLocalFromHistory(t, migrated, target, [
        catalogueRow('migrated-old', old, _episode(1)),
        catalogueRow('migrated-new', migrated, target),
      ]);
      expect(app.opened?.item.episodes?.map((row) => row.url), [
        'episode://1',
        'episode://2',
      ]);
      await closeLocalFromHistory(t, app);
    },
  );

  Future<_Harness> mountArchiveFiles(
    WidgetTester t,
    Future<File?> result, {
    List<DownloadItem>? rows,
    Future<PlayerSettings>? settings,
    String? requireArchiveLookup,
  }) async {
    t.view.physicalSize = const Size(1000, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final root = (await t.runAsync(
      () => Directory.systemTemp.createTemp('aw-archive-file-mock-'),
    ))!;
    final original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    addTearDown(() async {
      PathProviderPlatform.instance = original;
      await root.delete(recursive: true);
    });
    final app = _Harness(
      file: result,
      settings: settings,
      rows:
          rows ??
          [
            catalogueRow('missing-saved-item', _item, _episode(1)),
            catalogueRow('separate-saved-item', _item, _episode(2)),
          ],
      requireArchiveLookup: requireArchiveLookup,
      home: const DownloadsTab(),
    );
    await app.mount(t);
    await t.tap(find.text('المكتملة').hitTestable());
    await t.pumpAndSettle();
    await t.tap(find.text('Saved show').hitTestable());
    await t.pumpAndSettle();
    return app;
  }

  testWidgets(
    'swiping off Completed retires its open and permits a fresh distinct tap',
    (t) async {
      final media = _item.copyWith(contentType: MultimediaContentType.series);
      final a = _episode(1).copyWith(season: 2);
      final b = _episode(2).copyWith(season: 2);
      final archive = _ResumeArchive();
      await _saveResumeRecord(t, archive, media, a);
      final expected = await _saveResumeRecord(t, archive, media, b);
      final snapshot = await archive.store.all();
      final oldRead = Completer<List<LogicalDownloadRecordV2>>();
      final freshRead = Completer<List<LogicalDownloadRecordV2>>();
      final app = _Harness(
        archiveStore: archive,
        rows: [
          catalogueRow('departed-episode', media, a),
          catalogueRow('deliberate-episode', media, b),
        ],
        home: const DownloadsScreen(),
      );
      try {
        t.view.physicalSize = const Size(428, 926);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        await app.mount(t);
        final l10n = AppLocalizations.of(
          t.element(find.byType(DownloadsScreen)),
        )!;
        final tabView = find.byType(TabBarView);
        final tabs = t.widget<TabBarView>(tabView).controller!;
        await t.tap(find.text(l10n.downloadsTabCompleted).hitTestable());
        await t.pumpAndSettle();
        await t.tap(find.text(media.title).hitTestable());
        await t.pumpAndSettle();

        final baseline = archive.reads;
        archive.onRead = (read) => switch (read - baseline) {
          1 => oldRead.future,
          2 => freshRead.future,
          _ => archive.store.all(),
        };
        await t.tap(_downloadPlaybackSurface('departed-episode').hitTestable());
        await t.pump();
        expect(archive.reads - baseline, 1);
        await t.fling(tabView, const Offset(-360, 0), 1400);
        await t.pumpAndSettle();
        expect(tabs.index, 0);

        await t.tap(find.text(l10n.downloadsTabCompleted).hitTestable());
        await t.pumpAndSettle();
        final fresh = _downloadPlaybackSurface(
          'deliberate-episode',
        ).hitTestable();
        await t.tap(fresh);
        await t.pump();
        expect(archive.reads - baseline, 2);
        expect(oldRead.isCompleted, isFalse);
        expect(app.pushes.count, 0);

        // A's failure arrives while B owns the slot. The old finalizer must
        // neither toast over this new visit nor unlock B.
        oldRead.completeError(const FileSystemException('old archive lookup'));
        await t.pump();
        expect(app.notifications.messages, isEmpty);
        expect(app.watchHistory.opened, isEmpty);
        await t.tap(fresh);
        await t.pump();
        expect(archive.reads - baseline, 2);
        freshRead.complete(snapshot);
        await pumpUntil(t, () => app.pushes.count == 1, 'fresh archived episode');
        expect(app.opened?.episode, b);
        expect(app.opened?.progressUrl, b.url);
        expect(Uri.parse(app.opened!.videoUrl).toFilePath(), expected.path);
        expect(app.watchHistory.opened, [(b.url, 2, 2)]);
        app.router.pop();
        await t.pumpAndSettle();
        expect(fresh, findsOneWidget);
        expect(
          (app.container.read(downloadsProvider.notifier) as _Downloads)
              .removedIds,
          isEmpty,
        );
        expect(t.takeException(), isNull);
      } finally {
        if (!oldRead.isCompleted) oldRead.complete(snapshot);
        if (!freshRead.isCompleted) freshRead.complete(snapshot);
        await t.pump();
        await app.dispose(t);
        await t.pump(const Duration(seconds: 10));
      }
    },
  );

  testWidgets(
    'leaving Completed after lookup still retires the launch before settings',
    (t) async {
      final settings = Completer<PlayerSettings>();
      final app = await mountArchiveFiles(
        t,
        Future.value(File('/tmp/saved.mp4')),
        settings: settings.future,
      );
      try {
        final row = _downloadPlaybackSurface('missing-saved-item').hitTestable();
        final outgoing = t.element(row);
        final l10n = AppLocalizations.of(outgoing)!;
        final before = app.files.calls;
        await t.tap(row);
        await t.pump();
        expect(app.files.calls - before, 1);
        expect(app.container.read(playerSettingsProvider).isLoading, isTrue);
        await t.tap(find.text(l10n.downloads).hitTestable());
        await t.pump(const Duration(milliseconds: 16));
        expect(outgoing.mounted, isTrue);
        settings.complete(const PlayerSettings());
        await t.pump();
        await t.pumpAndSettle();
        expect(app.pushes.count, 0);
        expect(app.watchHistory.opened, isEmpty);
        expect(app.notifications.messages, isEmpty);
        expect(t.takeException(), isNull);
      } finally {
        if (!settings.isCompleted) settings.complete(const PlayerSettings());
        await app.dispose(t);
        await t.pump(const Duration(seconds: 10));
      }
    },
  );

  for (final (fault, language) in [
    ('size mismatch', 'ar'),
    ('missing file', 'en'),
    ('unmatched durable record', 'en'),
  ]) {
    testWidgets(
      'Completed keeps the selected record after a local $fault and retries',
      (t) async {
        final root = (await t.runAsync(
          () => Directory.systemTemp.createTemp('aw-archive-real-integrity-'),
        ))!;
        final previousPaths = PathProviderPlatform.instance;
        PathProviderPlatform.instance = _Paths(root.path);
        final file = File('${root.path}/episode.mp4');
        const validBytes = <int>[
          0,
          0,
          0,
          12,
          102,
          116,
          121,
          112,
          105,
          115,
          111,
          109,
        ];
        final sourceEpisode = _episode(1).copyWith(season: 2);
        const tracking = 'episode://saved-origin-key';
        final logical = logicalDownloadIdFor(
          animeId: _item.url,
          episodeKey: tracking,
          variantKey: 'fixture',
        );
        final record = LogicalDownloadRecordV2(
          schemaVersion: kLogicalDownloadSchemaVersionV2,
          logicalId: logical,
          mediaId: _item.url,
          unitKey: tracking,
          variantKey: 'fixture',
          generation: 1,
          taskId: taskIdForGeneration(logical, 1),
          intent: DownloadUserIntent.active,
          destinationPath: file.path,
          sourceDescriptor: const {},
          updatedAtMillis: 1,
          expectedBytes: validBytes.length,
          completedAtMillis: 1,
        );
        final store = InMemoryLogicalDownloadStoreV2();
        await t.runAsync(() async {
          await file.writeAsBytes(validBytes);
          await store.put(record);
        });
        final row = DownloadItem(
          task: DownloadTaskPresentation(
            taskId: record.taskId,
            url: 'https://downloads.invalid/fixture.mp4',
          ),
          status: TaskStatus.complete,
          progress: 1,
          item: _item,
          episode: sourceEpisode,
          timestamp: 1,
          logicalId: logical.value,
          trackingUrl: tracking,
          destinationPath: file.path,
        );
        final app = _Harness(
          rows: [row],
          archiveStore: store,
          home: const DownloadsScreen(),
        );
        try {
          t.view.physicalSize = const Size(430, 940);
          t.view.devicePixelRatio = 1;
          addTearDown(t.view.reset);
          await app.mount(t, locale: Locale(language));
          final l10n = AppLocalizations.of(
            t.element(find.byType(DownloadsScreen)),
          )!;
          await t.tap(find.text(l10n.downloadsTabCompleted).hitTestable());
          await t.pumpAndSettle();
          await t.tap(find.text('Saved show').hitTestable());
          await t.pumpAndSettle();
          final surface = _downloadPlaybackSurface(row.id);
          expect(surface.hitTestable(), findsOneWidget);
          // Change the file or metadata after the UI has published Complete.
          final changedBytes = validBytes.take(8).toList();
          switch (fault) {
            case 'size mismatch':
              await t.runAsync(() => file.writeAsBytes(changedBytes));
            case 'missing file':
              await t.runAsync(file.delete);
            case 'unmatched durable record':
              await store.remove(logical);
          }
          await t.tap(surface.hitTestable());
          await pumpUntil(
            t,
            () => app.notifications.messages.isNotEmpty,
            'unplayable archive feedback',
          );
          final downloads =
              app.container.read(downloadsProvider.notifier) as _Downloads;
          final contents = await t.runAsync(() async {
            return await file.exists() ? await file.readAsBytes() : null;
          });
          debugPrint(
            'C22_ARCHIVE_OPEN $fault bytes=${contents?.length} '
            'removals=${downloads.removedIds.length} launches=${app.pushes.count} '
            'message=${app.notifications.messages.single}',
          );
          expect(contents, switch (fault) {
            'size mismatch' => changedBytes,
            'missing file' => isNull,
            _ => validBytes,
          });
          expect(downloads.removedIds, isEmpty);
          expect(app.pushes.count, 0);
          expect(app.watchHistory.calls, 0);
          expect(app.notifications.messages, [
            language == 'en'
                ? 'Could not open the saved file. Try again.'
                : 'تعذّر فتح الملف المحفوظ. حاول مجددًا.',
          ]);
          expect(surface.hitTestable(), findsOneWidget);
          expect(
            (await store.get(logical))?.toJson(),
            fault == 'unmatched durable record' ? isNull : record.toJson(),
          );

          await t.runAsync(() async {
            await file.writeAsBytes(validBytes);
            await store.put(record);
          });
          await t.tap(surface.hitTestable());
          await pumpUntil(
            t,
            () => app.opened != null,
            'same archived file retry',
          );
          expect(app.pushes.count, 1);
          expect(Uri.parse(app.opened!.videoUrl).toFilePath(), file.path);
          expect(app.opened?.episode?.season, 2);
          expect(app.opened?.progressUrl, sourceEpisode.url);
          expect(app.watchHistory.calls, 1);
          expect(downloads.removedIds, isEmpty);
          expect(t.takeException(), isNull);
          app.router.pop();
          await t.pumpAndSettle();

          if (fault == 'missing file') {
            // Explicit deletion still confirms and reaches the exact row.
            await t.tap(find.byTooltip('Delete episode').hitTestable());
            await t.pumpAndSettle();
            expect(downloads.removedIds, isEmpty);
            await t.tap(
              find.widgetWithText(FilledButton, l10n.delete).hitTestable(),
            );
            await t.pumpAndSettle();
            expect(downloads.removedIds, [row.id]);
          }
        } finally {
          await app.dispose(t);
          await t.pump(const Duration(seconds: 10));
          PathProviderPlatform.instance = previousPaths;
          await t.runAsync(() => root.delete(recursive: true));
        }
      },
    );
  }

  testWidgets(
    'UI679 an unresolved archive lookup reports failure and keeps both records',
    (t) async {
      final app = await mountArchiveFiles(t, Future.value(null));
      await t.tap(_downloadPlaybackSurface('missing-saved-item'));
      await t.pumpAndSettle();
      final downloads =
          app.container.read(downloadsProvider.notifier) as _Downloads;
      expect(app.pushes.count, 0);
      expect(app.files.calls, 1);
      expect(downloads.removedIds, isEmpty);
      expect(
        app.notifications.messages.single,
        'تعذّر فتح الملف المحفوظ. حاول مجددًا.',
      );
      expect(_downloadPlaybackSurface('missing-saved-item'), findsOneWidget);
      expect(_downloadPlaybackSurface('separate-saved-item'), findsOneWidget);
      await app.dispose(t);
    },
  );

  testWidgets(
    'UI680 a missing-file response after leaving Downloads performs no cleanup or toast',
    (t) async {
      final pending = Completer<File?>();
      final app = await mountArchiveFiles(t, pending.future);
      await t.tap(_downloadPlaybackSurface('missing-saved-item'));
      await t.pump();
      expect(app.files.calls, 1);
      unawaited(app.router.push('/other'));
      await t.pumpAndSettle();
      pending.complete(null);
      await t.pumpAndSettle();
      final downloads =
          app.container.read(downloadsProvider.notifier) as _Downloads;
      expect(downloads.removedIds, isEmpty);
      expect(app.notifications.messages, isEmpty);
      expect(app.pushes.count, 0);
      expect(find.text('Other page').hitTestable(), findsOneWidget);
      app.router.pop();
      await t.pumpAndSettle();
      await app.dispose(t);
    },
  );

  testWidgets(
    'UI681 an earlier weak saved entry cannot override a verified exact work match',
    (t) async {
      final old = _item.copyWith(
        contentType: MultimediaContentType.series,
        title: 'Old draft title',
      );
      final current = old.copyWith(tmdbId: 188, title: 'Verified exact title');
      final episode = _episode(2).copyWith(name: 'Real saved episode');
      final app = await launchLocalFromHistory(t, current, episode, [
        catalogueRow(
          'weak-early-hint',
          old,
          episode.copyWith(name: 'Old episode label'),
        ),
        catalogueRow('strong-later-hint', current, episode),
      ]);
      expect(app.opened?.item.title, 'Verified exact title');
      expect(app.opened?.episode?.name, 'Real saved episode');
      await closeLocalFromHistory(t, app);
    },
  );

  testWidgets(
    'UI682 an ID-less history does not pick arbitrary metadata from an ambiguous reused work URL',
    (t) async {
      final old = _item.copyWith(
        contentType: MultimediaContentType.series,
        title: 'Saved before IDs',
      );
      final first = old.copyWith(tmdbId: 811, title: 'Other work one');
      final second = old.copyWith(tmdbId: 822, title: 'Other work two');
      final episode = _episode(2).copyWith(name: 'Archived history label');
      final app = await launchLocalFromHistory(t, old, episode, [
        catalogueRow(
          'old-collision-one',
          first,
          episode.copyWith(name: 'Foreign one'),
        ),
        catalogueRow(
          'old-collision-two',
          second,
          episode.copyWith(name: 'Foreign two'),
        ),
        catalogueRow('wrong-other-work', first, _episode(7)),
      ]);
      expect(app.opened?.item.title, old.title);
      expect(app.opened?.episode?.name, episode.name);
      expect(app.opened?.item.episodes?.single.url, episode.url);
      await closeLocalFromHistory(t, app);
    },
  );

  testWidgets(
    'UI683 an explicit conflicting work keeps an ambiguous legacy sibling out of the known playlist',
    (t) async {
      final legacy = _item.copyWith(contentType: MultimediaContentType.series);
      final current = legacy.copyWith(tmdbId: 781);
      final other = legacy.copyWith(tmdbId: 771);
      final episode = _episode(2);
      final app = await launchLocalFromHistory(t, current, episode, [
        catalogueRow('known-exact-picked', current, episode),
        catalogueRow('legacy-ambiguous-sibling', legacy, _episode(1)),
        catalogueRow('explicit-other-work', other, _episode(7)),
      ]);
      expect(app.opened?.item.episodes?.single.url, episode.url);
      await closeLocalFromHistory(t, app);
    },
  );

  testWidgets(
    'UI689 a temporarily unreadable archive file reports failure without deleting its record',
    (t) async {
      final pending = Completer<File?>();
      final app = await mountArchiveFiles(t, pending.future);
      await t.tap(_downloadPlaybackSurface('missing-saved-item'));
      await t.pump();
      expect(app.files.calls, 1);
      pending.completeError(
        const FileSystemException('synthetic temporarily unmounted volume'),
      );
      await t.pumpAndSettle();
      final unexpected = t.takeException();
      final downloads =
          app.container.read(downloadsProvider.notifier) as _Downloads;
      expect(unexpected, isNull);
      expect(
        app.notifications.messages.single,
        'تعذّر فتح الملف المحفوظ. حاول مجددًا.',
      );
      expect(downloads.removedIds, isEmpty);
      expect(app.pushes.count, 0);
      expect(_downloadPlaybackSurface('missing-saved-item'), findsOneWidget);
      await app.dispose(t);
    },
  );

  testWidgets(
    'UI690 a rejected archive file lookup after leaving remains silent and keeps the record',
    (t) async {
      final pending = Completer<File?>();
      final app = await mountArchiveFiles(t, pending.future);
      await t.tap(_downloadPlaybackSurface('missing-saved-item'));
      await t.pump();
      unawaited(app.router.push('/other'));
      await t.pumpAndSettle();
      pending.completeError(
        const FileSystemException('synthetic read interruption'),
      );
      await t.pumpAndSettle();
      final unexpected = t.takeException();
      final downloads =
          app.container.read(downloadsProvider.notifier) as _Downloads;
      expect(unexpected, isNull);
      expect(app.notifications.messages, isEmpty);
      expect(downloads.removedIds, isEmpty);
      expect(app.pushes.count, 0);
      expect(find.text('Other page').hitTestable(), findsOneWidget);
      app.router.pop();
      await t.pumpAndSettle();
      await app.dispose(t);
    },
  );

  DownloadItem archiveIdentityRow(
    String id,
    Episode? episode,
    String tracking, {
    MultimediaItem? work,
  }) => DownloadItem(
    task: DownloadTaskPresentation(taskId: id, url: 'https://cdn.test/$id.mp4'),
    status: TaskStatus.complete,
    progress: 1,
    item: work ?? _item,
    episode: episode,
    logicalId: 'owned-$id',
    trackingUrl: tracking,
    timestamp: 1,
  );

  testWidgets(
    'UI645 an archive episode without any unit key is not treated as a confirmed missing file',
    (t) async {
      final app = await mountArchiveFiles(
        t,
        Future.value(null),
        rows: [
          archiveIdentityRow(
            'archive-key-not-persisted',
            null,
            '',
            work: _item.copyWith(contentType: MultimediaContentType.series),
          ),
        ],
      );
      await t.tap(_downloadPlaybackSurface('archive-key-not-persisted'));
      await t.pumpAndSettle();
      final downloads =
          app.container.read(downloadsProvider.notifier) as _Downloads;
      expect(app.files.calls, 0);
      expect(app.pushes.count, 0);
      expect(downloads.removedIds, isEmpty);
      expect(
        app.notifications.messages.single,
        'تعذّر فتح الملف المحفوظ. حاول مجددًا.',
      );
      expect(
        _downloadPlaybackSurface('archive-key-not-persisted'),
        findsOneWidget,
      );
      await app.dispose(t);
    },
  );

  testWidgets(
    'UI691 a stored episode without optional display metadata still resolves its durable file key',
    (t) async {
      const tracking = 'episode://durable-save-1';
      final app = await mountArchiveFiles(
        t,
        Future.value(File('/tmp/archive-fixture.mp4')),
        rows: [archiveIdentityRow('archive-no-episode-info', null, tracking)],
        requireArchiveLookup: tracking,
      );
      await t.tap(_downloadPlaybackSurface('archive-no-episode-info'));
      await t.pumpAndSettle();
      expect(app.files.archiveLookupUrls, [tracking]);
      expect(
        Uri.parse(app.opened!.videoUrl).toFilePath(),
        '/tmp/archive-fixture.mp4',
      );
      expect(app.opened?.episode, isNull);
      final downloads =
          app.container.read(downloadsProvider.notifier) as _Downloads;
      expect(downloads.removedIds, isEmpty);
      expect(app.notifications.errors, 0);
      await closeLocalFromHistory(t, app);
    },
  );

  testWidgets(
    'UI692 a migrated episode verifies the durable archive key without replacing its display details',
    (t) async {
      final actualEpisode = _episode(2)
          .copyWith(name: 'Saved metadata is unchanged');
      const tracking = 'episode://pre-migration-record';
      final app = await mountArchiveFiles(
        t,
        Future.value(File('/tmp/archive-fixture.mp4')),
        rows: [
          archiveIdentityRow('archive-migrated-key', actualEpisode, tracking),
        ],
        requireArchiveLookup: tracking,
      );
      await t.tap(_downloadPlaybackSurface('archive-migrated-key'));
      await t.pumpAndSettle();
      expect(app.files.archiveLookupUrls, [tracking]);
      expect(app.opened?.episode?.name, actualEpisode.name);
      expect(app.opened?.progressUrl, actualEpisode.url);
      expect(app.notifications.errors, 0);
      await closeLocalFromHistory(t, app);
    },
  );

  testWidgets(
    'UI601 offline Continue Watching never lists another TMDB namespace',
    (t) async {
      final series = _item.copyWith(
        contentType: MultimediaContentType.series,
        tmdbId: 155,
      );
      final movie = series.copyWith(
        title: 'Archived movie',
        url: 'movie://155',
        contentType: MultimediaContentType.movie,
      );
      DownloadItem saved(String id, MultimediaItem media, Episode ep) =>
          DownloadItem(
            task: DownloadTaskPresentation(taskId: id, url: 'https://cdn.test/$id.mp4'),
            status: TaskStatus.complete,
            progress: 1,
            item: media,
            episode: ep,
            trackingUrl: ep.url,
            timestamp: 1,
          );
      final resume = _episode(2);
      final another = _episode(3);
      final foreign = _episode(7).copyWith(url: 'movie://155/clip');
      final history = HistoryItem(
        item: series,
        timestamp: 1,
        position: 15,
        duration: 100,
        lastEpisodeUrl: resume.url,
        episode: 2,
        season: 1,
      );
      final app = _Harness(
        rows: [
          saved('tracked', series, resume),
          saved('other-series-episode', series, another),
          saved('foreign-movie', movie, foreign),
        ],
        home: Align(
          alignment: Alignment.topCenter,
          child: ContinueWatchingCard(historyItem: history),
        ),
      );
      await app.mount(t);
      await t.tap(find.byType(ContinueWatchingCard));
      await t.pumpAndSettle();
      expect(app.pushes.count, 1);
      expect(app.opened?.progressUrl, resume.url);
      expect(app.opened?.item.episodes?.map((e) => e.url), [
        resume.url,
        another.url,
      ]);
      app.router.pop();
      await t.pumpAndSettle();
      await app.dispose(t);
    },
  );

  testWidgets(
    'UI602 simultaneous tracking key cannot substitute movie metadata for a series',
    (t) async {
      final original = _item.copyWith(
        contentType: MultimediaContentType.series,
        title: 'Downloaded series',
        tmdbId: 314,
      );
      final film = original.copyWith(
        title: 'Movie header should not replace series',
        contentType: MultimediaContentType.movie,
      );
      final seriesEpisode = _episode(2).copyWith(name: 'Saved series episode');
      DownloadItem saved(String id, MultimediaItem media, Episode ep) =>
          DownloadItem(
            task: DownloadTaskPresentation(taskId: id, url: 'https://cdn.test/$id.mp4'),
            status: TaskStatus.complete,
            progress: 1,
            item: media,
            episode: ep,
            trackingUrl: ep.url,
            timestamp: 1,
          );
      final history = HistoryItem(
        item: original,
        timestamp: 1,
        position: 25,
        duration: 100,
        lastEpisodeUrl: seriesEpisode.url,
        episode: 2,
        season: 1,
      );
      final app = _Harness(
        rows: [
          saved(
            'unrelated',
            film,
            seriesEpisode.copyWith(name: 'Wrong tracking metadata'),
          ),
          saved('right-series', original, seriesEpisode),
        ],
        home: Align(
          alignment: Alignment.topCenter,
          child: ContinueWatchingCard(historyItem: history),
        ),
      );
      await app.mount(t);
      await t.tap(find.byType(ContinueWatchingCard));
      await t.pumpAndSettle();
      expect(app.pushes.count, 1);
      expect(app.opened?.item.title, 'Downloaded series');
      expect(app.opened?.episode?.name, seriesEpisode.name);
      expect(app.opened?.progressUrl, seriesEpisode.url);
      app.router.pop();
      await t.pumpAndSettle();
      await app.dispose(t);
    },
  );

  testWidgets(
    'downloaded Continue Watching locks before tracking-url resolution',
    (tester) async {
      final file = Completer<File?>();
      final app = _Harness(file: file.future);
      await app.mount(tester);
      final history = HistoryItem(
        item: _item,
        timestamp: 1,
        position: 0,
        duration: 100,
        lastEpisodeUrl: 'episode://2',
        episode: 2,
        season: 1,
      );
      final requests = [
        for (var tap = 0; tap < 12; tap++)
          app.container
              .read(playbackLauncherProvider)
              .playFromContinueWatching(app.origin, history),
      ];
      await tester.pump();
      expect(app.files.calls, 1);
      file.complete(File('/tmp/saved.mp4'));
      await tester.pumpAndSettle();
      expect(app.pushes.count, 1);
      expect(app.opened?.progressUrl, 'episode://2');
      app.router.pop();
      await tester.pumpAndSettle();
      await Future.wait(requests);
      await app.dispose(tester);
    },
  );
}
