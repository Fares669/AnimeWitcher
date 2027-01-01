import 'dart:async';

import 'package:animewitcher/features/player/presentation/tizen_video_backend.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:video_view/video_view.dart' as vv;

class _FakeVideoPlayerPlatform extends VideoPlayerPlatform {
  _FakeVideoPlayerPlatform({
    this.audioTracks = const <VideoAudioTrack>[],
  });

  final bool audioTrackSupport = true;
  final List<VideoAudioTrack> audioTracks;
  Completer<int?>? Function(int callIndex, DataSource dataSource)?
  createCompleterForCall;

  final List<String> calls = <String>[];
  final List<DataSource> createdSources = <DataSource>[];
  final List<int> disposedIds = <int>[];
  final List<double> speedWrites = <double>[];
  final List<Duration> seeks = <Duration>[];
  final List<double> volumes = <double>[];
  final List<bool> loopings = <bool>[];
  final List<(int, bool)> displaySleepWrites = <(int, bool)>[];
  final List<(int, String)> selectedAudioTracks = <(int, String)>[];
  final Map<int, StreamController<VideoEvent>> _events =
      <int, StreamController<VideoEvent>>{};

  int initCount = 0;
  int _nextId = 1;
  Duration currentPosition = Duration.zero;
  Future<Duration> Function(int playerId)? onGetPosition;
  bool throwOnSetSpeed = false;
  bool throwOnInit = false;

  StreamController<VideoEvent> eventsFor(int id) =>
      _events.putIfAbsent(id, () => StreamController<VideoEvent>.broadcast());

  @override
  Future<void> init() async {
    initCount++;
    calls.add('init');
    if (throwOnInit) {
      throw StateError('init failed');
    }
  }

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final callIndex = createdSources.length;
    createdSources.add(options.dataSource);
    calls.add('create:${options.dataSource.uri}');
    final completer = createCompleterForCall?.call(
      callIndex,
      options.dataSource,
    );
    if (completer != null) {
      return completer.future;
    }
    final id = _nextId++;
    eventsFor(id);
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    return eventsFor(playerId).stream;
  }

  @override
  Future<void> play(int playerId) async {
    calls.add('play:$playerId');
  }

  @override
  Future<void> pause(int playerId) async {
    calls.add('pause:$playerId');
  }

  @override
  Future<void> seekTo(int playerId, Duration position) async {
    calls.add('seekTo:$playerId:${position.inMilliseconds}');
    seeks.add(position);
    currentPosition = position;
  }

  @override
  Future<Duration> getPosition(int playerId) async {
    calls.add('getPosition:$playerId');
    final callback = onGetPosition;
    if (callback != null) return callback(playerId);
    return currentPosition;
  }

  @override
  Future<void> setVolume(int playerId, double volume) async {
    calls.add('setVolume:$playerId:$volume');
    volumes.add(volume);
  }

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {
    calls.add('setSpeed:$playerId:$speed');
    if (throwOnSetSpeed) {
      throw StateError('speed rejected near end');
    }
    speedWrites.add(speed);
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {
    calls.add('setLooping:$playerId:$looping');
    loopings.add(looping);
  }

  @override
  Future<void> setPreventsDisplaySleepDuringVideoPlayback(
    int playerId,
    bool preventsDisplaySleepDuringVideoPlayback,
  ) async {
    displaySleepWrites.add((playerId, preventsDisplaySleepDuringVideoPlayback));
  }

  @override
  bool isAudioTrackSupportAvailable() => audioTrackSupport;

  @override
  Future<List<VideoAudioTrack>> getAudioTracks(int playerId) async =>
      audioTracks;

  @override
  Future<void> selectAudioTrack(int playerId, String trackId) async {
    selectedAudioTracks.add((playerId, trackId));
  }

  @override
  Future<void> dispose(int playerId) async {
    calls.add('dispose:$playerId');
    disposedIds.add(playerId);
    await _events.remove(playerId)?.close();
  }

  @override
  Widget buildViewWithOptions(VideoViewOptions options) {
    return SizedBox(key: ValueKey('tizen-view-${options.playerId}'));
  }

  Future<void> closeAll() async {
    for (final controller in _events.values) {
      await controller.close();
    }
    _events.clear();
  }
}

