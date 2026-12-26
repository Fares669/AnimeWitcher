import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:screen_brightness/screen_brightness.dart';

import '../../../core/platform/platform_capabilities.dart';
import '../../settings/presentation/player_settings_provider.dart';
import 'playback_chrome_deadline.dart';
import 'player_display_text.dart';

part 'player_gesture_handler.g.dart';

enum PlayerDragMode { none, vertical, horizontal }

@immutable
class PlayerGestureState {
  final PlayerGesture? currentGesture;
  final bool showOSD;
  final IconData osdIcon;
  final double? osdValue;
  final String osdLabel;
  final Alignment osdAlignment;
  final PlayerDragMode activeDragMode;
  final Duration? swipeSeekValue;
  final Duration? swipeSeekStartValue;
  final bool? swipeSeekForward;

  const PlayerGestureState({
    this.currentGesture,
    this.showOSD = false,
    this.osdIcon = Icons.settings,
    this.osdValue,
    this.osdLabel = "",
    this.osdAlignment = Alignment.center,
    this.activeDragMode = PlayerDragMode.none,
    this.swipeSeekValue,
    this.swipeSeekStartValue,
    this.swipeSeekForward,
  });

  static const Object _keep = Object();

  PlayerGestureState copyWith({
    Object? currentGesture = _keep,
    bool? showOSD,
    IconData? osdIcon,
    Object? osdValue = _keep,
    String? osdLabel,
    Alignment? osdAlignment,
    PlayerDragMode? activeDragMode,
    Object? swipeSeekValue = _keep,
    Object? swipeSeekStartValue = _keep,
    Object? swipeSeekForward = _keep,
  }) {
    return PlayerGestureState(
      currentGesture: identical(currentGesture, _keep)
          ? this.currentGesture
          : currentGesture as PlayerGesture?,
      showOSD: showOSD ?? this.showOSD,
      osdIcon: osdIcon ?? this.osdIcon,
      osdValue: identical(osdValue, _keep)
          ? this.osdValue
          : osdValue as double?,
      osdLabel: osdLabel ?? this.osdLabel,
      osdAlignment: osdAlignment ?? this.osdAlignment,
      activeDragMode: activeDragMode ?? this.activeDragMode,
      swipeSeekValue: identical(swipeSeekValue, _keep)
          ? this.swipeSeekValue
          : swipeSeekValue as Duration?,
      swipeSeekStartValue: identical(swipeSeekStartValue, _keep)
          ? this.swipeSeekStartValue
          : swipeSeekStartValue as Duration?,
      swipeSeekForward: identical(swipeSeekForward, _keep)
          ? this.swipeSeekForward
          : swipeSeekForward as bool?,
    );
  }
}

@Riverpod(keepAlive: true)
class PlayerGestureHandler extends _$PlayerGestureHandler {
  // We will initialize these via a setup method since they depend on the specific player instance
  Future<PlayerSettings> Function()? getSettings;
  bool? isTv;
  bool? isDesktop;

  // State from player
  Duration Function()? getDuration;
  Duration Function()? getPosition;
  bool Function()? canSeek;
  double Function()? getMaxVolumeLevel;

  // Callbacks to interact with UI
  VoidCallback? onInteraction;
  VoidCallback? onHideControls;
  Future<void> Function(Duration)? onSeekRelative;
  Future<void> Function(Duration)? onSeekTo;
  Future<double> Function()? getVolumeLevel;
  Future<double> Function(double value)? setVolumeLevel;
  Future<double> Function(double step)? onVolumeChange;
  Future<double> Function()? toggleMuteLevel;
  void Function(bool isLeft, Offset tapPos, int seekSeconds)?
  onDoubleTapAnimationStart;

  Timer? _toastTimer;
  PlaybackChromeDeadline? _levelDeadline;
  int _deviceSession = 0;
  int _dragSerial = 0;
  // Finishing a drag invalidates its outstanding reads, but its final write
  // is still valid until another action takes over the overlay.
  int _levelOwner = 0;
  int _volumeRevision = 0;
  double? _deviceVolume;
  bool _writingLevel = false;
  (PlayerGesture, double, int)? _pendingLevel;

  bool get supportsVolumeBoost => (getMaxVolumeLevel?.call() ?? 1.0) > 1.0;

  @override
  PlayerGestureState build() {
    ref.onDispose(() {
      _deviceSession++;
      _pendingLevel = null;
      _cancelOsdTimers();
    });
    return const PlayerGestureState();
  }

