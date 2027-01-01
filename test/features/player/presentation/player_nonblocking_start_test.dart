import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/provider_stream_exception.dart';
import 'package:animewitcher/core/providers/anime_data_source_settings_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/download_v2/download_transport_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/playback_launcher.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_card.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_screen.dart';
import 'package:animewitcher/features/library/presentation/widgets/completed_download_episode_card.dart';
import 'package:animewitcher/features/player/presentation/widgets/episode_watch_page.dart';
import 'package:animewitcher/features/player/presentation/widgets/animewitcher_player_controls.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_control_components.dart' show PlayerIconButton;
import 'package:animewitcher/features/player/presentation/widgets/player_side_panel.dart' show PlayerEpisodesPanel;
import 'package:animewitcher/features/player/presentation/widgets/player_stream_widgets.dart' show PlayerChromeFade, PlayerPlayPauseButton;
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/features/player/presentation/player_episode_rows.dart';
import 'package:animewitcher/features/player/presentation/episode_navigation.dart';
import 'package:animewitcher/features/home/presentation/widgets/continue_watching_card.dart';
import 'package:animewitcher/features/home/presentation/home_provider.dart';
import 'package:animewitcher/features/home/presentation/home_state.dart';
import 'package:animewitcher/features/onboarding/first_run_setup_screen.dart';
import 'package:animewitcher/features/search/data/mal_rankings.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/app_scaffold.dart';
import 'package:animewitcher/shared/widgets/custom_bottom_nav.dart';
import 'package:animewitcher/shared/widgets/paged_rail.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/player/presentation/player_controller_base.dart';
import 'package:animewitcher/features/player/presentation/player_platform_service.dart';
import 'package:animewitcher/features/player/presentation/player_gesture_handler.dart';
import 'package:animewitcher/features/player/presentation/player_screen.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart'
    as app_player;
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderOpacity;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:media_kit/media_kit.dart' as media;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:video_view/video_view.dart' as vv;

import '../../../support/arabic_surface_capture.dart';
import '../../../support/memory_storage_service.dart';
import '../../../core/services/download_v2/download_v2_test_support.dart';

part 'player_migrated_saved_cases.dart';
part 'player_home_return_cases.dart';
part 'player_home_pending_open_cases.dart';
part 'player_home_pending_ownership_cases.dart';

part 'player_seek_controller_cases.dart';
part 'player_silent_start_cases.dart';
part 'player_latest_episode_intent_cases.dart';
part 'player_fullscreen_startup_episodes_cases.dart';

class _ProbeFixture {
  final clients = <_ProbeClient>[];
  final heads = <String, Completer<http.StreamedResponse>>{};
  final methods = <String>[];
  final stalledBody = Completer<void>();
  final fallbackHeaders = <String, String>{};
  var bodyCanceled = false;

  http.Client create() {
    final client = _ProbeClient(this);
    clients.add(client);
    return client;
  }

  http.StreamedResponse response(int status, String type) =>
      http.StreamedResponse(
        Stream<List<int>>.empty(),
        status,
        headers: {'content-type': type},
      );

  void completeHead(String path, int status, String type) {
    final head = heads[path]!;
    if (!head.isCompleted) head.complete(response(status, type));
  }

  int get liveLosers =>
      (heads['/secondary.mp4']?.isCompleted == false ? 1 : 0) +
      (stalledBody.isCompleted && !bodyCanceled ? 1 : 0);

  void close() {
    for (final client in clients.toList()) {
      client.close();
    }
  }
}

class _ProbeClient extends http.BaseClient {
  _ProbeClient(this.fixture);
  final _ProbeFixture fixture;
  final ownHeads = <Completer<http.StreamedResponse>>[];
  final bodies = <StreamController<List<int>>>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final path = request.url.path;
    fixture.methods.add('${request.method} $path');
    if (request.method == 'HEAD') {
      final reply = Completer<http.StreamedResponse>();
      ownHeads.add(reply);
      fixture.heads[path] = reply;
      return reply.future;
    }
    if (path == '/tertiary.mp4') {
      for (final entry in request.headers.entries) {
        fixture.fallbackHeaders[entry.key.toLowerCase()] = entry.value;
      }
      final stream = StreamController<List<int>>(
        onListen: () => fixture.stalledBody.complete(),
        onCancel: () => fixture.bodyCanceled = true,
      );
      bodies.add(stream);
      return http.StreamedResponse(
        stream.stream,
        206,
        headers: {'content-type': 'video/mp4'},
      );
    }
    return fixture.response(404, 'text/html');
  }

  @override
  void close() {
    for (final head in ownHeads) {
      if (!head.isCompleted) head.completeError(const HttpException('closed'));
    }
    for (final body in bodies) {
      if (!body.isClosed) unawaited(body.close());
    }
  }
}

class _MeteredSourceAttempts extends UnmodifiableListView<SourceAttemptEntry> {
  _MeteredSourceAttempts(super.source, this.onAnyRow);

  final VoidCallback onAnyRow;

  @override
  bool any(bool Function(SourceAttemptEntry) test) => super.any((entry) {
    onAnyRow();
    return test(entry);
  });
}

class _CountedNavigationController extends PlayerController {
  int nextReads = 0;
  int failoverAnyRows = 0;

  void selectRenderer({
    bool native = false,
    bool live = false,
    bool seekable = true,
  }) {
    state = state.copyWith(
      useExoPlayer: native,
      isLive: live,
      isSeekable: seekable,
    );
  }

  bool _measureSourceAttemptScans = false;

  @override
  set state(PlayerState value) {
    final attempts = value.sourceAttempts;
    super.state =
        _measureSourceAttemptScans &&
            attempts.isNotEmpty &&
            attempts is! _MeteredSourceAttempts
        ? value.copyWith(
            sourceAttempts: _MeteredSourceAttempts(attempts, () {
              failoverAnyRows++;
            }),
          )
        : value;
  }

  void seedSourceCatalogue(
    List<StreamResult> streams, {
    Set<int> tried = const {0, 1},
  }) {
    // Begin a normal failover with the same statuses a prior checked batch
    // published. Keep measuring after the failed current row is replaced.
    _measureSourceAttemptScans = true;
    state = state.copyWith(
      streams: streams,
      sourceAttempts: [
        for (var i = 0; i < streams.length; i++)
          SourceAttemptEntry(
            index: i,
            status: tried.contains(i)
                ? SourceAttemptStatus.trying
                : SourceAttemptStatus.pending,
          ),
      ],
    );
  }

  @override
  Episode? get nextEpisode {
    nextReads++;
    return super.nextEpisode;
  }
}

class _ObservedVideoProperty<T> extends vv.VideoControllerProperty<T> {
  _ObservedVideoProperty(super.value);
  final registered = <VoidCallback>{};
  void report(T data) => value = data;

  @override
  void addListener(VoidCallback listener) {
    registered.add(listener);
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    registered.remove(listener);
    super.removeListener(listener);
  }
}

class _VideoController extends Fake implements vv.VideoController {
  @override
  final _ObservedVideoProperty<bool> loading = _ObservedVideoProperty(false);
  @override
  final _ObservedVideoProperty<int> position = _ObservedVideoProperty(0);
  @override
  final _ObservedVideoProperty<int> finishedTimes = _ObservedVideoProperty(0);
  @override
  final _ObservedVideoProperty<String?> error = _ObservedVideoProperty<String?>(
    null,
  );
  @override
  final _ObservedVideoProperty<vv.VideoControllerMediaInfo?> mediaInfo =
      _ObservedVideoProperty<vv.VideoControllerMediaInfo?>(null);
  @override
  final _ObservedVideoProperty<vv.VideoControllerPlaybackState> playbackState =
      _ObservedVideoProperty(vv.VideoControllerPlaybackState.closed);

  final jumps = <(int, bool)>[];
  @override
  bool seekTo(int position, {bool fast = false}) {
    jumps.add((position, fast));
    return true;
  }

  int get listenerCount => [
    loading.registered.length,
    position.registered.length,
    finishedTimes.registered.length,
    error.registered.length,
    mediaInfo.registered.length,
    playbackState.registered.length,
  ].reduce((a, b) => a + b);
}

class _Player extends Fake implements media.Player {
  final positions = StreamController<Duration>.broadcast(sync: true);
  final durations = StreamController<Duration>.broadcast(sync: true);
  final errors = StreamController<String>.broadcast(sync: true);
  final buffers = StreamController<bool>.broadcast(sync: true);
  final logs = StreamController<media.PlayerLog>.broadcast(sync: true);
  bool seekThrows = false;
  Completer<void>? holdNextSeek;
  int busySeeks = 0;
  int peakSeeks = 0;
  bool failNextSeek = false;
  bool trackSeekLock = false;

  final opened = <String>[];
  final openingHeaders = <Map<String, String>?>[];
  Completer<void>? pendingPause;
  Completer<void>? pendingOpen;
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
    logs.stream,
  );
  @override
  media.PlatformPlayer? get platform => native;
  @override
  Future<void> open(media.Playable playable, {bool play = true}) async {
    final mediaFile = playable as media.Media;
    opened.add(mediaFile.uri);
    openingHeaders.add(mediaFile.httpHeaders);
    await native?.open(playable, play: play);
    if (!openEnteredSignal.isCompleted) openEnteredSignal.complete();
    await pendingOpen?.future;
    value = value.copyWith(position: Duration.zero, playing: play);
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
    busySeeks++;
    if (busySeeks > peakSeeks) peakSeeks = busySeeks;
    final fail = failNextSeek;
    failNextSeek = false;
    final pending = holdNextSeek;
    holdNextSeek = null;
    try {
      if (trackSeekLock) await native!.seek(position);
      if (pending != null) await pending.future;
      if (seekThrows || fail) throw StateError('Seek unavailable');
      if (settleSeek) advance(position);
      if (!seekSignal.isCompleted) seekSignal.complete();
    } finally {
      busySeeks--;
    }
  }

  void advance(Duration position) {
    value = value.copyWith(position: position);
    positions.add(position);
  }

  Future<void> close() async {
    await positions.close();
    await durations.close();
    await errors.close();
    await buffers.close();
    await logs.close();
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

class _Streams extends Fake implements media.PlayerStream {
  _Streams(this.position, this.duration, this.error, this.buffering, this.log);
  @override
  final Stream<Duration> position;
  @override
  final Stream<Duration> duration;
  @override
  Stream<bool> get playing => const Stream.empty();
  @override
  Stream<bool> get completed => const Stream.empty();
  @override
  Stream<int?> get width => const Stream.empty();
  @override
  Stream<int?> get height => const Stream.empty();
  @override
  Stream<Duration> get buffer => const Stream.empty();
  @override
  final Stream<bool> buffering;
  @override
  Stream<double> get rate => const Stream.empty();
  @override
  final Stream<String> error;
  @override
  final Stream<media.PlayerLog> log;
  @override
  Stream<media.Track> get track => const Stream.empty();
}

class _Catalog extends AnimeWitcherProvider {
  final episodes = <Completer<List<Episode>>>[];
  final artwork = <Completer<List<Episode>>>[];
  int detailCalls = 0;
  int scheduleCalls = 0;
  int streamCalls = 0;
  Completer<List<StreamResult>>? pendingStreams;
  void Function(String)? onExtraction;
  Object? nextSynchronousExtractionError;
  final sourceRequests = <String>[];
  final extractions = <String>[];
  final results = <String, Future<List<StreamResult>>>{};
  List<StreamResult> choices = const [];
  @override
  Future<List<StreamResult>> loadStreamSources(String url) async {
    sourceRequests.add(url);
    return choices;
  }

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
    extractions.add(url);
    final error = nextSynchronousExtractionError;
    nextSynchronousExtractionError = null;
    if (error != null) throw error;
    onExtraction?.call(url);
    return results[url] ??
        pendingStreams?.future ??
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

class _Extensions extends ExtensionManager {
  _Extensions(this.catalog);
  final _Catalog catalog;
  @override
  List<AnimeWitcherProvider> build() => [catalog];
}

class _Automatic extends GeneralSettingsNotifier {
  @override
  GeneralSettings build() => const GeneralSettings(
    autoSelectStreamSource: true,
    streamServerPriority: ['First', 'Second'],
  );
}

class _Settings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();
}

class _ArtworkSettings extends AnimeDataSourceSettingsNotifier {
  @override
  AnimeDataSourceSettings build() => const AnimeDataSourceSettings();
}

class _SettingsRepository extends Fake implements SettingsRepository {
  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      key == 'player_skip_segments' ? false as T : defaultValue;
}

class _HistoryRepository extends Fake implements HistoryRepository {
  int position = 0;

  @override
  HistoryItem? getWatchHistoryItem(MultimediaItem item) => null;

  @override
  ({int position, int duration}) getEpisodeTimeline(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => (position: position, duration: 0);

  @override
  int getEpisodePosition(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => position;
  @override
  int getEpisodeDuration(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;

  @override
  int getPosition(String url) => position;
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
  final openedEpisodes = <String>[];
  Future<void>? pendingOpenWrite;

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
  }) async {
    if (lastEpisodeUrl != null) openedEpisodes.add(lastEpisodeUrl);
    await pendingOpenWrite;
  }
}

class _ContinueWatching extends ContinueWatchingNotifier {
  MultimediaItem? saved;
  String? savedLastStreamUrl;
  String? savedLastEpisodeUrl;
  int? savedSeason;
  int? savedEpisode;
  MultimediaItem? removedItem;
  MultimediaItem? completedItem;
  int unqualifiedRemovals = 0;
  @override
  Future<void> remove(String url) async {
    unqualifiedRemovals++;
  }

  @override
  Future<void> removeForItem(MultimediaItem item) async {
    removedItem = item;
  }

  @override
  Future<void> completeForItem(MultimediaItem item) async {
    completedItem = item;
  }

  @override
  List<HistoryItem> build() => const [];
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
  }) async {
    saved = item;
    savedLastStreamUrl = lastStreamUrl;
    savedLastEpisodeUrl = lastEpisodeUrl;
    savedSeason = season;
    savedEpisode = episode;
  }
}

class _RowStorage extends MemoryStorageService {
  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      (settings[key] as T?) ?? defaultValue;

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

class _RowWatched extends Fake implements EpisodeWatchRepository {
  @override
  bool? getExplicitState(String mainUrl, Episode episode) => null;

  @override
  bool isWatched(String mainUrl, Episode episode) => false;
}

class _RowDownloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => [];
}

class _Files extends DownloadedFiles {
  bool saved = true;
  final fixtures = <String, File>{};
  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {}

