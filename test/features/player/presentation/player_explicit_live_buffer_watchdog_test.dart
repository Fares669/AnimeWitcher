import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/features/player/presentation/player_controller_base.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:video_view/video_view.dart' as vv;

part 'player_event_ownership_cases.dart';

const _prune = bool.fromEnvironment(
  'AW_LIVE_VOD_TIMER_PRUNE',
  defaultValue: true,
);

final class _WatchdogTrace {
  int armed = 0;
  int ticks = 0;
  Future<T> own<T>(Future<T> Function() run) => runZoned(
    run,
    zoneSpecification: ZoneSpecification(
      createPeriodicTimer: (self, parent, zone, period, callback) {
        if (period != const Duration(seconds: 3) ||
            !StackTrace.current.toString().contains(
              'PlayerController._onBufferingChanged',
            )) {
          return parent.createPeriodicTimer(zone, period, callback);
        }
        armed++;
        return parent.createPeriodicTimer(zone, period, (timer) {
          ticks++;
          callback(timer);
        });
      },
    ),
  );
}

final class _Player extends Fake implements mk.Player {
  final positions = StreamController<Duration>.broadcast(sync: true);
  final durations = StreamController<Duration>.broadcast(sync: true);
  final buffering = StreamController<bool>.broadcast(sync: true);
  final completion = StreamController<bool>.broadcast(sync: true);
  final opened = <String>[];
  final errors = StreamController<String>.broadcast(sync: true);
  final playing = StreamController<bool>.broadcast(sync: true);
  final trackChanges = StreamController<mk.Track>.broadcast(sync: true);
  final audio = <String>[];
  int errorDeliveries = 0;
  void Function()? onNextOpen;

  final seeks = <Duration>[];
  int plays = 0;
  int pauses = 0;
  mk.PlayerState snapshot = const mk.PlayerState(
    duration: Duration(minutes: 2),
  );

  @override
  mk.PlayerState get state => snapshot;
  @override
  mk.PlatformPlayer? get platform => null;
  @override
  mk.PlayerStream get stream => _Streams(
    positions.stream,
    durations.stream,
    buffering.stream,
    completion.stream,
    errors.stream.map((message) {
      errorDeliveries++;
      return message;
    }),
    playing.stream,
    trackChanges.stream,
  );
  @override
  Future<void> open(mk.Playable playable, {bool play = true}) async {
    opened.add((playable as mk.Media).uri);
    snapshot = snapshot.copyWith(
      position: Duration.zero,
      playing: play,
      buffering: false,
    );
    final dispatch = onNextOpen;
    onNextOpen = null;
    dispatch?.call();
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    advance(position);
  }

  @override
  Future<void> play() async {
    plays++;
    snapshot = snapshot.copyWith(playing: true);
  }

  @override
  Future<void> pause() async {
    pauses++;
    snapshot = snapshot.copyWith(playing: false);
  }

  void advance(Duration position) {
    snapshot = snapshot.copyWith(position: position);
    positions.add(position);
  }

  void buffer(bool value) {
    snapshot = snapshot.copyWith(buffering: value);
    buffering.add(value);
  }

  @override
  Future<void> setSubtitleTrack(mk.SubtitleTrack track) async {}

  @override
  Future<void> setAudioTrack(mk.AudioTrack track) async {
    audio.add(track.id);
  }

  Future<void> close() async {
    await positions.close();
    await durations.close();
    await buffering.close();
    await completion.close();
    await errors.close();
    await playing.close();
    await trackChanges.close();
  }
}

final class _Streams extends Fake implements mk.PlayerStream {
  _Streams(
    this.position,
    this.duration,
    this.buffering,
    this.completed,
    this.error,
    this.playing,
    this.track,
  );
  @override
  final Stream<Duration> position;
  @override
  final Stream<Duration> duration;
  @override
  final Stream<bool> buffering;
  @override
  final Stream<bool> completed;
  @override
  final Stream<bool> playing;
  @override
  Stream<double> get rate => const Stream.empty();
  @override
  final Stream<String> error;
  @override
  Stream<mk.PlayerLog> get log => const Stream.empty();
  @override
  final Stream<mk.Track> track;
}

final class _VideoValue<T> extends vv.VideoControllerProperty<T> {
  _VideoValue(super.value);

