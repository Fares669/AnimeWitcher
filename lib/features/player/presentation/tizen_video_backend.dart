// ignore_for_file: invalid_use_of_protected_member

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:video_view/video_view.dart' as vv;

import '../../../core/services/local_proxy_service.dart';

/// Builds a loopback proxy URL that injects HTTP headers not supported
/// natively by `video_player_tizen`.
typedef TizenProxyUrlBuilder = Future<String> Function(
  String url,
  Map<String, String> headers,
);

/// Samsung Tizen AVPlay implementation of [vv.VideoController] backed directly
/// by [VideoPlayerPlatform] (`video_player_tizen`).
///
/// Only instantiate when `PlatformCapabilities.current.supportsTizenVideoPlayer`
/// is `true`.
///
/// Known `video_player_tizen` 2.7.0 constraints handled here:
/// - Native `httpHeaders` only forward exact-case `Cookie` and `User-Agent`;
///   any other header routes the stream through [LocalProxyService] with empty
///   native headers to avoid silently dropping headers or leaking credentials.
/// - `seekTo` only works reliably at playback speed `1.0`; non-unit speeds are
///   temporarily reset for the seek and restored afterwards.
/// - `setPlaybackSpeed` can fail near the end of media and resets to `1.0` on
///   loop replay.
/// - Native subtitle tracks are unavailable.
class TizenAvPlayVideoController extends vv.VideoController {
  TizenAvPlayVideoController({
    VideoPlayerPlatform? platform,
    TizenProxyUrlBuilder? proxyUrlBuilder,
    Duration positionPollInterval = const Duration(milliseconds: 250),
    bool? autoPlay,
    double? volume,
    double? speed,
    bool? looping,
    bool? keepScreenOn,
  }) : _injectedPlatform = platform,
       _proxyUrlBuilder = proxyUrlBuilder ?? _defaultProxyUrlBuilder,
       _positionPollInterval = positionPollInterval,
       super.create() {
    if (autoPlay != null) setAutoPlay(autoPlay);
    if (volume != null) setVolume(volume);
    if (speed != null) setSpeed(speed);
    if (looping != null) setLooping(looping);
    if (keepScreenOn != null) setKeepScreenOn(keepScreenOn);
  }

  static final Expando<Future<void>> _platformInits = Expando<Future<void>>(
    'tizen_video_platform_init',
  );

  static Future<String> _defaultProxyUrlBuilder(
    String url,
    Map<String, String> headers,
  ) async {
    await LocalProxyService.instance.startServer();
    return LocalProxyService.instance.getProxyUrl(url, headers: headers);
  }

  final VideoPlayerPlatform? _injectedPlatform;
  final TizenProxyUrlBuilder _proxyUrlBuilder;
  final Duration _positionPollInterval;

  VideoPlayerPlatform get _platform =>
      _injectedPlatform ?? VideoPlayerPlatform.instance;

  /// Active native texture/player id exposed to [TizenAvPlayVideoView].
  final ValueNotifier<int?> textureId = ValueNotifier<int?>(null);

  StreamSubscription<VideoEvent>? _eventSub;
  Timer? _positionTimer;
  Future<void> _seekChain = Future<void>.value();

  int _openGeneration = 0;
  int? _textureId;
  int? _pendingSeekMs;
  bool _initialized = false;
  int? _pollingPositionGeneration;
  bool _disposed = false;
  bool _autoPlay = false;
  bool _looping = false;
  bool _keepScreenOn = false;
  double _volume = 1.0;
  double _speed = 1.0;

  @override
  void open(
    String source, {
    Map<String, String>? headers,
    String? drmKey,
    String? drmKid,
  }) {
    openWithSubtitles(
      source,
      headers: headers,
      drmKey: drmKey,
      drmKid: drmKid,
    );
  }

  @override
  void openWithSubtitles(
    String source, {
    Map<String, String>? headers,
    List<vv.SubtitleTrackConfig>? subtitles,
    String? drmKey,
    String? drmKid,
  }) {
    if (_disposed) return;

    final generation = ++_openGeneration;
    _releaseCurrentPlayer(resetToClosed: false);

    loading.value = true;
    error.value = null;
    mediaInfo.value = null;
    videoSize.value = Size.zero;
    orientation.value = 0;
    position.value = 0;
    bufferRange.value = vv.VideoControllerBufferRange.empty;
    finishedTimes.value = 0;
    playbackState.value = vv.VideoControllerPlaybackState.paused;

    final headerCopy = headers == null
        ? const <String, String>{}
        : Map<String, String>.unmodifiable(headers);
    unawaited(_openAsync(generation, source, headerCopy));
  }

