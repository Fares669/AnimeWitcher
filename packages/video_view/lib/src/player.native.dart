// ignore_for_file: invalid_use_of_protected_member

import 'dart:async';
import 'dart:isolate';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'player.dart';

/// Native implementation of [VideoController].
class VideoControllerImplementation extends VideoController {
  static const _methodChannel = MethodChannel('VideoViewPlugin');
  static var _detectorStarted = false;

  /// The id of the player.
  /// It should be unique and never change again after the player is initialized, or null otherwise.
  int? get id => _id;
  int? _id;

  /// The id of the subtitle texture if available.
  int? get subId => _subId;
  int? _subId;

  StreamSubscription? _eventSubscription;
  String? _source;
  ({String method, Map<String, Object> arguments})? _pendingOpen;
  bool _creatingNative = false;
  var _seeking = false;
  var _position = 0;

  VideoControllerImplementation({bool deferNativeCreation = false})
    : super.create() {
    if (!deferNativeCreation) _startNativeCreation();
  }

  void _startNativeCreation() {
    if (disposed || _id != null || _creatingNative) return;
    _creatingNative = true;
    if (kDebugMode && !_detectorStarted) {
      _detectorStarted = true;
      final receivePort = ReceivePort();
      receivePort.listen((_) => _methodChannel.invokeMethod('dispose'));
      Isolate.spawn(
        (_) {},
        null,
        paused: true,
        onExit: receivePort.sendPort,
        debugName: 'Video_view restart detector',
      );
    }
    unawaited(_methodChannel.invokeMethod<Object?>('create').then<void>((value) {
      _creatingNative = false;
      if (value is! Map) {
        _failNativeCreation();
      } else if (disposed) {
        _methodChannel.invokeMethod('dispose', value['id']);
      } else {
        _subId = value['subId'];
        _id = value['id'];
        _eventSubscription = EventChannel('VideoViewPlugin/$_id')
            .receiveBroadcastStream()
            .listen((event) {
              if (!disposed) {
                final e = event as Map;
                final eventName = e['event'] as String;
                if (eventName == 'mediaInfo') {
                  if (_source == e['source']) {
                    final inferredIsLive = e['isLive'] ?? (e['duration'] == 0);
                    loading.value = false;
                    mediaInfo.value = VideoControllerMediaInfo(
                      e['duration'],
                      VideoControllerAudioInfo.batchFromMap(e['audioTracks']),
                      VideoControllerSubtitleInfo.batchFromMap(
                        e['subtitleTracks'],
                      ),
                      _source!,
                      isLive: inferredIsLive,
                      isSeekable: e['isSeekable'] ?? !inferredIsLive,
                    );
                    if (mediaInfo.value!.duration == 0) {
                      speed.value = 1;
                    }
                    if (autoPlay.value) {
                      _play();
                    } else {
                      playbackState.value = .paused;
                    }
                  }
                } else if (eventName == 'videoSize') {
                  if (playbackState.value != .closed || loading.value) {
                    final width = e['width'] as double;
                    final height = e['height'] as double;
                    final orientationValue = e['orientation'] as int? ?? 0;
                    if (orientation.value != orientationValue ||
                        width != videoSize.value.width ||
                        height != videoSize.value.height) {
                      orientation.value = orientationValue;
                      videoSize.value = width > 0 && height > 0
                          ? Size(width, height)
                          : .zero;
                    }
                  }
                } else if (eventName == 'position') {
                  final info = mediaInfo.value;
                  if (info != null) {
                    final rawValue = (e['value'] as num).toInt();
                    final rawDuration = e['duration'];
                    var targetDuration = info.duration;
                    if (rawDuration is num) {
                      final nextDuration = rawDuration.toInt();
                      if (nextDuration >= 0 && nextDuration != targetDuration) {
                        mediaInfo.value = info.copyWith(duration: nextDuration);
                        // Preserve the notifier's observable snapshot after
                        // a write; the unchanged playback path needs no reread.
                        targetDuration = mediaInfo.value?.duration ?? 0;
                      }
                    }

                    position.value =
                        (targetDuration > 0 && rawValue > targetDuration)
                        ? targetDuration
                        : rawValue < 0
                        ? 0
                        : rawValue;
                  }
                } else if (eventName == 'buffer') {
                  if (mediaInfo.value != null) {
                    bufferRange.value = VideoControllerBufferRange(
                      e['start'] as int,
                      e['end'] as int,
                    );
                  }
                } else if (eventName == 'error') {
                  // ignore errors when player is closed
                  if (playbackState.value != .closed || loading.value) {
                    _source = null;
                    loading.value = false;
                    error.value = e['value'];
                    _close();
                  }
                } else if (eventName == 'loading') {
                  if (mediaInfo.value != null) {
                    loading.value = e['value'];
                  }
                } else if (eventName == 'seekEnd') {
                  if (mediaInfo.value != null) {
                    _seeking = false;
                    loading.value = false;
                  }
                } else if (eventName == 'finished') {
                  if (mediaInfo.value != null) {
                    finishedTimes.value += 1;
                    loading.value = false;
                    if (mediaInfo.value!.duration == 0) {
                      _close();
                    } else if (!looping.value) {
                      playbackState.value = .paused;
                    }
                  }
                }
              }
            });
        final pending = _pendingOpen;
        _pendingOpen = null;
        if (pending != null) {
          _dispatchNativeOpen(pending);
          if (_position > 0) {
            seekTo(_position);
          }
        }
        _position = 0;
        if (volume.value != 1) {
          _setVolume();
        }
        if (speed.value != 1) {
          _setSpeed();
        }
        if (looping.value) {
          _setLooping();
        }
        if (maxBitRate.value > 0) {
          _setMaxBitRate();
        }
        if (maxResolution.value != .zero) {
          _setMaxResolution();
        }
        if (preferredAudioLanguage.value != null) {
          _setPreferredAudioLanguage();
        }
        if (preferredSubtitleLanguage.value != null) {
          _setPreferredSubtitleLanguage();
        }
        if (showSubtitle.value) {
          _setShowSubtitle();
        }
        if (keepScreenOn.value) {
          _setKeepScreenOn();
        }
      }
    }, onError: (Object _, StackTrace _) => _failNativeCreation()));
  }

