import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/providers/anime_data_source_settings_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/download_persistence_worker.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/stream_source_prefetch.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/player/data/anime4k.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart' as enhanced;
import 'package:animewitcher/features/player/data/anime4k_shader_library.dart';
import 'package:animewitcher/features/player/presentation/player_controller_base.dart';
import 'package:animewitcher/features/player/presentation/player_teardown.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/skip/data/anime_id_mappings.dart';
import 'package:animewitcher/features/skip/data/aniskip_service.dart';
import 'package:animewitcher/features/skip/data/intro_db_service.dart';
import 'package:animewitcher/features/skip/data/skip_segment_cache.dart';
import 'package:animewitcher/features/skip/data/skip_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:media_kit/media_kit.dart' as media;
// Set the platform facade directly so integration files stay in the fixture.
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _ReadCountEpisode extends Episode {
  _ReadCountEpisode(
    String url, {
    String? poster,
    super.name = 'Local active episode',
    super.episode = 0,
    super.season = 0,
  }) : super(url: url, posterUrl: poster);
  int urlReads = 0;

  @override
  String get url {
    urlReads++;
    return super.url;
  }
}

class _ReadCountStream extends StreamResult {
  _ReadCountStream(String url) : super(url: url, source: 'Fixture');

  int urlReads = 0;

  @override
  String get url {
    urlReads++;
    return super.url;
  }
}

class _Player extends Fake implements media.Player {
  final formats = StreamController<media.VideoParams>.broadcast(sync: true);
  final ends = StreamController<bool>.broadcast(sync: true);
  final plays = StreamController<bool>.broadcast(sync: true);
  final positions = StreamController<Duration>.broadcast(sync: true);
  final durations = StreamController<Duration>.broadcast(sync: true);
  final errors = StreamController<String>.broadcast(sync: true);
  final buffers = StreamController<bool>.broadcast(sync: true);
  bool seekThrows = false;
  bool emitDurationDuringOpen = false;
  Duration? nextMediaDuration;
  Duration? staleDurationBeforeReset;
  final opened = <String>[];
  final openingHeaders = <Map<String, String>?>[];
  Completer<void>? pendingPause;
  Completer<void>? pendingOpen;
  void Function(String)? beforeOpen;
  _ReadinessNative? native;
  final seeks = <Duration>[];
  final openEnteredSignal = Completer<void>();
  final openedSignal = Completer<void>();
  final seekSignal = Completer<void>();
  bool settleSeek = true;
  media.PlayerState value = const media.PlayerState();
  int stateReads = 0;

  @override
  media.PlayerState get state {
    stateReads++;
    return value;
  }
  @override
  media.PlayerStream get stream => _Streams(
    positions.stream,
    durations.stream,
    errors.stream,
    buffers.stream,
    formats.stream,
    ends.stream,
    plays.stream,
  );
  @override
  media.PlatformPlayer? get platform => native;
  @override
  Future<void> open(media.Playable playable, {bool play = true}) async {
    final mediaFile = playable as media.Media;
    opened.add(mediaFile.uri);
    openingHeaders.add(mediaFile.httpHeaders);
    beforeOpen?.call(mediaFile.uri);
    await native?.open(playable, play: play);
    if (!openEnteredSignal.isCompleted) openEnteredSignal.complete();
    await pendingOpen?.future;
    value = value.copyWith(position: Duration.zero, playing: play);
    if (staleDurationBeforeReset case final stale?) reportDuration(stale);
    if (nextMediaDuration case final next?) {
      reportDuration(Duration.zero); // Matches media_kit's open/stop contract.
      reportDuration(next);
    }
    if (emitDurationDuringOpen) durations.add(value.duration);
    if (!openedSignal.isCompleted) openedSignal.complete();
  }

  @override
  Future<void> pause() async {
    await native?.pause();
    await pendingPause?.future;
    value = value.copyWith(playing: false);
  }

  @override
  Future<void> play() async {
    await native?.play();
    value = value.copyWith(playing: true);
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    if (seekThrows) throw StateError("Seek unavailable");
    if (settleSeek) advance(position);
    if (!seekSignal.isCompleted) seekSignal.complete();
  }

  void advance(Duration position) {
    value = value.copyWith(position: position);
    positions.add(position);
  }

  void reportDuration(Duration duration) {
    value = value.copyWith(duration: duration);
    durations.add(duration);
  }

  Future<void> close() async {
    await formats.close();
    await ends.close();
    await plays.close();
    await positions.close();
    await durations.close();
    await errors.close();
    await buffers.close();
  }
}

// The native dependency acquires a shared lock before waiting for its renderer.
// Property calls here are no-ops so startup cannot rely on their incidental gate.
class _ReadinessNative extends Fake implements media.NativePlayer {
  final renderer = Completer<void>();
  final readinessReached = Completer<void>();
  final firstPropertyWrite = Completer<void>();
  bool openEntered = false;
  bool pauseEntered = false;
  bool playEntered = false;
  int propertyWrites = 0;
  final properties = <String, String>{};
  final cacheWrites = <String>[];
  final hardwareWrites = <String>[];
  Completer<void>? pendingProperties;

  @override
  Future<void> get waitForPlayerInitialization {
    _reachedReadiness();
    return Future.value();
  }

  void _reachedReadiness() {
    if (!readinessReached.isCompleted) readinessReached.complete();
  }

  @override
  Future<void> get waitForVideoControllerInitializationIfAttached =>
      renderer.future;
  @override
  Future<void> setProperty(
    String property,
    String value, {
    bool waitForInitialization = true,
  }) async {
    propertyWrites++;
    properties[property] = value;
    if (property == 'cache') cacheWrites.add(value);
    if (property == 'hwdec') hardwareWrites.add(value);
    if (!firstPropertyWrite.isCompleted) firstPropertyWrite.complete();
    await pendingProperties?.future;
  }

  @override
  Future<void> open(
    media.Playable playable, {
    bool play = true,
    bool synchronized = true,
  }) => media.NativePlayer.lock.synchronized(() async {
    openEntered = true;
    _reachedReadiness();
    await renderer.future;
  });

  @override
  Future<void> pause({bool synchronized = true}) =>
      media.NativePlayer.lock.synchronized(() async {
        pauseEntered = true;
        _reachedReadiness();
        await renderer.future;
      });

  @override
  Future<void> play({bool synchronized = true}) =>
      media.NativePlayer.lock.synchronized(() async {
        playEntered = true;
        _reachedReadiness();
        await renderer.future;
      });
}

class _ShaderProbeNative extends _ReadinessNative {
  final reads = <String>[];
  final shaderWrites = <String>[];
  bool shadersAccepted = true;

  @override
  Future<void> setProperty(
    String property,
    String value, {
    bool waitForInitialization = true,
  }) async {
    if (property == 'glsl-shaders') shaderWrites.add(value);
    await super.setProperty(
      property,
      value,
      waitForInitialization: waitForInitialization,
    );
  }

  @override
  Future<String> getProperty(
    String property, {
    bool waitForInitialization = true,
  }) async {
    reads.add(property);
    return switch (property) {
      'current-vo' => 'gpu',
      'gpu-dumb-mode' => 'no',
      'glsl-shaders' => shadersAccepted ? (properties[property] ?? '') : '',
      _ => '',
    };
  }
}

class _Streams extends Fake implements media.PlayerStream {
  _Streams(this.position, this.duration, this.error, this.buffering, this.videoParams, this.completed, this.playing);
  @override
  final Stream<media.VideoParams> videoParams;
  @override
  final Stream<Duration> position;
  @override
  final Stream<Duration> duration;
  @override
  final Stream<bool> playing;
  @override
  final Stream<bool> completed;
  @override
  final Stream<bool> buffering;
  @override
  Stream<double> get rate => const Stream.empty();
  @override
  final Stream<String> error;
  @override
  Stream<media.PlayerLog> get log => const Stream.empty();
  @override
  Stream<media.Track> get track => const Stream.empty();
}

class _Catalog extends AnimeWitcherProvider {
  final episodes = <Completer<List<Episode>>>[];
  final artwork = <Completer<List<Episode>>>[];
  int detailCalls = 0;
  int scheduleCalls = 0;
  int streamCalls = 0;
  final streamUrls = <String>[];
  Completer<List<StreamResult>>? pendingStreams;
  @override
  String get packageName => 'test.catalog';
  @override
  String get name => 'Test catalog';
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
  Future<MultimediaItem> getDetails(String url) {
    detailCalls++;
    return Completer<MultimediaItem>().future;
  }

  @override
  Future<NextAiring?> getNextAiring(String url) {
    scheduleCalls++;
    return Completer<NextAiring?>().future;
  }

  @override
  Future<List<StreamResult>> loadStreams(String url) {
    streamCalls++;
    streamUrls.add(url);
    return pendingStreams?.future ??
        Future.error(StateError('Local playback must not resolve sources'));
  }

  @override
  Future<List<Episode>> getEpisodes(String url) {
    final request = Completer<List<Episode>>();
    episodes.add(request);
    return request.future;
  }

  @override
  Future<List<Episode>> getEpisodeMetadata(String url) {
    final request = Completer<List<Episode>>();
    artwork.add(request);
    return request.future;
  }
}

// Count actual probes of the first row in the shared playback lookup.
class _CountedEpisode extends Episode {
  _CountedEpisode()
    : super(name: 'Episode 1', url: 'episode-1', season: 1, episode: 1);

  int urlReads = 0;

  @override
  String get url {
    urlReads++;
    return super.url;
  }
}

class _Extensions extends ExtensionManager {
  _Extensions(this.catalog);
  final _Catalog catalog;
  @override
  List<AnimeWitcherProvider> build() => [catalog];
}

class _Settings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();

  @override
  Future<void> setAnime4kEnabled(bool value) async {
    state = AsyncData(state.requireValue.copyWith(anime4kEnabled: value));
  }

  void useShaderFixture(String directory) {
    state = AsyncData(state.requireValue.copyWith(
      anime4kEnabled: true,
      anime4kMode: Anime4kMode.a,
      anime4kShaderDirectory: directory,
    ));
  }

  @override
  Future<void> setPrefetchNextEpisode(bool val) async {
    state = AsyncData(state.requireValue.copyWith(prefetchNextEpisode: val));
  }

  @override
  Future<void> setFillerBehaviour(FillerBehaviour val) async {
    state = AsyncData(state.requireValue.copyWith(fillerBehaviour: val));
  }
}

class _ArtworkSettings extends AnimeDataSourceSettingsNotifier {
  @override
  AnimeDataSourceSettings build() => const AnimeDataSourceSettings();
}

class _SettingsRepository extends Fake implements SettingsRepository {
  bool enableSkip = false;

  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      key == 'player_skip_segments' ? enableSkip as T : defaultValue;
}

class _AniSkip extends Fake implements AniSkipService {
  final durations = <(int, int?)>[];

  @override
  Future<List<SkipSegment>> getSkipSegments({
    int? tmdbId,
    String? imdbId,
    int? anilistId,
    int? malId,
    required int season,
    required int episode,
    int? duration,
  }) async {
    durations.add((episode, duration));
    return [
      SkipSegment(
        startTime: 2,
        endTime: duration == null || duration >= 60 ? 8 : 6,
        type: SkipType.intro,
      ),
    ];
  }
}