  bool _isActiveGeneration(int generation, [int? expectedId]) {
    if (_disposed || generation != _openGeneration) return false;
    if (expectedId != null && _textureId != expectedId) return false;
    return true;
  }

  Future<void> _ensurePlatformInitialized() {
    final platform = _platform;
    final existing = _platformInits[platform];
    if (existing != null) return existing;
    late final Future<void> initFuture;
    initFuture = platform.init().catchError((Object error, StackTrace s) {
      if (identical(_platformInits[platform], initFuture)) {
        _platformInits[platform] = null;
      }
      Error.throwWithStackTrace(error, s);
    });
    _platformInits[platform] = initFuture;
    return initFuture;
  }

  Future<void> _openAsync(
    int generation,
    String source,
    Map<String, String> headers,
  ) async {
    int? createdId;
    try {
      final dataSource = await _buildDataSource(source, headers);
      if (!_isActiveGeneration(generation)) return;

      await _ensurePlatformInitialized();
      if (!_isActiveGeneration(generation)) return;

      createdId = await _platform.createWithOptions(
        VideoCreationOptions(
          dataSource: dataSource,
          viewType: VideoViewType.textureView,
        ),
      );
      if (createdId == null) {
        if (_isActiveGeneration(generation)) {
          _reportFatalError('Failed to create Tizen video player');
        }
        return;
      }
      if (!_isActiveGeneration(generation)) {
        _disposeNativeId(createdId);
        return;
      }

      _textureId = createdId;
      textureId.value = createdId;

      final isHttpSource = _isHttpSource(source, dataSource);
      final playerId = createdId;
      _eventSub = _platform.videoEventsFor(playerId).listen(
        (event) => _handleVideoEvent(
          generation,
          playerId,
          source,
          event,
          isHttpSource: isHttpSource,
        ),
        onError: (Object err) {
          if (!_isActiveGeneration(generation, playerId)) return;
          _reportFatalError(err.toString());
        },
      );
    } catch (err) {
      if (createdId != null && !_isActiveGeneration(generation, createdId)) {
        _disposeNativeId(createdId);
      }
      if (_isActiveGeneration(generation)) {
        _reportFatalError(err.toString());
      }
    }
  }

  Future<DataSource> _buildDataSource(
    String source,
    Map<String, String> headers,
  ) async {
    final parsed = Uri.tryParse(source);
    final scheme = parsed?.scheme.toLowerCase() ?? '';

    if (scheme == 'file') {
      return DataSource(sourceType: DataSourceType.file, uri: source);
    }
    if (scheme == 'content') {
      return DataSource(sourceType: DataSourceType.contentUri, uri: source);
    }
    if (scheme.isEmpty) {
      return DataSource(
        sourceType: DataSourceType.file,
        uri: Uri.file(source).toString(),
      );
    }

    final formatHint = _detectFormatHint(source);
    final cleaned = <String, String>{};
    var needsProxy = false;
    for (final entry in headers.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) continue;
      final lower = key.toLowerCase();
      if (lower == 'cookie') {
        cleaned['Cookie'] = entry.value;
      } else if (lower == 'user-agent') {
        cleaned['User-Agent'] = entry.value;
      } else {
        needsProxy = true;
      }
    }

    if (needsProxy) {
      final proxied = await _proxyUrlBuilder(source, headers);
      return DataSource(
        sourceType: DataSourceType.network,
        uri: proxied,
        formatHint: formatHint,
      );
    }