  void _failNativeCreation() {
    _creatingNative = false;
    if (disposed) return;
    _source = null;
    _pendingOpen = null;
    _position = 0;
    loading.value = false;
    error.value = 'unsupported';
  }

  @override
  dispose() {
    if (!disposed) {
      // Cancel the event subscription BEFORE super.dispose() disposes the
      // ValueNotifier properties and notifies their listeners. If a native
      // event arrives between super.dispose() and the cancel call it would
      // try to write to already-disposed notifiers.
      _eventSubscription?.cancel();
      _pendingOpen = null;
      super.dispose();
      if (_id != null) {
        _methodChannel.invokeMethod('dispose', _id);
      }
    }
  }

  @override
  close() {
    if (!disposed) {
      _source = null;
      _pendingOpen = null;
      _position = 0;
      if (_id != null && (playbackState.value != .closed || loading.value)) {
        _methodChannel.invokeMethod('close', _id);
        _close();
      }
      loading.value = false;
    }
  }

  @override
  void open(
    String source, {
    Map<String, String>? headers,
    String? drmKey,
    String? drmKid,
  }) => _openNative(
    'open',
    source,
    headers: headers,
    drmKey: drmKey,
    drmKid: drmKid,
  );

  @override
  void openWithSubtitles(
    String source, {
    Map<String, String>? headers,
    List<SubtitleTrackConfig>? subtitles,
    String? drmKey,
    String? drmKid,
  }) => _openNative(
    'openWithSubtitles',
    source,
    headers: headers,
    subtitles: subtitles ?? const [],
    drmKey: drmKey,
    drmKid: drmKid,
  );

  void _openNative(
    String method,
    String source, {
    Map<String, String>? headers,
    List<SubtitleTrackConfig>? subtitles,
    String? drmKey,
    String? drmKid,
  }) {
    if (disposed) return;
    _source = source;
    final request = (
      method: method,
      arguments: <String, Object>{
        'value': source,
        if (headers != null && headers.isNotEmpty) 'headers': Map.of(headers),
        if (drmKey != null) 'drmKey': drmKey,
        if (drmKid != null) 'drmKid': drmKid,
        if (subtitles != null)
          'subtitles': subtitles.map((subtitle) => subtitle.toMap()).toList(),
      },
    );
    if (_id == null) {
      // The first open can precede the native ID. Keep the latest request's
      // complete options, not just its URL.
      _pendingOpen = request;
      loading.value = true;
      _startNativeCreation();
      return;
    }
    _dispatchNativeOpen(request);
  }