class _IntroDb extends Fake implements IntroDbService {
  final durations = <int?>[];

  @override
  Future<List<SkipSegment>> getSkipSegments({
    int? tmdbId,
    String? imdbId,
    int? anilistId,
    int? malId,
    required int? season,
    required int? episode,
    int? duration,
  }) async {
    durations.add(duration);
    return [
      SkipSegment(startTime: 1, endTime: 9, type: SkipType.intro),
      SkipSegment(startTime: 9, endTime: 11, type: SkipType.recap),
    ];
  }
}

class _SkipMappings extends Fake implements AnimeIdMappings {
  @override
  Future<AnimeIds?> byMalId(int malId, {int? aniListId, bool? isMovie}) async =>
      const AnimeIds(imdbId: 'ttTest');
}

class _SkipCache extends Fake implements SkipSegmentCache {
  var cached = const <SkipSegment>[];
  final firstWrite = Completer<void>();

  @override
  List<SkipSegment> readAny(List<String> keys) => cached;

  @override
  Future<void> write(List<String> keys, List<SkipSegment> segments) async {
    if (!firstWrite.isCompleted) firstWrite.complete();
  }
}

class _HistoryRepository extends Fake implements HistoryRepository {
  int position = 0;
  final removedContinueItems = <String>[];
  String? savedStreamUrl;

  @override
  String? getLastStreamUrl(String url) => savedStreamUrl;

  @override
  List<HistoryItem> getContinueWatching() => const [];

  @override
  Future<void> removeContinueWatching(String url) async {
    removedContinueItems.add(url);
  }
  @override
  int getEpisodePosition(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => position;
  @override
  int getPosition(String url) => position;
}

class _EpisodeWatch extends Fake implements EpisodeWatchRepository {
  final marked = <(String, Episode, bool)>[];

  @override
  Future<void> setWatched(String item, Episode episode, bool watched) async {
    marked.add((item, episode, watched));
  }
}

class _Account extends Fake implements AnimeWitcherAccountService {
  final pending = Completer<void>();
  int calls = 0;
  @override
  Future<void> syncContinueWatchingItem(String mainUrl) {
    calls++;
    return pending.future;
  }

  @override
  Future<int> remoteEpisodePosition({
    required String mainUrl,
    required String episodeUrl,
    bool refresh = false,
  }) async => 90000;
}

class _History extends WatchHistory {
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
  }) async {}
}

typedef _ProgressRow = ({
  int position,
  int duration,
  String? episodeUrl,
  String? streamUrl,
});

class _CheckpointProbe {
  bool hold = false;
  List<HistoryItem> initial = const [];
  final requests = <_ProgressRow>[];
  final finished = <_ProgressRow>[];
  final waits = <Completer<void>>[];
  final episodePosters = <String?>[];

  Future<void> checkpoint(_ProgressRow row) async {
    if (!hold) return;
    requests.add(row);
    final wait = Completer<void>();
    waits.add(wait);
    await wait.future;
    finished.add(row);
  }

  void finish() {
    for (final wait in waits) {
      if (!wait.isCompleted) wait.complete();
    }
  }
}

class _ContinueWatching extends ContinueWatchingNotifier {
  _ContinueWatching(this.probe);
  final _CheckpointProbe probe;
  @override
  List<HistoryItem> build() => probe.initial;
  @override
  Future<void> saveProgress(
    MultimediaItem item,
    int position,
    int duration, {
    String? lastStreamUrl,
    String? lastEpisodeUrl,
    int? season,
    int? episode,
    String? episodeTitle,
    String? episodeServerName,
    String? episodeServerNumber,
    String? episodePosterUrl,
  }) {
    if (probe.hold) probe.episodePosters.add(episodePosterUrl);
    return probe.checkpoint((
      position: position,
      duration: duration,
      episodeUrl: lastEpisodeUrl,
      streamUrl: lastStreamUrl,
    ));
  }
}

class _CheckpointPaths extends PathProviderPlatform {
  _CheckpointPaths(this.support);
  final Directory support;
  @override
  Future<String?> getApplicationSupportPath() async => support.path;
  @override
  Future<String?> getTemporaryPath() async => '${support.path}/subtitle-temp';
}

class _SubtitlePaths extends _CheckpointPaths {
  _SubtitlePaths(super.support, this.temporary);
  final Directory temporary;
  int temporaryLookups = 0;

  @override
  Future<String?> getTemporaryPath() async {
    temporaryLookups++;
    return temporary.path;
  }
}

class _CheckpointStorage extends StorageService {
  _CheckpointStorage(this.probe, {required super.downloadPersistenceWorker});
  final _CheckpointProbe probe;
  final entries = Completer<void>();

  @override
  Future<void> saveContinueWatchingProgress(
    MultimediaItem item,
    int positionMillis,
    int durationMillis, {
    String? lastStreamUrl,
    String? lastEpisodeUrl,
    int? season,
    int? episode,
    String? episodeTitle,
    String? episodeServerName,
    String? episodeServerNumber,
    String? episodePosterUrl,
    int? progressPercent,
    int? timestamp,
    String? syncedAccountUid,
    int? syncedAt,
  }) async {
    final wait = probe.checkpoint((
      position: positionMillis,
      duration: durationMillis,
      episodeUrl: lastEpisodeUrl,
      streamUrl: lastStreamUrl,
    ));
    if (probe.hold && !entries.isCompleted) entries.complete();
    await wait;
    await super.saveContinueWatchingProgress(
      item,
      positionMillis,
      durationMillis,
      lastStreamUrl: lastStreamUrl,
      lastEpisodeUrl: lastEpisodeUrl,
      season: season,
      episode: episode,
      episodeTitle: episodeTitle,
      episodeServerName: episodeServerName,
      episodeServerNumber: episodeServerNumber,
      episodePosterUrl: episodePosterUrl,
      progressPercent: progressPercent,
      timestamp: timestamp,
      syncedAccountUid: syncedAccountUid,
      syncedAt: syncedAt,
    );
  }
}

class _OfflineProgressAccount extends _Account {
  final progressCalls = <({int position, String? episodeUrl})>[];

  @override
  Future<void> saveContinueWatchingProgress({
    required MultimediaItem item,
    required int position,
    required int duration,
    String? episodeUrl,
    int? episodeNumber,
    String? episodeTitle,
    String? episodeServerName,
    String? episodeServerNumber,
    String? episodePosterUrl,
  }) async {
    progressCalls.add((position: position, episodeUrl: episodeUrl));
  }
}

class _Files extends DownloadedFiles {
  @override
  Map<String, File?> build() => const {};
  @override
  Future<File?> resolveFile(
    MultimediaItem item, {
    Episode? episode,
    String? logicalId,
  }) async => null;
}