    return DataSource(
      sourceType: DataSourceType.network,
      uri: source,
      formatHint: formatHint,
      httpHeaders: cleaned,
    );
  }

  VideoFormat? _detectFormatHint(String source) {
    final lower = source.toLowerCase();
    if (lower.contains('.m3u8')) return VideoFormat.hls;
    if (lower.contains('.mpd')) return VideoFormat.dash;
    if (lower.contains('.ism/manifest')) return VideoFormat.ss;
    return null;
  }

  bool _isHttpSource(String source, DataSource dataSource) {
    final sourceScheme = Uri.tryParse(source)?.scheme.toLowerCase();
    final dataUriScheme = Uri.tryParse(
      dataSource.uri ?? '',
    )?.scheme.toLowerCase();
    return sourceScheme == 'http' ||
        sourceScheme == 'https' ||
        dataUriScheme == 'http' ||
        dataUriScheme == 'https';
  }

  void _handleVideoEvent(
    int generation,
    int playerId,
    String source,
    VideoEvent event, {
    required bool isHttpSource,
  }) {
    if (!_isActiveGeneration(generation, playerId)) return;

    switch (event.eventType) {
      case VideoEventType.initialized:
        _initialized = true;
        loading.value = false;
        // video_player_tizen 2.7.0 rewrites duration 0 -> 1 ms and treats
        // HTTP/HTTPS sources with duration == 1 ms as live streams.
        final rawDurationMs = event.duration?.inMilliseconds ?? 0;
        final isLive =
            rawDurationMs <= 0 || (rawDurationMs == 1 && isHttpSource);
        final durationMs = isLive || rawDurationMs < 0 ? 0 : rawDurationMs;
        mediaInfo.value = vv.VideoControllerMediaInfo(
          durationMs,
          const <String, vv.VideoControllerAudioInfo>{},
          const <String, vv.VideoControllerSubtitleInfo>{},
          source,
          isLive: isLive,
          isSeekable: !isLive,
        );
        videoSize.value = event.size ?? Size.zero;
        orientation.value = _rotationToOrientation(event.rotationCorrection);
        unawaited(_applyInitialSettings(generation, playerId, source));
        final pendingSeek = _pendingSeekMs;
        _pendingSeekMs = null;
        if (pendingSeek != null && !isLive) {
          seekTo(pendingSeek);
        }
        if (_autoPlay) {
          play();
        } else {
          playbackState.value = vv.VideoControllerPlaybackState.paused;
        }
      case VideoEventType.completed:
        finishedTimes.value = finishedTimes.value + 1;
        if (_looping) {
          // video_player_tizen resets playback rate to 1.0 on loop replay.
          if (_speed != 1.0) {
            unawaited(_safeSetPlaybackSpeed(playerId, _speed, generation));
          }
        } else {
          _stopPositionPolling();
          playbackState.value = vv.VideoControllerPlaybackState.paused;
          final durationMs = mediaInfo.value?.duration ?? 0;
          if (durationMs > 0) {
            position.value = durationMs;
          }
        }
      case VideoEventType.bufferingStart:
        loading.value = true;
      case VideoEventType.bufferingEnd:
        loading.value = false;
      case VideoEventType.bufferingUpdate:
        bufferRange.value = _mapBufferRange(event.buffered);
      case VideoEventType.isPlayingStateUpdate:
        final playing = event.isPlaying ?? false;
        if (playing) {
          playbackState.value = vv.VideoControllerPlaybackState.playing;
          _startPositionPolling(generation, playerId);
        } else {
          _stopPositionPolling();
          playbackState.value = vv.VideoControllerPlaybackState.paused;
        }
      case VideoEventType.unknown:
        break;
    }
  }

  Future<void> _applyInitialSettings(
    int generation,
    int playerId,
    String source,
  ) async {
    await _safeCall(() => _platform.setVolume(playerId, _volume));
    if (!_isActiveGeneration(generation, playerId)) return;
    await _safeCall(() => _platform.setLooping(playerId, _looping));
    if (!_isActiveGeneration(generation, playerId)) return;
    await _safeCall(
      () => _platform.setPreventsDisplaySleepDuringVideoPlayback(
        playerId,
        _keepScreenOn,
      ),
    );
    if (!_isActiveGeneration(generation, playerId)) return;
    if (_speed != 1.0) {
      await _safeSetPlaybackSpeed(playerId, _speed, generation);
    }
    if (!_isActiveGeneration(generation, playerId)) return;
    if (_platform.isAudioTrackSupportAvailable()) {
      await _loadAudioTracks(generation, playerId, source);
    }
  }

  Future<void> _loadAudioTracks(
    int generation,
    int playerId,
    String source,
  ) async {
    try {
      final tracks = await _platform.getAudioTracks(playerId);
      if (!_isActiveGeneration(generation, playerId)) return;
      final current = mediaInfo.value;
      if (current == null || current.source != source) return;
      final mapped = <String, vv.VideoControllerAudioInfo>{
        for (final track in tracks)
          track.id: vv.VideoControllerAudioInfo(
            format: track.codec,
            language: track.language,
            title: track.label,
            bitRate: track.bitrate,
            channels: track.channelCount,
            sampleRate: track.sampleRate,
          ),
      };
      String? selectedId;
      for (final track in tracks) {
        if (track.isSelected) {
          selectedId = track.id;
          break;
        }
      }
      mediaInfo.value = current.copyWith(audioTracks: mapped);
      if (selectedId != null && overrideAudio.value == null) {
        overrideAudio.value = selectedId;
      }
    } catch (err) {
      if (kDebugMode) {
        debugPrint('TizenAvPlayVideoController.getAudioTracks: $err');
      }
    }
  }

  int _rotationToOrientation(int? rotationCorrection) {
    final degrees = rotationCorrection ?? 0;
    return (((degrees ~/ 90) % 4) + 4) % 4;
  }

  vv.VideoControllerBufferRange _mapBufferRange(List<DurationRange>? ranges) {
    if (ranges == null || ranges.isEmpty) {
      return vv.VideoControllerBufferRange.empty;
    }
    final currentPos = position.value;
    DurationRange? chosen;
    for (final range in ranges) {
      final startMs = range.start.inMilliseconds;
      final endMs = range.end.inMilliseconds;
      if (currentPos >= startMs && currentPos <= endMs) {
        chosen = range;
        break;
      }
      if (chosen == null || endMs > chosen.end.inMilliseconds) {
        chosen = range;
      }
    }
    if (chosen == null) return vv.VideoControllerBufferRange.empty;
    return vv.VideoControllerBufferRange(
      chosen.start.inMilliseconds,
      chosen.end.inMilliseconds,
    );
  }

  void _startPositionPolling(int generation, int playerId) {
    if (_positionTimer != null || _positionPollInterval <= Duration.zero) {
      return;
    }
    _positionTimer = Timer.periodic(_positionPollInterval, (timer) {
      if (!_isActiveGeneration(generation, playerId) ||
          _pollingPositionGeneration == generation) {
        return;
      }
      _pollingPositionGeneration = generation;
      unawaited(
        _pollPositionOnce(generation, playerId, timer).whenComplete(() {
          // A retiring source may complete after the next source has
          // started polling. It must not release that source's request.
          if (_pollingPositionGeneration == generation) {
            _pollingPositionGeneration = null;
          }
        }),
      );
    });
  }

  Future<void> _pollPositionOnce(
    int generation,
    int playerId,
    Timer timer,
  ) async {
    try {
      final current = await _platform.getPosition(playerId);
      if (!_isActiveGeneration(generation, playerId) ||
          !identical(_positionTimer, timer)) {
        return;
      }
      final ms = current.inMilliseconds;
      position.value = ms < 0 ? 0 : ms;
    } catch (err) {
      if (kDebugMode) {
        debugPrint('TizenAvPlayVideoController.getPosition: $err');
      }
    }
  }

  void _stopPositionPolling() {
    _positionTimer?.cancel();
    _positionTimer = null;
    // Cancel future polls, not an already-started native platform call.
    // Resume waits for that same source's call to drain; a different
    // source can poll independently without waiting for the old player.
  }

  void _reportFatalError(String message) {
    _stopPositionPolling();
    loading.value = false;
    error.value = message;
    playbackState.value = vv.VideoControllerPlaybackState.closed;
  }

  Future<void> _safeSetPlaybackSpeed(
    int playerId,
    double targetSpeed,
    int generation,
  ) async {
    if (!_isActiveGeneration(generation, playerId)) return;
    try {
      await _platform.setPlaybackSpeed(playerId, targetSpeed);
    } catch (err) {
      // video_player_tizen may reject speed updates within the last 3 seconds.
      if (kDebugMode) {
        debugPrint('TizenAvPlayVideoController.setPlaybackSpeed: $err');
      }
    }
  }

  Future<void> _safeCall(Future<void> Function() action) async {
    try {
      await action();
    } catch (err) {
      if (kDebugMode) debugPrint('TizenAvPlayVideoController: $err');
    }
  }

  void _disposeNativeId(int playerId) {
    unawaited(
      _platform.dispose(playerId).catchError((Object err) {
        if (kDebugMode) {
          debugPrint('TizenAvPlayVideoController.dispose($playerId): $err');
        }
      }),
    );
  }

  void _releaseCurrentPlayer({required bool resetToClosed}) {
    _stopPositionPolling();
    final sub = _eventSub;
    _eventSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    final oldId = _textureId;
    _textureId = null;
    _initialized = false;
    _pendingSeekMs = null;
    if (!_disposed && textureId.value != null) {
      textureId.value = null;
    }
    if (oldId != null) {
      _disposeNativeId(oldId);
    }
    if (resetToClosed && !_disposed) {
      loading.value = false;
      error.value = null;
      mediaInfo.value = null;
      videoSize.value = Size.zero;
      orientation.value = 0;
      position.value = 0;
      bufferRange.value = vv.VideoControllerBufferRange.empty;
      finishedTimes.value = 0;
      playbackState.value = vv.VideoControllerPlaybackState.closed;
    }
  }

  int _clampPositionMs(int value) {
    final nonNegative = value < 0 ? 0 : value;
    final durationMs = mediaInfo.value?.duration ?? 0;
    if (durationMs > 0 && nonNegative > durationMs) return durationMs;
    return nonNegative;
  }

  @override
  void close() {
    if (_disposed) return;
    _openGeneration++;
    _releaseCurrentPlayer(resetToClosed: true);
  }

  @override
  bool play() {
    if (_disposed) return false;
    _autoPlay = true;
    autoPlay.value = true;
    final id = _textureId;
    if (id == null || !_initialized) return true;
    final generation = _openGeneration;
    playbackState.value = vv.VideoControllerPlaybackState.playing;
    _startPositionPolling(generation, id);
    unawaited(
      _platform.play(id).catchError((Object err) {
        if (kDebugMode) debugPrint('TizenAvPlayVideoController.play: $err');
        if (_isActiveGeneration(generation, id)) {
          _stopPositionPolling();
          playbackState.value = vv.VideoControllerPlaybackState.paused;
        }
      }),
    );
    return true;
  }

  @override
  bool pause() {
    if (_disposed) return false;
    _autoPlay = false;
    autoPlay.value = false;
    _stopPositionPolling();
    final id = _textureId;
    if (id == null || !_initialized) {
      if (id != null) {
        playbackState.value = vv.VideoControllerPlaybackState.paused;
      }
      return true;
    }
    playbackState.value = vv.VideoControllerPlaybackState.paused;
    unawaited(_safeCall(() => _platform.pause(id)));
    return true;
  }

  @override
  bool seekTo(int position, {bool fast = false}) {
    if (_disposed) return false;
    final clamped = _clampPositionMs(position);
    final id = _textureId;
    if (id == null || !_initialized) {
      if (loading.value || id != null) {
        _pendingSeekMs = clamped;
        return true;
      }
      return false;
    }
    final generation = _openGeneration;
    _seekChain = _seekChain.then(
      (_) => _performSeek(generation, id, clamped),
    );
    return true;
  }

  Future<void> _performSeek(int generation, int playerId, int targetMs) async {
    if (!_isActiveGeneration(generation, playerId)) return;
    final target = _clampPositionMs(targetMs);
    final resetSpeedForSeek = _speed != 1.0;
    try {
      if (resetSpeedForSeek) {
        // video_player_tizen seekTo only works reliably at playback speed 1.0.
        await _safeCall(() => _platform.setPlaybackSpeed(playerId, 1.0));
        if (!_isActiveGeneration(generation, playerId)) return;
      }
      await _platform.seekTo(playerId, Duration(milliseconds: target));
      if (_isActiveGeneration(generation, playerId)) {
        position.value = target;
      }
    } catch (err) {
      if (kDebugMode) debugPrint('TizenAvPlayVideoController.seekTo: $err');
    } finally {
      if (resetSpeedForSeek &&
          _isActiveGeneration(generation, playerId) &&
          _speed != 1.0) {
        await _safeSetPlaybackSpeed(playerId, _speed, generation);
      }
    }
  }

  @override
  bool setVolume(double volume) {
    if (_disposed || !volume.isFinite) return false;
    final clamped = volume.clamp(0.0, 1.0).toDouble();
    _volume = clamped;
    this.volume.value = clamped;
    final id = _textureId;
    if (id != null && _initialized) {
      unawaited(_safeCall(() => _platform.setVolume(id, clamped)));
    }
    return true;
  }

  @override
  bool setSpeed(double speed) {
    if (_disposed || !speed.isFinite) return false;
    final clamped = speed.clamp(0.5, 2.0).toDouble();
    _speed = clamped;
    this.speed.value = clamped;
    final id = _textureId;
    if (id != null && _initialized) {
      unawaited(_safeSetPlaybackSpeed(id, clamped, _openGeneration));
    }
    return true;
  }

  @override
  bool setLooping(bool looping) {
    if (_disposed) return false;
    _looping = looping;
    this.looping.value = looping;
    final id = _textureId;
    if (id != null && _initialized) {
      unawaited(_safeCall(() => _platform.setLooping(id, looping)));
    }
    return true;
  }

  @override
  bool setAutoPlay(bool autoPlay) {
    if (_disposed) return false;
    _autoPlay = autoPlay;
    this.autoPlay.value = autoPlay;
    return true;
  }

  @override
  bool setMaxResolution(Size resolution) {
    if (_disposed) return false;
    maxResolution.value = resolution;
    return false;
  }

  @override
  bool setMaxBitRate(int bitrate) {
    if (_disposed || bitrate < 0) return false;
    maxBitRate.value = bitrate;
    return false;
  }

  @override
  bool setPreferredAudioLanguage(String? language) {
    if (_disposed) return false;
    preferredAudioLanguage.value = language;
    return true;
  }

  @override
  bool setPreferredSubtitleLanguage(String? language) {
    if (_disposed) return false;
    preferredSubtitleLanguage.value = language;
    return false;
  }

  @override
  bool setShowSubtitle(bool show) {
    if (_disposed) return false;
    showSubtitle.value = show;
    return false;
  }

  @override
  bool setOverrideAudio(String? trackId) {
    if (_disposed) return false;
    overrideAudio.value = trackId;
    final id = _textureId;
    if (id != null &&
        _initialized &&
        trackId != null &&
        _platform.isAudioTrackSupportAvailable()) {
      unawaited(_safeCall(() => _platform.selectAudioTrack(id, trackId)));
    }
    return _platform.isAudioTrackSupportAvailable();
  }

  @override
  bool setOverrideSubtitle(String? trackId) {
    if (_disposed) return false;
    overrideSubtitle.value = trackId;
    return false;
  }

  @override
  bool setKeepScreenOn(bool keepOn) {
    if (_disposed) return false;
    _keepScreenOn = keepOn;
    keepScreenOn.value = keepOn;
    final id = _textureId;
    if (id != null && _initialized) {
      unawaited(
        _safeCall(
          () => _platform.setPreventsDisplaySleepDuringVideoPlayback(
            id,
            keepOn,
          ),
        ),
      );
    }
    return true;
  }

  @override
  bool setDisplayMode(vv.VideoControllerDisplayMode mode) {
    if (_disposed) return false;
    return mode == vv.VideoControllerDisplayMode.normal;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _openGeneration++;
    _releaseCurrentPlayer(resetToClosed: false);
    textureId.dispose();
    super.dispose();
  }
}