  @override
  Map<String, File?> build() => const {};
  @override
  Future<File?> resolveFile(
    MultimediaItem item, {
    Episode? episode,
    String? logicalId,
  }) async => saved
      ? fixtures[episode!.url] ?? File('/saved/${episode.url}.mp4')
      : null;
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
  late _CountedNavigationController controller;
  late _Catalog catalog;
  late _Player player;
  late _Account account;
  late _HistoryRepository history;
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
    controller = _CountedNavigationController();
    container = ProviderContainer(
      overrides: [
        extensionManagerProvider.overrideWith(() => _Extensions(catalog)),
        activeProviderProvider.overrideWithValue(catalog),
        playerSettingsProvider.overrideWith(_Settings.new),
        generalSettingsProvider.overrideWith(_Automatic.new),
        animeDataSourceSettingsProvider.overrideWith(_ArtworkSettings.new),
        settingsRepositoryProvider.overrideWithValue(_SettingsRepository()),
        historyRepositoryProvider.overrideWithValue(history),
        animeWitcherAccountServiceProvider.overrideWithValue(account),
        watchHistoryProvider.overrideWith(_History.new),
        continueWatchingProvider.overrideWith(_ContinueWatching.new),
        downloadedFilesProvider.overrideWith(_Files.new),
        playerControllerProvider.overrideWith(() => controller),
      ],
    );
    await container.read(playerSettingsProvider.future);
    container.read(playerControllerProvider.notifier);
  });
  tearDown(() async {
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

  Future<void> startSource({bool local = false, bool live = false}) async {
    final episode = _episode(1);
    final url = local
        ? '/saved/episode.mp4'
        : 'https://video.test/original.mp4';
    await controller.init(
      player: player,
      item: _item([episode, _episode(2)]),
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

  group('startup server', () {
    const first = StreamResult(
      url: 'https://video.test/link-a',
      source: 'First',
      requiresResolution: true,
    );
    const link = StreamResult(
      url: 'https://video.test/link-b',
      source: 'Second',
      requiresResolution: true,
    );
    const fallback = StreamResult(
      url: 'https://video.test/selected.mp4',
      source: 'Second',
    );

    const third = StreamResult(
      url: 'https://video.test/link-c',
      source: 'Third',
      requiresResolution: true,
    );

    Future<File> fixtureClip(String tag) async {
      final file = File.fromUri(
        testDirectory.uri.resolve('auto-start-$tag.y4m'),
      );
      return file.writeAsBytes([
        ...ascii.encode('YUV4MPEG2 W4 H4 F2:1 Ip A1:1 C420jpeg\nFRAME\n'),
        ...List.filled(16, 48),
        ...List.filled(8, 128),
      ]);
    }

    Future<void> start(Future<List<StreamResult>> firstResult) {
      final episode = _episode(1);
      player.value = player.value.copyWith(
        duration: const Duration(minutes: 24),
      );
      return controller.init(
        player: player,
        item: _item([episode]),
        videoUrl: episode.url,
        episode: episode,
        selectedSource: first,
        sourceResolution: firstResult,
      );
    }

    Future<void> startAutomatic() {
      final episode = _episode(1);
      return controller.init(
        player: player,
        item: _item([episode]),
        videoUrl: episode.url,
        episode: episode,
        autoSelectEpisodeSource: true,
      );
    }

    test(
      'pre-init, local files and remote URLs do not offer a picker',
      () async {
        expect(controller.canChooseEpisodeSource, isFalse);
        final episode = _episode(1);
        for (final (provider, url) in [
          ('Local', fallback.url),
          ('Remote', fallback.url),
          (catalog.packageName, '/saved/episode.mp4'),
        ]) {
          await controller.init(
            player: player,
            item: _item([episode]).copyWith(provider: provider),
            videoUrl: url,
            episode: episode,
            selectedSource: fallback,
          );
          expect(controller.canChooseEpisodeSource, isFalse);
          expect(await controller.episodeSources(), isEmpty);
        }
        expect(catalog.sourceRequests, isEmpty);
      },
    );

    _silentStartupControllerCases(
      () => (
        catalog: catalog,
        player: player,
        controller: controller,
        history: history,
        container: container,
      ),
      startAutomatic,
      fixtureClip,
    );

    test(
      'automatic priority and fallback still apply until a manual choice',
      () async {
        catalog.choices = [link, first];
        catalog.results[first.url] = Future.value(const []);
        catalog.results[link.url] = Future.value([fallback]);
        await startAutomatic();
        expect(catalog.extractions, [first.url, link.url]);
        expect(player.opened, [fallback.url]);
        expect(controller.currentState.currentStream?.refreshUrl, link.url);
      },
    );

    test(
      'automatic startup tries the second server after the first open fails',
      () async {
        final a = await fixtureClip('a');
        final b = await fixtureClip('b');
        history.position = 42000;
        player.value = player.value.copyWith(
          duration: const Duration(minutes: 24),
        );
        catalog.choices = [link, first];
        catalog.results[first.url] = Future.value([
          StreamResult(url: a.path, source: 'First'),
        ]);
        catalog.results[link.url] = Future.value([
          StreamResult(url: b.path, source: 'Second'),
        ]);
        final firstOpen = Completer<void>();
        player.pendingOpen = firstOpen;
        final startup = startAutomatic();
        try {
          await player.openEnteredSignal.future.timeout(
            const Duration(seconds: 5),
          );
          expect(player.opened, [a.path]);
          expect(catalog.extractions, [first.url]);
          expect(controller.hasConfirmedPlaybackFrame, isFalse);
          player.pendingOpen = null;
          firstOpen.completeError(const HttpException('fixture open failed'));
          await startup;
          await flush();
          expect(catalog.sourceRequests, ['episode-1']);
          expect(catalog.extractions, [first.url, link.url]);
          await player.openedSignal.future.timeout(const Duration(seconds: 5));
          expect(player.opened, [a.path, b.path]);
          await player.seekSignal.future.timeout(const Duration(seconds: 5));
          await flush();
          expect(player.seeks, [const Duration(seconds: 42)]);
          expect(player.state.position, const Duration(seconds: 42));
          expect(controller.currentState.currentStream?.refreshUrl, link.url);
          expect(controller.hasConfirmedPlaybackFrame, isTrue);
          expect(controller.currentState.errorMessage, isNull);
          expect(controller.currentState.activeEpisodeUrl, 'episode-1');
          expect(
            container.read(generalSettingsProvider).autoSelectStreamSource,
            isTrue,
          );
        } finally {
          player.pendingOpen = null;
          if (!firstOpen.isCompleted) firstOpen.complete();
          await startup;
        }
      },
    );

    test(
      'a working automatic source does not extract another server',
      () async {
        final a = await fixtureClip('primary-only');
        catalog.choices = [link, first];
        catalog.results[first.url] = Future.value([
          StreamResult(url: a.path, source: 'First'),
        ]);
        await startAutomatic();
        player.advance(const Duration(milliseconds: 100));
        await flush();
        expect(controller.hasConfirmedPlaybackFrame, isTrue);
        expect(player.opened, [a.path]);
        expect(catalog.sourceRequests, ['episode-1']);
        expect(catalog.extractions, [first.url]);
      },
    );

    for (final manualSucceeds in [true, false]) {
      test(
        'manual choice owns pending auto fallback (success=$manualSucceeds)',
        () async {
          final a = await fixtureClip('ownership-a');
          final b = await fixtureClip('ownership-b');
          final c = await fixtureClip('ownership-c');
          final backup = Completer<List<StreamResult>>();
          final manual = Completer<List<StreamResult>>();
          catalog.choices = [link, third, first];
          catalog.results[first.url] = Future.value([
            StreamResult(url: a.path, source: 'First'),
          ]);
          catalog.results[link.url] = backup.future;
          catalog.results[third.url] = manual.future;
          await startAutomatic();
          expect(controller.hasConfirmedPlaybackFrame, isFalse);
          // Backends can also publish their terminal error after open returns.
          player.errors.add('Failed to read the test media');
          await flush();
          expect(catalog.extractions, [first.url, link.url]);
          expect(await controller.episodeSources(), catalog.choices);
          expect(catalog.sourceRequests, ['episode-1']);
          // Retired A's late events must not stop or duplicate the B request.
          player.advance(const Duration(seconds: 1));
          player.errors.add('Late failure from the retired test media');
          await flush();
          expect(controller.hasConfirmedPlaybackFrame, isFalse);
          expect(catalog.extractions, [first.url, link.url]);

          final selection = controller.switchToSource(third);
          try {
            await flush();
            expect(catalog.extractions, [first.url, link.url, third.url]);
            backup.complete([StreamResult(url: b.path, source: 'Second')]);
            await flush();
            expect(player.opened, [a.path]);
            expect(
              controller.currentState.uiPhase.kind,
              isNot(PlaybackUiPhaseKind.error),
            );
            manual.complete([
              if (manualSucceeds) StreamResult(url: c.path, source: 'Third'),
            ]);
            expect(await selection, manualSucceeds);
            if (manualSucceeds) {
              player.advance(const Duration(milliseconds: 100));
              expect(controller.hasConfirmedPlaybackFrame, isTrue);
              expect(player.opened, [a.path, c.path]);
            } else {
              expect(player.opened, [a.path]);
              expect(
                controller.currentState.uiPhase.kind,
                PlaybackUiPhaseKind.error,
              );
              expect(controller.canChooseEpisodeSource, isTrue);
            }
            expect(controller.currentState.activeEpisodeUrl, 'episode-1');
            expect(catalog.sourceRequests, ['episode-1']);
            expect(
              container.read(generalSettingsProvider).autoSelectStreamSource,
              isTrue,
            );
          } finally {
            if (!backup.isCompleted) backup.complete(const []);
            if (!manual.isCompleted) manual.complete(const []);
            await selection;
          }
        },
      );
    }

    test(
      'a terminal rate limit during auto fallback does not try another server',
      () async {
        final a = await fixtureClip('rate-limited-a');
        final backup = Completer<List<StreamResult>>();
        catalog.choices = [link, third, first];
        catalog.results[first.url] = Future.value([
          StreamResult(url: a.path, source: 'First'),
        ]);
        catalog.results[link.url] = backup.future;
        await startAutomatic();
        player.errors.add('Failed to read the test media');
        await flush();
        expect(catalog.extractions, [first.url, link.url]);
        backup.completeError(
          const ProviderRateLimitException('fixture rate limit'),
        );
        await flush();
        expect(controller.currentState.errorMessage, 'fixture rate limit');
        expect(controller.currentState.uiPhase.kind, PlaybackUiPhaseKind.error);
        expect(controller.canChooseEpisodeSource, isTrue);
        expect(player.opened, [a.path]);
        expect(catalog.extractions, [first.url, link.url]);
        expect(catalog.sourceRequests, ['episode-1']);
      },
    );

    test('a failed downloaded file does not use Auto Select', () async {
      final a = await fixtureClip('downloaded');
      final episode = _episode(1);
      catalog.choices = [first, link];
      final rejectedOpen = Completer<void>();
      player.pendingOpen = rejectedOpen;
      final startup = controller.init(
        player: player,
        item: _item([episode]),
        videoUrl: a.path,
        episode: episode,
        autoSelectEpisodeSource: true,
      );
      try {
        await player.openEnteredSignal.future.timeout(
          const Duration(seconds: 5),
        );
        player.pendingOpen = null;
        rejectedOpen.completeError(const HttpException('fixture open failed'));
        await startup;
        await flush();
        expect(player.opened, [a.path]);
        expect(controller.currentState.uiPhase.kind, PlaybackUiPhaseKind.error);
        expect(catalog.sourceRequests, isEmpty);
        expect(catalog.extractions, isEmpty);
      } finally {
        player.pendingOpen = null;
        if (!rejectedOpen.isCompleted) rejectedOpen.complete();
        await startup;
      }
    });

    test(
      'an unusable backup is skipped before opening the next mirror',
      () async {
        final a = await fixtureClip('unusable-a');
        final c = await fixtureClip('unusable-c');
        catalog.choices = [link, third, first];
        catalog.results[first.url] = Future.value([
          StreamResult(url: a.path, source: 'First'),
        ]);
        catalog.results[link.url] = Future.value([
          const StreamResult(url: ' ', source: 'Blank'),
          const StreamResult(
            url: 'fixture:unresolved',
            source: 'Link',
            requiresResolution: true,
          ),
        ]);
        catalog.results[third.url] = Future.value([
          StreamResult(url: c.path, source: 'Third'),
        ]);
        await startAutomatic();
        player.errors.add('Failed to read the test media');
        for (var i = 0; i < 50 && player.opened.length < 2; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(player.opened, [a.path, c.path]);
        expect(catalog.extractions, [first.url, link.url, third.url]);
        expect(catalog.sourceRequests, ['episode-1']);
      },
    );

    testWidgets('automatic fallback recovers the actual Arabic watch page', (
      tester,
    ) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(428, 926);
      addTearDown(tester.view.reset);
      final clips = (await tester.runAsync(() async {
        await loadArabicSurfaceFonts();
        await (FontLoader('packages/lucide_icons_flutter/Lucide200')..addFont(
              rootBundle.load(
                'packages/lucide_icons_flutter/assets/build_font/LucideVariable-w200.ttf',
              ),
            ))
            .load();
        return [await fixtureClip('visible-a'), await fixtureClip('visible-b')];
      }))!;
      catalog.choices = [link, first];
      catalog.results[first.url] = Future.value([
        StreamResult(url: clips.first.path, source: 'First'),
      ]);
      final backup = Completer<List<StreamResult>>();
      catalog.results[link.url] = backup.future;
      final episode = _episode(1).copyWith(name: 'الرحلة الأولى');
      final item = _item([episode]).copyWith(title: 'مدينة النجوم');
      final scope = ProviderContainer(
        overrides: [
          storageServiceProvider.overrideWithValue(_RowStorage()),
          episodeWatchRepositoryProvider.overrideWithValue(_RowWatched()),
          watchHistoryProvider.overrideWith(_History.new),
          continueWatchingProvider.overrideWith(_ContinueWatching.new),
          downloadsProvider.overrideWith(_RowDownloads.new),
          downloadedFilesProvider.overrideWith(_Files.new),
          extensionManagerProvider.overrideWith(() => _Extensions(catalog)),
          activeProviderProvider.overrideWithValue(catalog),
          animeDataSourceSettingsProvider.overrideWith(_ArtworkSettings.new),
          playerSettingsProvider.overrideWith(_Settings.new),
          generalSettingsProvider.overrideWith(_Automatic.new),
          settingsRepositoryProvider.overrideWithValue(_SettingsRepository()),
          historyRepositoryProvider.overrideWithValue(history),
          animeWitcherAccountServiceProvider.overrideWithValue(account),
          deviceProfileProvider.overrideWithValue(
            const AsyncData(DeviceProfile()),
          ),
        ],
      );
      addTearDown(scope.dispose);
      final visible = scope.read(app_player.playerControllerProvider.notifier);
      final watch = scope.listen(
        app_player.playerControllerProvider,
        (_, _) {},
      );
      addTearDown(watch.close);
      final messenger = tester.binding.defaultBinaryMessenger;
      for (final channel in const [
        MethodChannel('com.yosemiteyss.flutter_volume_controller/method'),
        MethodChannel('com.yosemiteyss.flutter_volume_controller/event'),
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async => null);
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      }
      final rejectedOpen = Completer<void>();
      player.pendingOpen = rejectedOpen;
      Future<void>? startup;
      const boundary = ValueKey('auto-server-fallback-visual');
      const gear = ValueKey('playerSettingsButton');
      final platform = PlayerPlatformService(nativePip: false);
      Future<void> pumpBackend() async {
        // Both stock and fixed screenshots advance the same visual clock.
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump(const Duration(milliseconds: 30));
        }
      }

      try {
        startup = visible.init(
          player: player,
          item: item,
          videoUrl: episode.url,
          episode: episode,
          autoSelectEpisodeSource: true,
        );
        await pumpBackend();
        expect(player.opened, [clips.first.path]);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: scope,
            child: RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                locale: const Locale('ar'),
                theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: Consumer(
                  builder: (_, ref, _) {
                    final playback = ref.watch(
                      app_player.playerControllerProvider,
                    );
                    return EpisodeWatchPage(
                      item: item,
                      episodes: playback.episodes,
                      current: visible.currentEpisode,
                      expanded: false,
                      onPlay: (_) => fail('Fallback must not need another tap'),
                      player: Stack(
                        fit: StackFit.expand,
                        children: [
                          // Shared bundled demo still, not a decoded fixture frame.
                          const Image(
                            image: AssetImage(
                              'assets/images/anime4k_sample.jpg',
                            ),
                            fit: BoxFit.cover,
                          ),
                          AnimeWitcherPlayerControls(
                            player: player,
                            title: item.title,
                            platformService: platform,
                            waitingForEpisodeFrame:
                                playback.uiPhase.fullscreenBlocking ||
                                !visible.hasConfirmedPlaybackFrame,
                            episodePlaybackError: playback.errorMessage,
                            onToggleEpisodeFullscreen: () {},
                            onBackPointer: () {},
                            onResize: (_) {},
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        final page = tester.element(find.byType(EpisodeWatchPage));
        player.pendingOpen = null;
        rejectedOpen.completeError(const HttpException('fixture open failed'));
        await pumpBackend();
        await captureArabicSurface(
          tester,
          boundary,
          'auto-server-fallback-pending',
        );
        final reachedBackup = catalog.extractions.length == 2;
        if (reachedBackup) {
          expect(find.byKey(gear).hitTestable(), findsOneWidget);
          expect(find.text('جارٍ البحث عن مصادر التشغيل'), findsOneWidget);
          expect(player.opened, [clips.first.path]);
        }
        backup.complete([StreamResult(url: clips.last.path, source: 'Second')]);
        await pumpBackend();
        if (player.opened.contains(clips.last.path)) {
          player.advance(const Duration(milliseconds: 100));
        }
        await tester.pump(const Duration(milliseconds: 300));
        await captureArabicSurface(
          tester,
          boundary,
          'auto-server-fallback-ready',
        );
        expect(catalog.sourceRequests, [episode.url]);
        expect(catalog.extractions, [first.url, link.url]);
        expect(player.opened, [clips.first.path, clips.last.path]);
        expect(visible.hasConfirmedPlaybackFrame, isTrue);
        expect(visible.currentEpisode, episode);
        expect(visible.currentState.uiPhase.isIdle, isTrue);
        expect(find.text('تعذّر تشغيل المصدر'), findsNothing);
        expect(tester.element(find.byType(EpisodeWatchPage)), same(page));
      } finally {
        player.pendingOpen = null;
        if (!rejectedOpen.isCompleted) rejectedOpen.complete();
        if (!backup.isCompleted) backup.complete(const []);
        await tester.pump();
        if (startup != null) {
          await tester.runAsync(
            () => startup!.timeout(const Duration(seconds: 5)),
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });

    test(
      'empty automatic inventory reopens choices on the same episode',
      () async {
        await startAutomatic();
        expect(controller.currentState.errorMessage, isNotEmpty);
        expect(controller.canChooseEpisodeSource, isTrue);
        catalog.choices = [fallback];
        final retry = (await controller.episodeSources()).single;
        expect(await controller.switchToSource(retry), isTrue);
        expect(player.opened, [fallback.url]);
        expect(controller.currentState.errorMessage, isNull);
        expect(controller.currentState.activeEpisodeUrl, 'episode-1');
        expect(
          container.read(generalSettingsProvider).autoSelectStreamSource,
          isTrue,
        );
      },
    );

    for (final failLate in [false, true]) {
      test(
        'B supersedes automatic A without new probes (error=$failLate)',
        () async {
          final pending = Completer<List<StreamResult>>();
          catalog.choices = [link, first];
          catalog.results[first.url] = pending.future;
          catalog.results[link.url] = Future.value([fallback]);
          final initial = startAutomatic();
          await flush();
          expect(controller.canChooseEpisodeSource, isTrue);
          expect(catalog.extractions, [first.url]);
          final choices = await controller.episodeSources();
          expect(catalog.sourceRequests, ['episode-1']);
          expect(await controller.switchToSource(choices.first), isTrue);
          if (failLate) {
            pending.completeError(StateError('A failed late'));
          } else {
            pending.complete(const [
              StreamResult(url: 'https://video.test/late.mp4', source: 'First'),
            ]);
          }
          await initial;
          expect(player.opened, [fallback.url]);
          expect(catalog.extractions, [first.url, link.url]);
          expect(controller.currentState.currentStream, same(fallback));
          expect(controller.currentState.errorMessage, isNull);
          expect(
            container.read(generalSettingsProvider).autoSelectStreamSource,
            isTrue,
          );
          expect(container.read(generalSettingsProvider).streamServerPriority, [
            'First',
            'Second',
          ]);
        },
      );
    }

    test(
      'a cached episode list remains visible while startup buffers',
      () async {
        final pending = Completer<List<StreamResult>>();
        final startup = start(pending.future);
        await flush();
        expect(catalog.episodes, hasLength(1));
        expect(controller.currentState.uiPhase.fullscreenBlocking, isTrue);
        expect(controller.currentState.episodes, hasLength(1));
        expect(controller.currentState.isEpisodeCatalogLoading, isFalse);
        pending.complete([fallback]);
        await startup;
      },
    );

    test('terminal failure can retry a previously empty list', () async {
      await start(Future.value(const []));
      expect(controller.currentState.errorMessage, isNotEmpty);
      expect(await controller.episodeSources(), isEmpty);
      catalog.choices = [link];
      expect(await controller.episodeSources(), [link]);
      expect(catalog.sourceRequests, ['episode-1', 'episode-1']);
    });

    test(
      'a different server clears the blocking failure and resumes',
      () async {
        history.position = 42000;
        await start(Future.value(const []));
        expect(controller.currentState.errorMessage, isNotEmpty);
        catalog.choices = [link];
        final choice = (await controller.episodeSources()).single;
        catalog.pendingStreams = Completer<List<StreamResult>>()
          ..complete([first, fallback]);
        expect(await controller.switchToSource(choice), isTrue);
        expect(controller.currentState.errorMessage, isNull);
        expect(controller.currentState.activeEpisodeUrl, 'episode-1');
        expect(controller.currentState.streams, [fallback]);
        expect(player.opened, [fallback.url]);
        expect(player.seeks, [const Duration(seconds: 42)]);
        expect(catalog.streamCalls, 1);
      },
    );

    for (final failLate in [false, true]) {
      test('manual choice owns late source result (error=$failLate)', () async {
        final pending = Completer<List<StreamResult>>();
        final initial = start(pending.future);
        await flush();
        expect(controller.currentState.activeEpisodeUrl, 'episode-1');
        catalog.choices = [first, fallback];
        final choice = (await controller.episodeSources()).last;
        final before = controller.currentState.sourceSessionId;
        expect(await controller.switchToSource(choice), isTrue);
        expect(controller.currentState.sourceSessionId, isNot(before));
        player.advance(const Duration(seconds: 5));
        if (failLate) {
          pending.completeError(StateError('obsolete'));
        } else {
          pending.complete(const [
            StreamResult(url: 'https://video.test/late.mp4', source: 'First'),
          ]);
        }
        await initial;
        expect(controller.currentState.errorMessage, isNull);
        expect(controller.currentState.currentStream, same(fallback));
        expect(controller.currentState.streams, [fallback]);
        expect(player.opened, [fallback.url]);
        expect(catalog.sourceRequests, ['episode-1']);
      });
    }
  });

  group('in-page automatic', () {
    const link = StreamResult(
      url: 'https://video.test/link',
      source: 'First',
      requiresResolution: true,
    );
    const second = StreamResult(
      url: 'https://video.test/two.mp4',
      source: 'Second',
    );

    void useOnlineEpisodes() {
      (container.read(downloadedFilesProvider.notifier) as _Files).saved =
          false;
    }

    testWidgets('a real row changes the existing player with one extraction', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(402, 874);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      useOnlineEpisodes();
      final episodes = [_episode(1), _episode(2)];
      final item = _item(episodes);
      final active = ValueNotifier(episodes.first);
      addTearDown(active.dispose);
      await controller.init(
        player: player,
        item: item,
        videoUrl: episodes.first.url,
        episode: episodes.first,
        selectedSource: const StreamResult(
          url: 'https://video.test/one.mp4',
          source: 'First',
        ),
      );
      player.advance(const Duration(seconds: 5));
      final pending = Completer<List<StreamResult>>();
      catalog.choices = [link];
      catalog.results[link.url] = pending.future;
      final subscription = container.listen(playerControllerProvider, (
        _,
        state,
      ) {
        active.value = controller.currentEpisode ?? episodes.first;
      });
      addTearDown(subscription.close);
      const surface = ValueKey('same-player');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(_RowStorage()),
            downloadsProvider.overrideWith(_RowDownloads.new),
            downloadedFilesProvider.overrideWith(_Files.new),
            watchHistoryProvider.overrideWith(_History.new),
          ],
          child: MaterialApp(
            theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: ValueListenableBuilder<Episode>(
              valueListenable: active,
              builder: (_, current, _) => EpisodeWatchPage(
                item: item,
                episodes: episodes,
                current: current,
                expanded: false,
                player: const ColoredBox(key: surface, color: Colors.black),
                onPlay: controller.replaceEpisodeAutomatically,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final viewport = tester.element(find.byKey(surface));
      final row = find.byWidgetPredicate(
        (w) => w is EpisodeCard && w.episode == episodes.last,
      );
      await tester.tap(row);
      await tester.pump();
      await tester.pump();
      expect(controller.currentState.activeEpisodeUrl, episodes.last.url);
      expect(controller.currentState.currentStream, isNull);
      expect(controller.canChooseEpisodeSource, isTrue);
      expect(tester.widget<EpisodeCard>(row).isCurrent, isTrue);
      expect(catalog.sourceRequests, [episodes.last.url]);
      expect(catalog.extractions, [link.url]);
      pending.complete([second]);
      await tester.pumpAndSettle();
      expect(player.opened.last, second.url);
      expect(catalog.extractions, [link.url]);
      expect(tester.element(find.byKey(surface)), same(viewport));
      expect(Navigator.of(viewport).canPop(), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.disposeController(player: player);
    });

    test('late previous episode cannot overwrite a newer row or transfer its clock', () async {
      useOnlineEpisodes();
      player.value = player.value.copyWith(
        duration: const Duration(minutes: 24),
      );
      await startSource();
      final pending = Completer<List<StreamResult>>();
      catalog.choices = [link];
      catalog.results[link.url] = pending.future;
      final older = controller.replaceEpisodeAutomatically(_episode(2));
      await flush();
      expect(catalog.extractions, [link.url]);
      player.advance(const Duration(minutes: 3));
      controller.saveProgress();
      final bookmarks = container.read(
        continueWatchingProvider.notifier,
      ) as _ContinueWatching;
      expect(bookmarks.savedLastEpisodeUrl, isNot('episode-2'));
      expect(controller.hasConfirmedPlaybackFrame, isFalse);
      catalog.choices = [second];
      await controller.replaceEpisodeAutomatically(_episode(3));
      pending.complete([
        const StreamResult(
          url: 'https://video.test/stale.mp4',
          source: 'First',
        ),
      ]);
      await older;
      expect(controller.currentEpisode?.episode, 3);
      expect(controller.currentState.activeEpisodeUrl, 'episode-3');
      expect(catalog.sourceRequests, ['episode-2', 'episode-3']);
      expect(player.opened.skip(1), [second.url]);
    });

    testWidgets(
      'a saved episode row leaves loading without waiting for history',
      (tester) async {
        tester.view
          ..physicalSize = const Size(428, 926)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.runAsync(loadArabicSurfaceFonts);
        final episodes = [
          _episode(1).copyWith(name: 'الرحلة الأولى'),
          _episode(2).copyWith(name: 'وصول القطار'),
        ];
        final files = _Files();
        final journal = _History();
        final scope = ProviderContainer(
          overrides: [
            extensionManagerProvider.overrideWith(() => _Extensions(catalog)),
            activeProviderProvider.overrideWithValue(catalog),
            animeDataSourceSettingsProvider.overrideWith(_ArtworkSettings.new),
            playerSettingsProvider.overrideWith(_Settings.new),
            generalSettingsProvider.overrideWith(_Automatic.new),
            settingsRepositoryProvider.overrideWithValue(_SettingsRepository()),
            storageServiceProvider.overrideWithValue(_RowStorage()),
            historyRepositoryProvider.overrideWithValue(history),
            animeWitcherAccountServiceProvider.overrideWithValue(account),
            episodeWatchRepositoryProvider.overrideWithValue(_RowWatched()),
            watchHistoryProvider.overrideWith(() => journal),
            continueWatchingProvider.overrideWith(_ContinueWatching.new),
            downloadedFilesProvider.overrideWith(() => files),
            downloadsProvider.overrideWith(_RowDownloads.new),
            deviceProfileProvider.overrideWithValue(
              const AsyncData(DeviceProfile()),
            ),
          ],
        );
        addTearDown(scope.dispose);
        final visibleController = scope.read(
          app_player.playerControllerProvider.notifier,
        );
        final subscription = scope.listen(
          app_player.playerControllerProvider,
          (_, _) {},
        );
        addTearDown(subscription.close);
        await tester.runAsync(() async {
          final directory = await testDirectory.createTemp('row-');
          for (final (index, episode) in episodes.indexed) {
            final file = File('${directory.path}/${episode.url}.y4m');
            await file.writeAsBytes([
              ...ascii.encode('YUV4MPEG2 W4 H4 F2:1 Ip A1:1 C420jpeg\n'),
              ...ascii.encode('FRAME\n'),
              ...List.filled(16, 48 + index * 64),
              ...List.filled(8, 128),
            ]);
            files.fixtures[episode.url] = file;
          }
        });
        final diskWrite = Completer<void>();
        final item = _item(episodes).copyWith(title: 'مدينة النجوم');
        final firstPath = files.fixtures[episodes.first.url]!.path;
        final secondPath = files.fixtures[episodes.last.url]!.path;
        Iterable<String> openedPaths() => player.opened.map(
          (url) => url.startsWith('file:') ? Uri.parse(url).toFilePath() : url,
        );
        await tester.runAsync(() async {
          await visibleController
              .init(
                player: player,
                item: item,
                videoUrl: firstPath,
                episode: episodes.first,
              )
              .timeout(const Duration(seconds: 5));
          player.advance(const Duration(seconds: 5));
        });
        expect(visibleController.hasConfirmedPlaybackFrame, isTrue);
        const boundary = ValueKey('saved-episode-startup-surface');
        final platform = PlayerPlatformService(nativePip: false);
        final messenger = tester.binding.defaultBinaryMessenger;
        for (final channel in const [
          MethodChannel('com.yosemiteyss.flutter_volume_controller/method'),
          MethodChannel('com.yosemiteyss.flutter_volume_controller/event'),
        ]) {
          messenger.setMockMethodCallHandler(channel, (_) async => null);
          addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        }
        Future<void>? changed;
        Future<void> startRow(Episode episode) async {
          await visibleController.replaceEpisodeAutomatically(episode);
        }

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: scope,
            child: RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                locale: const Locale('ar'),
                theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: Consumer(
                  builder: (_, ref, _) {
                    final state = ref.watch(
                      app_player.playerControllerProvider,
                    );
                    return EpisodeWatchPage(
                      item: item,
                      episodes: episodes,
                      current: visibleController.currentEpisode,
                      expanded: false,
                      onPlay: (episode) => changed = startRow(episode),
                      player: Stack(
                        fit: StackFit.expand,
                        children: [
                          // Bundle demo artwork stands in for the test backend.
                          const Image(
                            image: AssetImage(
                              'assets/images/anime4k_sample.jpg',
                            ),
                            fit: BoxFit.cover,
                          ),
                          AnimeWitcherPlayerControls(
                            player: player,
                            title: item.title,
                            platformService: platform,
                            waitingForEpisodeFrame:
                                state.uiPhase.fullscreenBlocking ||
                                !visibleController.hasConfirmedPlaybackFrame,
                            onToggleEpisodeFullscreen: () {},
                            onBackPointer: () {},
                            onResize: (_) {},
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        final row = find.byWidgetPredicate(
          (w) => w is EpisodeCard && w.episode == episodes.last,
        );
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        expect(row.hitTestable(), findsOneWidget);
        final deck = tester.element(find.byType(EpisodeWatchPage));
        journal.pendingOpenWrite = diskWrite.future;
        const loading = 'جارٍ تحميل الحلقة التالية';
        try {
          await tester.tap(row);
          await tester.pump();
          // B's local payload worker may need real I/O time. The held journal
          // remains pending in both runs; the fake transport alone reports frame.
          for (var i = 0; i < 10; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 25)),
            );
            await tester.pump(const Duration(milliseconds: 30));
          }
          if (openedPaths().contains(secondPath)) {
            player.advance(const Duration(milliseconds: 100));
          }
          await tester.pump(const Duration(milliseconds: 300));
          await captureArabicSurface(
            tester,
            boundary,
            'offline-episode-history',
          );
          expect(journal.openedEpisodes, [episodes.last.url]);
          expect(diskWrite.isCompleted, isFalse);
          expect(openedPaths(), [firstPath, secondPath]);
          expect(find.text(loading), findsNothing);
          expect(visibleController.hasConfirmedPlaybackFrame, isTrue);
          expect(tester.widget<EpisodeCard>(row).isCurrent, isTrue);
          expect(tester.element(find.byType(EpisodeWatchPage)), same(deck));
          expect(catalog.sourceRequests, isEmpty);
          expect(catalog.extractions, isEmpty);
        } finally {
          diskWrite.complete();
          await tester.pump();
          if (changed != null) {
            for (var i = 0; i < 10 && player.opened.length < 2; i++) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 25)),
              );
              await tester.pump(const Duration(milliseconds: 30));
            }
          }
          await tester.pumpWidget(const SizedBox.shrink());
        }
      },
    );

    for (final rejectJournal in [false, true]) {
      test(
        'a downloaded episode does not wait for or fail with history '
        '(write rejected: $rejectJournal)',
        () async {
          final first = _episode(1);
          final second = _episode(2);
          await startSource(local: true);
          expect(controller.currentEpisode, first);
          expect(controller.hasConfirmedPlaybackFrame, isTrue);

          final journal =
              container.read(watchHistoryProvider.notifier) as _History;
          final diskWrite = Completer<void>();
          journal.pendingOpenWrite = diskWrite.future;
          final change = controller.loadEpisode(second);
          try {
            // The local payload probe runs on its worker isolate. Await the
            // backend under a bound, with the storage completion still held.
            await change.timeout(const Duration(seconds: 5));
            expect(journal.openedEpisodes, [second.url]);
            expect(controller.currentEpisode?.url, second.url);
            expect(diskWrite.isCompleted, isFalse);
            expect(player.opened, ['/saved/episode.mp4', '/saved/episode-2.mp4']);
            player.advance(const Duration(milliseconds: 100));
            await flush();
            expect(controller.hasConfirmedPlaybackFrame, isTrue);
            expect(controller.currentState.uiPhase.fullscreenBlocking, isFalse);
            expect(catalog.sourceRequests, isEmpty);
            expect(catalog.extractions, isEmpty);
            if (rejectJournal) {
              diskWrite.completeError(StateError('simulated local write failure'));
            } else {
              diskWrite.complete();
            }
            await flush();
            expect(controller.hasConfirmedPlaybackFrame, isTrue);
            expect(controller.currentState.errorMessage, isNull);
            expect(controller.currentEpisode, second);
          } finally {
            if (!diskWrite.isCompleted) diskWrite.complete();
            await change;
          }
          expect(journal.openedEpisodes, [second.url]);
          expect(player.opened, hasLength(2));
        },
      );
    }

    test('a downloaded next episode still needs no provider sources', () async {
      await startSource();
      await controller.replaceEpisodeAutomatically(_episode(2));
      expect(controller.currentEpisode?.episode, 2);
      expect(player.opened.last, '/saved/episode-2.mp4');
      expect(catalog.sourceRequests, isEmpty);
      expect(catalog.extractions, isEmpty);
    });

    test(
      'a saved choice cannot open a path that later fails validation',
      () async {
        await startSource(local: true);
        final next = _episode(2);
        final files =
            container.read(downloadedFilesProvider.notifier) as _Files;
        final previous = controller.currentState.sourceSessionId;
        final notices = container.read(notificationServiceProvider);
        addTearDown(notices.clearToasts);
        final saved = await files.resolveEpisodeFileForPlayback(
          controller.multimediaItem!,
          episode: next,
        );
        final choice = SavedEpisodePlaybackSource(saved!.path);
        files.saved = false;
        await controller.replaceEpisode(next, choice);
        expect(controller.currentEpisode, _episode(1));
        expect(controller.currentState.sourceSessionId, previous);
        expect(player.opened, ['/saved/episode.mp4']);
        expect(catalog.sourceRequests, isEmpty);
        expect(catalog.extractions, isEmpty);
        expect(notices.toasts, hasLength(1));
        final journal =
            container.read(watchHistoryProvider.notifier) as _History;
        expect(journal.openedEpisodes, isEmpty);

        files.saved = true;
        await controller.replaceEpisode(next, choice);
        expect(controller.currentEpisode, next);
        expect(player.opened, ['/saved/episode.mp4', saved.path]);
        expect(journal.openedEpisodes, [next.url]);
      },
    );
  });

  group('quality controller', () {
    const link = StreamResult(
      url: 'https://video.test/link-a',
      source: 'First',
      requiresResolution: true,
    );
    const linkB = StreamResult(
      url: 'https://video.test/link-b',
      source: 'Second',
      requiresResolution: true,
    );
    const older = StreamResult(
      url: 'https://video.test/older.mp4',
      source: 'Older',
    );
    const latest = StreamResult(
      url: 'https://video.test/selected.mp4',
      source: 'Latest',
    );
    const initialTime = Duration(seconds: 5);
    const blank = StreamResult(url: '  ', source: 'Blank');
    const unresolved = StreamResult(
      url: 'https://video.test/unresolved',
      source: 'Unresolved',
      requiresResolution: true,
    );

    setUp(() async {
      // Readiness and position belong to the fake backend, not a real file.
      player.value = player.value.copyWith(
        duration: const Duration(minutes: 24),
      );
      await startSource();
      expect(controller.hasConfirmedPlaybackFrame, isTrue);
      expect(player.state.position, initialTime);
      expect(player.opened, hasLength(1));
    });

    Completer<List<StreamResult>> gate() {
      final result = Completer<List<StreamResult>>();
      catalog.pendingStreams = result;
      return result;
    }

    test(
      'P203 a delayed resolver cannot override a later direct choice',
      () async {
        final slow = gate();
        final first = controller.switchToSource(link);
        await flush();
        expect(await controller.switchToSource(latest), isTrue);
        slow.complete([older]);
        final stale = await first;
        expect(player.opened.skip(1), [latest.url]);
        expect(controller.currentState.currentStream, same(latest));
        expect(stale, isFalse);
      },
    );

    test('P204 an older result cannot start playing while a later request is pending', () async {
      final a = gate();
      final first = controller.switchToSource(link);
      await flush();
      final b = gate();
      final second = controller.switchToSource(linkB);
      await flush();
      expect(catalog.streamCalls, 2);
      a.complete([older]);
      final stale = await first;
      final interim = player.opened.length;
      b.complete([latest]);
      expect(await second, isTrue);
      expect(interim, 1);
      expect(stale, isFalse);
      expect(player.opened.last, latest.url);
    });

    test('P205 rejection of the latest request does not resurrect the previous one', () async {
      final original = controller.currentState.currentStream;
      final a = gate();
      final first = controller.switchToSource(link);
      await flush();
      gate().complete([]);
      expect(await controller.switchToSource(linkB), isFalse);
      a.complete([older]);
      final stale = await first;
      expect(controller.currentState.currentStream, same(original));
      expect(player.opened, hasLength(1));
      expect(stale, isFalse);
    });

    test(
      'P206 overlapping direct choices open only the latest backend URL',
      () async {
        final first = controller.switchToSource(older);
        final second = controller.switchToSource(latest);
        final results = await Future.wait([first, second]);
        expect(player.opened.skip(1), [latest.url]);
        expect(results, [false, true]);
      },
    );

    test('P207 superseded backend completion does not seek the active player again', () async {
      final pending = Completer<void>();
      player.pendingOpen = pending;
      final first = controller.switchToSource(older);
      await flush();
      expect(player.opened.last, older.url);
      player.pendingOpen = null;
      expect(await controller.switchToSource(latest), isTrue);
      final seeks = player.seeks.length;
      pending.complete();
      final stale = await first;
      expect(player.seeks, hasLength(seeks));
      expect(stale, isFalse);
      expect(controller.currentState.currentStream, same(latest));
    });

    test(
      'P208 duplicate in-flight requests reuse one provider extraction',
      () async {
        final pending = gate();
        final first = controller.switchToSource(link);
        final second = controller.switchToSource(link);
        await flush();
        pending.complete([latest]);
        final results = await Future.wait([first, second]);
        expect(catalog.streamCalls, 1);
        expect(player.opened.skip(1), [latest.url]);
        expect(results, [false, true]);
      },
    );

    test('P209 retry after a failed extraction uses a fresh result', () async {
      gate().complete([]);
      expect(await controller.switchToSource(link), isFalse);
      gate().complete([latest]);
      expect(await controller.switchToSource(link), isTrue);
      expect(catalog.streamCalls, 2);
      expect(player.opened.skip(1), [latest.url]);
    });

    test('rapid A B A quality choice reuses exact pending extraction', () async {
      const stock = bool.fromEnvironment('CYCLE27_SOURCE_EXTRACTION_BASELINE');
      final selected = latest.copyWith(headers: const {
        'Referer': 'https://fixture.test/episode',
        'X-Fixture-Variant': 'A',
      });
      final session = controller.currentState.sourceSessionId;
      final seeksBefore = player.seeks.length;
      final originalOpen = player.opened.single;
      final a = gate();
      final first = controller.switchToSource(link);
      await flush();
      final b = gate();
      final second = controller.switchToSource(linkB);
      await flush();
      final unusedOrStock = gate();
      final third = controller.switchToSource(link);
      await flush();
      expect(catalog.extractions, [link.url, linkB.url, if (stock) link.url]);
      expect(catalog.streamCalls, stock ? 3 : 2);
      await controller.pause();
      b.complete([older]);
      expect(await second, isFalse);
      expect(player.opened, [originalOpen]);
      expect(player.seeks, hasLength(seeksBefore));
      a.complete([selected]);
      unusedOrStock.complete([selected]);
      expect(await Future.wait([first, third]), [false, true]);
      expect(player.opened, [originalOpen, selected.url]);
      expect(player.seeks.skip(seeksBefore), [initialTime]);
      expect(player.openingHeaders.last?['Referer'], 'https://fixture.test/episode');
      expect(player.openingHeaders.last?['X-Fixture-Variant'], 'A');
      expect(controller.currentState.currentStream, same(selected));
      expect(controller.currentState.sourceSessionId, session);
      expect(player.state.position, initialTime);
      expect(player.state.playing, isFalse);
      debugPrintSynchronously('CYCLE27_SOURCE_PENDING provider_calls=${catalog.streamCalls} accepted=1 opens=${player.opened.length-1} seeks=${player.seeks.length-seeksBefore}');
    });

    test('same-link synchronous provider reentry owns the newest choice', () async {
      const stock = bool.fromEnvironment('CYCLE27_SOURCE_EXTRACTION_BASELINE');
      final pending = gate();
      Future<bool>? nested;
      catalog.onExtraction = (url) {
        expect(url, link.url);
        catalog.onExtraction = null;
        nested = controller.switchToSource(link);
      };
      final first = controller.switchToSource(link);
      await flush();
      expect(nested, isNotNull);
      expect(catalog.streamCalls, stock ? 2 : 1);
      final seeksBefore = player.seeks.length;
      pending.complete([latest]);
      expect(await Future.wait([first, nested!]), [false, true]);
      expect(player.opened.skip(1), [latest.url]);
      expect(player.seeks.skip(seeksBefore), [initialTime]);
    });

    test('failed or completed extraction is never kept for retry', () async {
      final a = gate();
      final first = controller.switchToSource(link);
      await flush();
      final b = gate();
      final second = controller.switchToSource(linkB);
      await flush();
      a.completeError(StateError('fixture old extraction failed'));
      expect(await first, isFalse);
      final retry = gate();
      final third = controller.switchToSource(link);
      await flush();
      expect(catalog.extractions, [link.url, linkB.url, link.url]);
      b.complete([older]);
      expect(await second, isFalse);
      expect(player.opened, hasLength(1));
      retry.complete([latest]);
      expect(await third, isTrue);
      expect(player.opened.skip(1), [latest.url]);
      catalog.nextSynchronousExtractionError = StateError('fixture sync failure');
      expect(await controller.switchToSource(link), isFalse);
      expect(player.opened, hasLength(2));
      gate().complete([older]);
      expect(await controller.switchToSource(link), isTrue);
      expect(catalog.extractions, [link.url, linkB.url, link.url, link.url, link.url]);
      expect(player.opened.skip(1), [latest.url, older.url]);
      expect(player.state.position, initialTime);
    });

    test('retired same-link extraction cannot remove a new session request', () async {
      final retired = gate();
      final stale = controller.switchToSource(link);
      await flush();
      final previousSession = controller.currentState.sourceSessionId;
      controller.disposeController(player: player);
      await flush();
      await startSource();
      expect(controller.hasConfirmedPlaybackFrame, isTrue);
      expect(controller.currentState.sourceSessionId, isNot(previousSession));
      final openCount = player.opened.length;
      final seekCount = player.seeks.length;
      final fresh = gate();
      final current = controller.switchToSource(link);
      await flush();
      expect(catalog.streamCalls, 2);
      retired.complete([older]);
      expect(await stale, isFalse);
      expect(player.opened, hasLength(openCount));
      final newer = controller.switchToSource(link);
      await flush();
      expect(catalog.streamCalls, 2);
      fresh.complete([latest]);
      expect(await Future.wait([current, newer]), [false, true]);
      expect(player.opened.skip(openCount), [latest.url]);
      expect(player.seeks.skip(seekCount), [initialTime]);
      expect(controller.currentState.currentStream, same(latest));
    });

    test(
      'P210 a source switch restores position without overriding pause',
      () async {
        await controller.pause();
        expect(player.state.playing, isFalse);
        expect(await controller.switchToSource(latest), isTrue);
        expect(player.state.position, initialTime);
        expect(player.state.playing, isFalse);
        await controller.play();
        expect(player.state.playing, isTrue);
      },
    );

    test('P211 zero-position pause never autoplays the new source', () async {
      player.advance(Duration.zero);
      await controller.pause();
      expect(await controller.switchToSource(latest), isTrue);
      expect(player.opened.last, latest.url);
      expect(player.state.position, Duration.zero);
      expect(player.state.playing, isFalse);
    });

    for (final (code, event, playing) in [
      ('P212', 'pause during extraction', false),
      ('P213', 'resume during extraction', true),
      ('P214', 'background without PiP', false),
      ('P215', 'background in PiP', true),
    ]) {
      test('$code $event is respected when the new server opens', () async {
        if (code == 'P213') await controller.pause();
        final pending = gate();
        final switching = controller.switchToSource(link);
        await flush();
        switch (code) {
          case 'P212':
            await controller.pause();
          case 'P213':
            await controller.play();
          case 'P214':
          case 'P215':
            controller.setInPip(code == 'P215');
            controller.setAppBackgrounded(true);
        }
        pending.complete([latest]);
        expect(await switching, isTrue);
        expect(player.state.position, initialTime);
        expect(player.state.playing, playing);
      });
    }

    test('P216 pause while the replacement backend is opening blocks post-seek play', () async {
      final pending = Completer<void>();
      player.pendingOpen = pending;
      final switching = controller.switchToSource(latest);
      await flush();
      expect(player.opened.last, latest.url);
      await controller.pause();
      pending.complete();
      expect(await switching, isTrue);
      expect(player.state.position, initialTime);
      expect(player.state.playing, isFalse);
    });

    test(
      'P217 regular confirmed switches reuse their session and preserve play',
      () async {
        final session = controller.currentState.sourceSessionId;
        expect(await controller.switchToSource(latest), isTrue);
        expect(controller.currentState.sourceSessionId, session);
        expect(player.state.position, initialTime);
        expect(player.state.playing, isTrue);
      },
    );

    test(
      'P218 another unresolved server link is not sent to the backend',
      () async {
        gate().complete([unresolved]);
        final before = controller.currentState.currentStream;
        final ok = await controller.switchToSource(link);
        expect(player.opened, hasLength(1));
        expect(controller.currentState.currentStream, same(before));
        expect(ok, isFalse);
      },
    );

    test(
      'P219 skip unusable rows before the first playable extracted candidate',
      () async {
        gate().complete([blank, unresolved, latest, older]);
        expect(await controller.switchToSource(link), isTrue);
        expect(player.opened.skip(1), [latest.url]);
        expect(controller.currentState.currentStream, same(latest));
      },
    );

    test(
      'P220 empty direct URL preserves the playing source and position',
      () async {
        final before = controller.currentState;
        expect(await controller.switchToSource(blank), isFalse);
        expect(controller.currentState, same(before));
        expect(player.opened, hasLength(1));
        expect(player.state.position, initialTime);
      },
    );

    test('P221 empty resolution link never requests provider data', () async {
      gate().complete([latest]);
      final result = await controller.switchToSource(link.copyWith(url: '  '));
      expect(catalog.streamCalls, 0);
      expect(player.opened, hasLength(1));
      expect(result, isFalse);
    });
  });

  test(
    'closing the player releases its native video notifier listeners',
    () async {
      final episode = _episode(1);
      final video = _VideoController();
      await controller.init(
        player: player,
        item: _item([episode]),
        videoUrl: '/saved/video-fixture.mp4',
        episode: episode,
        videoViewController: video,
      );
      expect(video.listenerCount, 6);
      controller.disposeController(player: player);
      await flush();
      debugPrint(
        'METRIC playback_native_listeners_after_close=${video.listenerCount}',
      );
      expect(video.listenerCount, 0);
    },
  );

  test('MediaKit controller reuses the healthy playback clock snapshot', () async {
    void reportDuration(int seconds) {
      final duration = Duration(seconds: seconds);
      player.value = player.value.copyWith(duration: duration);
      player.durations.add(duration);
    }

    await startSource();
    reportDuration(120);
    await flush();
    player.stateReads = 0;
    for (var i = 0; i < 30; i++) {
      player.advance(Duration(milliseconds: 1000 + i * 40));
    }
    final reads = player.stateReads;
    debugPrintSynchronously('PLAYBACK0887_MEDIAKIT_STATE_READS $reads');
    expect(container.read(playerControllerProvider).showNextEpisodeOverlay, isFalse);
    reportDuration(80);
    player.advance(const Duration(seconds: 63));
    expect(container.read(playerControllerProvider).showNextEpisodeOverlay, isFalse);
    player.advance(const Duration(seconds: 66));
    expect(container.read(playerControllerProvider).nextEpisodeTitle, _episode(2).name);
    expect(container.read(playerControllerProvider).showNextEpisodeOverlay, isTrue);
    expect(reads, 30);
  });


  test('already-checked failover does not republish unchanged source statuses', () async {
    final episode = _episode(1);
    final sources = [
      for (var i = 0; i < 30; i++)
        StreamResult(url: 'https://video.test/source-$i.mp4', source: '$i'),
    ];
    await controller.init(
      player: player,
      item: _item([episode]),
      videoUrl: sources.first.url,
      episode: episode,
      selectedSource: sources.first,
    );
    controller.seedSourceCatalogue(sources);
    var duplicate = 0;
    final changes = <List<SourceAttemptStatus>>[];
    final watch = container.listen(playerControllerProvider, (previous, next) {
      final before = previous?.sourceAttempts;
      final after = next.sourceAttempts;
      if (before == null || identical(before, after)) return;
      if (before.length == after.length &&
          Iterable.generate(before.length, (i) => i).every(
            (i) => before[i].index == after[i].index && before[i].status == after[i].status,
          )) {
        duplicate++;
      } else {
        changes.add(after.take(2).map((entry) => entry.status).toList());
      }
    });
    try {
      player.errors.add('Connection reset by peer');
      await flush();
      expect(player.opened, sources.take(2).map((source) => source.url));
      expect(container.read(playerControllerProvider).currentStreamIndex, 1);
      player.advance(const Duration(seconds: 5));
      await flush();
      expect(changes, [
        [SourceAttemptStatus.failed, SourceAttemptStatus.trying],
        [SourceAttemptStatus.failed, SourceAttemptStatus.playing],
      ]);
      debugPrintSynchronously('PLAYBACK0896_DUPLICATE_SOURCE_ATTEMPTS $duplicate');
      expect(duplicate, 0);
      const stock = bool.fromEnvironment('PLAYBACK_RESUME03_BASELINE');
      debugPrintSynchronously(
        'PLAYBACK_RESUME03 checked rows=${controller.failoverAnyRows}',
      );
      expect(controller.failoverAnyRows, stock ? 30 : 0);
    } finally {
      watch.close();
    }
  });

  for (final (caseName, count, tried, expectedRows, probes) in [
    ('last candidate', 2, const {0}, 0, false),
    ('nonadjacent previous check', 8, const {0, 3}, 4, false),
    ('new unchecked batch', 8, const {0}, 8, true),
  ]) {
    test('failover retains probe policy for $caseName', () async {
      final probe = _ProbeFixture();
      addTearDown(probe.close);
      final episode = _episode(1);
      final paths = [for (var i = 0; i < count; i++) '/failover-$i.mp4'];
      final sources = [
        for (final path in paths)
          StreamResult(url: 'https://video.test$path', source: path),
      ];
      await http.runWithClient(() async {
        await controller.init(
          player: player,
          item: _item([episode]),
          videoUrl: sources.first.url,
          episode: episode,
          selectedSource: sources.first,
        );
        controller.seedSourceCatalogue(sources, tried: tried);
        player.errors.add('Connection reset by peer');
        await flush();
        if (probes) {
          expect(probe.heads.keys, paths.skip(1).take(3));
          expect(player.opened, [sources.first.url]);
          probe.completeHead(paths[1], 200, 'video/mp4');
          await flush();
          expect(
            probe.methods,
            paths.skip(1).take(3).map((path) => 'HEAD $path'),
          );
        } else {
          expect(probe.methods, isEmpty);
        }
        expect(player.opened, sources.take(2).map((source) => source.url));
        expect(container.read(playerControllerProvider).currentStreamIndex, 1);
        player.advance(const Duration(seconds: 5));
        await flush();
        expect(
          container.read(playerControllerProvider).sourceAttempts[1].status,
          SourceAttemptStatus.playing,
        );
        const stock = bool.fromEnvironment('PLAYBACK_RESUME03_BASELINE');
        debugPrintSynchronously(
          'PLAYBACK_RESUME03 $caseName rows=${controller.failoverAnyRows} heads=${probe.heads.length}',
        );
        expect(
          controller.failoverAnyRows,
          stock && count == 2 ? 2 : expectedRows,
        );
      }, probe.create);
    });
  }

  test('priority winner stops two losing health probes', () async {
    final probe = _ProbeFixture();
    addTearDown(probe.close);
    final episode = _episode(1);
    const urls = [
      'https://video.test/preferred.mp4',
      'https://video.test/secondary.mp4',
      'https://video.test/tertiary.mp4',
    ];
    await http.runWithClient(() async {
      final startup = controller.init(
        player: player,
        item: _item([episode]),
        videoUrl: episode.url,
        episode: episode,
        sourceResolution: Future.value([
          for (final url in urls)
            StreamResult(
              url: url,
              source: 'mirror',
              headers: const {'Referer': 'https://catalog.test'},
            ),
        ]),
      );
      await flush();
      expect(probe.heads.keys, [
        '/preferred.mp4',
        '/secondary.mp4',
        '/tertiary.mp4',
      ]);
      probe.completeHead('/tertiary.mp4', 405, 'text/html');
      await probe.stalledBody.future.timeout(const Duration(seconds: 2));
      expect(probe.fallbackHeaders['range'], 'bytes=0-511');
      expect(probe.fallbackHeaders['referer'], 'https://catalog.test');
      expect(player.opened, isEmpty);
      expect(probe.liveLosers, 2);
      probe.completeHead('/preferred.mp4', 200, 'video/mp4');
      await startup.timeout(const Duration(seconds: 2));
      await flush();
      expect(player.opened, [urls.first]);
      expect(container.read(playerControllerProvider).currentStreamIndex, 0);
      expect(probe.methods, [
        'HEAD /preferred.mp4',
        'HEAD /secondary.mp4',
        'HEAD /tertiary.mp4',
        'GET /tertiary.mp4',
      ]);
      const baseline = bool.fromEnvironment('PLAYBACK_MEASURE_0932_BASELINE');
      debugPrintSynchronously('PLAYBACK0932_LIVE_LOSERS ${probe.liveLosers}');
      expect(probe.liveLosers, baseline ? 2 : 0);
    }, probe.create);
  });

  for (final count in [7, 8, 32]) {
    test(
      'parallel startup preserves ordered $count-mirror snapshots',
      () async {
        final probe = _ProbeFixture();
        addTearDown(probe.close);
        final episode = _episode(1);
        final paths = [for (var i = 0; i < count; i++) '/batch-$i.mp4'];
        final sources = [
          for (final path in paths)
            StreamResult(url: 'https://video.test$path', source: path),
        ];
        final snapshots = <List<SourceAttemptEntry>>[];
        final watch = container.listen(playerControllerProvider, (
          before,
          next,
        ) {
          final attempts = next.sourceAttempts;
          if (attempts.length == count &&
              !identical(before?.sourceAttempts, attempts)) {
            snapshots.add(attempts);
          }
        });
        addTearDown(watch.close);

        await http.runWithClient(() async {
          final startup = controller.init(
            player: player,
            item: _item([episode]),
            videoUrl: episode.url,
            episode: episode,
            sourceResolution: Future.value(sources),
          );
          await flush();
          expect(probe.heads.keys, paths.take(3));
          expect(player.opened, isEmpty);
          expect(snapshots, hasLength(2));
          final (pending, checking) = (snapshots[0], snapshots[1]);
          for (var i = 0; i < count; i++) {
            expect(pending[i].index, i);
            expect(checking[i].index, i);
            expect(pending[i].status, SourceAttemptStatus.pending);
            expect(
              checking[i].status,
              i < 3 ? SourceAttemptStatus.trying : SourceAttemptStatus.pending,
            );
            if (i >= 3) expect(checking[i], same(pending[i]));
          }

          probe.completeHead(paths.first, 200, 'video/mp4');
          await startup.timeout(const Duration(seconds: 2));
          player.advance(const Duration(seconds: 1));
          await flush();
          expect(player.opened, [sources.first.url]);
          expect(probe.methods, paths.take(3).map((path) => 'HEAD $path'));
          final playing = container
              .read(playerControllerProvider)
              .sourceAttempts;
          expect(playing.first.status, SourceAttemptStatus.playing);
          expect(checking.first.status, SourceAttemptStatus.trying);
          expect(pending.first.status, SourceAttemptStatus.pending);
        }, probe.create);
      },
    );
  }

  test(
    'an early lower health success still waits for the preferred failure',
    () async {
      final probe = _ProbeFixture();
      addTearDown(probe.close);
      final episode = _episode(1);
      final sources = [
        const StreamResult(
          url: 'https://video.test/preferred.mp4',
          source: 'first',
        ),
        const StreamResult(
          url: 'https://video.test/secondary.mp4',
          source: 'second',
        ),
      ];
      await http.runWithClient(() async {
        final startup = controller.init(
          player: player,
          item: _item([episode]),
          videoUrl: episode.url,
          episode: episode,
          sourceResolution: Future.value(sources),
        );
        await flush();
        expect(probe.heads.keys, ['/preferred.mp4', '/secondary.mp4']);
        probe.completeHead('/secondary.mp4', 200, 'video/mp4');
        await flush();
        expect(player.opened, isEmpty);
        probe.completeHead('/preferred.mp4', 405, 'text/html');
        await startup.timeout(const Duration(seconds: 2));
        expect(player.opened, [sources.last.url]);
        expect(probe.methods, [
          'HEAD /preferred.mp4',
          'HEAD /secondary.mp4',
          'GET /preferred.mp4',
        ]);
      }, probe.create);
    },
  );

  test('player opens a prepared source without resolving it again', () async {
    final episode = _episode(1);
    final prepared = Completer<List<StreamResult>>();
    final startup = controller.init(
      player: player,
      item: _item([episode]),
      videoUrl: episode.url,
      episode: episode,
      selectedSource: const StreamResult(
        url: 'witanime-source://stream/picked',
        source: 'GoFile',
        requiresResolution: true,
      ),
      sourceResolution: prepared.future,
    );
    await flush();
    expect(player.opened, isEmpty);
    expect(catalog.streamCalls, 0);
    const url = 'https://video.test/prepared.mp4';
    prepared.complete(const [StreamResult(url: url, source: 'GoFile')]);
    await startup;
    expect(player.opened, [url]);
    expect(catalog.streamCalls, 0);
  });

  test('debug output redacts stream, header, DRM and license values', () async {
    final messages = <String>[];
    final previous = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) messages.add(message);
    };
    addTearDown(() => debugPrint = previous);
    const url =
        'https://user:password@video.test/private-path?token=stream-secret';
    final native = _ReadinessNative()..renderer.complete();
    player.native = native;
    await controller.init(
      player: player,
      item: _item([_episode(1)]),
      videoUrl: url,
      episode: _episode(1),
      selectedSource: const StreamResult(
        url: url,
        source: 'Selected',
        headers: {
          'Authorization': 'Bearer auth-secret',
          'Cookie': 'session=cookie-secret',
          'X-Custom': 'custom-secret',
        },
        drmKid: '0123456789abcdef0123456789abcdef',
        drmKey: 'abcdef0123456789abcdef0123456789',
        licenseUrl: 'https://license.test/private-license?token=license-secret',
      ),
    );
    player.logs.add(
      const media.PlayerLog(
        prefix: 'ffmpeg',
        level: 'error',
        text: 'Opening https://video.test/engine-path?token=engine-secret',
      ),
    );
    player.logs.add(
      const media.PlayerLog(
        prefix: 'ffmpeg',
        level: 'error',
        text: 'server rejected custom-secret',
      ),
    );
    player.logs.add(
      const media.PlayerLog(
        prefix: 'ffmpeg',
        level: 'error',
        text: 'X-Unknown: engine-header-secret',
      ),
    );
    await flush();
    final output = messages.join('\n');
    for (final secret in [
      'password',
      'private-path',
      'stream-secret',
      'auth-secret',
      'cookie-secret',
      'custom-secret',
      '0123456789abcdef0123456789abcdef',
      'abcdef0123456789abcdef0123456789',
      'private-license',
      'license-secret',
      'engine-path',
      'engine-secret',
      'engine-header-secret',
    ]) {
      expect(output, isNot(contains(secret)), reason: secret);
    }
    expect(output, contains('redacted'));
    expect(output, contains('[MPV/error]'));
    // Only logging changes: playback still receives the original credentials.
    expect(player.opened, [url]);
    expect(
      native.properties['http-header-fields'],
      contains('Bearer auth-secret'),
    );
    expect(
      native.properties['demuxer-lavf-o'],
      contains('abcdef0123456789abcdef0123456789'),
    );
    expect(
      native.properties['tls-verify'],
      isNot('no'),
      reason: 'Native playback must keep TLS certificate verification enabled',
    );
  });

  test(
    'native live playback keeps TLS certificate verification enabled',
    () async {
      final native = _ReadinessNative()..renderer.complete();
      player.native = native;
      final episode = _episode(1, url: 'https://video.test/live/channel');

      await controller.init(
        player: player,
        item: _item(<Episode>[episode], type: MultimediaContentType.livestream),
        videoUrl: episode.url,
        episode: episode,
        selectedSource: StreamResult(url: episode.url, source: 'Live'),
      );

      expect(
        native.properties['tls-verify'],
        isNot('no'),
        reason: 'Live playback must not disable certificate validation',
      );
    },
  );

  for (final next in [false, true]) {
    test(
      'series header preserves episode titles during ${next ? 'next' : 'selected'} playback',
      () async {
        final first = _episode(1).copyWith(name: 'Original first title');
        final second = _episode(2).copyWith(name: 'Original second title');
        await controller.init(
          player: player,
          item: _item([first, second]),
          videoUrl: '/saved/episode-1.mp4',
          episode: first,
        );
        player.advance(const Duration(seconds: 5));
        await flush();
        expect(controller.currentState.playerTitle, 'Saved show');
        expect(controller.currentEpisode?.name, first.name);

        if (next) {
          final before = controller.nextReads;
          await controller.playNextEpisode();
          final reads = controller.nextReads - before;
          debugPrint('PLAYBACK0859_NEXT_EPISODE_LOOKUPS $reads');
          expect(reads, 1);
        } else {
          await controller.loadEpisode(second);
        }
        expect(controller.currentState.playerTitle, 'Saved show');
        expect(controller.currentEpisode?.name, second.name);
      },
    );
  }

  Future<_Player> replaceRoute({bool live = false}) async {
    controller.disposeController(player: player);
    final replacement = _Player();
    additionalPlayers.add(replacement);
    final episode = _episode(4);
    final url = live ? 'https://video.test/new.m3u8' : '/saved/replacement.mp4';
    await controller.init(
      player: replacement,
      item: _item(
        [episode],
        url: 'anime-b',
        type: live
            ? MultimediaContentType.livestream
            : MultimediaContentType.anime,
      ),
      videoUrl: url,
      episode: episode,
      selectedSource: live ? StreamResult(url: url, source: 'Live') : null,
    );
    replacement.advance(const Duration(seconds: 5));
    await flush();
    return replacement;
  }

  group('transport ownership', () {
    _registerSeekCases(
      () => controller,
      () => player,
      () => startSource(local: true),
      () => replaceRoute(),
      flush,
    );
  });

  Future<Completer<void>> pageEntryGate(WidgetTester tester) async {
    // Real IO continuations must not wait on fake-zone microtasks after expiry.
    final gate = (await tester.runAsync(() async => Completer<void>()))!;
    Timer(const Duration(milliseconds: 500), gate.complete);
    return gate;
  }

  Future<({Future<void> done})> prepareEntry(
    WidgetTester tester, {
    required Future<void> localPlaybackReady,
    String url = '/saved/entry.mp4',
    _Player? target,
    _ReadinessNative? native,
  }) async {
    final activePlayer = target ?? player;
    late Future<void> startup;
    await tester.runAsync(() async {
      final activeNative = native ?? (_ReadinessNative()..renderer.complete());
      activePlayer.native = activeNative;
      final episode = _episode(1);
      startup = controller.init(
        player: activePlayer,
        item: _item([episode, _episode(2)]),
        videoUrl: url,
        episode: episode,
        selectedSource: StreamResult(url: url, source: 'Selected'),
        localPlaybackReady: localPlaybackReady,
      );
      await activeNative.readinessReached.future;
    });
    return (done: startup);
  }

  testWidgets('local engine waits until 500 ms from page entry', (
    tester,
  ) async {
    final ready = (await pageEntryGate(tester)).future;
    await tester.pump(const Duration(milliseconds: 200));
    final entry = await prepareEntry(tester, localPlaybackReady: ready);
    expect(player.opened, isEmpty);
    expect(player.state.playing, isFalse);
    await tester.pump(const Duration(milliseconds: 299));
    expect(player.opened, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.runAsync(() => entry.done);
    expect(player.opened, ['/saved/entry.mp4']);
  });

  testWidgets('remote engine does not wait for the local entry deadline', (
    tester,
  ) async {
    final ready = (await pageEntryGate(tester)).future;
    final entry = await prepareEntry(
      tester,
      localPlaybackReady: ready,
      url: 'https://video.test/entry.mp4',
    );
    await tester.runAsync(() => entry.done);
    expect(player.opened, ['https://video.test/entry.mp4']);
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('slow local preparation does not add another 500 ms', (
    tester,
  ) async {
    final ready = (await pageEntryGate(tester)).future;
    final native = (await tester.runAsync(() async => _ReadinessNative()))!;
    final entry = await prepareEntry(
      tester,
      localPlaybackReady: ready,
      native: native,
    );
    await tester.pump(const Duration(milliseconds: 700));
    expect(player.opened, isEmpty);
    await tester.runAsync(() async {
      native.renderer.complete();
      await entry.done;
    });
    expect(player.opened, ['/saved/entry.mp4']);
  });

  testWidgets('leaving before the local deadline prevents engine open', (
    tester,
  ) async {
    final ready = (await pageEntryGate(tester)).future;
    final entry = await prepareEntry(tester, localPlaybackReady: ready);
    await tester.runAsync(
      () async => controller.disposeController(player: player),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(() => entry.done);
    expect(player.opened, isEmpty);
  });

  testWidgets(
    'replacement route gets its own deadline and abandons the old open',
    (tester) async {
      final oldReady = (await pageEntryGate(tester)).future;
      final oldEntry = await prepareEntry(tester, localPlaybackReady: oldReady);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.runAsync(
        () async => controller.disposeController(player: player),
      );
      final replacement = (await tester.runAsync(() async => _Player()))!;
      additionalPlayers.add(replacement);
      final ready = (await pageEntryGate(tester)).future;
      final entry = await prepareEntry(
        tester,
        localPlaybackReady: ready,
        target: replacement,
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() => oldEntry.done);
      expect(player.opened, isEmpty);
      expect(replacement.opened, isEmpty);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.runAsync(() => entry.done);
      expect(player.opened, isEmpty);
      expect(replacement.opened, ['/saved/entry.mp4']);
    },
  );

  testWidgets(
    'changing source before the deadline abandons the pending local open',
    (tester) async {
      final ready = (await pageEntryGate(tester)).future;
      final entry = await prepareEntry(tester, localPlaybackReady: ready);
      await tester.runAsync(() async {
        await controller.switchToSource(
          const StreamResult(
            url: 'https://video.test/replacement.mp4',
            source: 'Replacement',
          ),
        );
      });
      expect(player.opened, ['https://video.test/replacement.mp4']);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(() => entry.done);
      expect(player.opened, ['https://video.test/replacement.mp4']);
    },
  );

  for (final resumeMs in [0, 90000]) {
    testWidgets(
      'background pause remains effective at the local deadline with bookmark $resumeMs',
      (tester) async {
        history.position = resumeMs;
        player.value = player.value.copyWith(
          duration: const Duration(minutes: 20),
        );
        final ready = (await pageEntryGate(tester)).future;
        final entry = await prepareEntry(tester, localPlaybackReady: ready);
        await tester.runAsync(() async {
          controller.setAppBackgrounded(true);
          await controller.pause(onlyWhileBackgrounded: true);
        });
        expect(player.state.playing, isFalse);
        await tester.pump(const Duration(milliseconds: 500));
        await tester.runAsync(() => entry.done);
        expect(player.opened, ['/saved/entry.mp4']);
        if (resumeMs > 0) {
          expect(player.seeks, [Duration(milliseconds: resumeMs)]);
        }
        expect(player.state.playing, isFalse);
      },
    );
  }

  for (final inPip in [false, true]) {
    testWidgets(
      '${inPip ? 'PiP' : 'returning foreground before the deadline'} allows local autoplay',
      (tester) async {
        final ready = (await pageEntryGate(tester)).future;
        final entry = await prepareEntry(tester, localPlaybackReady: ready);
        await tester.runAsync(() async {
          controller.setAppBackgrounded(true);
          if (inPip) {
            controller.setInPip(true);
          } else {
            await controller.pause(onlyWhileBackgrounded: true);
            controller.setAppBackgrounded(false);
          }
        });
        await tester.pump(const Duration(milliseconds: 500));
        await tester.runAsync(() => entry.done);
        expect(player.state.playing, isTrue);
      },
    );
  }

  testWidgets(
    'next downloaded episode reuses the elapsed page-entry deadline',
    (tester) async {
      final ready = (await pageEntryGate(tester)).future;
      final entry = await prepareEntry(tester, localPlaybackReady: ready);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(() async {
        await entry.done;
        player.advance(const Duration(seconds: 5));
        await controller.playNextEpisode();
      });
      expect(player.opened, ['/saved/entry.mp4', '/saved/episode-2.mp4']);
    },
  );

  test(
    'brief buffering foreground does not refresh a healthy source',
    () async {
      await startSource();
      final pending = Completer<List<StreamResult>>();
      catalog.pendingStreams = pending;
      player.buffers.add(true);
      await Future<void>.delayed(const Duration(milliseconds: 450));
      controller.setAppBackgrounded(false);
      await flush();
      expect(catalog.streamCalls, 0);
      expect(connectivityChecks, 0);
      // No error, no pause, no ten-minute expiry, no 12-second stall occurred.
    },
  );

  test('completed native movie removes progress using item identity', () async {
    final item = MultimediaItem(
      title: 'native',
      url: 'same',
      posterUrl: '',
      provider: 'com.fares669.animewitcher.native',
      contentType: MultimediaContentType.movie,
    );
    await controller.init(
      player: player,
      item: item,
      videoUrl: 'https://video.test/movie.mp4',
    );
    player.value = player.value.copyWith(
      position: const Duration(seconds: 95),
      duration: const Duration(seconds: 100),
    );
    controller.saveProgress();
    await flush();
    final history =
        container.read(continueWatchingProvider.notifier) as _ContinueWatching;
    expect(history.removedItem, same(item));
    expect(history.unqualifiedRemovals, 0);
  });

  test(
    'legacy untagged playback progress preserves its original identity',
    () async {
      final item = MultimediaItem(
        title: 'legacy',
        url: 'same',
        posterUrl: '',
        contentType: MultimediaContentType.movie,
      );
      await controller.init(
        player: player,
        item: item,
        videoUrl: 'https://video.test/movie.mp4',
      );
      player.value = player.value.copyWith(
        position: const Duration(seconds: 50),
        duration: const Duration(seconds: 100),
      );
      controller.saveProgress();
      await flush();
      final history = container.read(
        continueWatchingProvider.notifier,
      ) as _ContinueWatching;
      expect(history.saved?.provider, isNull);
      expect(history.saved?.url, item.url);
    },
  );

  test('transient error waits for progress before refreshing source', () async {
    await startSource();
    final pending = Completer<List<StreamResult>>();
    catalog.pendingStreams = pending;
    player.advance(const Duration(seconds: 6));
    player.errors.add('Failed to open external subtitle');
    await flush();
    expect(catalog.streamCalls, 0);
    player.advance(const Duration(seconds: 7));
    await Future<void>.delayed(const Duration(milliseconds: 2100));
    expect(catalog.streamCalls, 0);
    expect(connectivityChecks, 0);
  });

  test(
    'recovery regression: reopen error at zero respects in-flight guard',
    () async {
      await startSource(live: true);
      player.value = player.value.copyWith(
        duration: const Duration(minutes: 24),
      );
      player.advance(const Duration(seconds: 90));
      final pending = Completer<void>();
      player.pendingPause = pending;
      player.errors.add('Network stalled');
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      await flush();
      expect(player.opened, hasLength(2));
      expect(player.state.position, Duration.zero);
      player.errors.add('Network stalled while reopen is preparing');
      await flush();
      expect(
        controller.currentState.sourceAttempts.first.status.name,
        isNot('failed'),
      );
      expect(controller.currentState.uiPhase.kind.name, isNot('error'));
      pending.complete();
      await flush();
    },
  );

  test(
    'recovery regression: old position callback cannot unlock in-flight check',
    () async {
      await startSource(live: true);
      pendingConnectivity = Completer<List<String>>();
      player.errors.add('Network stalled');
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      await flush();
      expect(connectivityChecks, 1);
      player.advance(const Duration(seconds: 6));
      player.errors.add('Network stalled again');
      await flush();
      expect(connectivityChecks, 1);
      pendingConnectivity!.complete(<String>['none']);
      await flush();
    },
  );

  test(
    'recovery regression: reconnect retains checkpoint across engine reset',
    () async {
      await startSource(live: true);
      player.value = player.value.copyWith(
        duration: const Duration(minutes: 24),
      );
      player.advance(const Duration(seconds: 90));
      pendingConnectivity = Completer<List<String>>();
      player.errors.add('Network stalled');
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      await flush();
      player.value = player.value.copyWith(position: Duration.zero);
      pendingConnectivity!.complete(<String>['wifi']);
      await flush();
      expect(player.opened, hasLength(2));
      expect(player.seeks, [const Duration(seconds: 90)]);
      expect(player.state.position, const Duration(seconds: 90));
      expect(player.state.playing, isTrue);
    },
  );

  test('engine reset to zero is not mistaken for recovery progress', () async {
    await startSource(live: true);
    player.value = player.value.copyWith(duration: const Duration(minutes: 24));
    player.advance(const Duration(seconds: 90));
    player.errors.add('Network stalled');
    player.value = player.value.copyWith(position: Duration.zero);
    await Future<void>.delayed(const Duration(milliseconds: 2100));
    await flush();
    expect(player.opened, hasLength(2));
    expect(player.seeks, [const Duration(seconds: 90)]);
    expect(player.state.position, const Duration(seconds: 90));
  });

  test('recovery regression: generic HLS name retains VOD bookmark', () async {
    history.position = 90000;
    player.value = player.value.copyWith(duration: const Duration(minutes: 24));
    final episode = _episode(1);
    await controller.init(
      player: player,
      item: _item([episode]),
      videoUrl: 'https://video.test/episode/stream.m3u8',
      episode: episode,
      selectedSource: StreamResult(
        url: 'https://video.test/episode/stream.m3u8',
        source: 'Selected',
      ),
    );
    expect(controller.currentState.isLive, isFalse);
    expect(player.seeks, [const Duration(seconds: 90)]);
    expect(player.state.position, const Duration(seconds: 90));
  });

  test('recovery regression: failed recovery seek stays paused instead of playing zero', () async {
    await startSource(live: true);
    player.value = player.value.copyWith(duration: const Duration(minutes: 24));
    player.advance(const Duration(seconds: 90));
    player.seekThrows = true;
    player.errors.add('Network stalled');
    await Future<void>.delayed(const Duration(milliseconds: 2100));
    await flush();
    expect(player.opened, hasLength(2));
    expect(player.seeks, [const Duration(seconds: 90)]);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(player.state.position, Duration.zero);
    expect(player.state.playing, isFalse);
    controller.disposeController(player: player);
    await flush();
  });
  test(
    'connected network notification during brief buffering does not reopen',
    () async {
      await startSource();
      player.buffers.add(true);
      await Future<void>.delayed(const Duration(milliseconds: 450));
      final delivered = Completer<void>();
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            'dev.fluttercommunity.plus/connectivity_status',
            const StandardMethodCodec().encodeSuccessEnvelope(['wifi']),
            (_) => delivered.complete(),
          );
      await delivered.future;
      await flush();
      expect(connectivityChecks, 0);
      expect(catalog.streamCalls, 0);
      expect(player.opened, hasLength(1));
    },
  );

  test(
    'pausing during the error observation window cancels recovery',
    () async {
      await startSource();
      player.errors.add('Connection reset by peer');
      await controller.pause();
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      expect(connectivityChecks, 0);
      expect(catalog.streamCalls, 0);
      expect(player.opened, hasLength(1));
      expect(player.state.playing, isFalse);
    },
  );

  test(
    'offline recovery checkpoint clears when original playback advances',
    () async {
      await startSource(live: true);
      pendingConnectivity = Completer<List<String>>();
      player.errors.add('Connection reset by peer');
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      pendingConnectivity!.complete(['none']);
      await flush();
      player.advance(const Duration(seconds: 20));
      await controller.pause();
      await controller.play();
      await flush();
      expect(player.opened, hasLength(1));
      expect(connectivityChecks, 1);
      expect(player.state.position, const Duration(seconds: 20));
    },
  );

  test('local playback recovery never checks a router connection', () async {
    await startSource(local: true);
    player.errors.add('Connection reset by peer');
    await Future<void>.delayed(const Duration(milliseconds: 2100));
    await flush();
    expect(connectivityChecks, 0);
    expect(catalog.streamCalls, 0);
    expect(player.opened, ['/saved/episode.mp4']);
  });

  test(
    'late signed URL recovery cannot reopen a replacement download',
    () async {
      await startSource();
      final pending = Completer<List<StreamResult>>();
      catalog.pendingStreams = pending;
      player.errors.add('Connection reset by peer');
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      await flush();
      expect(
        catalog.streamCalls,
        1,
        reason: 'Recovery must reach the pending resolver',
      );
      final replacement = await replaceRoute();
      pending.complete([
        StreamResult(url: 'https://video.test/stale.mp4', source: 'Resolved'),
      ]);
      await flush();
      expect(
        controller.currentState.currentStream?.url,
        '/saved/replacement.mp4',
      );
      expect(replacement.opened, ['/saved/replacement.mp4']);
    },
  );

  test('late Wi-Fi check cannot reopen a replacement download', () async {
    await startSource();
    final pending = Completer<List<String>>();
    pendingConnectivity = pending;
    player.errors.add('Connection reset by peer');
    await Future<void>.delayed(const Duration(milliseconds: 2100));
    await flush();
    expect(connectivityChecks, 1);
    final replacement = await replaceRoute();
    pending.complete(['wifi']);
    await flush();
    expect(replacement.opened, ['/saved/replacement.mp4']);
    expect(catalog.streamCalls, 0);
  });

  test(
    'late manual source resolution cannot hijack a replacement route',
    () async {
      await startSource(local: true);
      final pending = Completer<List<StreamResult>>();
      catalog.pendingStreams = pending;
      final switching = controller.switchToSource(
        StreamResult(
          url: 'https://video.test/provider-page',
          source: 'Provider',
          requiresResolution: true,
        ),
      );
      await flush();
      expect(catalog.streamCalls, 1);
      final replacement = await replaceRoute();
      pending.complete([
        StreamResult(url: 'https://video.test/stale.mp4', source: 'Resolved'),
      ]);
      expect(await switching, isFalse);
      expect(replacement.opened, ['/saved/replacement.mp4']);
    },
  );

  for (final next in [false, true]) {
    test(
      'late ${next ? 'next' : 'selected'} episode pause cannot reopen a replacement route',
      () async {
        await startSource(local: true);
        final pending = Completer<void>();
        player.pendingPause = pending;
        final transition = next
            ? controller.playNextEpisode()
            : controller.loadEpisode(_episode(2));
        await flush();
        final replacement = await replaceRoute();
        pending.complete();
        await transition;
        await flush();
        expect(controller.currentEpisode?.url, 'episode-4');
        expect(replacement.opened, ['/saved/replacement.mp4']);
      },
    );
  }

  Future<void> startLive() async {
    final episode = _episode(1);
    await controller.init(
      player: player,
      item: _item([episode], type: MultimediaContentType.livestream),
      videoUrl: 'https://video.test/live.m3u8',
      episode: episode,
      selectedSource: StreamResult(
        url: 'https://video.test/live.m3u8',
        source: 'Live',
      ),
    );
    player.advance(const Duration(seconds: 5));
    await flush();
  }

  test('explicit live metadata still skips saved VOD bookmarks', () async {
    history.position = 90000;
    player.value = player.value.copyWith(duration: const Duration(minutes: 24));
    await startLive();
    expect(controller.currentState.isLive, isTrue);
    expect(player.seeks, isEmpty);
  });

  test('replacement route resets an old pending stall recovery', () async {
    await startLive();
    final pending = Completer<void>();
    player.pendingOpen = pending;
    player.errors.add('Network stalled');
    await flush();
    expect(player.opened, hasLength(2));
    final replacement = await replaceRoute(live: true);
    replacement.errors.add('Network stalled');
    await flush();
    expect(replacement.opened, hasLength(2));
    pending.complete();
    await flush();
  });

  test(
    'old stall completion cannot clear the replacement recovery guard',
    () async {
      await startLive();
      final oldPending = Completer<void>();
      player.pendingOpen = oldPending;
      player.errors.add('Network stalled');
      await flush();
      expect(player.opened, hasLength(2));
      final replacement = await replaceRoute(live: true);
      final newPending = Completer<void>();
      replacement.pendingOpen = newPending;
      replacement.errors.add('Network stalled');
      await flush();
      expect(replacement.opened, hasLength(2));
      oldPending.complete();
      await flush();
      replacement.advance(const Duration(seconds: 5));
      replacement.errors.add('Network stalled');
      await flush();
      expect(replacement.opened, hasLength(2));
      newPending.complete();
      await flush();
    },
  );

  test(
    'local startup skips network cookie and cache directory preparation',
    () async {
      final pendingDirectory = Completer<String>();
      var temporaryLookups = 0;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async {
          if (call.method == 'getTemporaryDirectory') {
            temporaryLookups++;
            return pendingDirectory.future;
          }
          return testDirectory.path;
        },
      );
      final native = _ReadinessNative()..renderer.complete();
      player.native = native;
      final startup = startSource(local: true);
      try {
        await player.openedSignal.future.timeout(const Duration(seconds: 2));
        expect(temporaryLookups, 0);
        expect(native.properties, isNot(contains('cookies-file')));
        expect(native.properties, isNot(contains('cache-dir')));
      } finally {
        pendingDirectory.complete(testDirectory.path);
        await startup;
        messenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => call.method == 'getApplicationSupportDirectory'
              ? testDirectory.path
              : '/nonexistent/player-tests',
        );
      }
    },
  );

  test(
    'remote startup preserves network cookie and cache properties',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => testDirectory.path,
      );
      final native = _ReadinessNative()..renderer.complete();
      player.native = native;
      try {
        await startSource();
        expect(native.properties['cookies-file'], endsWith('mpv_cookies.txt'));
        expect(native.properties['cache-dir'], testDirectory.path);
      } finally {
        messenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => call.method == 'getApplicationSupportDirectory'
              ? testDirectory.path
              : '/nonexistent/player-tests',
        );
      }
    },
  );

  test(
    'startup waits for native properties before renderer readiness',
    () async {
      final pending = Completer<void>();
      final native = _ReadinessNative()..pendingProperties = pending;
      player.native = native;
      final episode = _episode(1);
      final startup = controller.init(
        player: player,
        item: _item([episode]),
        videoUrl: '/saved/episode.mp4',
        episode: episode,
      );
      try {
        await native.firstPropertyWrite.future.timeout(
          const Duration(seconds: 2),
        );
        expect(native.propertyWrites, 1);
        expect(native.openEntered, isFalse);
      } finally {
        pending.complete();
        native.renderer.complete();
        await startup;
      }
    },
  );

  test(
    'startup waits for native renderer before taking the shared open lock',
    () async {
      final native = _ReadinessNative();
      player.native = native;
      final episode = _episode(1);
      final startup = controller.init(
        player: player,
        item: _item([episode]),
        videoUrl: '/saved/episode.mp4',
        episode: episode,
      );
      await native.readinessReached.future.timeout(const Duration(seconds: 1));
      await flush();
      var nextEngineCanStart = false;
      final nextEngine = media.NativePlayer.lock.synchronized(
        () => nextEngineCanStart = true,
      );
      try {
        await flush();
        expect(nextEngineCanStart, isTrue);
        expect(native.openEntered, isFalse);
      } finally {
        native.renderer.complete();
        await startup;
        await nextEngine;
      }
      expect(native.openEntered, isTrue);
      expect(player.opened, ['/saved/episode.mp4']);
    },
  );

  test(
    'late renderer readiness cannot enter an abandoned native open',
    () async {
      final native = _ReadinessNative();
      player.native = native;
      final episode = _episode(1);
      final startup = controller.init(
        player: player,
        item: _item([episode]),
        videoUrl: '/saved/episode.mp4',
        episode: episode,
      );
      await native.readinessReached.future.timeout(const Duration(seconds: 1));
      await flush();
      final replacement = await replaceRoute();
      native.renderer.complete();
      await startup;
      await flush();
      expect(native.openEntered, isFalse);
      expect(player.opened, isEmpty);
      expect(replacement.opened, ['/saved/replacement.mp4']);
    },
  );

  for (final pausing in [true, false]) {
    test(
      '${pausing ? 'pause' : 'play'} waits for renderer outside the shared native lock',
      () async {
        await startSource(local: true);
        final native = _ReadinessNative();
        player.native = native;
        final operation = pausing ? controller.pause() : controller.play();
        await native.readinessReached.future.timeout(
          const Duration(seconds: 1),
        );
        await flush();
        var nextEngineCanStart = false;
        final nextEngine = media.NativePlayer.lock.synchronized(
          () => nextEngineCanStart = true,
        );
        try {
          await flush();
          expect(nextEngineCanStart, isTrue);
          expect(pausing ? native.pauseEntered : native.playEntered, isFalse);
        } finally {
          native.renderer.complete();
          await operation;
          await nextEngine;
        }
        expect(pausing ? native.pauseEntered : native.playEntered, isTrue);
      },
    );

    test(
      'late renderer cannot ${pausing ? 'pause' : 'play'} an abandoned player',
      () async {
        await startSource(local: true);
        final native = _ReadinessNative();
        player.native = native;
        final operation = pausing ? controller.pause() : controller.play();
        await native.readinessReached.future.timeout(
          const Duration(seconds: 1),
        );
        await flush();
        final replacement = await replaceRoute();
        native.renderer.complete();
        await operation;
        expect(pausing ? native.pauseEntered : native.playEntered, isFalse);
        expect(replacement.opened, ['/saved/replacement.mp4']);
      },
    );
  }

  for (final resumeBeforeReady in [true, false]) {
    test(
      'lifecycle pause ${resumeBeforeReady ? 'is cancelled on foreground' : 'dispatches while backgrounded'} after renderer readiness',
      () async {
        await startSource(local: true);
        final native = _ReadinessNative();
        player.native = native;
        controller.setAppBackgrounded(true);
        final pausing = controller.pause(onlyWhileBackgrounded: true);
        await native.readinessReached.future.timeout(
          const Duration(seconds: 1),
        );
        await flush();
        if (resumeBeforeReady) controller.setAppBackgrounded(false);
        native.renderer.complete();
        await pausing;
        expect(native.pauseEntered, !resumeBeforeReady);
        expect(player.state.playing, resumeBeforeReady);
      },
    );
  }

  for (final payload in [
    '#EXTM3U\n#EXT-X-TARGETDURATION:12\nhttps://video.test/segment.ts\n',
    '<?xml version="1.0"?><MPD><Period /></MPD>',
    '<!doctype html><html><body>Sign in</body></html>',
  ]) {
    test(
      'local text artifact is rejected before native startup without remote fallback: ${payload.substring(0, 8)}',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'aw-local-payload-',
        );
        final file = await File('${directory.path}/episode.mp4')
            .writeAsString(payload);
        try {
          final episode = _episode(1);
          final native = _ReadinessNative();
          player.native = native;
          await controller
              .init(
                player: player,
                item: _item([episode]),
                videoUrl: file.path,
                episode: episode,
              )
              .timeout(const Duration(seconds: 1));
          await flush();
          expect(player.opened, isEmpty);
          expect(native.openEntered, isFalse);
          expect(native.propertyWrites, 0);
          expect(
            controller.currentState.uiPhase.kind,
            PlaybackUiPhaseKind.error,
          );
          expect(controller.currentState.errorMessage, isNotEmpty);
          expect(catalog.streamCalls, 0);
          expect(connectivityChecks, 0);
          expect(await file.readAsString(), payload);
        } finally {
          player.native?.renderer.complete();
          await directory.delete(recursive: true);
        }
      },
    );
  }

  test('unknown binary local video is left to the native engine', () async {
    final directory = await Directory.systemTemp.createTemp('aw-local-binary-');
    final file = await File('${directory.path}/episode.mp4')
        .writeAsBytes([0, 0, 0, 24, 102, 116, 121, 112, 105, 115, 111, 109]);
    try {
      final episode = _episode(1);
      await controller.init(
        player: player,
        item: _item([episode]),
        videoUrl: file.path,
        episode: episode,
      );
      expect(player.opened, [file.path]);
      expect(
        controller.currentState.uiPhase.kind,
        isNot(PlaybackUiPhaseKind.error),
      );
      expect(await file.length(), 12);
    } finally {
      await directory.delete(recursive: true);
    }
  });

  for (final local in [true, false]) {
    test(
      'opens ${local ? 'downloaded' : 'selected streaming'} episode without a cloud bookmark wait',
      () async {
        final episode = _episode(1);
        final url = local
            ? '/saved/episode.mp4'
            : 'https://video.test/episode.mp4';
        final startup = controller.init(
          player: player,
          item: _item([episode]),
          videoUrl: url,
          episode: episode,
          selectedSource: local
              ? null
              : StreamResult(url: url, source: 'Selected'),
        );
        await player.openedSignal.future.timeout(const Duration(seconds: 1));
        expect(
          player.opened,
          [url],
          reason:
              'The engine must open before a hanging cloud request resolves',
        );
        player.advance(const Duration(milliseconds: 100));
        expect(controller.currentState.uiPhase.fullscreenBlocking, isFalse);
        expect(
          account.calls,
          0,
          reason: 'Late player-triggered imports can overwrite newer local progress',
        );
        await startup;
        account.pending.complete();
        await Future<void>.delayed(Duration.zero);
        expect(player.seeks, isEmpty);
        expect(player.opened, [url]);
      },
    );
  }

  test(
    'clamps an oversized bookmark for both seeking and video reveal',
    () async {
      final episode = _episode(1);
      history.position = 90000;
      player.value = player.value.copyWith(
        duration: const Duration(seconds: 20),
      );
      final startup = controller.init(
        player: player,
        item: _item([episode]),
        videoUrl: '/saved/shorter.mp4',
        episode: episode,
      );
      await startup.timeout(const Duration(seconds: 1));
      expect(player.seeks, [const Duration(seconds: 20)]);
      expect(
        player.state.playing,
        isTrue,
        reason: 'Do not wait for the unreachable 90-second bookmark after seeking to 20 seconds',
      );
      expect(controller.currentState.uiPhase.fullscreenBlocking, isFalse);
      await startup;
    },
  );

  test('publishes the full catalog while artwork is pending without altering playback', () async {
    final first = _episode(1);
    // The usable local bookmark keeps this focused on catalog hydration in the baseline.
    history.position = 15000;
    player.value = player.value.copyWith(duration: const Duration(minutes: 20));
    await controller.init(
      player: player,
      item: _item([first]),
      videoUrl: '/saved/episode.mp4',
      episode: first,
    );
    expect(player.opened, ['/saved/episode.mp4']);
    expect(catalog.episodes, hasLength(1));
    expect(catalog.artwork, hasLength(1));
    final phase = controller.currentState.uiPhase;
    final source = controller.currentState.currentStream;
    final session = controller.currentState.sourceSessionId;
    final second = _episode(2);
    catalog.episodes.single.complete([first, second]);
    await Future<void>.delayed(Duration.zero);
    expect(controller.multimediaItem!.episodes!.map((e) => e.url), [
      first.url,
      second.url,
    ]);
    expect(controller.nextEpisode?.url, second.url);
    expect(controller.currentState.uiPhase, same(phase));
    expect(controller.currentState.currentStream, same(source));
    expect(controller.currentState.sourceSessionId, session);
    catalog.artwork.single.complete([
      second.copyWith(posterUrl: 'https://image.test/2.jpg'),
    ]);
    await Future<void>.delayed(Duration.zero);
    expect(controller.nextEpisode?.posterUrl, 'https://image.test/2.jpg');
    expect(player.opened, ['/saved/episode.mp4']);
    expect(catalog.detailCalls, 0);
    expect(catalog.scheduleCalls, 0);
  });
  test(
    'a valid local bookmark stays paused and hidden until the seek settles',
    () async {
      final episode = _episode(1);
      history.position = 15000;
      player.settleSeek = false;
      player.value = player.value.copyWith(
        duration: const Duration(minutes: 20),
      );
      final startup = controller.init(
        player: player,
        item: _item([episode]),
        videoUrl: '/saved/episode.mp4',
        episode: episode,
      );
      await player.seekSignal.future.timeout(const Duration(seconds: 1));
      expect(player.seeks, [const Duration(seconds: 15)]);
      expect(player.state.playing, isFalse);
      expect(controller.currentState.uiPhase.fullscreenBlocking, isTrue);
      player.advance(const Duration(seconds: 15));
      await startup;
      expect(player.state.playing, isTrue);
      expect(controller.currentState.uiPhase.fullscreenBlocking, isFalse);
      expect(account.calls, 0);
    },
  );

  test('a short seek needs a landing but an explicit restart still seeks to zero', () async {
    final episode = _episode(1);
    history.position = 4000;
    player.settleSeek = false;
    player.value = player.value.copyWith(
      duration: const Duration(minutes: 20),
    );
    final startup = controller.init(
      player: player,
      item: _item([episode]),
      videoUrl: '/saved/episode.mp4',
      episode: episode,
    );
    await player.seekSignal.future.timeout(const Duration(seconds: 1));
    await flush();
    final wasHeldAtZero = !player.state.playing &&
        !controller.hasConfirmedPlaybackFrame &&
        controller.currentState.uiPhase.fullscreenBlocking;
    player.advance(const Duration(milliseconds: 3900));
    await startup.timeout(const Duration(seconds: 1));
    expect(wasHeldAtZero, isTrue);
    expect(player.seeks, [const Duration(seconds: 4)]);
    expect(player.state.playing, isTrue);
    expect(controller.currentState.uiPhase.isIdle, isTrue);

    player.settleSeek = true;
    await controller.seekTo(Duration.zero);
    expect(player.seeks, [const Duration(seconds: 4), Duration.zero]);
    expect(player.state.position, Duration.zero);
    expect(controller.currentState.uiPhase.isIdle, isTrue);
    expect(player.opened, ['/saved/episode.mp4']);
    expect(catalog.sourceRequests, isEmpty);
  });

  Future<void> startCatalog(
    List<Episode> episodes, {
    String animeUrl = 'anime-a',
    String file = '/saved/episode.mp4',
    MultimediaContentType type = MultimediaContentType.anime,
  }) async {
    history.position = 15000;
    player.value = player.value.copyWith(duration: const Duration(minutes: 20));
    await controller.init(
      player: player,
      item: _item(episodes, url: animeUrl, type: type),
      videoUrl: file,
      episode: episodes.first,
    );
    expect(catalog.episodes, isNotEmpty);
    expect(catalog.artwork, isNotEmpty);
  }

  Episode resumeHint({int? season, int? number = 1}) {
    final history = HistoryItem.fromMap({
      'title': 'Single-season show',
      'url': 'anime-a',
      'type': 'anime',
      'lastEpisodeUrl': 'show|1',
      'episode': number,
      'season': season,
      'episodeTitle': 'مركزية الشمس ماذا عن ذلك؟',
      'episodePosterUrl': 'stored-poster',
    });
    return container
        .read(playbackLauncherProvider)
        .episodeFromContinueWatching(history);
  }

  for (final (label, platform, size) in [
    ('phone', TargetPlatform.iOS, const Size(428, 926)),
    ('desktop', TargetPlatform.linux, const Size(1280, 800)),
  ]) {
    testWidgets(
      'uncached Continue Watching shows the shared skeleton on $label only while loading',
      (tester) async {
        tester.view
          ..physicalSize = size
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.runAsync(loadArabicSurfaceFonts);
        final hint = resumeHint();
        // Local bookmark startup uses real IO/timers. Keep it and the
        // provider continuations out of the tester's fake clock.
        await tester.runAsync(
          () => startCatalog([hint]).timeout(const Duration(seconds: 10)),
        );
        expect(controller.currentState.isEpisodeCatalogLoading, isTrue);
        expect(controller.currentState.uiPhase.fullscreenBlocking, isFalse);
        expect(player.state.playing, isTrue);

        final shown = ValueNotifier(controller.currentState);
        final activeSession = controller.currentState.sourceSessionId;
        final subscription = container.listen(
          playerControllerProvider,
          (_, next) => shown.value = next,
        );
        addTearDown(shown.dispose);
        addTearDown(subscription.close);
        const capture = ValueKey('continue-episode-capture');
        const video = ValueKey('continue-episode-video');
        const sort = ValueKey('watch-episode-sort-toggle');
        const artwork = AssetImage('assets/images/anime4k_sample.jpg');
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              storageServiceProvider.overrideWithValue(_RowStorage()),
              downloadsProvider.overrideWith(_RowDownloads.new),
              downloadedFilesProvider.overrideWith(_Files.new),
              watchHistoryProvider.overrideWith(_History.new),
            ],
            child: RepaintBoundary(
              key: capture,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette),
                locale: const Locale('ar'),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: ValueListenableBuilder<PlayerState>(
                  valueListenable: shown,
                  builder: (_, state, _) => EpisodeWatchPage(
                    item: controller.multimediaItem!.copyWith(
                      title: 'مدينة النجوم',
                    ),
                    episodes: state.episodes,
                    episodesLoading: state.isEpisodeCatalogLoading,
                    current: controller.currentEpisode,
                    expanded: false,
                    onPlay: (_) =>
                        fail('The loading rows must not play an episode'),
                    player: const ColoredBox(
                      key: video,
                      color: Colors.black,
                      child: Image(image: artwork, fit: BoxFit.cover),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 220));

        expect(find.byType(EpisodeLoadingRow), findsWidgets);
        expect(find.byType(EpisodeCard), findsNothing);
        expect(find.text('مدينة النجوم'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('watch-episode-heading')),
          findsOneWidget,
        );
        expect(find.byKey(sort).hitTestable(), findsOneWidget);
        final viewport = tester.element(find.byKey(video));

        // The sort button remains usable and does not restart the request.
        final firstSkeleton = tester.getRect(
          find.byType(EpisodeLoadingRow).first,
        );
        await tester.tap(find.byKey(sort));
        await tester.pump(const Duration(milliseconds: 220));
        expect(
          tester.getRect(find.byType(EpisodeLoadingRow).first),
          firstSkeleton,
        );
        expect(catalog.episodes, hasLength(1));
        await captureArabicSurface(
          tester,
          capture,
          label == 'phone'
              ? 'episode-continue-loading-ar'
              : 'episode-continue-loading-desktop-ar',
        );

        final first = _episode(1, url: hint.url).copyWith(name: hint.name);
        final second = _episode(2);
        await tester.runAsync(() async {
          catalog.episodes.single.complete([first, second]);
          await flush();
        });
        await tester.pumpAndSettle();
        expect(find.byType(EpisodeLoadingRow), findsNothing);
        final cards = tester.widgetList<EpisodeCard>(find.byType(EpisodeCard));
        expect(cards.map((row) => row.episode), [second, first]);
        expect(cards.where((row) => row.isCurrent).single.episode, first);
        expect(tester.element(find.byKey(video)), same(viewport));
        expect(controller.currentState.isEpisodeCatalogLoading, isFalse);
        expect(controller.currentState.sourceSessionId, activeSession);
        expect(player.opened, ['/saved/episode.mp4']);
        expect(catalog.episodes, hasLength(1));
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }

  for (final fails in [false, true]) {
    test(
      'an uncached Continue Watching catalogue ends on ${fails ? 'error' : 'empty'}',
      () async {
        final hint = resumeHint();
        await startCatalog([hint]);
        expect(controller.currentState.isEpisodeCatalogLoading, isTrue);
        if (fails) {
          catalog.episodes.single.completeError(StateError('offline'));
        } else {
          catalog.episodes.single.complete(const []);
        }
        await flush();
        expect(controller.currentState.isEpisodeCatalogLoading, isFalse);
        expect(controller.currentState.episodes, [hint]);
        expect(controller.currentEpisode, same(hint));
        expect(controller.currentState.errorMessage, isNull);
        expect(catalog.episodes, hasLength(1));
        expect(player.opened, ['/saved/episode.mp4']);
      },
    );
  }

  test(
    'an old catalogue response cannot end loading on a reopened watch route',
    () async {
      final hint = resumeHint();
      await startCatalog([hint]);
      await startCatalog([hint], file: '/saved/reopened.mp4');
      expect(controller.currentState.isEpisodeCatalogLoading, isTrue);
      expect(catalog.episodes, hasLength(2));
      catalog.episodes.first.completeError(StateError('retired request'));
      await flush();
      expect(controller.currentState.isEpisodeCatalogLoading, isTrue);

      // A genuinely single-episode catalogue is complete after one response.
      final sole = _episode(1, url: hint.url);
      catalog.episodes.last.complete([sole]);
      await flush();
      expect(controller.currentState.isEpisodeCatalogLoading, isFalse);
      expect(controller.currentState.episodes, [sole]);
      expect(
        controller.currentEpisode,
        same(controller.currentState.episodes.single),
      );
      expect(player.opened.last, '/saved/reopened.mp4');
      expect(catalog.episodes, hasLength(2));
    },
  );

  for (final local in [false, true]) {
    test(
      'Continue Watching reconciles a seasonless hint once (local=$local)',
      () async {
        final hint = resumeHint(season: local ? 0 : null);
        final first = _episode(1, url: hint.url, dubStatus: DubStatus.subbed);
        final second = _episode(2, url: 'show|2', dubStatus: DubStatus.subbed);
        final url = local
            ? '/saved/episode.mp4'
            : 'https://video.test/direct.mp4';
        history.position = 15000;
        player.value = player.value.copyWith(
          duration: const Duration(minutes: 20),
        );
        await controller.init(
          player: player,
          item: _item([hint]),
          videoUrl: local ? url : hint.url,
          episode: hint,
          selectedSource: local ? null : StreamResult(url: url, source: 'Test'),
        );
        final session = controller.currentState.sourceSessionId;
        expect(controller.currentState.isEpisodeCatalogLoading, isTrue);
        if (local) {
          catalog.artwork.single.complete([
            first.copyWith(posterUrl: 'artwork'),
          ]);
          await flush();
          expect(controller.currentState.isEpisodeCatalogLoading, isTrue);
        }
        catalog.episodes.single.complete([first, second]);
        await flush();
        final rows = buildPlayerEpisodeRows(controller.currentState.episodes);
        expect(rows, [
          first,
          second,
        ], reason: 'One season, no headers or duplicates');
        expect(controller.multimediaItem!.episodes, [first, second]);
        expect(controller.currentEpisode, same(rows.first));
        expect(controller.currentEpisode?.dubStatus, DubStatus.subbed);
        expect(
          controller.currentEpisode?.posterUrl,
          local ? 'artwork' : 'stored-poster',
        );
        expect(controller.currentState.activeEpisodeUrl, hint.url);
        expect(controller.currentState.sourceSessionId, session);
        expect(controller.currentState.isEpisodeCatalogLoading, isFalse);
        expect(controller.nextEpisode, same(second));
        expect(controller.previousEpisode, isNull);
        expect(player.opened, [url]);

        controller.saveProgress();
        await flush();
        final checkpoint = container.read(
          continueWatchingProvider.notifier,
        ) as _ContinueWatching;
        expect(checkpoint.savedLastEpisodeUrl, first.url);
        expect(checkpoint.savedSeason, 1);
        expect(checkpoint.savedEpisode, 1);
      },
    );
  }

  test(
    'Continue Watching prefers the actual special when seasons reuse a URL',
    () async {
      final hint = resumeHint(season: 0);
      final main = _episode(1, url: hint.url, dubStatus: DubStatus.subbed);
      final special = main.copyWith(season: 0, name: 'Special');
      await startCatalog([hint]);
      catalog.episodes.single.complete([main, special]);
      await flush();
      expect(controller.currentState.episodes, [main, special]);
      expect(controller.currentEpisode, special);
      expect(controller.currentEpisode?.name, 'Special');
      // The playback queue sorts seasons even if the provider sent 1 first.
      expect(controller.multimediaItem!.episodes, [special, main]);
      expect(controller.previousEpisode, isNull);
      expect(controller.nextEpisode, main);
    },
  );

  test(
    'Continue Watching never drops an actual saved special or a different URL',
    () async {
      final special = _episode(1, url: 'show|1').copyWith(season: 0);
      final other = _episode(1, url: 'show|2').copyWith(season: 0);
      final main = _episode(1, url: special.url);
      await startCatalog([special, other]);
      catalog.episodes.single.complete([main]);
      await flush();
      expect(controller.currentState.episodes, [main, special, other]);
      expect(controller.currentEpisode, same(special));
      expect(controller.nextEpisode, same(other));
    },
  );

  test(
    'Continue Watching keeps distinct seasons and editions of one number',
    () async {
      final hint = resumeHint(season: 2);
      final first = _episode(1, url: hint.url, dubStatus: DubStatus.subbed);
      final dubbed = first.copyWith(season: 2, dubStatus: DubStatus.dubbed);
      final subbed = first.copyWith(url: 'show|1-sub', season: 2);
      final next = _episode(
        2,
        url: 'show|2',
        dubStatus: DubStatus.dubbed,
      ).copyWith(season: 2);
      await startCatalog([hint]);
      catalog.episodes.single.complete([first, dubbed, subbed, next]);
      await flush();
      final rows = controller.currentState.episodes;
      expect(rows, [first, dubbed, subbed, next]);
      expect(controller.currentEpisode, same(rows[1]));
      expect(controller.currentEpisode?.dubStatus, DubStatus.dubbed);
      expect(controller.nextEpisode, same(next));
    },
  );

  test(
    'Continue Watching keeps both editions without a third untagged row',
    () async {
      final hint = resumeHint();
      final sub = _episode(1, url: hint.url, dubStatus: DubStatus.subbed);
      final dub = sub.copyWith(dubStatus: DubStatus.dubbed);
      await startCatalog([hint]);
      catalog.episodes.single.complete([sub, dub]);
      await flush();
      final rows = controller.currentState.episodes;
      expect(rows.map((e) => e.dubStatus), [
        DubStatus.subbed,
        DubStatus.dubbed,
      ]);
      expect(controller.currentEpisode, same(rows.first));
    },
  );

  test(
    'Continue Watching does not guess between seasons sharing a URL',
    () async {
      final hint = resumeHint();
      final first = _episode(1, url: hint.url);
      final second = first.copyWith(season: 2);
      await startCatalog([hint]);
      catalog.episodes.single.complete([first, second]);
      await flush();
      expect(controller.currentState.episodes, containsAll([first, second]));
      expect(controller.currentEpisode, same(hint));
    },
  );

  test(
    'Continue Watching retains an unmatched URL despite the same number',
    () async {
      final hint = resumeHint();
      final another = _episode(1, url: 'show|other');
      await startCatalog([hint]);
      catalog.episodes.single.complete([another]);
      await flush();
      expect(controller.currentState.episodes, [another, hint]);
      expect(controller.currentEpisode, same(hint));
      expect(controller.currentState.activeEpisodeUrl, hint.url);
      expect(player.opened, ['/saved/episode.mp4']);
    },
  );

  test('Continue Watching late hint hydration never undoes a switch', () async {
    final hint = resumeHint(number: null);
    final first = _episode(1, url: hint.url);
    final second = _episode(2);
    await startCatalog([hint, second]);
    await controller.loadEpisode(second);
    catalog.episodes.single.complete([first, second]);
    await flush();
    expect(controller.currentState.episodes, [first, second]);
    expect(controller.currentEpisode, same(second));
    expect(controller.currentState.activeEpisodeUrl, second.url);
    expect(controller.previousEpisode, first);
  });

  test('catalog refresh reuses episodes without poster changes', () async {
    const savedPoster = 'https://image.test/saved.jpg';
    const newPoster = 'https://image.test/metadata.jpg';
    final fetched = [
      for (var i = 1; i <= 1200; i++)
        _episode(i, poster: i == 1 ? 'https://image.test/original.jpg' : null),
    ];
    await startCatalog([fetched.first, _episode(5, poster: savedPoster)]);
    catalog.episodes.single.complete(fetched);
    await flush();
    final imported = controller.currentState.episodes;
    final copies = [
      for (var i = 0; i < fetched.length; i++)
        if (!identical(fetched[i], imported[i])) i,
    ];
    debugPrint('METRIC playback_catalogue_episode_clones=${copies.length}');
    expect(copies, [4]);
    expect(imported[4].posterUrl, savedPoster);

    catalog.artwork.single.complete([
      fetched.first, // Already the same artwork.
      _episode(6, poster: newPoster),
    ]);
    await flush();
    final enriched = controller.currentState.episodes;
    expect(enriched.first, same(imported.first));
    expect(enriched[4].posterUrl, savedPoster);
    expect(enriched[5].posterUrl, newPoster);
    expect(enriched[6], same(imported[6]));
  });

  test('canonical player catalog keeps a verified title until artwork refresh',
      () async {
    final episode = _episode(1).copyWith(name: 'رحلة البداية');
    final fromDetails = episode.copyWith(
      posterUrl: 'https://image.test/first.jpg',
      aniZipEnglishTitle: 'The First Journey',
    );
    final second = _episode(2);
    await startCatalog([fromDetails, second]);
    final session = controller.currentState.sourceSessionId;

    catalog.episodes.single.complete([episode, second]);
    await flush();
    expect(controller.currentEpisode?.aniZipEnglishTitle, 'The First Journey');
    expect(controller.currentState.episodes.last, same(second));

    catalog.artwork.single.complete([
      episode.copyWith(
        posterUrl: 'https://image.test/first.jpg',
        aniZipEnglishTitle: 'A New Journey',
      ),
    ]);
    await flush();
    final active = controller.currentEpisode!;
    expect(active.aniZipEnglishTitle, 'A New Journey');
    expect(active.name, 'رحلة البداية');
    expect(active.url, episode.url);
    expect(controller.currentState.sourceSessionId, session);
    expect(catalog.artwork, hasLength(1));
    expect(catalog.episodes, hasLength(1));
    expect(player.opened, ['/saved/episode.mp4']);
  });

  test('artwork arriving first is retained when the catalog follows', () async {
    final first = _episode(1);
    final second = _episode(2);
    await startCatalog([first]);
    catalog.artwork.single.complete([
      second.copyWith(posterUrl: 'https://image.test/2.jpg'),
    ]);
    await Future<void>.delayed(Duration.zero);
    catalog.episodes.single.complete([first, second]);
    await Future<void>.delayed(Duration.zero);
    expect(controller.nextEpisode?.posterUrl, 'https://image.test/2.jpg');
  });

  test(
    'offline catalog failure keeps saved next and previous episodes usable',
    () async {
      final episodes = [_episode(1), _episode(2), _episode(3)];
      await startCatalog(episodes);
      catalog.episodes.single.completeError(StateError('offline'));
      catalog.artwork.single.completeError(StateError('offline'));
      await Future<void>.delayed(Duration.zero);
      expect(controller.nextEpisode?.url, episodes[1].url);
      await controller.playNextEpisode();
      expect(player.opened.last, '/saved/episode-2.mp4');
      expect(controller.previousEpisode?.url, episodes.first.url);
      expect(controller.nextEpisode?.url, episodes.last.url);
    },
  );

  test(
    'catalog failure does not discard independently fetched artwork',
    () async {
      final first = _episode(1);
      await startCatalog([first]);
      catalog.episodes.single.completeError(StateError('offline catalog'));
      catalog.artwork.single.complete([
        first.copyWith(posterUrl: 'https://image.test/1.jpg'),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(
        controller.multimediaItem!.episodes!.single.posterUrl,
        'https://image.test/1.jpg',
      );
    },
  );

  for (final sameAnime in [true, false]) {
    test(
      'late metadata cannot overwrite a ${sameAnime ? 'reopened' : 'different'} player route',
      () async {
        await startCatalog([_episode(1)]);
        final replacement = _episode(4);
        await startCatalog(
          [replacement],
          animeUrl: sameAnime ? 'anime-a' : 'anime-b',
          file: '/saved/replacement.mp4',
        );
        catalog.episodes.first.complete([_episode(1), _episode(2)]);
        catalog.artwork.first.complete([
          _episode(1, poster: 'https://stale.test/1.jpg'),
        ]);
        await Future<void>.delayed(Duration.zero);
        expect(controller.multimediaItem!.episodes!.map((e) => e.url), [
          replacement.url,
        ]);
        expect(controller.currentEpisode?.url, replacement.url);
        expect(
          controller.currentState.currentStream?.url,
          '/saved/replacement.mp4',
        );
      },
    );
  }

  test('late metadata after disposal does not mutate the player', () async {
    await startCatalog([_episode(1)]);
    controller.disposeController(player: player);
    await Future<void>.delayed(Duration.zero);
    final disposedState = controller.currentState;
    final savedItem = controller.multimediaItem;
    catalog.episodes.single.complete([_episode(1), _episode(2)]);
    catalog.artwork.single.complete([
      _episode(1, poster: 'https://stale.test/1.jpg'),
    ]);
    await Future<void>.delayed(Duration.zero);
    expect(controller.currentState, same(disposedState));
    expect(controller.multimediaItem, same(savedItem));
  });

  test(
    'background completion keeps an in-place episode switch authoritative',
    () async {
      final first = _episode(1);
      final second = _episode(2);
      await startCatalog([first, second]);
      await controller.loadEpisode(second);
      catalog.episodes.single.complete([first, second, _episode(3)]);
      catalog.artwork.single.complete([
        first.copyWith(posterUrl: 'https://image.test/1.jpg'),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(controller.currentEpisode?.url, second.url);
      expect(controller.currentState.activeEpisodeUrl, second.url);
      expect(
        controller.currentState.currentStream?.url,
        '/saved/episode-2.mp4',
      );
      expect(controller.nextEpisode?.url, 'episode-3');
      expect(player.opened, ['/saved/episode.mp4', '/saved/episode-2.mp4']);
    },
  );

  test(
    'movie variants keep exact saved identity when absent from the server',
    () async {
      final dubbed = _episode(
        0,
        url: 'movie-dub',
        dubStatus: DubStatus.dubbed,
      ).copyWith(serverName: 'مدبلج', serverNumber: '0');
      final translated = _episode(
        0,
        url: 'movie-sub',
        dubStatus: DubStatus.subbed,
      );
      await startCatalog([dubbed], type: MultimediaContentType.movie);
      catalog.episodes.single.complete([translated]);
      catalog.artwork.single.complete([
        translated.copyWith(posterUrl: 'https://image.test/sub.jpg'),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(
        controller.multimediaItem!.episodes!.map((e) => e.url),
        containsAll([translated.url, dubbed.url]),
      );
      expect(controller.currentEpisode?.url, dubbed.url);
      expect(controller.currentEpisode?.dubStatus, DubStatus.dubbed);
      expect(controller.currentEpisode?.serverName, 'مدبلج');
      expect(controller.currentState.activeEpisodeUrl, dubbed.url);
      expect(controller.currentState.currentStream?.url, '/saved/episode.mp4');
    },
  );
  test(
    'hydrates the current history hint by URL before dub-aware navigation',
    () async {
      final hint = _episode(1, url: 'dub-1').copyWith(name: '');
      await startCatalog([hint]);
      final dubbed = _episode(
        1,
        url: 'dub-1',
        dubStatus: DubStatus.dubbed,
      ).copyWith(name: 'Server title', serverName: 'مدبلج');
      catalog.episodes.single.complete([
        _episode(1, url: 'sub-1', dubStatus: DubStatus.subbed),
        dubbed,
        _episode(2, url: 'sub-2', dubStatus: DubStatus.subbed),
        _episode(2, url: 'dub-2', dubStatus: DubStatus.dubbed),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(controller.currentEpisode?.url, hint.url);
      expect(controller.currentEpisode?.dubStatus, DubStatus.dubbed);
      expect(controller.currentEpisode?.name, 'Server title');
      expect(controller.nextEpisode?.url, 'dub-2');
      catalog.artwork.single.complete([
        dubbed.copyWith(posterUrl: 'https://image.test/dub-1.jpg'),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(
        controller.currentEpisode?.posterUrl,
        'https://image.test/dub-1.jpg',
      );
      expect(controller.currentState.activeEpisodeUrl, hint.url);
      expect(player.opened, ['/saved/episode.mp4']);
    },
  );
  test(
    'episode-list listeners rebuild for both catalog and artwork updates',
    () async {
      final first = _episode(1);
      await startCatalog([first]);
      final updates = <List<Episode>>[];
      final subscription = container.listen(
        playerControllerProvider.select((state) => state.episodes),
        (_, next) => updates.add(next),
      );
      addTearDown(subscription.close);
      catalog.episodes.single.complete([first, _episode(2)]);
      await Future<void>.delayed(Duration.zero);
      expect(updates, hasLength(1));
      expect(updates.single, hasLength(2));
      catalog.artwork.single.complete([
        _episode(2, poster: 'https://image.test/2.jpg'),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(updates, hasLength(2));
      expect(updates.last.last.posterUrl, 'https://image.test/2.jpg');
    },
  );
}