  void report(T next) => value = next;
}

final class _Video extends Fake implements vv.VideoController {
  @override
  final _VideoValue<bool> loading = _VideoValue<bool>(false);
  @override
  final _VideoValue<int> position = _VideoValue<int>(0);
  @override
  final _VideoValue<int> finishedTimes = _VideoValue<int>(0);
  @override
  final _VideoValue<String?> overrideSubtitle = _VideoValue(null);
  @override
  final _VideoValue<String?> error = _VideoValue<String?>(null);
  @override
  final _VideoValue<vv.VideoControllerMediaInfo?> mediaInfo = _VideoValue(null);
  @override
  final _VideoValue<vv.VideoControllerPlaybackState> playbackState =
      _VideoValue(vv.VideoControllerPlaybackState.closed);

  @override
  void close() {}

  @override
  bool setSpeed(double speed) => true;

  void reportVod(String source) => mediaInfo.report(
    vv.VideoControllerMediaInfo(120000, const {}, const {}, source),
  );
}

final class _Settings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();
}

final class _Preferences extends Fake implements SettingsRepository {
  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      key == 'player_skip_segments' ? false as T : defaultValue;
}

final class _History extends Fake implements HistoryRepository {
  @override
  int getPosition(String url) => 0;

  @override
  List<HistoryItem> getContinueWatching() => const [];

  @override
  Future<void> saveContinueWatchingProgress(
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
  }) async {}
}

final class _Controller extends PlayerController {
  // Project the renderer flag for the native branch not exposed on Linux.
  void selectNative(bool enabled) =>
      state = state.copyWith(useExoPlayer: enabled);
  int? interceptedSaves;
  @override
  void saveProgress() {
    final count = interceptedSaves;
    if (count == null) {
      super.saveProgress();
    } else {
      interceptedSaves = count + 1;
    }
  }

  void seedBackup(StreamResult primary, StreamResult backup) {
    // Mimic the two source-attempt rows already admitted by the real picker.
    state = state.copyWith(
      streams: [primary, backup],
      currentStreamIndex: 0,
      sourceAttempts: const [
        SourceAttemptEntry(index: 0, status: SourceAttemptStatus.playing),
        SourceAttemptEntry(index: 1, status: SourceAttemptStatus.trying),
      ],
    );
  }
}

final class _Fixture {
  _Fixture() {
    scope = ProviderContainer(
      overrides: [
        settingsRepositoryProvider.overrideWithValue(_Preferences()),
        historyRepositoryProvider.overrideWithValue(_History()),
        playerSettingsProvider.overrideWith(_Settings.new),
        playerControllerProvider.overrideWith(() => controller),
      ],
    );
  }
  final controller = _Controller();
  final player = _Player();
  final trace = _WatchdogTrace();
  late final ProviderContainer scope;

  Future<void> setup(
    String url, {
    bool explicit = false,
    _Video? video,
    _Player? engine,
  }) => trace.own(() async {
    await scope.read(playerSettingsProvider.future);
    scope.read(playerControllerProvider.notifier);
    final item = MultimediaItem.fromJson({
      'title': 'Fixture',
      'url': '',
      'posterUrl': '',
      'provider': 'Local',
      'type': explicit ? 'live' : 'movie',
    });
    expect(
      item.contentType,
      explicit ? MultimediaContentType.livestream : MultimediaContentType.movie,
    );
    await controller.init(
      player: engine ?? player,
      item: item,
      videoUrl: url,
      selectedSource: StreamResult(url: url, source: 'Primary'),
      videoViewController: video,
    );
  });

  Future<void> cleanup() async {
    controller.disposeController(player: player);
    scope.dispose();
    await player.close();
  }
}