/// Displays the native Tizen texture owned by [TizenAvPlayVideoController].
class TizenAvPlayVideoView extends StatelessWidget {
  const TizenAvPlayVideoView({
    super.key,
    required this.controller,
    this.videoFit = BoxFit.contain,
    this.platform,
  });

  final TizenAvPlayVideoController controller;
  final BoxFit videoFit;
  final VideoPlayerPlatform? platform;

  @override
  Widget build(BuildContext context) {
    final videoPlatform = platform ?? controller._platform;
    return ValueListenableBuilder<int?>(
      valueListenable: controller.textureId,
      builder: (context, id, _) {
        if (id == null) return const SizedBox.shrink();
        final view = videoPlatform.buildViewWithOptions(
          VideoViewOptions(playerId: id),
        );
        return ListenableBuilder(
          listenable: Listenable.merge([
            controller.videoSize,
            controller.orientation,
          ]),
          builder: (context, _) {
            final size = controller.videoSize.value;
            if (size.width <= 0 || size.height <= 0) {
              return SizedBox.expand(child: view);
            }
            final rotated =
                controller.orientation.value == 1 ||
                controller.orientation.value == 3;
            final width = rotated ? size.height : size.width;
            final height = rotated ? size.width : size.height;
            return FittedBox(
              fit: videoFit,
              clipBehavior: Clip.hardEdge,
              child: SizedBox(width: width, height: height, child: view),
            );
          },
        );
      },
    );
  }
}