Future<void> _flush() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

const _positionInterval = Duration(milliseconds: 25);

void _openPlaying(
  FakeAsync clock,
  TizenAvPlayVideoController controller,
  _FakeVideoPlayerPlatform platform,
  int id,
) {
  controller.setAutoPlay(true);
  controller.open('https://cdn.example.com/video-$id.mp4');
  clock.flushMicrotasks();
  expect(controller.textureId.value, id);
  platform.eventsFor(id).add(
    VideoEvent(
      eventType: VideoEventType.initialized,
      duration: const Duration(seconds: 60),
      size: const Size(1280, 720),
    ),
  );
  clock.flushMicrotasks();
  expect(controller.playbackState.value, vv.VideoControllerPlaybackState.playing);
}

void main() {
  late _FakeVideoPlayerPlatform platform;
  late List<(String, Map<String, String>)> proxyCalls;
  late TizenAvPlayVideoController controller;

  setUp(() {
    platform = _FakeVideoPlayerPlatform(
      audioTracks: const [
        VideoAudioTrack(
          id: '0',
          label: 'Japanese',
          language: 'ja',
          isSelected: true,
        ),
        VideoAudioTrack(
          id: '1',
          label: 'English',
          language: 'en',
          isSelected: false,
        ),
      ],
    );
    proxyCalls = <(String, Map<String, String>)>[];
    controller = TizenAvPlayVideoController(
      platform: platform,
      positionPollInterval: _positionInterval,
      proxyUrlBuilder: (url, headers) async {
        proxyCalls.add((url, Map<String, String>.from(headers)));
        return 'http://127.0.0.1:43210/proxy?url=${Uri.encodeQueryComponent(url)}';
      },
    );
  });

  tearDown(() async {
    controller.dispose();
    await platform.closeAll();
  });

  test('opens direct HLS URL without proxying and maps initialized metadata', () async {
    controller.setAutoPlay(true);
    controller.open('https://cdn.example.com/master.m3u8');
    await _flush();

    expect(platform.initCount, 1);
    expect(proxyCalls, isEmpty);
    expect(platform.createdSources, hasLength(1));
    expect(platform.createdSources.first.sourceType, DataSourceType.network);
    expect(platform.createdSources.first.uri, 'https://cdn.example.com/master.m3u8');
    expect(platform.createdSources.first.formatHint, VideoFormat.hls);
    expect(platform.createdSources.first.httpHeaders, isEmpty);
    expect(controller.textureId.value, 1);

    platform.eventsFor(1).add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(seconds: 120),
        size: const Size(1920, 1080),
        rotationCorrection: 90,
      ),
    );
    await _flush();

    expect(controller.loading.value, isFalse);
    expect(controller.videoSize.value, const Size(1920, 1080));
    expect(controller.orientation.value, 1);
    expect(controller.mediaInfo.value?.duration, 120000);
    expect(controller.mediaInfo.value?.isLive, isFalse);
    expect(controller.mediaInfo.value?.isSeekable, isTrue);
    expect(controller.mediaInfo.value?.audioTracks.keys, ['0', '1']);
    expect(controller.overrideAudio.value, '0');
    expect(controller.playbackState.value, vv.VideoControllerPlaybackState.playing);
    expect(platform.calls, contains('play:1'));
  });

  test('passes Cookie and User-Agent directly with exact native casing', () async {
    controller.open(
      'https://cdn.example.com/video.mp4',
      headers: const {
        'cookie': 'session=abc',
        'user-agent': 'AnimeWitcher/1.0',
      },
    );
    await _flush();

    expect(proxyCalls, isEmpty);
    expect(platform.createdSources.single.uri, 'https://cdn.example.com/video.mp4');
    expect(platform.createdSources.single.httpHeaders, {
      'Cookie': 'session=abc',
      'User-Agent': 'AnimeWitcher/1.0',
    });
  });

  test('routes through proxy when Referer or other unsupported header is present', () async {
    controller.open(
      'https://cdn.example.com/stream.m3u8',
      headers: const {
        'User-Agent': 'AnimeWitcher/1.0',
        'referer': 'https://origin.example.com/',
        'Authorization': 'Bearer secret',
      },
    );
    await _flush();

    expect(proxyCalls, hasLength(1));
    expect(proxyCalls.single.$1, 'https://cdn.example.com/stream.m3u8');
    expect(proxyCalls.single.$2['referer'], 'https://origin.example.com/');
    expect(proxyCalls.single.$2['Authorization'], 'Bearer secret');
    expect(
      platform.createdSources.single.uri,
      startsWith('http://127.0.0.1:43210/proxy?url='),
    );
    expect(platform.createdSources.single.httpHeaders, isEmpty);
  });

  test('cancels stale async open and disposes late native player', () async {
    final firstCompleter = Completer<int?>();
    final secondCompleter = Completer<int?>();
    platform.createCompleterForCall = (callIndex, _) =>
        callIndex == 0 ? firstCompleter : secondCompleter;

    controller.open('https://cdn.example.com/first.mp4');
    await _flush();
    controller.open('https://cdn.example.com/second.mp4');
    await _flush();

    secondCompleter.complete(2);
    await _flush();
    expect(controller.textureId.value, 2);

    firstCompleter.complete(1);
    await _flush();

    expect(controller.textureId.value, 2);
    expect(platform.disposedIds, contains(1));
  });

  test('seekTo resets speed to 1.0, seeks, and restores non-unit speed', () async {
    controller.open('https://cdn.example.com/vod.mp4');
    await _flush();
    platform.eventsFor(1).add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(seconds: 100),
        size: const Size(1280, 720),
      ),
    );
    await _flush();

    expect(controller.setSpeed(1.5), isTrue);
    await _flush();
    platform.calls.clear();

    expect(controller.seekTo(45000), isTrue);
    await _flush();

    expect(platform.calls, [
      'setSpeed:1:1.0',
      'seekTo:1:45000',
      'setSpeed:1:1.5',
    ]);
    expect(controller.position.value, 45000);
    expect(controller.speed.value, 1.5);
  });

  test('handles speed rejection errors gracefully during seek and setSpeed', () async {
    controller.open('https://cdn.example.com/vod.mp4');
    await _flush();
    platform.eventsFor(1).add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(seconds: 100),
        size: const Size(1280, 720),
      ),
    );
    await _flush();

    controller.setSpeed(1.75);
    await _flush();
    platform.throwOnSetSpeed = true;

    controller.seekTo(98000);
    await _flush();

    expect(platform.seeks, [const Duration(milliseconds: 98000)]);
    expect(controller.position.value, 98000);
    expect(controller.error.value, isNull);
  });

  test('applies volume, speed, looping, and audio selection', () async {
    controller.setVolume(0.4);
    controller.setSpeed(1.25);
    controller.setLooping(true);
    controller.setKeepScreenOn(true);

    controller.open('https://cdn.example.com/vod.mp4');
    await _flush();
    platform.eventsFor(1).add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(seconds: 60),
        size: const Size(1280, 720),
      ),
    );
    await _flush();

    expect(platform.volumes, contains(0.4));
    expect(platform.speedWrites, contains(1.25));
    expect(platform.loopings, contains(true));
    expect(platform.displaySleepWrites, contains((1, true)));

    expect(controller.setOverrideAudio('1'), isTrue);
    await _flush();
    expect(platform.selectedAudioTracks, [(1, '1')]);
  });

  test('maps buffering, playing poll, completed, loop speed restore, and error events', () async {
    controller.open('https://cdn.example.com/vod.mp4');
    await _flush();
    platform.eventsFor(1).add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(seconds: 60),
        size: const Size(1280, 720),
      ),
    );
    await _flush();

    platform.eventsFor(1).add(
      VideoEvent(eventType: VideoEventType.bufferingStart),
    );
    await _flush();
    expect(controller.loading.value, isTrue);

    platform.eventsFor(1).add(
      VideoEvent(
        eventType: VideoEventType.bufferingUpdate,
        buffered: [
          DurationRange(
            const Duration(seconds: 5),
            const Duration(seconds: 25),
          ),
        ],
      ),
    );
    platform.eventsFor(1).add(
      VideoEvent(eventType: VideoEventType.bufferingEnd),
    );
    await _flush();
    expect(controller.loading.value, isFalse);
    expect(controller.bufferRange.value, vv.VideoControllerBufferRange(5000, 25000));

    platform.currentPosition = const Duration(milliseconds: 12345);
    platform.eventsFor(1).add(
      VideoEvent(
        eventType: VideoEventType.isPlayingStateUpdate,
        isPlaying: true,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(controller.position.value, 12345);
    expect(controller.playbackState.value, vv.VideoControllerPlaybackState.playing);

    platform.eventsFor(1).add(
      VideoEvent(
        eventType: VideoEventType.isPlayingStateUpdate,
        isPlaying: false,
      ),
    );
    await _flush();
    final pollsWhenPaused = platform.calls
        .where((c) => c.startsWith('getPosition:'))
        .length;
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(
      platform.calls.where((c) => c.startsWith('getPosition:')).length,
      pollsWhenPaused,
    );

    controller.setSpeed(1.5);
    controller.setLooping(true);
    await _flush();
    platform.calls.clear();
    platform.eventsFor(1).add(VideoEvent(eventType: VideoEventType.completed));
    await _flush();
    expect(controller.finishedTimes.value, 1);
    expect(platform.calls, contains('setSpeed:1:1.5'));

    controller.setLooping(false);
    platform.eventsFor(1).add(VideoEvent(eventType: VideoEventType.completed));
    await _flush();
    expect(controller.finishedTimes.value, 2);
    expect(controller.playbackState.value, vv.VideoControllerPlaybackState.paused);
    expect(controller.position.value, 60000);

    platform.eventsFor(1).addError('decoder failure');
    await _flush();
    expect(controller.error.value, 'decoder failure');
    expect(controller.playbackState.value, vv.VideoControllerPlaybackState.closed);
  });

  test('close and dispose release native player and stop polling', () async {
    controller.open('https://cdn.example.com/vod.mp4');
    await _flush();
    platform.eventsFor(1).add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(seconds: 60),
        size: const Size(1280, 720),
      ),
    );
    await _flush();
    controller.play();
    await _flush();

    controller.close();
    await _flush();
    expect(controller.textureId.value, isNull);
    expect(controller.playbackState.value, vv.VideoControllerPlaybackState.closed);
    expect(platform.disposedIds, contains(1));

    final pollsAfterClose = platform.calls
        .where((c) => c.startsWith('getPosition:'))
        .length;
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(
      platform.calls.where((c) => c.startsWith('getPosition:')).length,
      pollsAfterClose,
    );
  });

  group('native position poll ownership', () {
    test('pause and resume never overlap a pending poll for one source', () {
      fakeAsync((clock) {
        final samples = <Completer<Duration>>[];
        platform.onGetPosition = (_) {
          final sample = Completer<Duration>();
          samples.add(sample);
          return sample.future;
        };
        try {
          _openPlaying(clock, controller, platform, 1);
          clock.elapse(_positionInterval);
          expect(samples, hasLength(1));

          controller.pause();
          clock.elapse(_positionInterval * 3);
          expect(samples, hasLength(1));
          controller.play();
          clock.elapse(_positionInterval * 3);
          expect(samples, hasLength(1));

          samples.first.complete(const Duration(seconds: 1));
          clock.flushMicrotasks();
          // No late sample from the canceled playback clock.
          expect(controller.position.value, 0);
          clock.elapse(_positionInterval);
          expect(samples, hasLength(2));
          samples.last.complete(const Duration(seconds: 2));
          clock.flushMicrotasks();
          expect(controller.position.value, 2000);
        } finally {
          controller.close();
          clock.flushMicrotasks();
        }
      });
    });

    test('an old source cannot release a newer pending native request', () {
      fakeAsync((clock) {
        final retired = Completer<Duration>();
        final current = Completer<Duration>();
        platform.onGetPosition = (id) => id == 1
            ? retired.future
            : current.future;
        final polls = platform.calls.where((c) => c.startsWith('getPosition:'));
        try {
          _openPlaying(clock, controller, platform, 1);
          clock.elapse(_positionInterval);
          expect(polls, ['getPosition:1']);

          _openPlaying(clock, controller, platform, 2);
          clock.elapse(_positionInterval);
          expect(polls, ['getPosition:1', 'getPosition:2']);

          retired.complete(const Duration(seconds: 20));
          clock.flushMicrotasks();
          expect(controller.position.value, 0);
          clock.elapse(_positionInterval * 3);
          expect(polls, ['getPosition:1', 'getPosition:2']);

          current.complete(const Duration(seconds: 3));
          clock.flushMicrotasks();
          expect(controller.position.value, 3000);
          clock.elapse(_positionInterval);
          expect(polls, ['getPosition:1', 'getPosition:2', 'getPosition:2']);
        } finally {
          controller.close();
          clock.flushMicrotasks();
        }
      });
    });

    test('an in-flight poll cannot rewind a completed episode', () {
      fakeAsync((clock) {
        final pending = Completer<Duration>();
        platform.onGetPosition = (_) => pending.future;
        try {
          _openPlaying(clock, controller, platform, 1);
          clock.elapse(_positionInterval);
          expect(platform.calls.where((c) => c == 'getPosition:1'), hasLength(1));

          platform.eventsFor(1).add(VideoEvent(eventType: VideoEventType.completed));
          clock.flushMicrotasks();
          expect(controller.position.value, 60000);
          pending.complete(const Duration(seconds: 59));
          clock.flushMicrotasks();
          clock.elapse(_positionInterval * 3);
          expect(controller.position.value, 60000);
          expect(platform.calls.where((c) => c == 'getPosition:1'), hasLength(1));
        } finally {
          controller.close();
          clock.flushMicrotasks();
        }
      });
    });
  });

  test('treats 1ms duration on HTTP/HTTPS sources as live and non-seekable', () async {
    controller.open('https://cdn.example.com/live/master.m3u8');
    await _flush();

    platform.eventsFor(1).add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(milliseconds: 1),
        size: const Size(1280, 720),
      ),
    );
    await _flush();

    expect(controller.mediaInfo.value?.duration, 0);
    expect(controller.mediaInfo.value?.isLive, isTrue);
    expect(controller.mediaInfo.value?.isSeekable, isFalse);
  });

  test('play before initialized defers native play and polling until ready', () async {
    controller.open('https://cdn.example.com/vod.mp4');
    await _flush();
    expect(controller.textureId.value, 1);

    expect(controller.play(), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 70));

    expect(
      controller.playbackState.value,
      vv.VideoControllerPlaybackState.paused,
    );
    expect(platform.calls.where((c) => c == 'play:1'), isEmpty);
    expect(platform.calls.where((c) => c.startsWith('getPosition:')), isEmpty);

    platform.eventsFor(1).add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(seconds: 60),
        size: const Size(1280, 720),
      ),
    );
    await _flush();

    expect(
      controller.playbackState.value,
      vv.VideoControllerPlaybackState.playing,
    );
    expect(platform.calls.where((c) => c == 'play:1'), hasLength(1));
  });

  test('pause before initialized cancels deferred autoplay cleanly', () async {
    controller.setAutoPlay(true);
    controller.open('https://cdn.example.com/vod.mp4');
    await _flush();

    expect(controller.pause(), isTrue);
    await _flush();
    expect(platform.calls.where((c) => c == 'pause:1'), isEmpty);

    platform.eventsFor(1).add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(seconds: 60),
        size: const Size(1280, 720),
      ),
    );
    await _flush();

    expect(
      controller.playbackState.value,
      vv.VideoControllerPlaybackState.paused,
    );
    expect(platform.calls.where((c) => c == 'play:1'), isEmpty);
  });

  testWidgets('TizenAvPlayVideoView reacts to textureId changes', (tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: TizenAvPlayVideoView(controller: controller),
      ),
    );
    expect(find.byKey(const ValueKey('tizen-view-1')), findsNothing);

    controller.open('https://cdn.example.com/vod.mp4');
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const ValueKey('tizen-view-1')), findsOneWidget);
  });
}
