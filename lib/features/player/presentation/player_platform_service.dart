import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/legacy.dart';
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:video_view/video_view.dart' as vv;

import '../../../core/platform/platform_capabilities.dart';
import 'player_pip.dart';

typedef _PipUpdate = ({
  bool active,
  bool enabled,
  bool isPlaying,
  int? width,
  int? height,
});

class PlayerPlatformService {
  PlayerPlatformService({MethodChannel? pipChannel, bool? nativePip})
    : _pipChannel = pipChannel ?? PlayerPip.channel,
      _nativePip = nativePip;

  final MethodChannel _pipChannel;
  final bool? _nativePip;

  ({_PipUpdate value, Future<void> result})? _pendingPipUpdate;
  double _softwareVolume = 1.0;

  /// Owns the secondary VideoView controller configuration for the player.
  vv.VideoController createAdaptiveController() =>
      vv.VideoController(autoPlay: true, deferNativeCreation: true);

  Future<double> getVolumeLevel() async {
    if (!PlatformCapabilities.current.supportsDeviceVolume) {
      return _softwareVolume;
    }
    final value = await FlutterVolumeController.getVolume();
    if (value == null || !value.isFinite) {
      throw StateError('Device volume is unavailable');
    }
    return value.clamp(0.0, 1.0);
  }

  Future<double> setVolumeLevel(
    double value, {
    required Future<void> Function(double) setEngineVolume,
  }) async {
    if (!value.isFinite) throw ArgumentError.value(value, 'volume');
    final target = value.clamp(0.0, 1.0);
    if (!PlatformCapabilities.current.supportsDeviceVolume) {
      _softwareVolume = target;
      await setEngineVolume(target);
      return target;
    }
    // Keep one volume control: engine attenuation must not multiply OS volume.
    await setEngineVolume(1.0);
    await FlutterVolumeController.setVolume(target);
    // iOS applies MPVolumeView asynchronously; its listener reports the actual
    // level later. An immediate read here would return the previous value.
    return target;
  }