  void _dispatchNativeOpen(
    ({String method, Map<String, Object> arguments}) request,
  ) {
    error.value = null;
    _close();
    _methodChannel.invokeMethod(request.method, {
      'id': _id,
      ...request.arguments,
    });
    loading.value = true;
  }

  @override
  play() {
    if (!disposed) {
      if (_id != null && playbackState.value == .paused) {
        _play();
        return true;
      } else if (!autoPlay.value &&
          playbackState.value == .closed &&
          _source != null) {
        autoPlay.value = true;
        return true;
      }
    }
    return false;
  }

  @override
  pause() {
    if (!disposed) {
      if (_id != null && playbackState.value == .playing) {
        _methodChannel.invokeMethod('pause', _id);
        playbackState.value = .paused;
        if (!_seeking) {
          loading.value = false;
        }
        return true;
      } else if (autoPlay.value &&
          playbackState.value == .closed &&
          _source != null) {
        autoPlay.value = false;
        return true;
      }
    }
    return false;
  }

  @override
  seekTo(position, {fast = false}) {
    if (!disposed) {
      if (_id == null) {
        _position = position;
        return true;
      }
      final info = mediaInfo.value;
      if (info == null) {
        if (loading.value && position > 30) {
          _methodChannel.invokeMethod('seekTo', {
            'id': _id,
            'position': position,
            'fast': true,
          });
          return true;
        }
      } else {
        final duration = info.duration;
        if (duration > 0) {
          if (position < 0) {
            position = 0;
          } else if (position > duration) {
            position = duration;
          }
          _methodChannel.invokeMethod('seekTo', {
            'id': _id,
            'position': position,
            'fast': fast,
          });
          loading.value = true;
          _seeking = true;
          return true;
        }
      }
    }
    return false;
  }

  @override
  bool setVolume(double value) {
    if (!disposed && value.isFinite) {
      if (value < 0) {
        value = 0;
      } else if (value > 1) {
        value = 1;
      }
      volume.value = value;
      _setVolume();
      return true;
    }
    return false;
  }

  @override
  setSpeed(value) {
    if (!disposed && mediaInfo.value?.duration != 0) {
      if (value < 0.5) {
        value = 0.5;
      } else if (value > 2) {
        value = 2;
      }
      speed.value = value;
      if (_id != null) {
        _setSpeed();
      }
      return true;
    }
    return false;
  }

  @override
  setLooping(value) {
    if (!disposed && value != looping.value) {
      looping.value = value;
      if (_id != null) {
        _setLooping();
      }
      return true;
    }
    return false;
  }

  @override
  setAutoPlay(value) {
    if (!disposed && value != autoPlay.value) {
      autoPlay.value = value;
      return true;
    }
    return false;
  }

  @override
  setMaxResolution(value) {
    if (!disposed &&
        value.width >= 0 &&
        value.height >= 0 &&
        (value.width != maxResolution.value.width ||
            value.height != maxResolution.value.height)) {
      maxResolution.value = value;
      if (_id != null) {
        _setMaxResolution();
      }
      return true;
    }
    return false;
  }

  @override
  setMaxBitRate(value) {
    if (!disposed && value >= 0 && value != maxBitRate.value) {
      maxBitRate.value = value;
      if (_id != null) {
        _setMaxBitRate();
      }
      return true;
    }
    return false;
  }

  @override
  setPreferredAudioLanguage(value) {
    if (!disposed && value != preferredAudioLanguage.value) {
      preferredAudioLanguage.value = value;
      if (_id != null) {
        _setPreferredAudioLanguage();
      }
      return true;
    }
    return false;
  }

  @override
  setPreferredSubtitleLanguage(value) {
    if (!disposed && value != preferredSubtitleLanguage.value) {
      preferredSubtitleLanguage.value = value;
      if (_id != null) {
        _setPreferredSubtitleLanguage();
      }
      return true;
    }
    return false;
  }