  int init({
    required Future<PlayerSettings> Function() getSettings,
    required bool isTv,
    required bool isDesktop,
    required Duration Function() getDuration,
    required Duration Function() getPosition,
    required bool Function() canSeek,
    required double Function() getMaxVolumeLevel,
    required VoidCallback onInteraction,
    required VoidCallback onHideControls,
    required Future<void> Function(Duration) onSeekRelative,
    required Future<void> Function(Duration) onSeekTo,
    required Future<double> Function() getVolumeLevel,
    required Future<double> Function(double value) setVolumeLevel,
    required Future<double> Function(double step) onVolumeChange,
    required Future<double> Function() toggleMuteLevel,
    required void Function(bool isLeft, Offset tapPos, int seekSeconds)
    onDoubleTapAnimationStart,
  }) {
    _deviceSession++;
    _dragSerial++;
    _writingLevel = false;
    _pendingLevel = null;
    this.getSettings = getSettings;
    this.isTv = isTv;
    this.isDesktop = isDesktop;
    this.getDuration = getDuration;
    this.getPosition = getPosition;
    this.canSeek = canSeek;
    this.getMaxVolumeLevel = getMaxVolumeLevel;
    this.onInteraction = onInteraction;
    this.onHideControls = onHideControls;
    this.onSeekRelative = onSeekRelative;
    this.onSeekTo = onSeekTo;
    this.getVolumeLevel = getVolumeLevel;
    this.setVolumeLevel = setVolumeLevel;
    this.onVolumeChange = onVolumeChange;
    this.toggleMuteLevel = toggleMuteLevel;
    this.onDoubleTapAnimationStart = onDoubleTapAnimationStart;
    return _deviceSession;
  }

  void detachDeviceControls({int? session}) {
    if (session != null && session != _deviceSession) return;
    _deviceSession++;
    _dragSerial++;
    _writingLevel = false;
    _pendingLevel = null;
    _cancelOsdTimers();
    // This notifier outlives the player route. Do not retain closures that
    // capture the disposed controls State and its player/backend references.
    getSettings = null;
    getDuration = null;
    getPosition = null;
    canSeek = null;
    getMaxVolumeLevel = null;
    onInteraction = null;
    onHideControls = null;
    onSeekRelative = null;
    onSeekTo = null;
    getVolumeLevel = null;
    setVolumeLevel = null;
    onVolumeChange = null;
    toggleMuteLevel = null;
    onDoubleTapAnimationStart = null;
    final detachedSession = _deviceSession;
    Future.microtask(() {
      if (ref.mounted && detachedSession == _deviceSession) {
        state = const PlayerGestureState();
      }
    });
  }

  void syncDeviceVolume(double value) {
    if (!value.isFinite) return;
    _volumeRevision++;
    _deviceVolume = value.clamp(0.0, 1.0);
    if (state.activeDragMode == PlayerDragMode.vertical) return;
    _showVolumeOsd(_deviceVolume!);
  }

  void syncDeviceBrightness(double value) {
    if (!value.isFinite ||
        !state.showOSD ||
        state.osdLabel != 'Brightness' ||
        state.activeDragMode == PlayerDragMode.vertical) {
      return;
    }
    final clamped = value.clamp(0.0, 1.0);
    if (clamped == state.osdValue) return;
    state = state.copyWith(osdValue: clamped);
  }

  Future<void> _writeDeviceLevel(PlayerGesture gesture, double value) async {
    _pendingLevel = (gesture, value, _levelOwner);
    if (_writingLevel) return;
    _writingLevel = true;
    final session = _deviceSession;
    try {
      while (_pendingLevel != null && session == _deviceSession) {
        final (type, target, owner) = _pendingLevel!;
        _pendingLevel = null;
        try {
          if (type == PlayerGesture.brightness) {
            if (!PlatformCapabilities.current.supportsDeviceBrightness) continue;
            await ScreenBrightness().setSystemScreenBrightness(target);
          } else {
            // Some devices do not echo a volume write. Prefer any real
            // hardware callback that arrived while this write was in flight.
            final revision = _volumeRevision;
            final applied = await setVolumeLevel?.call(target);
            if (session != _deviceSession || owner != _levelOwner) continue;
            if (revision == _volumeRevision &&
                applied != null &&
                applied.isFinite) {
              _deviceVolume = applied.clamp(0.0, 1.0);
            }
            if (_pendingLevel == null &&
                state.activeDragMode == PlayerDragMode.none &&
                state.showOSD &&
                state.osdLabel == 'Volume' &&
                _deviceVolume != null) {
              _showVolumeOsd(_deviceVolume!);
            }
          }
        } catch (error) {
          if (session != _deviceSession || owner != _levelOwner) continue;
          _pendingLevel = null;
          state = state.copyWith(
            activeDragMode: PlayerDragMode.none,
            currentGesture: null,
          );
          var message = type == PlayerGesture.brightness
              ? playerDisplayText(
                  ref,
                  english: 'Could not change device brightness',
                  arabic: 'تعذّر تغيير سطوع الجهاز',
                )
              : playerDisplayText(
                  ref,
                  english: 'Could not change device volume',
                  arabic: 'تعذّر تغيير صوت الجهاز',
                );
          if (type == PlayerGesture.brightness &&
              PlatformCapabilities.current.supportsDeviceBrightness &&
              error is PlatformException) {
            try {
              if (!await ScreenBrightness().canChangeSystemBrightness) {
                message = playerDisplayText(
                  ref,
                  english: 'Allow changes to system settings, then swipe again to adjust brightness',
                  arabic: 'اسمح بتعديل إعدادات النظام، ثم اسحب لتغيير السطوع مجددًا',
                );
              }
            } catch (_) {
              // An unsupported platform still shows the original failure.
            }
          }
          if (session == _deviceSession && owner == _levelOwner) {
            showToast(message, Icons.error_outline);
          }
        }
      }
    } finally {
      if (session == _deviceSession) _writingLevel = false;
    }
  }