  Future<double> changeVolume(
    double step, {
    required Future<void> Function(double) setEngineVolume,
  }) async {
    if (!step.isFinite) throw ArgumentError.value(step, 'step');
    if (step == 0) return getVolumeLevel();
    if (!PlatformCapabilities.current.supportsDeviceVolume) {
      return setVolumeLevel(
        _softwareVolume + step,
        setEngineVolume: setEngineVolume,
      );
    }
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      await setEngineVolume(1.0);
      // A fixed 5% increment rounds down to zero on 15-step Android outputs.
      if (step > 0) {
        await FlutterVolumeController.raiseVolume(null);
      } else {
        await FlutterVolumeController.lowerVolume(null);
      }
      return getVolumeLevel();
    }
    return setVolumeLevel(
      await getVolumeLevel() + step,
      setEngineVolume: setEngineVolume,
    );
  }

  bool get _usesNativePip {
    if (_nativePip != null) return _nativePip;
    if (kIsWeb) return false;
    try {
      return Platform.isAndroid;
    } catch (e) {
      if (kDebugMode) debugPrint('PlayerPlatformService.nativePip: $e');
      return false;
    }
  }

  Map<String, dynamic> _pipPayload({
    required bool isPlaying,
    bool? active,
    bool? enabled,
    int? width,
    int? height,
  }) {
    final aspect = PlayerPip.clampAspectRatio(width ?? 16, height ?? 9);
    return <String, dynamic>{
      'isPlaying': isPlaying,
      'width': aspect.$1,
      'height': aspect.$2,
      'active': ?active,
      'enabled': ?enabled,
    };
  }

  /// Enters Android system Picture-in-Picture.
  /// Returns `false` when unavailable (including iOS).
  Future<bool> enterPip({
    required bool isPlaying,
    int? width,
    int? height,
  }) async {
    if (!_usesNativePip) return false;
    // Manual entry can change the native parameters independently.
    _pendingPipUpdate = null;
    try {
      final result = await _pipChannel.invokeMethod<bool>(
        'enterPip',
        _pipPayload(isPlaying: isPlaying, width: width, height: height),
      );
      return result ?? false;
    } catch (e) {
      if (kDebugMode) debugPrint('PIP Error: $e');
      return false;
    }
  }

  /// Keeps native PiP params in sync (auto-enter, aspect, session).
  /// Call while the player is open and with [active] false on dispose.
  Future<void> updatePipSession({
    required bool active,
    required bool enabled,
    required bool isPlaying,
    int? width,
    int? height,
  }) async {
    if (!_usesNativePip) return;
    final update = (
      active: active,
      enabled: enabled,
      isPlaying: isPlaying,
      width: width,
      height: height,
    );
    final pending = _pendingPipUpdate;
    if (pending != null && pending.value == update) return pending.result;

    final result = _sendPipUpdate(update);
    _pendingPipUpdate = (value: update, result: result);
    await result;
    if (identical(_pendingPipUpdate?.result, result)) {
      _pendingPipUpdate = null;
    }
  }

  Future<void> _sendPipUpdate(_PipUpdate update) async {
    try {
      await _pipChannel.invokeMethod<void>(
        'updatePip',
        _pipPayload(
          isPlaying: update.isPlaying,
          active: update.active,
          enabled: update.enabled,
          width: update.width,
          height: update.height,
        ),
      );
    } catch (e) {
      if (kDebugMode) debugPrint('PIP session error: $e');
    }
  }

  Future<bool> isPipAvailable() async {
    if (!_usesNativePip) return false;
    try {
      final result = await _pipChannel.invokeMethod<bool>('isPipAvailable');
      return result ?? false;
    } catch (e) {
      if (kDebugMode) debugPrint('PIP availability error: $e');
      return false;
    }
  }

  // Physical orientation is independent of our portrait/landscape locks.
  // Share one event handler so an old route cannot cancel its replacement.
  static final _phonePosture = const EventChannel(
    'com.animewitcher.app.player/episode_orientation',
  ).receiveBroadcastStream();
  StreamSubscription<dynamic>? _postureSubscription;
  // Null for the standalone player. Orientation and presentation are separate:
  // a fullscreen episode can be held either upright or sideways.
  bool? _episodeFullscreen;
  bool? _lastLandscape;

  void _stopEpisodeRotation() {
    final current = _postureSubscription;
    _postureSubscription = null;
    unawaited(current?.cancel());
  }

  /// One listener follows the visible phone episode across expand/minimize.
  /// Only a new sideways posture can expand an inline episode.
  void syncEpisodeRotation({
    required bool active,
    required bool isTablet,
    required bool isTv,
    required bool Function() canRotate,
    required VoidCallback onLandscape,
  }) {
    if (!active ||
        !_isMobile ||
        isTablet ||
        isTv ||
        _orientationEnded ||
        _episodeFullscreen == null) {
      _stopEpisodeRotation();
      return;
    }
    _postureSubscription ??= _phonePosture.listen(
      (value) {
        if (_orientationEnded ||
            _postureSubscription == null ||
            value is! bool ||
            value == _lastLandscape ||
            !canRotate()) {
          return;
        }
        final first = _lastLandscape == null;
        _lastLandscape = value;
        if (_episodeFullscreen == true) {
          // A late first sample (or replay on resume) isn't a turn. Don't
          // immediately reverse an explicit Expand/Rotate button press.
          if (!first) _lockOrientation(landscape: value);
        } else if (value) {
          onLandscape();
        }
      },
      onError: (Object error) {
        // Sensor unavailable: leave the normal buttons in charge.
        if (kDebugMode) debugPrint('Episode rotation unavailable: $error');
      },
    );
  }

  Future<void> _orientationChange = Future<void>.value();
  Future<void>? _orientationRestore;
  List<DeviceOrientation>? _requestedOrientations;
  Orientation? _manualOrientation;
  int _orientationRequestId = 0;

  static const _landscape = [
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ];
  static const _portrait = [
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ];
  bool _orientationEnded = false;

  bool get _isMobile =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  void _setOrientation(List<DeviceOrientation> orientations) {
    if (!_isMobile ||
        _orientationEnded ||
        identical(_requestedOrientations, orientations)) {
      return;
    }
    // Both call sites supply canonical const orientation policies. Native
    // width and height events often ask for the same policy in one session.
    final requestId = ++_orientationRequestId;
    _requestedOrientations = orientations;
    _orientationChange = _orientationChange
        .then((_) async {
          // Metadata can arrive in a burst while the platform is busy.
          // Only the latest request should enter the channel.
          if (_orientationEnded || requestId != _orientationRequestId) return;
          await SystemChrome.setPreferredOrientations(orientations);
        })
        .catchError((Object error) {
          if (requestId == _orientationRequestId) {
            _requestedOrientations = null;
            _manualOrientation = null;
          }
          if (kDebugMode) debugPrint('Player orientation: $error');
        });
  }

  /// Ends this route's orientation session before navigation or engine teardown.
  Future<void> restoreOrientation({
    required bool isTablet,
    required bool isTv,
  }) {
    _orientationEnded = true;
    _stopEpisodeRotation();
    return _orientationRestore ??= _orientationChange
        .then((_) async {
          if (!_isMobile || isTv) return;
          await SystemChrome.setPreferredOrientations(
            isTablet ? const [] : const [DeviceOrientation.portraitUp],
          );
        })
        .catchError((Object error) {
          if (kDebugMode) debugPrint('Player orientation restoration: $error');
        });
  }

  void setEpisodePageOrientation({required bool fullscreen}) {
    if (!_isMobile || _orientationEnded) return;
    if (!fullscreen && _episodeFullscreen == true) {
      // Minimize while sideways must survive a resume/PiP replay. If the
      // phone hasn't reported yet, wait for upright before auto-expanding.
      _lastLandscape ??= true;
    }
    _episodeFullscreen = fullscreen;
    _lockOrientation(landscape: fullscreen);
  }

  void _lockOrientation({required bool landscape}) {
    _manualOrientation = landscape
        ? Orientation.landscape
        : Orientation.portrait;
    _setOrientation(landscape ? _landscape : _portrait);
  }

  void toggleOrientation(BuildContext context) {
    if (!_isMobile || _orientationEnded || _episodeFullscreen == false) return;
    // The device viewport can still report the old size while the channel
    // is applying the previous tap. Toggle from the user's latest intent.
    final previous = _manualOrientation ?? MediaQuery.orientationOf(context);
    _lockOrientation(landscape: previous != Orientation.landscape);
  }

  void updateOrientation(int? width, int? height) {
    // A video's aspect never decides whether a watch page is upright.
    if (_episodeFullscreen != null ||
        _manualOrientation != null ||
        width == null ||
        height == null ||
        width <= 0 ||
        height <= 0) {
      return;
    }
    _setOrientation(width >= height ? _landscape : _portrait);
  }

  Future<bool> toggleFullscreen() async {
    if (!PlatformCapabilities.current.supportsWindowManager) return false;
    try {
      final isFull = await windowManager.isFullScreen();
      if (!isFull) {
        await windowManager.setFullScreen(true);
        return true;
      } else {
        await windowManager.setFullScreen(false);
        return false;
      }
    } catch (e) {
      if (kDebugMode) debugPrint('PlayerPlatformService.toggleFullscreen: $e');
    }
    return false;
  }
}