const _channel = MethodChannel('dev.fluttercommunity.plus/connectivity');
const _status = MethodChannel('dev.fluttercommunity.plus/connectivity_status');
const _primary = 'https://fixture.invalid/episode.mp4';
const _maybeLive = 'https://fixture.invalid/live/classifiable.mp4';
const _backup = 'https://fixture.invalid/backup.mp4';
const _confirmed = Duration(seconds: 6);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  var connectivityChecks = 0;
  var networkAvailable = true;
  setUp(() {
    connectivityChecks = 0;
    networkAvailable = true;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method != 'check') return null;
      connectivityChecks++;
      return <String>[networkAvailable ? 'wifi' : 'none'];
    });
    messenger.setMockMethodCallHandler(_status, (call) async => null);
  });
  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, null);
    messenger.setMockMethodCallHandler(_status, null);
  });

  group('renderer owner', _registerEventOwnership);

  testWidgets('explicit live avoids VOD watchdog in startup, PiP and recovery', (
    tester,
  ) async {
    final scene = _Fixture();
    addTearDown(scene.cleanup);
    await scene.setup(_primary, explicit: true);
    expect(scene.controller.currentState.isLive, true);
    expect(scene.controller.hasConfirmedPlaybackFrame, false);
    scene.player.buffer(true);
    await tester.pump(const Duration(seconds: 6));
    final startup = scene.trace.ticks;
    expect(startup, _prune ? 0 : 2);
    expect(
      scene.controller.currentState.uiPhase.kind,
      PlaybackUiPhaseKind.bufferingInitial,
    );
    scene.player.buffer(false);
    scene.player.advance(_confirmed);
    expect(scene.controller.hasConfirmedPlaybackFrame, true);

    scene.player.buffer(true);
    scene.controller.setInPip(true);
    scene.controller.setAppBackgrounded(true);
    await tester.pump(const Duration(seconds: 18));
    final pip = scene.trace.ticks - startup;
    expect(pip, _prune ? 0 : 6);
    expect(
      scene.controller.currentState.uiPhase.kind,
      PlaybackUiPhaseKind.bufferingRuntime,
    );
    scene.controller.setInPip(false);
    scene.controller.setAppBackgrounded(true);
    final parked = scene.trace.ticks;
    await tester.pump(const Duration(seconds: 12));
    expect(scene.trace.ticks, parked);

    await scene.trace.own(() async {
      scene.controller.setAppBackgrounded(false);
    });
    await tester.pump(const Duration(seconds: 9));
    final resumed = scene.trace.ticks - parked;
    expect(resumed, _prune ? 0 : 3);
    await scene.controller.pause();
    final paused = scene.trace.ticks;
    await tester.pump(const Duration(seconds: 9));
    expect(scene.trace.ticks, paused);
    await scene.trace.own(scene.controller.play);
    await tester.pump(const Duration(seconds: 6));
    final played = scene.trace.ticks - paused;
    expect(played, _prune ? 0 : 2);
    expect(scene.player.seeks, isEmpty);
    scene.player.completion.add(true);
    await _settle(tester);
    expect(scene.player.opened, [_primary, _primary]);
    // Live EOF reconnection intentionally resets the backend to position zero.
    expect(scene.player.seeks, [Duration.zero]);

    final oldSession = scene.controller.currentState.sourceSessionId;
    final beforeReplacement = scene.trace.ticks;
    await scene.setup(_backup);
    expect(scene.controller.currentState.sourceSessionId, isNot(oldSession));
    expect(scene.controller.currentState.isLive, false);
    await tester.pump(const Duration(seconds: 6));
    expect(scene.trace.ticks, beforeReplacement);
    scene.player.advance(const Duration(seconds: 23));
    scene.player.buffer(true);
    await tester.pump(const Duration(seconds: 6));
    final replacement = scene.trace.ticks - beforeReplacement;
    expect(replacement, 2);
    expect(scene.player.seeks, [Duration.zero]);
    scene.controller.disposeController(player: scene.player);
    await tester.pump(const Duration(seconds: 15));
    expect(scene.trace.ticks - beforeReplacement, replacement);
    print(
      'LIVE_VOD_WATCHDOG known startup=$startup pip=$pip resumed=$resumed played=$played replacement=$replacement reconnect=1',
    );
  });

  testWidgets(
    'actual VOD recovery thresholds and provisional same-session classification stay unchanged',
    (tester) async {
      final vod = _Fixture();
      final uncertain = _Fixture();
      final moved = _Fixture();
      final info = _Video();
      addTearDown(vod.cleanup);
      addTearDown(uncertain.cleanup);
      addTearDown(moved.cleanup);
      await vod.setup(_primary);
      await uncertain.setup(_maybeLive, video: info);
      await moved.setup(_primary);
      expect(vod.controller.currentState.isLive, false);
      expect(uncertain.controller.currentState.isLive, true);
      for (final (fixture, url) in [
        (vod, _primary),
        (uncertain, _maybeLive),
        (moved, _primary),
      ]) {
        fixture.controller.seedBackup(
          StreamResult(url: url, source: 'Primary'),
          const StreamResult(url: _backup, source: 'Backup'),
        );
        fixture.player.advance(_confirmed);
        expect(fixture.controller.hasConfirmedPlaybackFrame, true);
      }
      final mediaSession = uncertain.controller.currentState.sourceSessionId;
      final realTime = Stopwatch()..start();
      vod.player.buffer(true);
      uncertain.player.buffer(true);
      moved.player.buffer(true);

      Future<void> after(int milliseconds) async {
        final remaining =
            Duration(milliseconds: milliseconds) - realTime.elapsed;
        if (remaining > Duration.zero) {
          await tester.runAsync(() => Future<void>.delayed(remaining));
        }
      }

      await tester.pump(const Duration(seconds: 6));
      expect(vod.trace.ticks, 2);
      expect(uncertain.trace.ticks, 2);
      await after(11200);
      moved.player.advance(const Duration(seconds: 23));
      await tester.pump(const Duration(seconds: 3));
      expect(vod.player.seeks, isEmpty);
      expect(uncertain.player.seeks, isEmpty);
      info.reportVod(_maybeLive);
      // VideoControllerProperty coalesces updates in a microtask.
      await tester.pump();
      expect(uncertain.controller.currentState.isLive, false);
      expect(uncertain.controller.currentState.sourceSessionId, mediaSession);
      expect(uncertain.trace.armed, 1);
      await after(12450);
      await tester.pump(const Duration(seconds: 3));
      await _settle(tester);
      for (final fixture in [vod, uncertain]) {
        expect(fixture.player.seeks, [_confirmed]);
        expect(fixture.player.plays, 1);
        expect(fixture.player.opened, hasLength(1));
        expect(fixture.trace.ticks, 4);
      }
      expect(moved.trace.ticks, 4);
      expect(
        moved.player.seeks,
        isEmpty,
        reason: 'position movement starts a new buffering window',
      );
      moved.controller.disposeController(player: moved.player);

      await after(24200);
      final beforeReopen = connectivityChecks;
      await tester.pump(const Duration(seconds: 12));
      expect(connectivityChecks, beforeReopen);
      expect(vod.player.opened, [_primary]);
      expect(uncertain.player.opened, [_maybeLive]);
      // An actual failed network check leaves the same VOD watchdog active,
      // unlike a successful reopen, which legitimately restarts buffering.
      networkAvailable = false;
      await after(25450);
      await tester.pump(const Duration(seconds: 3));
      await _settle(tester);
      expect(connectivityChecks - beforeReopen, 2);
      expect(vod.player.opened, [_primary]);
      expect(uncertain.player.opened, [_maybeLive]);
      expect(vod.player.seeks, [_confirmed]);
      expect(uncertain.player.seeks, [_confirmed]);

      await after(44200);
      await tester.pump(const Duration(seconds: 15));
      expect(vod.player.opened, hasLength(1));
      expect(uncertain.player.opened, hasLength(1));
      await after(45450);
      await tester.pump(const Duration(seconds: 3));
      await _settle(tester);
      expect(vod.player.opened, [_primary, _backup]);
      expect(uncertain.player.opened, [_maybeLive, _backup]);
      expect(vod.controller.currentState.currentStream?.url, _backup);
      expect(uncertain.controller.currentState.currentStream?.url, _backup);
      expect(vod.trace.ticks, 15);
      expect(uncertain.trace.ticks, 15);
      await tester.pump(const Duration(seconds: 9));
      expect(vod.trace.ticks, 15);
      expect(uncertain.trace.ticks, 15);
      vod.controller.disposeController(player: vod.player);
      uncertain.controller.disposeController(player: uncertain.player);
      await _settle(tester);
      print(
        'LIVE_VOD_WATCHDOG controls ticks=15,15 phase=12,27,45 reclassifications=1,1 escalations=nudge,reopen-check,failover position-reset=1',
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