  void _hideOsd() {
    if (!state.showOSD) return;
    state = state.copyWith(showOSD: false);
  }

  void _cancelOsdTimers() {
    _toastTimer?.cancel();
    _toastTimer = null;
    _levelDeadline?.cancel();
  }

  void _triggerOSDTimer() {
    // Repeated level echoes refresh one trailing deadline. Text toasts still
    // have a separate two-second lifetime and can replace a pending deadline.
    _toastTimer?.cancel();
    _toastTimer = null;
    (_levelDeadline ??= PlaybackChromeDeadline(
      _hideOsd,
      const Duration(seconds: 1),
    )).restart();
  }

  void dismissOSD() {
    // The tap already hid the overlay; its old deadline has no work left.
    _cancelOsdTimers();
    _hideOsd();
  }

  void showToast(String message, IconData icon) {
    state = state.copyWith(
      showOSD: true,
      osdIcon: icon,
      osdLabel: message,
      osdValue: null,
      osdAlignment: Alignment.bottomCenter,
    );

    _cancelOsdTimers();
    _toastTimer = Timer(const Duration(seconds: 2), () {
      _toastTimer = null;
      _hideOsd();
    });
  }

  // Pixels from each edge that are reserved for system gestures.
  static const double _edgeExclusionHorizontal = 48.0; // left/right
  static const double _edgeExclusionTop = 48.0; // top

  Future<void> handleDragStart(
    DragStartDetails details,
    double screenWidth,
    double screenHeight,
  ) async {
    if ((isTv ?? false) || (isDesktop ?? false)) return;
    if (state.activeDragMode == PlayerDragMode.horizontal) return;

    final x = details.globalPosition.dx;
    final y = details.globalPosition.dy;

    if (x < _edgeExclusionHorizontal ||
        x > screenWidth - _edgeExclusionHorizontal ||
        y < _edgeExclusionTop) {
      return;
    }

    final isLeftHalf = x < screenWidth / 2;
    final type = isLeftHalf ? PlayerGesture.brightness : PlayerGesture.volume;
    final alignment = isLeftHalf
        ? Alignment.centerRight
        : Alignment.centerLeft; // Opposite side

    final session = _deviceSession;
    final drag = ++_dragSerial;
    _levelOwner++;
    double startVal;
    try {
      if (type == PlayerGesture.brightness) {
        if (!PlatformCapabilities.current.supportsDeviceBrightness) return;
        // Clear a reader/older-player override before following device brightness.
        await ScreenBrightness().resetApplicationScreenBrightness();
        if (session != _deviceSession || drag != _dragSerial) return;
        startVal = await ScreenBrightness().system;
      } else {
        if (!PlatformCapabilities.current.supportsDeviceVolume ||
            getVolumeLevel == null) {
          return;
        }
        startVal = await getVolumeLevel!();
      }
    } catch (_) {
      if (session == _deviceSession && drag == _dragSerial) {
        showToast(
          playerDisplayText(
            ref,
            english: 'Could not read the device level',
            arabic: 'تعذّر قراءة مستوى الجهاز',
          ),
          Icons.error_outline,
        );
      }
      return;
    }
    if (session != _deviceSession || drag != _dragSerial) return;
    if (!startVal.isFinite) return;
    startVal = startVal.clamp(0.0, 1.0);
    if (type == PlayerGesture.volume) _deviceVolume = startVal;

    state = state.copyWith(
      activeDragMode: PlayerDragMode.vertical,
      currentGesture: type,
      showOSD: true,
      osdIcon: _getIconForValue(type, startVal),
      osdValue: startVal,
      osdLabel: type == PlayerGesture.brightness ? "Brightness" : "Volume",
      osdAlignment: alignment,
      swipeSeekValue: null,
      swipeSeekStartValue: null,
      swipeSeekForward: null,
    );

    _cancelOsdTimers();
  }