  @override
  setShowSubtitle(value) {
    if (!disposed && value != showSubtitle.value) {
      showSubtitle.value = value;
      if (_id != null) {
        _setShowSubtitle();
      }
      return true;
    }
    return false;
  }

  @override
  setKeepScreenOn(value) {
    if (!disposed && value != keepScreenOn.value) {
      keepScreenOn.value = value;
      if (_id != null) {
        _setKeepScreenOn();
      }
      return true;
    }
    return false;
  }

  @override
  setOverrideAudio(trackId) => _overrideTrack(trackId, true);

  @override
  setOverrideSubtitle(trackId) => _overrideTrack(trackId, false);

  @override
  setDisplayMode(_) => false;

  bool _overrideTrack(String? trackId, bool isAudio) {
    if (!disposed && mediaInfo.value != null) {
      final VideoControllerProperty<String?> overrided;
      final Map<String, Object> tracks;
      if (isAudio) {
        tracks = mediaInfo.value!.audioTracks;
        overrided = overrideAudio;
      } else {
        tracks = mediaInfo.value!.subtitleTracks;
        overrided = overrideSubtitle;
      }
      if (overrided.value != trackId) {
        bool enabled = trackId != null;
        final String tid;
        if (!enabled) {
          tid = overrided.value!;
        } else if (tracks.containsKey(trackId)) {
          tid = trackId;
        } else {
          return false;
        }
        final ids = tid.split('.');
        _methodChannel.invokeMethod('overrideTrack', {
          'id': _id,
          'groupId': int.parse(ids[0]),
          'trackId': int.parse(ids[1]),
          'enabled': enabled,
        });
        overrided.value = trackId;
        return true;
      }
    }
    return false;
  }

  void _setMaxResolution() => _methodChannel.invokeMethod('setMaxResolution', {
    'id': _id,
    'width': maxResolution.value.width,
    'height': maxResolution.value.height,
  });

  void _setMaxBitRate() => _methodChannel.invokeMethod('setMaxBitRate', {
    'id': _id,
    'value': maxBitRate.value,
  });

  void _setVolume() {
    // The creation callback already applies a non-default pending gain.
    // Never invoke a native setter with a null player ID: the native method
    // can run before create completes, notably during a system-volume swipe.
    final id = _id;
    if (disposed || id == null) return;
    unawaited(
      _methodChannel
          .invokeMethod<void>('setVolume', {'id': id, 'value': volume.value})
          .catchError((Object error) {
            // The engine may have been torn down before the reply. A failed
            // engine-only adjustment must not escape the gesture callback.
            if (kDebugMode && !disposed) {
              debugPrint('VideoView volume update failed: $error');
            }
          }),
    );
  }

  void _setSpeed() => _methodChannel.invokeMethod('setSpeed', {
    'id': _id,
    'value': speed.value,
  });

  void _setLooping() => _methodChannel.invokeMethod('setLooping', {
    'id': _id,
    'value': looping.value,
  });

  void _setPreferredAudioLanguage() => _methodChannel.invokeMethod(
    'setPreferredAudioLanguage',
    {'id': _id, 'value': preferredAudioLanguage.value ?? ''},
  );

  void _setPreferredSubtitleLanguage() => _methodChannel.invokeMethod(
    'setPreferredSubtitleLanguage',
    {'id': _id, 'value': preferredSubtitleLanguage.value ?? ''},
  );

  void _setShowSubtitle() => _methodChannel.invokeMethod('setShowSubtitle', {
    'id': _id,
    'value': showSubtitle.value,
  });

  void _setKeepScreenOn() => _methodChannel.invokeMethod('setKeepScreenOn', {
    'id': _id,
    'value': keepScreenOn.value,
  });

  void _play() {
    playbackState.value = .playing;
    _methodChannel.invokeMethod('play', _id);
  }

  void _close() {
    orientation.value = 0;
    _seeking = false;
    mediaInfo.value = null;
    videoSize.value = .zero;
    position.value = 0;
    bufferRange.value = .empty;
    finishedTimes.value = 0;
    playbackState.value = .closed;
    overrideAudio.value = overrideSubtitle.value = null;
  }
}