Episode _episode(
  int number, {
  String? url,
  String? poster,
  DubStatus dubStatus = DubStatus.none,
}) => Episode(
  name: 'Episode $number',
  url: url ?? 'episode-$number',
  season: 1,
  episode: number,
  posterUrl: poster,
  dubStatus: dubStatus,
);
MultimediaItem _item(
  List<Episode> episodes, {
  String url = 'anime-a',
  MultimediaContentType type = MultimediaContentType.anime,
}) => MultimediaItem(
  title: 'Saved show',
  url: url,
  posterUrl: '',
  contentType: type,
  provider: 'test.catalog',
  episodes: episodes,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory testDirectory;
  setUpAll(() async {
    testDirectory = await Directory.systemTemp.createTemp('player-startup-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => call.method == 'getApplicationSupportDirectory'
              ? testDirectory.path
              : '/nonexistent/player-tests',
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
          (_) async => null,
        );
  });
  tearDownAll(() async {
    await testDirectory.delete(recursive: true);
  });

  late ProviderContainer container;
  late PlayerController controller;
  late _Catalog catalog;
  late _Player player;
  late _Account account;
  late _HistoryRepository history;
  late _EpisodeWatch episodeWatch;
  late _CheckpointProbe checkpointProbe;
  late _SettingsRepository settings;
  late _AniSkip aniSkip;
  late _IntroDb introDb;
  late _SkipCache skipCache;
  final additionalPlayers = <_Player>[];
  int connectivityChecks = 0;
  Completer<List<String>>? pendingConnectivity;

  setUp(() async {
    connectivityChecks = 0;
    pendingConnectivity = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/connectivity'),
          (call) async {
            if (call.method != 'check') return null;
            connectivityChecks++;
            return pendingConnectivity?.future ?? <String>['wifi'];
          },
        );
    catalog = _Catalog();
    player = _Player();
    account = _Account();
    history = _HistoryRepository();
    episodeWatch = _EpisodeWatch();
    checkpointProbe = _CheckpointProbe();
    settings = _SettingsRepository();
    aniSkip = _AniSkip();
    introDb = _IntroDb();
    skipCache = _SkipCache();
    container = ProviderContainer(
      overrides: [
        extensionManagerProvider.overrideWith(() => _Extensions(catalog)),
        activeProviderProvider.overrideWithValue(catalog),
        playerSettingsProvider.overrideWith(_Settings.new),
        animeDataSourceSettingsProvider.overrideWith(_ArtworkSettings.new),
        settingsRepositoryProvider.overrideWithValue(settings),
        aniSkipServiceProvider.overrideWithValue(aniSkip),
        introDbServiceProvider.overrideWithValue(introDb),
        animeIdMappingsProvider.overrideWithValue(_SkipMappings()),
        skipSegmentCacheProvider.overrideWithValue(skipCache),
        historyRepositoryProvider.overrideWithValue(history),
        episodeWatchRepositoryProvider.overrideWithValue(episodeWatch),
        animeWitcherAccountServiceProvider.overrideWithValue(account),
        watchHistoryProvider.overrideWith(_History.new),
        continueWatchingProvider.overrideWith(
          () => _ContinueWatching(checkpointProbe),
        ),
        downloadedFilesProvider.overrideWith(_Files.new),
      ],
    );
    await container.read(playerSettingsProvider.future);
    controller = container.read(playerControllerProvider.notifier);
  });
  tearDown(() async {
    checkpointProbe.finish();
    container.dispose();
    if (!account.pending.isCompleted) account.pending.complete();
    for (final request in [...catalog.episodes, ...catalog.artwork]) {
      if (!request.isCompleted) request.complete(const []);
    }
    await Future<void>.delayed(Duration.zero);
    await player.close();
    for (final extra in additionalPlayers) {
      await extra.close();
    }
    additionalPlayers.clear();
  });

  Future<void> flush() async {
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> startSource({
    bool local = false,
    bool live = false,
    List<Episode>? episodes,
  }) async {
    final episode = episodes?.first ?? _episode(1);
    final url = local
        ? '/saved/episode.mp4'
        : 'https://video.test/original.mp4';
    await controller.init(
      player: player,
      item: _item(episodes ?? [episode, _episode(2)]),
      videoUrl: url,
      episode: episode,
      selectedSource: local
          ? null
          : StreamResult(
              url: url,
              source: 'Selected',
              refreshUrl: live ? null : 'https://video.test/refresh',
            ),
    );
    player.advance(const Duration(seconds: 5));
    await flush();
  }

  for (final local in [false, true]) {
    test(
      'episode return keeps its last view until landing (local=$local)',
      () async {
        await startSource(local: local);
        final shown = controller.currentState;
        expect(shown.uiPhase.fullscreenBlocking, isFalse);
        final landed = Completer<void>();
        controller.disposeController(
          player: player,
          retainPresentationUntil: landed.future,
        );
        await flush();
        expect(controller.isDisposed, isTrue);
        expect(controller.currentState, same(shown));
        // Late source callbacks must not cover the paused frame with a loader.
        player.buffers.add(true);
        player.errors.add('stale network error');
        await flush();
        expect(controller.currentState, same(shown));

        landed.complete();
        await flush();
        expect(controller.currentState.sourceSessionId, 0);
        expect(controller.currentState.episodes, isEmpty);
      },
    );
  }

  test('a returning player cannot reset a newer episode at landing', () async {
    await startSource();
    final landed = Completer<void>();
    controller.disposeController(
      player: player,
      retainPresentationUntil: landed.future,
    );
    final replacement = _Player();
    additionalPlayers.add(replacement);
    final next = _episode(3);
    await controller.init(
      player: replacement,
      item: _item([next]),
      episode: next,
      videoUrl: '/saved/next.mp4',
    );
    replacement.advance(const Duration(seconds: 5));
    await flush();
    final playing = controller.currentState;
    expect(playing.uiPhase.fullscreenBlocking, isFalse);
    landed.complete();
    controller.disposeController(player: player);
    await flush();
    expect(controller.isDisposed, isFalse);
    expect(controller.currentState, same(playing));
    expect(controller.currentEpisode, same(next));
  });

  Future<void> startSkipFixture({int? runtime}) async {
    settings.enableSkip = true;
    final episodes = [_episode(1), _episode(2)];
    const selected = StreamResult(
      url: 'https://video.test/one.mp4',
      source: 'Selected',
    );
    await controller.init(
      player: player,
      item: _item(episodes).copyWith(
        syncData: {
          'malId': '101',
          if (runtime != null) 'awDuration': '$runtime',
        },
      ),
      videoUrl: selected.url,
      episode: episodes.first,
      selectedSource: selected,
    );
  }

  for (final incomplete in [false, true]) {
    test('catalogue merges offline posters only when needed (incomplete=$incomplete)', () async {
      const oldPoster = 'https://image.test/saved.png';
      const newPoster = 'https://image.test/current.png';
      final saved = [
        for (var i = 0; i < 1000; i++)
          _ReadCountEpisode('catalogue:$i', poster: oldPoster),
      ];
      final fetched = [
        for (var i = 0; i < 999; i++)
          _ReadCountEpisode(
            'catalogue:$i',
            name: 'Provider episode $i',
            poster: incomplete && i == 0 ? null : newPoster,
          ),
      ];
      const url = 'https://video.test/local-fixture.mp4';
      await controller.init(
        player: player,
        item: _item(saved),
        videoUrl: url,
        // Keep the active row distinct from the poster-fallback probe.
        // copyWith returns a plain Episode, unlike the read-count fixture.
        episode: _ReadCountEpisode('catalogue:1', name: 'Current episode'),
        selectedSource: const StreamResult(url: url, source: 'Fixture'),
      );
      catalog.artwork.single.complete(const []);
      await flush();
      for (final previous in saved) { previous.urlReads = 0; }
      catalog.episodes.single.complete(fetched);
      await flush();
      final result = controller.currentState.episodes;
      expect(result, hasLength(1000));
      expect(result.last, same(saved.last));
      expect(result.first.posterUrl, incomplete ? oldPoster : newPoster);
      expect(result[1], same(fetched[1]));
      final reads = saved.fold<int>(0, (total, previous) => total + previous.urlReads);
      debugPrint('PLAYBACK0875_SAVED_URL_READS incomplete=$incomplete $reads');
      expect(reads, incomplete ? 2000 : 1000);
    });
  }

  test('catalogue reconciliation reads the active progress URL once', () async {
    const activeUrl = 'catalogue:active';
    final active = _ReadCountEpisode(activeUrl);
    await controller.init(
      player: player,
      item: _item([active]),
      videoUrl: 'https://video.test/local-fixture.mp4',
      episode: active,
      selectedSource: const StreamResult(
        url: 'https://video.test/local-fixture.mp4',
        source: 'Local fixture',
      ),
    );
    catalog.artwork.single.complete(const []);
    await flush();
    final remote = [
      for (var i = 0; i < 1199; i++)
        _ReadCountEpisode('catalogue:$i', name: 'Counter fixture $i'),
      _ReadCountEpisode(activeUrl, name: 'Refreshed active episode'),
    ];
    active.urlReads = 0;
    catalog.episodes.single.complete(remote);
    await flush();
    expect(controller.currentEpisode, same(remote.last));
    debugPrint('PLAYBACK0870_PROGRESS_URL_READS ${active.urlReads}');
    expect(active.urlReads, lessThanOrEqualTo(4));
    expect(controller.currentState.episodes, hasLength(1200));
  });

  test(
    'catalogue reconciliation keeps different editions sharing a link',
    () async {
      const activeUrl = 'catalogue:shared-link';
      final active = Episode(
        name: 'Saved dubbed episode',
        url: activeUrl,
        season: 2,
        episode: 3,
        dubStatus: DubStatus.dubbed,
      );
      await controller.init(
        player: player,
        item: _item([active]),
        videoUrl: 'https://video.test/local-fixture.mp4',
        episode: active,
        selectedSource: const StreamResult(
          url: 'https://video.test/local-fixture.mp4',
          source: 'Local fixture',
        ),
      );
      catalog.artwork.single.complete(const []);
      await flush();
      final differentSeason = active.copyWith(
        name: 'Season zero special',
        season: 0,
      );
      final differentEdition = active.copyWith(
        name: 'Subtitles',
        dubStatus: DubStatus.subbed,
      );
      final matching = active.copyWith(name: 'Refreshed dubbed episode');
      catalog.episodes.single.complete([
        differentSeason,
        differentEdition,
        matching,
      ]);
      await flush();
      expect(controller.currentState.episodes, [
        same(differentSeason),
        same(differentEdition),
        same(matching),
      ]);
      expect(controller.currentEpisode, same(matching));
    },
  );

  testWidgets('repeated buffering indications publish one visible phase', (
    tester,
  ) async {
    final phases = <PlaybackUiPhase>[];
    final listener = container.listen(playerControllerProvider, (previous, next) {
      if (next.uiPhase.kind == PlaybackUiPhaseKind.bufferingRuntime &&
          !identical(previous?.uiPhase, next.uiPhase)) {
        phases.add(next.uiPhase);
      }
    });
    try {
      const url = 'https://video.test/local-fixture.mp4';
      await controller.init(
        player: player,
        item: _item([], type: MultimediaContentType.movie),
        videoUrl: url,
        selectedSource: const StreamResult(url: url, source: 'Local fixture'),
      );
      player.advance(const Duration(seconds: 1));
      expect(controller.currentState.uiPhase.isIdle, isTrue);
      for (var i = 0; i < 12; i++) {
        player.buffers.add(true);
        await tester.pump(const Duration(milliseconds: 401));
      }
      debugPrint('PLAYBACK0874_BUFFER_PHASE_PUBLISHES ${phases.length}');
      expect(phases, hasLength(1));
      expect(phases.single.fullscreenBlocking, isFalse);
      player.buffers.add(false);
      await tester.pump(const Duration(milliseconds: 200));
      expect(controller.currentState.uiPhase.isIdle, isTrue);
    } finally {
      listener.close();
      controller.disposeController(player: player);
    }
  });

  test(
    'a picked video reaches the player without catalog or history work',
    () async {
      final folder = await testDirectory.createTemp('picked-video-');
      final file = await File.fromUri(
        folder.uri.resolve('a%20video%20%231.mp4'),
      ).writeAsBytes([0, 0, 0, 24, 102, 116, 121, 112]);
      final extra = PlayerRouteExtra.localVideo(
        title: 'a video #1.mp4',
        uri: file.uri,
      );
      // A legacy history row with no id must not become this file's bookmark.
      history.position = 32000;
      checkpointProbe.hold = true;
      await controller.init(
        player: player,
        item: extra.item,
        videoUrl: extra.videoUrl,
      );
      player.reportDuration(const Duration(minutes: 2));
      player.advance(const Duration(seconds: 45));
      controller.saveProgress();
      player.advance(const Duration(seconds: 115));
      controller.saveProgress();
      controller.disposeController(player: player);
      await flush();

      // media_kit normalizes escaped file URLs to a native filesystem path.
      expect(player.opened, [file.path]);
      expect(player.seeks, isEmpty);
      expect(catalog.detailCalls, 0);
      expect(catalog.streamCalls, 0);
      expect(catalog.episodes, isEmpty);
      expect(checkpointProbe.requests, isEmpty);
      expect(history.removedContinueItems, isEmpty);
      expect(episodeWatch.marked, isEmpty);
      expect(account.calls, 0);
    },
  );

  for (final bookmark in ['unrelated', 'matching', 'series override']) {
    test('offline playback picks the same saved source ($bookmark)', () async {
      final folder = await testDirectory.createTemp('startup-source-');
      final paths = [
        for (var i = 0; i < 2; i++)
          (File('${folder.path}/video-$i.mp4')..writeAsBytesSync([
            0, 0, 0, 24, 102, 116, 121, 112, 105, 115, 111, 109,
            0, 0, 0, 0, 105, 115, 111, 109, 109, 112, 52, 50,
          ])).path,
      ];
      final row = _episode(1);
      final show = _item([row]);
      checkpointProbe.initial = [
        HistoryItem(
          item: bookmark == 'unrelated' ? _item([], url: 'unrelated') : show,
          position: 0,
          duration: 0,
          lastStreamUrl: paths[1],
          timestamp: 0,
        ),
      ];
      if (bookmark == 'series override') history.savedStreamUrl = paths[0];
      await controller.init(
        player: player,
        item: show,
        videoUrl: row.url,
        episode: row,
        sourceResolution: Future.value([
          for (var i = 0; i < paths.length; i++)
            StreamResult(url: paths[i], source: 'Local ${i + 1}'),
        ]),
      );
      expect(player.opened, [paths[bookmark == 'matching' ? 1 : 0]]);
      controller.disposeController(player: player);
      await flush();
    });
  }

  for (final shape in ['dense', 'sparse', 'duplicate', 'duplicate no-op']) {
    test(
      'playback source status preserves $shape catalogue publication',
      () async {
        final folder = await testDirectory.createTemp('attempt-orders-');
        final path =
            (File('${folder.path}/video.mp4')..writeAsBytesSync([
                  0,
                  0,
                  0,
                  24,
                  102,
                  116,
                  121,
                  112,
                  105,
                  115,
                  111,
                  109,
                  0,
                  0,
                  0,
                  0,
                  105,
                  115,
                  111,
                  109,
                  109,
                  112,
                  52,
                  50,
                ]))
                .path;
        final episode = _episode(1);
        await controller.init(
          player: player,
          item: _item([episode]),
          videoUrl: episode.url,
          episode: episode,
          sourceResolution: Future.value([
            for (var index = 0; index < 32; index++)
              StreamResult(url: path, source: 'Local fixture $index'),
          ]),
        );
        expect(player.opened, [path]);
        expect(controller.currentState.currentStreamIndex, 0);
        final attempts = controller.currentState.sourceAttempts;
        expect(
          attempts.map((entry) => entry.index),
          List.generate(32, (i) => i),
        );
        expect(attempts.map((entry) => entry.status), [
          for (var index = 0; index < 32; index++)
            index < 3
                ? SourceAttemptStatus.trying
                : SourceAttemptStatus.pending,
        ]);
        final alternative = switch (shape) {
          'sparse' => [attempts[4], attempts[0], attempts[3]],
          'duplicate' => [attempts[4], attempts[0], attempts[0], attempts[3]],
          'duplicate no-op' => [
            attempts[0].copyWith(status: SourceAttemptStatus.playing),
            attempts[4],
            attempts[0],
          ],
          _ => attempts,
        };
        if (!identical(alternative, attempts)) {
          controller.state = controller.currentState.copyWith(
            sourceAttempts: alternative,
          );
        }

        final publications = <List<SourceAttemptEntry>>[];
        final watch = container.listen(playerControllerProvider, (prior, next) {
          if (!identical(prior?.sourceAttempts, next.sourceAttempts)) {
            publications.add(next.sourceAttempts);
          }
        });
        try {
          player.advance(const Duration(seconds: 1));
          expect(controller.hasConfirmedPlaybackFrame, isTrue);
          expect(controller.currentState.uiPhase.isIdle, isTrue);
          final current = controller.currentState.sourceAttempts;
          if (shape == 'duplicate no-op') {
            // Legacy short-circuit: the indexed entry is already playing.
            expect(current, same(alternative));
            expect(publications, isEmpty);
          } else {
            expect(
              current.map((entry) => entry.index),
              alternative.map((e) => e.index),
            );
            expect(publications, hasLength(1));
            expect(publications.single, same(current));
            for (var index = 0; index < alternative.length; index++) {
              final before = alternative[index];
              if (before.index == 0) {
                expect(before.status, SourceAttemptStatus.trying);
                expect(current[index].status, SourceAttemptStatus.playing);
              } else {
                expect(current[index], same(before));
              }
            }
          }
          player.advance(const Duration(seconds: 2));
          expect(controller.currentState.sourceAttempts, same(current));
        } finally {
          watch.close();
          controller.disposeController(player: player);
          await flush();
        }
      },
    );
  }

  group('quality rollback', () {
    const next = StreamResult(
      url: 'https://video.test/next.mp4',
      source: 'Second',
    );
    const rejected = StreamResult(
      url: 'https://video.test/broken.mp4',
      source: 'Broken',
    );
    const held = Duration(seconds: 26);
    late StreamResult initial;

    setUp(() async {
      await startSource();
      initial = controller.currentState.currentStream!;
      player.value = player.value.copyWith(
        position: held,
        duration: const Duration(minutes: 24),
      );
      controller.state = controller.currentState.copyWith(
        streams: [initial, next, rejected],
        currentStreamIndex: 0,
      );
    });

    test('P223 two switches roll back to the last good server rather than the first one', () async {
      expect(await controller.switchToSource(next), isTrue);
      player.beforeOpen = (url) {
        if (url == rejected.url) throw StateError('unavailable');
      };
      expect(await controller.switchToSource(rejected), isTrue);
      await flush();
      expect(player.opened, [initial.url, next.url, rejected.url, next.url]);
      final state = controller.currentState;
      expect(state.currentStream, same(next));
      expect(state.currentStreamIndex, 1);
      expect(state.streams[state.currentStreamIndex], same(next));
      expect(player.state.position, held);
    });

    test('P224 if even the original fails the cursor does not advertise a successful rollback', () async {
      player.beforeOpen = (_) => throw StateError('both unavailable');
      expect(await controller.switchToSource(rejected), isTrue);
      await flush();
      expect(player.opened, [initial.url, rejected.url, initial.url]);
      expect(controller.currentState.errorMessage, isNotNull);
      expect(controller.currentState.currentStreamIndex, 2);
    });

    test('P225 replacing the catalogue mid-rollback never selects an unrelated old slot', () async {
      player.beforeOpen = (url) {
        if (url == rejected.url) throw StateError('unavailable');
        if (url == initial.url) {
          controller.state = controller.currentState.copyWith(
            streams: [
              next,
              rejected,
              initial.copyWith(url: 'https://video.test/other.mp4'),
            ],
          );
        }
      };
      expect(await controller.switchToSource(rejected), isTrue);
      await flush();
      expect(player.opened.last, initial.url);
      expect(controller.currentState.currentStream, same(initial));
      expect(controller.currentState.currentStreamIndex, isNot(0));
    });

    test(
      'P226 a shared URL and server do not alias different track selections',
      () async {
        final alt = next.copyWith(headers: {'X-Fixture-Language': 'en'});
        final chosen = next.copyWith(headers: {'X-Fixture-Language': 'ar'});
        controller.state = controller.currentState.copyWith(
          streams: [initial, alt, chosen],
        );
        expect(await controller.switchToSource(chosen), isTrue);
        expect(player.openingHeaders.last?['X-Fixture-Language'], 'ar');
        final state = controller.currentState;
        expect(state.currentStream, same(chosen));
        expect(state.currentStreamIndex, 2);
      },
    );

    test('P227 a newly extracted object picks the matching rendition among duplicate links', () async {
      final hd = next.copyWith(quality: '720p');
      final fhd = next.copyWith(quality: '1080p');
      controller.state = controller.currentState.copyWith(
        streams: [initial, hd, fhd],
      );
      final resolved = fhd.copyWith(headers: {'X-Fixture': 'fresh'});
      expect(await controller.switchToSource(resolved), isTrue);
      final state = controller.currentState;
      expect(state.currentStream, same(resolved));
      expect(state.streams[state.currentStreamIndex], same(fhd));
    });

    test(
      'P228 retrying the active object does not scan adjacent mirrors',
      () async {
        final others = [
          for (var i = 0; i < 512; i++)
            _ReadCountStream('https://video.test/fixture-$i.mp4'),
        ];
        controller.state = controller.currentState.copyWith(
          streams: [...others, initial],
          currentStreamIndex: others.length,
        );
        expect(await controller.switchToSource(initial), isTrue);
        expect(player.opened, [initial.url, initial.url]);
        final reads = others.fold<int>(0, (n, row) => n + row.urlReads);
        debugPrint('P228 unrelated URL reads $reads');
        expect(reads, 0);
        expect(controller.currentState.currentStreamIndex, others.length);
      },
    );

    test(
      'P229 catalogue-free signed links still open without inventing a row',
      () async {
        final outside = next.copyWith(url: 'https://video.test/outside.mp4');
        expect(await controller.switchToSource(outside), isTrue);
        expect(controller.currentState.currentStream, same(outside));
        expect(controller.currentState.currentStreamIndex, 0);
        expect(player.opened.last, outside.url);
      },
    );

    test(
      'P230 a rejected replacement rolls back without resuming paused content',
      () async {
        await controller.pause();
        player.beforeOpen = (url) {
          if (url == rejected.url) throw StateError('unavailable');
        };
        expect(await controller.switchToSource(rejected), isTrue);
        await flush();
        expect(player.opened, [initial.url, rejected.url, initial.url]);
        expect(controller.currentState.currentStream, same(initial));
        expect(player.state.position, held);
        expect(player.state.playing, isFalse);
      },
    );
  });

  test('P222 a failed manual source reverts without rescanning the catalogue', () async {
    await startSource();
    const heldPosition = Duration(seconds: 75);
    player.value = player.value.copyWith(
      position: heldPosition,
      duration: const Duration(minutes: 24),
    );
    final original = controller.currentState.currentStream!;
    const failing = StreamResult(
      url: 'https://video.test/broken-mirror.mp4',
      source: 'Manual mirror',
    );
    final mirrors = [
      for (var i = 0; i < 48; i++)
        _ReadCountStream('https://video.test/fixture-$i.mp4'),
    ];
    controller.state = controller.currentState.copyWith(
      streams: [...mirrors, original, failing],
      currentStreamIndex: mirrors.length,
    );
    var normalReads = 0;
    player.beforeOpen = (url) {
      if (url != failing.url) return;
      for (final mirror in mirrors) {
        normalReads += mirror.urlReads;
        mirror.urlReads = 0;
      }
      throw StateError('Local fake rejects the selected mirror');
    };
    try {
      expect(await controller.switchToSource(failing), isTrue);
      await flush();
      final revertReads = mirrors.fold(0, (sum, row) => sum + row.urlReads);
      expect(normalReads, 48);
      expect(player.opened, [original.url, failing.url, original.url]);
      expect(player.seeks, [heldPosition]);
      expect(player.value.position, heldPosition);
      expect(player.value.playing, isTrue);
      expect(controller.currentState.currentStream, same(original));
      final restored = controller.currentState;
      expect(restored.currentStreamIndex, mirrors.length);
      expect(restored.streams[restored.currentStreamIndex], same(original));
      expect(controller.currentState.errorMessage, isNull);
      debugPrint('PLAYBACK0934_REVERT_CATALOGUE_READS $revertReads');
      expect(
        revertReads,
        const bool.fromEnvironment('AW0934_STOCK') ? 48 : 0,
      );
    } finally {
      controller.disposeController(player: player);
      await flush();
    }
  });

  test('source discovery publishes fetching phase once while provider waits', () async {
    final pending = Completer<List<StreamResult>>();
    catalog.pendingStreams = pending;
    final observed = <PlayerState>[];
    final listener = container.listen(playerControllerProvider, (_, next) {
      if (next.uiPhase.kind == PlaybackUiPhaseKind.fetchingSources) {
        observed.add(next);
      }
    });
    addTearDown(listener.close);
    final startup = controller.init(
      player: player,
      item: _item([], type: MultimediaContentType.movie),
      videoUrl: 'https://video.test/search/fixture',
    );
    await flush();
    final calls = catalog.streamCalls;
    final visible = controller.currentState.uiPhase;
    final publishes = observed.length;
    pending.complete(const []);
    await startup;
    expect(calls, 1);
    expect(visible.kind, PlaybackUiPhaseKind.fetchingSources);
    debugPrint('PLAYBACK0866_FETCHING_PHASE_PUBLISHES $publishes');
    expect(publishes, 1);
    expect(player.opened, isEmpty);
  });

  for (final local in [false, true]) {
    test(
      'paused Anime4K toggles without seek/reopen (${local ? 'downloaded' : 'streaming'})',
      () async {
        final native = _ShaderProbeNative()..renderer.complete();
        player.native = native;
        player.value = player.value.copyWith(
          videoParams: const media.VideoParams(
            w: 1920,
            h: 1080,
            dw: 1920,
            dh: 1080,
            rotate: 0,
            gamma: 'bt.1886',
            pixelformat: 'yuv420p',
            colormatrix: 'bt.709',
            colorlevels: 'tv',
          ),
        );
        final ctrl = container.read(enhanced.playerControllerProvider.notifier);
        final url = local
            ? '/saved/anime4k-test.mp4'
            : 'https://video.test/anime4k.mp4';
        final episode = _episode(1);
        await ctrl.init(
          player: player,
          item: _item([episode]),
          videoUrl: url,
          episode: episode,
          selectedSource: local
              ? null
              : StreamResult(url: url, source: 'Test source'),
        );
        addTearDown(() => ctrl.disposeController(player: player));
        player.advance(const Duration(seconds: 9));
        await ctrl.pause();
        final prefs =
            container.read(playerSettingsProvider.notifier) as _Settings;
        final shaderFolder = await testDirectory.createTemp('paused-anime4k-');
        addTearDown(() => shaderFolder.delete(recursive: true));
        for (final name in [
          'Anime4K_Clamp_Highlights.glsl',
          'Anime4K_Restore_CNN_M.glsl',
          'Anime4K_Upscale_CNN_x2_M.glsl',
          'Anime4K_Upscale_CNN_x2_S.glsl',
        ]) {
          File('${shaderFolder.path}/$name')
              .writeAsStringSync('// deterministic shim, not executed');
        }
        final held = player.state.position;
        final initialSeeks = List.of(player.seeks);
        final initialOpens = List.of(player.opened);
        prefs.useShaderFixture(shaderFolder.path);
        await ctrl.applyAnime4kShaders();
        expect(
          native.shaderWrites.last,
          contains('Anime4K_Restore_CNN_M.glsl'),
        );
        await prefs.setAnime4kEnabled(false);
        await ctrl.applyAnime4kShaders();
        expect(native.shaderWrites.last, '');
        await prefs.setAnime4kEnabled(true);
        await ctrl.applyAnime4kShaders();
        expect(
          native.shaderWrites.last,
          contains('Anime4K_Restore_CNN_M.glsl'),
        );
        expect(player.state.playing, isFalse);
        expect(player.state.position, held);
        expect(player.seeks, initialSeeks);
        expect(player.opened, initialOpens);
      },
    );
  }

  test('clearing an inactive shader pipeline skips acceptance reads', () async {
    final native = _ShaderProbeNative()..renderer.complete();
    player.native = native;
    const url = 'https://video.test/local-fixture.mp4';
    await controller.init(
      player: player,
      item: _item([], type: MultimediaContentType.movie),
      videoUrl: url,
      selectedSource: const StreamResult(url: url, source: 'offline'),
    );
    await flush();
    native.reads.clear();
    native.shaderWrites.clear();
    for (var i = 0; i < 12; i++) {
      await controller.applyAnime4kShaders();
    }
    final clearReads = native.reads.length;
    expect(native.shaderWrites, List.filled(12, ''));
    debugPrint('PLAYBACK0910_EMPTY_SHADER_READS $clearReads');

    final shaderFolder = await testDirectory.createTemp('shader-apply-');
    for (final name in [
      'Anime4K_Clamp_Highlights.glsl',
      'Anime4K_Restore_CNN_M.glsl',
      'Anime4K_Upscale_CNN_x2_M.glsl',
      'Anime4K_Upscale_CNN_x2_S.glsl',
    ]) {
      File('${shaderFolder.path}/$name')
          .writeAsStringSync('// deterministic shim, not executed');
    }
    final fixture = await const Anime4kShaderLibrary().pipeline(
      mode: Anime4kMode.a,
      quality: Anime4kQuality.m,
      directory: shaderFolder.path,
    );
    expect(fixture.files, hasLength(4));
    (container.read(playerSettingsProvider.notifier) as _Settings)
        .useShaderFixture(shaderFolder.path);
    native.reads.clear();
    native.shaderWrites.clear();
    await controller.applyAnime4kShaders();
    expect(native.shaderWrites, [fixture.value]);
    expect(native.reads, ['current-vo', 'glsl-shaders', 'gpu-dumb-mode']);

    native.shadersAccepted = false;
    native.reads.clear();
    await controller.applyAnime4kShaders();
    expect(native.reads, ['current-vo', 'glsl-shaders']);
    expect(player.opened, [url]);
    expect(clearReads, 0);
  });

  for (final live in [false, true]) {
    test('native cache config writes one setting per open (live=$live)', () async {
      final native = _ReadinessNative()..renderer.complete();
      player.native = native;
      final url = live
          ? 'https://video.test/live/fixture.m3u8'
          : 'https://video.test/movie.mp4';
      await controller.init(
        player: player,
        item: _item(
          [],
          type: live
              ? MultimediaContentType.livestream
              : MultimediaContentType.movie,
        ),
        videoUrl: url,
        selectedSource: StreamResult(url: url, source: 'Selected'),
      );
      expect(player.opened, [url]);
      expect(native.properties['cache'], 'yes');
      expect(native.properties['cache-secs'], live ? '8' : '180');
      expect(native.properties['network-timeout'], '30');
      debugPrint(
        'PLAYBACK0838_CACHE_WRITES live=$live count=${native.cacheWrites.length}',
      );
      expect(native.cacheWrites, ['yes']);
    });
  }

  for (final live in [false, true]) {
    test('native hardware decode is configured once (live=$live)', () async {
      final native = _ReadinessNative()..renderer.complete();
      player.native = native;
      final url = live
          ? 'https://video.test/live/fixture.m3u8'
          : 'https://video.test/movie.mp4';
      await controller.init(
        player: player,
        item: _item(
          [],
          type: live
              ? MultimediaContentType.livestream
              : MultimediaContentType.movie,
        ),
        videoUrl: url,
        selectedSource: StreamResult(url: url, source: 'Selected'),
      );
      expect(player.opened, [url]);
      final expected = live || Platform.isWindows ? 'auto-safe' : 'auto';
      expect(native.properties['hwdec'], expected);
      debugPrint('PLAYBACK0860_HWDEC live=$live ${native.hardwareWrites.length}');
      expect(native.hardwareWrites, [expected]);
    });
  }

  for (final changed in [false, true]) {
    test('artwork only notifies playback for real changes (changed=$changed)', () async {
      const originalPoster = 'https://artwork.test/original.png';
      const changedPoster = 'https://artwork.test/different.png';
      final first = _episode(1, poster: originalPoster);
      await startSource(episodes: [first, _episode(2)]);
      catalog.episodes.single.complete(const []);
      await flush();
      final previous = controller.currentState;
      final states = <PlayerState>[];
      final observer = container.listen(
        playerControllerProvider,
        (_, next) => states.add(next),
      );
      addTearDown(observer.close);
      catalog.artwork.single.complete([
        _episode(1, poster: changed ? changedPoster : originalPoster),
      ]);
      await flush();
      final current = controller.currentState;
      expect(
        current.episodes.first.posterUrl,
        changed ? changedPoster : originalPoster,
      );
      if (changed) {
        expect(current.episodes, isNot(same(previous.episodes)));
      } else {
        expect(current.episodes, same(previous.episodes));
      }
      debugPrint(
        'PLAYBACK0843_ARTWORK_STATE_PUBLICATIONS changed=$changed count=${states.length}',
      );
      expect(states, hasLength(changed ? 1 : 0));
    });
  }

  test('non-HLS playback sends unchanged headers without proxying', () async {
    const url = 'https://video.test/fixture.mp4';
    const headers = {
      'Cookie': 'fixture=yes',
      'Referer': 'https://ref.test/fixture',
      'User-Agent': 'FixturePlayer',
      'X-Example': 'fixture',
    };
    await controller.init(
      player: player,
      item: _item([], type: MultimediaContentType.movie),
      videoUrl: url,
      selectedSource: StreamResult(
        url: url,
        source: 'Selected',
        headers: headers,
      ),
    );
    expect(player.opened, [url]);
    expect(player.openingHeaders, [headers]);
  });

  test('adaptive buffering still activates on the second VOD stall', () async {
    await startSource();
    player.reportDuration(const Duration(minutes: 24));
    final transitions = <bool>[];
    final observer = container.listen(
      playerControllerProvider.select(
        (state) => state.isAdaptiveBufferingActive,
      ),
      (_, next) => transitions.add(next),
    );
    addTearDown(observer.close);
    void stall() {
      player.buffers.add(true);
      player.buffers.add(false);
    }

    stall();
    expect(controller.currentState.isAdaptiveBufferingActive, isFalse);
    stall();
    expect(controller.currentState.isAdaptiveBufferingActive, isTrue);
    for (var i = 0; i < 120; i++) {
      stall();
    }
    expect(transitions, [true]);
  });

  test(
    'skip cache is immediate and fast duration selects the shown segment',
    () async {
      skipCache.cached = [
        SkipSegment(startTime: 0, endTime: 4, type: SkipType.intro),
      ];
      player.pendingOpen = Completer<void>();
      player.nextMediaDuration = const Duration(seconds: 29);
      final opening = startSkipFixture();
      await player.openEnteredSignal.future;
      expect(controller.currentState.skipSegments.single.endTime, 4);
      expect(aniSkip.durations, isEmpty);
      player.pendingOpen!.complete();
      await opening;
      await skipCache.firstWrite.future.timeout(const Duration(seconds: 2));
      expect(aniSkip.durations, [(1, 29)]);
      expect(introDb.durations, [29]);
      expect(
        controller.currentState.skipSegments.map((s) => (s.type, s.endTime)),
        [(SkipType.intro, 6), (SkipType.recap, 11)],
      );
    },
  );

  test('skip duration cannot inherit the previous episode or source', () async {
    player.nextMediaDuration = const Duration(seconds: 61);
    await startSkipFixture();
    await skipCache.firstWrite.future.timeout(const Duration(seconds: 2));

    player.advance(const Duration(seconds: 5));
    player.nextMediaDuration = const Duration(seconds: 24);
    player.staleDurationBeforeReset = const Duration(seconds: 61);
    final episode = _episode(2);
    await controller.loadEpisode(
      episode,
      selectedSource: const StreamResult(
        url: 'https://video.test/two.mp4',
        source: 'Selected',
      ),
    );
    await flush();
    expect(aniSkip.durations, [(1, 61), (2, 24)]);
    expect(controller.currentState.skipSegments.first.endTime, 6);

    player.advance(const Duration(seconds: 5));
    final sourceSessionId = controller.currentState.sourceSessionId;
    player.nextMediaDuration = const Duration(seconds: 73);
    player.staleDurationBeforeReset = const Duration(seconds: 24);
    expect(
      await controller.switchToSource(
        const StreamResult(
          url: 'https://video.test/alt.mp4',
          source: 'Alternate',
        ),
      ),
      isTrue,
    );
    await flush();
    expect(controller.currentState.sourceSessionId, sourceSessionId);
    expect(aniSkip.durations, [(1, 61), (2, 24), (2, 73)]);
    expect(controller.currentState.skipSegments.first.endTime, 8);
  });

  test('skip wait cancels on Back before duration arrives', () async {
    await startSkipFixture();
    controller.disposeController(player: player);
    player.reportDuration(const Duration(seconds: 49));
    await flush();
    expect(aniSkip.durations, isEmpty);
    expect(introDb.durations, isEmpty);
  });

  test('skip no-duration timer wakeups and late refresh', () async {
    final watch = Stopwatch()..start();
    var pollWakes = 0;
    var deadlineWakes = 0;
    final benchmark =
        Platform.environment['ANIMEWITCHER_TEST_SKIP_TIMER_BENCH'];
    await runZoned(
      () async {
        await startSkipFixture(runtime: 2);
        await skipCache.firstWrite.future.timeout(const Duration(seconds: 15));
        expect(aniSkip.durations, [(1, 120)]);
        expect(introDb.durations, [120]);
        expect(controller.currentState.skipSegments.first.endTime, 8);
        final initialWakes = (pollWakes, deadlineWakes);
        // ignore: avoid_print
        print(
          'SKIP TIMER: ${initialWakes.$1}x100ms, ${initialWakes.$2}x4s, '
          '${watch.elapsedMilliseconds}ms until merged skip segments',
        );
        if (benchmark == 'stock') return;
        expect(initialWakes, (0, 1));
        player.reportDuration(const Duration(seconds: 26));
        await flush();
        expect(aniSkip.durations, [(1, 120), (1, 26)]);
        expect(introDb.durations, [120, 26]);
        expect(controller.currentState.skipSegments.first.endTime, 6);
        player.reportDuration(const Duration(seconds: 27));
        await flush();
        expect(aniSkip.durations.length, 2);
      },
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, delay, callback) {
          final source = StackTrace.current.toString();
          final isPolling =
              delay == const Duration(milliseconds: 100) &&
              source.contains('_awaitDurationSeconds');
          final isDeadline =
              delay == const Duration(seconds: 4) &&
              source.contains('SkipDurationWait.wait');
          return parent.createTimer(zone, delay, () {
            if (isPolling) pollWakes++;
            if (isDeadline) deadlineWakes++;
            callback();
          });
        },
      ),
    );
  });

  final skipClip1 = Platform.environment['ANIMEWITCHER_TEST_SKIP_CLIP_1'];
  final skipClip2 = Platform.environment['ANIMEWITCHER_TEST_SKIP_CLIP_2'];
  final skipLibrary = Platform.environment['ANIMEWITCHER_TEST_LIBMPV'];
  test(
    'native skip duration and chapters follow unequal local files',
    () async {
      final priorNativeMode = media.NativePlayer.test;
      media.NativePlayer.test = true;
      addTearDown(() => media.NativePlayer.test = priorNativeMode);
      media.MediaKit.ensureInitialized(libmpv: skipLibrary);
      settings.enableSkip = true;

      final native = media.Player(
        configuration: const media.PlayerConfiguration(muted: true),
      );
      final episodes = [_episode(1), _episode(2)];
      const deadline = Duration(seconds: 7);
      try {
        await controller
            .init(
              player: native,
              item: _item(episodes).copyWith(syncData: const {'malId': '101'}),
              videoUrl: skipClip1!,
              episode: episodes.first,
              selectedSource: StreamResult(url: skipClip1, source: 'Local'),
            )
            .timeout(deadline);
        await skipCache.firstWrite.future.timeout(deadline);
        expect(aniSkip.durations, [(1, 14)]);
        expect(
          controller.currentState.skipSegments.last,
          isA<SkipSegment>()
              .having((s) => s.type, 'type', SkipType.outro)
              .having((s) => s.startTime, 'start', 12)
              .having((s) => s.endTime, 'end', 14),
        );

        if (controller.currentState.isLoading) {
          await native.stream.position
              .firstWhere((position) => position > const Duration(seconds: 1))
              .timeout(deadline);
        }
        expect(controller.currentState.isLoading, isFalse);
        final reachedSecondOutro = Completer<SkipSegment>();
        final watch = container.listen(playerControllerProvider, (_, next) {
          for (final segment in next.skipSegments) {
            if (segment.type == SkipType.outro &&
                segment.endTime == 19 &&
                !reachedSecondOutro.isCompleted) {
              reachedSecondOutro.complete(segment);
            }
          }
        });
        try {
          await controller
              .loadEpisode(
                episodes.last,
                selectedSource: StreamResult(url: skipClip2!, source: 'Local'),
              )
              .timeout(deadline);
          expect(
            (await reachedSecondOutro.future.timeout(deadline)).startTime,
            17,
          );
        } finally {
          watch.close();
        }
        expect(aniSkip.durations, [(1, 14), (2, 19)]);
      } finally {
        controller.disposeController(player: native);
        await stopPlayerBeforeExit(native).timeout(deadline);
        await native.dispose().timeout(deadline);
      }
    },
    skip:
        !Platform.isLinux ||
        skipClip1 == null ||
        skipClip2 == null ||
        skipLibrary == null,
    timeout: const Timeout(Duration(seconds: 25)),
  );

  test('bookmark save reads one MediaKit timeline snapshot', () async {
    await startSource();
    checkpointProbe.hold = true;
    player.stateReads = 0;
    for (var i = 0; i < 10; i++) {
      player.value = player.value.copyWith(
        position: Duration(milliseconds: 8100 + i * 100),
        duration: const Duration(minutes: 24),
      );
      controller.saveProgress();
    }
    final reads = player.stateReads;
    debugPrint('PLAYBACK0920_BOOKMARK_ENGINE_READS $reads');
    expect(checkpointProbe.requests.map((row) => row.position), [
      for (var i = 0; i < 10; i++) 8100 + i * 100,
    ]);
    expect(checkpointProbe.requests.map((row) => row.duration), List.filled(10, 1440000));
    checkpointProbe.finish();
    await flush();
    expect(reads, 10);
  });

  test('repeated completions share the in-flight next bookmark', () async {
    final first = _episode(1);
    final next = _episode(2);
    await startSource(episodes: [first, next]);
    checkpointProbe.hold = true;
    player.value = player.value.copyWith(
      position: const Duration(minutes: 23),
      duration: const Duration(minutes: 24),
    );
    for (var i = 0; i < 10; i++) {
      controller.saveProgress();
    }
    final duplicated = checkpointProbe.requests.length;
    debugPrint('PLAYBACK0916_COMPLETION_BOOKMARKS $duplicated');
    expect(episodeWatch.marked, [('anime-a', first, true)]);
    expect(checkpointProbe.requests, everyElement((
      position: 0,
      duration: 0,
      episodeUrl: next.url,
      streamUrl: null,
    )));
    checkpointProbe.finish();
    await flush();
    controller.saveProgress();
    expect(checkpointProbe.requests.length, duplicated + 1);
    checkpointProbe.finish();
    await flush();
    container.read(accountDataRevisionProvider.notifier).bump();
    controller.saveProgress();
    expect(checkpointProbe.requests.length, duplicated + 2);
    checkpointProbe.finish();
    await flush();
    expect(duplicated, 1);
  });

  test('live history joins only an in-flight write for the same open and account', () async {
    const primary = 'https://video.test/live/fixture.m3u8';
    const backup = 'https://video.test/live/backup.m3u8';
    final channel = _item([], type: MultimediaContentType.livestream).copyWith(
      posterUrl: 'https://fixture.invalid/channel-poster.jpg',
      bannerUrl: 'https://fixture.invalid/channel-banner.jpg',
    );
    await controller.init(
      player: player,
      item: channel,
      videoUrl: primary,
      selectedSource: const StreamResult(url: primary, source: 'Live'),
    );
    player.advance(const Duration(seconds: 5));
    await flush();
    expect(controller.hasConfirmedPlaybackFrame, isTrue);
    checkpointProbe.hold = true;

    for (var i = 0; i < 10; i++) {
      controller.saveProgress();
    }
    expect(checkpointProbe.requests, hasLength(1));
    checkpointProbe.waits.first.completeError(StateError('local write failed'));
    await flush();
    expect(checkpointProbe.requests, hasLength(2));
    checkpointProbe.waits[1].complete();
    await flush();

    // A completed write is not a permanent skip. A retiring source's
    // accepted request also must not retry after a replacement open.
    controller.saveProgress();
    controller.saveProgress();
    expect(checkpointProbe.requests, hasLength(3));
    final session = controller.currentState.sourceSessionId;
    player.value = player.value.copyWith(position: Duration.zero);
    expect(await controller.switchToSource(
      const StreamResult(url: backup, source: 'Live backup'),
    ), isTrue);
    expect(player.opened.last, backup);
    expect(controller.currentState.sourceSessionId, session);
    checkpointProbe.waits[2].completeError(StateError('retired open failed'));
    await flush();
    expect(checkpointProbe.requests, hasLength(3));

    controller.saveProgress();
    expect(checkpointProbe.requests, hasLength(4));
    container.read(accountDataRevisionProvider.notifier).bump();
    controller.saveProgress();
    expect(checkpointProbe.requests, hasLength(5));
    controller.disposeController(player: player);
    expect(checkpointProbe.requests, hasLength(5));

    checkpointProbe.finish();
    await flush();
    expect(checkpointProbe.finished, hasLength(3));
    expect(checkpointProbe.requests, everyElement((
      position: 0,
      duration: 0,
      episodeUrl: null,
      streamUrl: null,
    )));
    expect(checkpointProbe.episodePosters, List<String?>.filled(5, null));
  });

  test('close coalesces only the matching in-flight checkpoint', () async {
    await startSource();
    player.value = player.value.copyWith(
      position: const Duration(seconds: 8),
      duration: const Duration(minutes: 24),
    );
    checkpointProbe.hold = true;
    controller.saveProgress();
    controller.disposeController(player: player);
    expect(checkpointProbe.requests.map((r) => r.position), [8000]);

    checkpointProbe.finish();
    await flush();
    expect(checkpointProbe.finished, checkpointProbe.requests);
  });

  test('new position, rewind and account revision each persist', () async {
    await startSource();
    checkpointProbe.hold = true;
    void saveAt(int seconds) {
      player.value = player.value.copyWith(
        position: Duration(seconds: seconds),
        duration: const Duration(minutes: 24),
      );
      controller.saveProgress();
    }

    saveAt(8);
    saveAt(8);
    saveAt(13);
    saveAt(8);
    container.read(accountDataRevisionProvider.notifier).bump();
    saveAt(8);
    expect(checkpointProbe.requests.map((r) => r.position), [
      8000,
      13000,
      8000,
      8000,
    ]);

    checkpointProbe.finish();
    await flush();
    saveAt(8);
    expect(checkpointProbe.requests.length, 5, reason: 'not a permanent skip');
  });

  test(
    'overlap retries a failed local checkpoint without rewinding a newer save',
    () async {
      await startSource();
      checkpointProbe.hold = true;
      void saveAt(int seconds) {
        player.value = player.value.copyWith(
          position: Duration(seconds: seconds),
          duration: const Duration(minutes: 24),
        );
        controller.saveProgress();
      }

      saveAt(8);
      saveAt(8);
      checkpointProbe.waits.first.completeError(
        StateError('local write failed'),
      );
      await flush();
      expect(checkpointProbe.requests.map((r) => r.position), [8000, 8000]);

      saveAt(8);
      saveAt(13);
      checkpointProbe.waits[1].completeError(StateError('older write failed'));
      await flush();
      expect(checkpointProbe.requests.map((r) => r.position), [
        8000,
        8000,
        13000,
      ]);
      checkpointProbe.finish();
      await flush();
      expect(checkpointProbe.finished.last.position, 13000);
    },
  );

  final nativeClip = Platform.environment['ANIMEWITCHER_TEST_PROGRESS_CLIP'];
  final nativeLibrary = Platform.environment['ANIMEWITCHER_TEST_LIBMPV'];

  test(
    'native pause and immediate exit share a durable progress checkpoint',
    () async {
      final priorNativeMode = media.NativePlayer.test;
      media.NativePlayer.test = true;
      addTearDown(() => media.NativePlayer.test = priorNativeMode);
      media.MediaKit.ensureInitialized(libmpv: nativeLibrary);
      final native = media.Player(
        configuration: const media.PlayerConfiguration(muted: true),
      );
      addTearDown(native.dispose);

      final previousPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _CheckpointPaths(testDirectory);
      addTearDown(() => PathProviderPlatform.instance = previousPaths);
      final gate = _CheckpointProbe();
      final worker = DownloadPersistenceWorker.forDirectory(testDirectory.path);
      addTearDown(worker.close);
      final storage = _CheckpointStorage(
        gate,
        downloadPersistenceWorker: worker,
      );
      await storage.init();
      addTearDown(Hive.close);
      final offline = _OfflineProgressAccount();
      final actual = ProviderContainer(
        overrides: [
          extensionManagerProvider.overrideWith(() => _Extensions(catalog)),
          activeProviderProvider.overrideWithValue(catalog),
          playerSettingsProvider.overrideWith(_Settings.new),
          animeDataSourceSettingsProvider.overrideWith(_ArtworkSettings.new),
          settingsRepositoryProvider.overrideWithValue(_SettingsRepository()),
          historyRepositoryProvider.overrideWithValue(
            HistoryRepository(storage, offline),
          ),
          animeWitcherAccountServiceProvider.overrideWithValue(offline),
          watchHistoryProvider.overrideWith(_History.new),
          downloadedFilesProvider.overrideWith(_Files.new),
        ],
      );
      addTearDown(actual.dispose);
      addTearDown(gate.finish);
      await actual.read(playerSettingsProvider.future);
      final ctrl = actual.read(playerControllerProvider.notifier);
      final episode = _episode(1);
      final series = _item([episode, _episode(2)]);
      const nativeTimeout = Duration(seconds: 6);

      final playingPosition = native.stream.position
          .firstWhere((p) => p >= const Duration(milliseconds: 250))
          .timeout(nativeTimeout);
      await ctrl
          .init(
            player: native,
            item: series,
            episode: episode,
            videoUrl: nativeClip!,
          )
          .timeout(nativeTimeout);
      await playingPosition;
      expect(native.state.duration, greaterThan(const Duration(seconds: 30)));
      expect(native.state.playing, isTrue);
      await flush();
      offline.progressCalls.clear();

      gate.hold = true;
      await ctrl.pause().timeout(nativeTimeout);
      await storage.entries.future.timeout(nativeTimeout);
      final paused = gate.requests.single;
      expect(paused.position, greaterThan(0));
      expect(paused.episodeUrl, episode.url);

      // Same controller operation called by PlayerScreen.Back, before the
      // engine stops or clears its timeline.
      ctrl.disposeController(player: native);
      expect(gate.requests, [paused]);
      gate.finish();
      final deadline = Stopwatch()..start();
      while (offline.progressCalls.length < gate.requests.length &&
          deadline.elapsed < nativeTimeout) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(offline.progressCalls.length, gate.requests.length);
      expect(Hive.box<dynamic>(StorageService.kContinueWatchingBox).length, 2);
      final row = storage.getContinueWatching().single;
      expect(row['position'], paused.position);
      expect(row['duration'], paused.duration);
      expect(row['lastEpisodeUrl'], episode.url);
      expect(row['episodePosterUrl'], isNull);
      expect(
        actual.read(continueWatchingProvider).single.position,
        paused.position,
      );
      expect(catalog.streamCalls, 0);
    },
    skip: !Platform.isLinux || nativeClip == null || nativeLibrary == null,
    timeout: const Timeout(Duration(seconds: 24)),
  );

  test(
    'player teardown never opens the shared subtitle temp directory',
    () async {
      final temporary = await testDirectory.createTemp('subtitle-boundary-');
      final paths = _SubtitlePaths(testDirectory, temporary);
      final before = PathProviderPlatform.instance;
      PathProviderPlatform.instance = paths;
      addTearDown(() => PathProviderPlatform.instance = before);
      final sibling = await File(
        '${temporary.path}/temp_sub_for_another_player.srt',
      ).writeAsString('external subtitle');
      final sidecar = await File('${temporary.path}/sub_user_selected.srt')
          .writeAsString('user-selected subtitle');

      // This is also the teardown used when leaving before startup succeeds.
      controller.disposeController();
      await flush();

      expect(paths.temporaryLookups, 0);
      expect(await sidecar.readAsString(), 'user-selected subtitle');
      expect(await sibling.readAsString(), 'external subtitle');
    },
  );

  final subtitleClip = Platform.environment['ANIMEWITCHER_TEST_LOCAL_CLIP'];
  test(
    'native local playback can reopen the same external subtitle after Back',
    () async {
      final priorNativeMode = media.NativePlayer.test;
      media.NativePlayer.test = true;
      addTearDown(() => media.NativePlayer.test = priorNativeMode);
      media.MediaKit.ensureInitialized(libmpv: nativeLibrary);

      final temporary = await testDirectory.createTemp('subtitle-reopen-');
      final paths = _SubtitlePaths(testDirectory, temporary);
      final before = PathProviderPlatform.instance;
      PathProviderPlatform.instance = paths;
      addTearDown(() => PathProviderPlatform.instance = before);
      const cue = 'Sidecar kept after Back';
      final subtitle = await File('${temporary.path}/sub_user_selected.srt')
          .writeAsString('1\n00:00:00,000 --> 00:00:15,000\n$cue\n');
      final neighbor = await File(
        '${temporary.path}/temp_sub_for_another_player.srt',
      ).writeAsString('external subtitle');
      final item = _item(
        const [],
        type: MultimediaContentType.movie,
      ).copyWith(provider: 'Local');
      final selected = StreamResult(
        url: subtitleClip!,
        source: 'Local',
        subtitles: [
          SubtitleFile(
            url: subtitle.uri.toString(),
            label: 'Fixture',
            lang: 'en',
          ),
        ],
      );
      const deadline = Duration(seconds: 6);

      for (var visit = 0; visit < 2; visit++) {
        final native = media.Player(
          configuration: const media.PlayerConfiguration(muted: true),
        );
        try {
          final cueReady = native.stream.subtitle
              .firstWhere((lines) => lines.any((line) => line.contains(cue)))
              .timeout(deadline);
          final selectedTrackReady = native.stream.track
              .firstWhere(
                (track) => track.subtitle.id == subtitle.uri.toString(),
              )
              .timeout(deadline);
          await Future.wait([
            controller
                .init(
                  player: native,
                  item: item,
                  videoUrl: selected.url,
                  selectedSource: selected,
                )
                .timeout(deadline),
            cueReady,
            selectedTrackReady,
          ]);
          expect(
            native.state.duration,
            greaterThan(const Duration(seconds: 10)),
          );
          expect(native.state.playing, isTrue);
          expect(
            controller.currentState.externalSubtitles.single.url,
            subtitle.uri.toString(),
          );
          final beforeBack = paths.temporaryLookups;

          // PlayerScreen.Back calls these in this order.
          controller.disposeController(player: native);
          await stopPlayerBeforeExit(native).timeout(deadline);
          await flush();
          expect(paths.temporaryLookups, beforeBack);
          expect(await subtitle.exists(), isTrue);
          expect(await neighbor.readAsString(), 'external subtitle');
        } finally {
          await native.dispose().timeout(deadline);
        }
      }
    },
    skip: !Platform.isLinux || subtitleClip == null || nativeLibrary == null,
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test('end-of-episode ticks reuse lookup and do not retry a failed warm', () async {
    final first = _CountedEpisode();
    final current = _episode(199);
    final next = _episode(200);
    final directUrl = 'https://video.test/original.mp4';
    await controller.init(
      player: player,
      item: _item([
        first,
        for (var i = 2; i < 199; i++) _episode(i),
        current,
        next,
      ]),
      videoUrl: directUrl,
      episode: current,
      selectedSource: StreamResult(url: directUrl, source: 'Selected'),
    );
    await flush();

    player.value = player.value.copyWith(duration: const Duration(minutes: 24));
    const startMs = 1425000;
    player.advance(const Duration(milliseconds: startMs - 100));
    await flush();
    expect(catalog.streamCalls, 0);
    expect(controller.currentState.showNextEpisodeOverlay, isFalse);
    first.urlReads = 0;

    for (var i = 0; i < 150; i++) {
      player.advance(Duration(milliseconds: startMs + i * 100));
      // Let the fake provider's failed Future settle and the cache forget it
      // so each tick can expose a real speculative retry, not just a warm call.
      await flush();
      if (i == 0) {
        expect(controller.currentState.showNextEpisodeOverlay, isTrue);
        expect(controller.currentState.nextEpisodeTitle, next.name);
        controller.dismissNextEpisodeOverlay();
      }
    }
    // ignore: avoid_print
    print(
      'PLAYBACK_END_PROFILE lookups=${first.urlReads} failed_warms=${catalog.streamCalls}',
    );
    expect(first.urlReads, 1);
    expect(catalog.streamUrls, [next.url]);
    expect(controller.currentState.showNextEpisodeOverlay, isFalse);

    // A viewer's explicit request is not gated by speculative attempts.
    final source = StreamResult(
      url: 'https://video.test/next.mp4',
      source: 'Other',
    );
    catalog.pendingStreams = Completer<List<StreamResult>>()
      ..complete([source]);
    final fetched = await container
        .read(streamSourcePrefetchProvider)
        .sources(catalog, next.url);
    expect(fetched, [source]);
    expect(catalog.streamUrls, [next.url, next.url]);
  });

  test('a rewind re-arms warming without retrying on clock jitter', () async {
    await startSource();
    player.value = player.value.copyWith(duration: const Duration(minutes: 24));

    player.advance(const Duration(seconds: 1425));
    await flush();
    controller.dismissNextEpisodeOverlay();
    expect(catalog.streamCalls, 1);

    player.advance(const Duration(milliseconds: 1424500));
    await flush();
    player.advance(const Duration(seconds: 1425));
    await flush();
    expect(catalog.streamCalls, 1);

    player.advance(const Duration(seconds: 1420));
    await flush();
    player.advance(const Duration(seconds: 1425));
    await flush();
    expect(catalog.streamCalls, 2);
    expect(controller.currentState.showNextEpisodeOverlay, isFalse);
  });

  test('a warmed adjacent episode stays ready through tail clock samples', () async {
    final first = _episode(1);
    final next = _ReadCountEpisode('episode-2', season: 1, episode: 2);
    await startSource(episodes: [first, next]);
    player.value = player.value.copyWith(duration: const Duration(minutes: 24));
    player.advance(const Duration(seconds: 1425));
    await flush();
    expect(catalog.streamUrls, ['episode-2']);
    expect(controller.currentState.showNextEpisodeOverlay, isTrue);
    next.urlReads = 0;
    for (var i = 1; i <= 20; i++) {
      player.advance(Duration(milliseconds: 1425000 + i * 10));
    }
    await flush();
    final reads = next.urlReads;
    debugPrint('PLAYBACK0915_WARM_NEXT_URL_READS $reads');
    expect(catalog.streamUrls, ['episode-2']);
    expect(controller.currentState.nextEpisodeTitle, next.name);
    expect(reads, 0);
  });

  test('an end-window warm follows enabled and skip-filler settings', () async {
    final settings = container.read(playerSettingsProvider.notifier);
    await settings.setPrefetchNextEpisode(false);
    await settings.setFillerBehaviour(FillerBehaviour.skip);
    final first = _episode(1);
    final filler = _episode(2).copyWith(isFiller: true);
    final story = _episode(3);
    await startSource(episodes: [first, filler, story]);
    player.value = player.value.copyWith(duration: const Duration(minutes: 24));

    player.advance(const Duration(seconds: 1425));
    await flush();
    expect(controller.currentState.nextEpisodeTitle, filler.name);
    expect(catalog.streamCalls, 0);

    await settings.setPrefetchNextEpisode(true);
    player.advance(const Duration(seconds: 1426));
    await flush();
    expect(catalog.streamUrls, [story.url]);

    await settings.setFillerBehaviour(FillerBehaviour.note);
    player.advance(const Duration(seconds: 1427));
    await flush();
    player.advance(const Duration(seconds: 1428));
    await flush();
    expect(catalog.streamUrls, [story.url, filler.url]);
  });

  test(
    'a late episode list can populate an initially empty end overlay',
    () async {
      final first = _episode(1);
      final next = _episode(2);
      await startSource(episodes: [first]);
      player.value = player.value.copyWith(
        duration: const Duration(minutes: 24),
      );
      player.advance(const Duration(seconds: 1425));
      await flush();
      expect(controller.currentState.showNextEpisodeOverlay, isFalse);
      expect(history.removedContinueItems, ['anime-a']);

      catalog.episodes.single.complete([first, next]);
      await flush();
      player.advance(const Duration(seconds: 1426));
      await flush();
      expect(controller.currentState.showNextEpisodeOverlay, isTrue);
      expect(controller.currentState.nextEpisodeTitle, next.name);
      expect(catalog.streamUrls, [next.url]);
    },
  );

  for (final background in [false, true]) {
    test(
      'reviewer: ${background ? "background" : "pause"} during connectivity prevents reopen and resume',
      () async {
        await startSource(live: true);
        player.value = player.value.copyWith(
          duration: const Duration(minutes: 24),
        );
        player.advance(const Duration(seconds: 90));
        pendingConnectivity = Completer<List<String>>();
        player.errors.add('Network stalled');
        await Future<void>.delayed(const Duration(milliseconds: 2100));
        expect(connectivityChecks, 1);
        if (background) controller.setAppBackgrounded(true);
        await controller.pause(onlyWhileBackgrounded: background);
        pendingConnectivity!.complete(<String>['wifi']);
        await flush();
        expect(player.opened, hasLength(1));
        expect(player.state.playing, isFalse);
        expect(player.state.position, const Duration(seconds: 90));
        if (background) controller.setAppBackgrounded(false);
        await controller.play();
        await flush();
        expect(
          player.opened,
          hasLength(2),
          reason: 'Cancelled attempt must release its lock so explicit play can recover',
        );
        expect(player.state.position, const Duration(seconds: 90));
        expect(player.state.playing, isTrue);
      },
    );
  }

  for (final emitDuration in [false, true]) {
    test(
      'reviewer: fallback restoration does not trigger nested refresh, duration race=$emitDuration',
      () async {
        await startSource();
        player.value = player.value.copyWith(
          duration: const Duration(minutes: 24),
        );
        player.advance(const Duration(seconds: 90));
        final fallback = StreamResult(
          url: 'https://video.test/fallback.mp4',
          source: 'Fallback',
          refreshUrl: 'https://video.test/fallback-refresh',
        );
        // Seed the source list without external health checks; source loading and recovery remain real.
        // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
        controller.state = controller.currentState.copyWith(
          streams: [controller.currentState.currentStream!, fallback],
        );
        player.emitDurationDuringOpen = emitDuration;
        catalog.pendingStreams = Completer<List<StreamResult>>();
        player.errors.add('Network stalled');
        await Future<void>.delayed(const Duration(milliseconds: 2100));
        expect(catalog.streamCalls, 1);
        catalog.pendingStreams!.completeError(StateError('HTTP 401 expired'));
        await flush();
        expect(player.opened, [
          'https://video.test/original.mp4',
          'https://video.test/fallback.mp4',
        ]);
        expect(
          catalog.streamCalls,
          1,
          reason: 'A restored fallback must play without refreshing again',
        );
        expect(player.state.position, const Duration(seconds: 90));
        expect(player.state.playing, isTrue);
        expect(controller.currentState.currentStream?.url, fallback.url);
      },
    );
  }

  test(
    'reviewer: next episode clears the pause marker and can recover',
    () async {
      await startSource(live: true);
      await controller.playNextEpisode(
        selectedSource: StreamResult(
          url: 'https://video.test/episode-2.mp4',
          source: 'Selected',
        ),
      );
      player.value = player.value.copyWith(
        duration: const Duration(minutes: 24),
      );
      player.advance(const Duration(seconds: 90));
      await flush();
      expect(player.state.playing, isTrue);
      player.errors.add('Network stalled on next episode');
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      await flush();
      expect(
        connectivityChecks,
        1,
        reason: 'Internal transition pause must not block new episode recovery',
      );
      expect(player.opened, hasLength(3));
    },
  );

  test('reviewer: duration-owned failed fallback seek stays paused and fails over once', () async {
    await startSource();
    player.value = player.value.copyWith(duration: const Duration(minutes: 24));
    player.advance(const Duration(seconds: 90));
    final fallback = StreamResult(
      url: 'https://video.test/fallback.mp4',
      source: 'Fallback',
    );
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    controller.state = controller.currentState.copyWith(
      streams: [controller.currentState.currentStream!, fallback],
    );
    player.emitDurationDuringOpen = true;
    player.seekThrows = true;
    catalog.pendingStreams = Completer<List<StreamResult>>();
    player.errors.add('Network stalled');
    await Future<void>.delayed(const Duration(milliseconds: 2100));
    catalog.pendingStreams!.completeError(StateError('HTTP 401 expired'));
    await flush();
    expect(player.opened, hasLength(2));
    expect(player.seeks, [const Duration(seconds: 90)]);
    expect(player.state.position, Duration.zero);
    expect(player.state.playing, isFalse);
    expect(controller.currentState.uiPhase.kind.name, 'error');
    expect(controller.currentState.sourceAttempts.first.status.name, 'failed');
  });

  test(
    'reviewer: repeated restore failure is bounded and never plays zero',
    () async {
      await startSource(live: true);
      player.value = player.value.copyWith(
        duration: const Duration(minutes: 24),
      );
      player.advance(const Duration(seconds: 90));
      player.seekThrows = true;
      player.errors.add('Network stalled');
      await Future<void>.delayed(const Duration(milliseconds: 8300));
      await flush();
      expect(connectivityChecks, 3);
      expect(player.opened, hasLength(4));
      expect(player.seeks, List.filled(3, const Duration(seconds: 90)));
      expect(player.state.playing, isFalse);
      expect(player.state.position, Duration.zero);
      expect(controller.currentState.uiPhase.kind.name, 'error');
    },
  );

  test('reviewer: explicit play failed refresh uses bounded retries rather than holding forever', () async {
    await startSource(live: true);
    player.value = player.value.copyWith(duration: const Duration(minutes: 24));
    player.advance(const Duration(seconds: 90));
    pendingConnectivity = Completer<List<String>>();
    player.errors.add('Network stalled');
    await Future<void>.delayed(const Duration(milliseconds: 2100));
    pendingConnectivity!.complete(<String>['none']);
    await flush();
    expect(connectivityChecks, 1);
    expect(player.opened, hasLength(1));
    pendingConnectivity = null;
    player.seekThrows = true;
    await controller.play();
    await Future<void>.delayed(const Duration(milliseconds: 6300));
    await flush();
    expect(
      connectivityChecks,
      4,
      reason: 'Offline check plus exactly three failed restore attempts',
    );
    expect(player.opened, hasLength(4));
    expect(player.seeks, List.filled(3, const Duration(seconds: 90)));
    expect(player.state.playing, isFalse);
    expect(player.state.position, Duration.zero);
    expect(controller.currentState.uiPhase.kind.name, 'error');
  });

  for (final lifecyclePause in [false, true]) {
    test(
      'reviewer: foreground resumes a recovery held before background, lifecycle pause=$lifecyclePause',
      () async {
        await startSource(live: true);
        player.value = player.value.copyWith(
          duration: const Duration(minutes: 24),
        );
        player.advance(const Duration(seconds: 90));
        final pendingPause = Completer<void>();
        player.pendingPause = pendingPause;
        player.errors.add('Network stalled');
        await Future<void>.delayed(const Duration(milliseconds: 2100));
        await flush();
        expect(player.opened, hasLength(2));
        expect(
          player.state.playing,
          isFalse,
          reason: 'Recovery opened held, so screen records it was not playing',
        );
        controller.setAppBackgrounded(true);
        final backgroundPause = lifecyclePause
            ? controller.pause(onlyWhileBackgrounded: true)
            : Future<void>.value();
        await flush();
        pendingPause.complete();
        await backgroundPause;
        await flush();
        player.pendingPause = null;
        expect(player.state.playing, isFalse);
        controller.setAppBackgrounded(false);
        // Match PlayerScreen: wasPlayingBeforeBackground was false, so no explicit play call here.
        await flush();
        expect(player.opened, hasLength(3));
        expect(player.state.playing, isTrue);
        expect(player.state.position, const Duration(seconds: 90));
      },
    );
  }

  test(
    'reviewer: pausing a fallback restore does not mark source failed',
    () async {
      await startSource();
      player.value = player.value.copyWith(
        duration: const Duration(minutes: 24),
      );
      player.advance(const Duration(seconds: 90));
      final fallback = StreamResult(
        url: 'https://video.test/fallback.mp4',
        source: 'Fallback',
      );
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      controller.state = controller.currentState.copyWith(
        streams: [controller.currentState.currentStream!, fallback],
      );
      final pendingPause = Completer<void>();
      player.pendingPause = pendingPause;
      catalog.pendingStreams = Completer<List<StreamResult>>();
      player.errors.add('Network stalled');
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      catalog.pendingStreams!.completeError(StateError('HTTP 401 expired'));
      await flush();
      expect(player.opened, hasLength(2));
      final userPause = controller.pause();
      await flush();
      pendingPause.complete();
      await userPause;
      await flush();
      expect(player.state.playing, isFalse);
      expect(controller.currentState.uiPhase.kind.name, isNot('error'));
      expect(player.opened, hasLength(2));
      player.pendingPause = null;
      await controller.play();
      await flush();
      expect(player.opened, hasLength(3));
      expect(player.state.playing, isTrue);
      expect(player.state.position, const Duration(seconds: 90));
    },
  );
}