  void handleDragUpdate(DragUpdateDetails details) {
    if (state.activeDragMode != PlayerDragMode.vertical) return;
    if (state.currentGesture == null ||
        state.currentGesture == PlayerGesture.none) {
      return;
    }

    final delta = -(details.primaryDelta ?? 0) / 300;
    if (delta == 0) return;

    final oldVal = state.osdValue ?? 0.0;
    final newVal = (oldVal + delta).clamp(0.0, 1.0);
    // Further overscroll at the limit changes neither the OSD nor the device.
    if (newVal == oldVal) return;
    final type = state.currentGesture!;
    state = state.copyWith(
      osdValue: newVal,
      osdIcon: _getIconForValue(type, newVal),
      osdLabel: type == PlayerGesture.brightness ? 'Brightness' : 'Volume',
    );
    unawaited(_writeDeviceLevel(type, newVal));
  }

  void handleDragEnd(DragEndDetails details) {
    _dragSerial++;
    if (state.activeDragMode != PlayerDragMode.vertical) return;
    final wasVolume = state.currentGesture == PlayerGesture.volume;
    state = state.copyWith(
      activeDragMode: PlayerDragMode.none,
      currentGesture: null,
    );
    if (wasVolume && !_writingLevel && _deviceVolume != null) {
      _showVolumeOsd(_deviceVolume!);
    }
    _triggerOSDTimer();
  }

  Future<void> handleHorizontalDragStart(
    DragStartDetails details,
    bool isControlsVisible,
    double screenWidth,
    double screenHeight,
    double bottomPadding,
  ) async {
    if (state.activeDragMode == PlayerDragMode.vertical) return;
    final duration = _seekableDuration();
    if (duration == null || canSeek == null) return;

    if ((isTv ?? false) || (isDesktop ?? false)) return;

    final x = details.globalPosition.dx;
    if (x < _edgeExclusionHorizontal ||
        x > screenWidth - _edgeExclusionHorizontal) {
      return;
    }

    if (isControlsVisible) {
      if (details.globalPosition.dy > (screenHeight - 56 - bottomPadding)) {
        return;
      }
    }

    _dragSerial++;
    _levelOwner++;
    final position = getPosition?.call() ?? Duration.zero;
    final startPosition = _clampPosition(position, duration);
    state = state.copyWith(
      activeDragMode: PlayerDragMode.horizontal,
      currentGesture: null,
      showOSD: false,
      osdValue: null,
      swipeSeekValue: startPosition,
      swipeSeekStartValue: startPosition,
      swipeSeekForward: null,
    );
  }

  void handleHorizontalDragUpdate(DragUpdateDetails details) {
    if (state.activeDragMode != PlayerDragMode.horizontal) return;
    final duration = _seekableDuration();
    if (duration == null) {
      cancelHorizontalDrag();
      return;
    }
    final previous = state.swipeSeekValue;
    if (previous == null) return;

    final delta = details.primaryDelta ?? 0;
    final newMs = (previous.inMilliseconds + (delta * 200)).toInt();
    final clamped = newMs.clamp(0, duration.inMilliseconds);
    final oldDirection = state.swipeSeekForward;
    final direction = delta == 0 ? oldDirection : delta > 0;
    // The target stays clamped while the finger keeps moving past the end.
    if (previous.inMicroseconds == clamped * 1000 &&
        oldDirection == direction) {
      return;
    }

    state = state.copyWith(
      swipeSeekValue: Duration(milliseconds: clamped),
      swipeSeekForward: direction,
    );
  }

  void handleHorizontalDragEnd(DragEndDetails details) {
    if (state.activeDragMode != PlayerDragMode.horizontal) return;
    final target = state.swipeSeekValue;
    final start = state.swipeSeekStartValue;
    final duration = _seekableDuration();
    cancelHorizontalDrag();
    if (target == null || duration == null || target == start) return;
    final clamped = _clampPosition(target, duration);
    if (clamped != start) unawaited(onSeekTo?.call(clamped));
  }

  Duration? _seekableDuration() {
    final duration = getDuration?.call();
    if (duration == null ||
        duration <= Duration.zero ||
        canSeek?.call() == false) {
      return null;
    }
    return duration;
  }

  Duration _clampPosition(Duration position, Duration duration) {
    if (position < Duration.zero) return Duration.zero;
    return position > duration ? duration : position;
  }

  void cancelHorizontalDrag() {
    if (state.activeDragMode != PlayerDragMode.horizontal) return;
    state = state.copyWith(
      activeDragMode: PlayerDragMode.none,
      swipeSeekValue: null,
      swipeSeekStartValue: null,
      swipeSeekForward: null,
    );
  }

  /// The picture no longer owns input (the OS cancelled the pointer, a
  /// dialog opened, or the backing episode changed). Do not commit the seek.
  void cancelPictureGestures() {
    _dragSerial++;
    _levelOwner++;
    if (state.activeDragMode == PlayerDragMode.horizontal) {
      cancelHorizontalDrag();
    } else if (state.activeDragMode == PlayerDragMode.vertical) {
      _cancelOsdTimers();
      state = state.copyWith(
        activeDragMode: PlayerDragMode.none,
        currentGesture: null,
        showOSD: false,
        osdValue: null,
      );
    }
  }

  Future<void> handleDoubleTap(Offset tapPosition, double screenWidth) async {
    final readSettings = getSettings;
    if (readSettings == null || _seekableDuration() == null) return;

    final session = _deviceSession;
    final input = _dragSerial;
    final PlayerSettings settings;
    try {
      settings = await readSettings();
    } catch (_) {
      if (session == _deviceSession && input == _dragSerial) {
        showToast(
          playerDisplayText(
            ref,
            english: 'Could not read the seek settings',
            arabic: 'تعذّرت قراءة إعدادات التخطّي',
          ),
          Icons.error_outline,
        );
      }
      return;
    }
    if (session != _deviceSession ||
        input != _dragSerial ||
        _seekableDuration() == null)
      return;
    final isLeft = tapPosition.dx < screenWidth / 2;
    final seconds = settings.seekDuration;

    onDoubleTapAnimationStart?.call(isLeft, tapPosition, seconds);

    if (isLeft) {
      unawaited(
        onSeekRelative?.call(Duration(seconds: -seconds)) ?? Future.value(),
      );
    } else {
      unawaited(
        onSeekRelative?.call(Duration(seconds: seconds)) ?? Future.value(),
      );
    }
  }

  Future<void> toggleMute() async {
    final session = _deviceSession;
    try {
      final value = await toggleMuteLevel?.call();
      if (value == null || session != _deviceSession) return;
      _showVolumeOsd(value);
    } catch (_) {
      if (session == _deviceSession) {
        showToast(
          playerDisplayText(
            ref,
            english: 'Could not change device volume',
            arabic: 'تعذّر تغيير صوت الجهاز',
          ),
          Icons.error_outline,
        );
      }
    }
  }

  Future<void> changeVolume(double step) async {
    final session = _deviceSession;
    try {
      final value = await onVolumeChange?.call(step);
      if (value == null || session != _deviceSession) return;
      _showVolumeOsd(value);
    } catch (_) {
      if (session == _deviceSession) {
        showToast(
          playerDisplayText(
            ref,
            english: 'Could not change device volume',
            arabic: 'تعذّر تغيير صوت الجهاز',
          ),
          Icons.error_outline,
        );
      }
    }
  }

  void _showVolumeOsd(double value) {
    final String label = "Volume ${(value * 100).toInt()}%";

    final icon = _getIconForValue(PlayerGesture.volume, value);
    final current = state;
    if (!current.showOSD ||
        current.osdValue != value ||
        current.osdIcon != icon ||
        current.osdLabel != label) {
      state = current.copyWith(
        showOSD: true,
        osdIcon: icon,
        osdValue: value,
        osdLabel: label,
      );
    }
    // A repeated hardware event refreshes the deadline even if it did not
    // change anything visible.
    _triggerOSDTimer();
  }

  IconData _getIconForValue(PlayerGesture type, double value) {
    if (type == PlayerGesture.brightness) {
      if (value <= 0.0) return Icons.brightness_low;
      if (value < 0.3) return Icons.brightness_low;
      if (value < 0.7) return Icons.brightness_medium;
      return Icons.brightness_high;
    } else if (type == PlayerGesture.volume) {
      if (value <= 0.0) return Icons.volume_off;
      if (value < 0.3) return Icons.volume_mute;
      if (value < 0.7) return Icons.volume_down;
      if (value <= 1.0 || !supportsVolumeBoost) return Icons.volume_up;
      return Icons.campaign;
    }
    return Icons.settings;
  }
}
