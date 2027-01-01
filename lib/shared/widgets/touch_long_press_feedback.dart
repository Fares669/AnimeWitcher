import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/platform/platform_capabilities.dart';
import '../../core/providers/device_info_provider.dart';

const _hapticsChannel = MethodChannel('com.animewitcher.app/long_press_haptics');

/// Confirms a recognized physical hold, never the initial pointer down.
/// Keep the existing gesture recognizer/semantics and only add one mobile
/// impact when the long-press action confirms that it changed selection.
class TouchLongPressFeedback extends StatefulWidget {
  const TouchLongPressFeedback({
    super.key,
    required this.onLongPress,
    required this.builder,
  });

  final bool Function()? onLongPress;
  final Widget Function(VoidCallback? onLongPress) builder;

  /// Call only from an accepted touch gesture. Preview routes confirm after
  /// successfully opening, so an ignored duplicate route doesn't vibrate.
  static void confirm(BuildContext context) {
    if (_isSupported(context)) {
      unawaited(_request('confirmLongPress'));
    }
  }

  static bool _isSupported(BuildContext context) {
    final platform = defaultTargetPlatform;
    final capabilities = PlatformCapabilities.current;
    if (capabilities.isWeb ||
        capabilities.isTv ||
        capabilities.isTizen ||
        (platform != TargetPlatform.iOS && platform != TargetPlatform.android) ||
        MediaQuery.maybeNavigationModeOf(context) == NavigationMode.directional) {
      return false;
    }

    if (platform == TargetPlatform.android) {
      // The native handler also checks the hardware's TV mode. In particular,
      // don't drop a real handset touch just because a profile is still loading
      // or the handset is in a fullscreen landscape layout.
      try {
        final container = ProviderScope.containerOf(context, listen: false);
        if (container.read(deviceProfileProvider).asData?.value?.isTv == true) {
          return false;
        }
      } on StateError {
        // Standalone widgets may lack the app's provider scope.
      }
    }
    return true;
  }

  static Future<void> _request(String method) async {
    try {
      await _hapticsChannel.invokeMethod<void>(method);
    } on MissingPluginException {
      // A host without the native channel cannot pre-warm. A confirmed hold on
      // an older iOS host can still request Flutter's UIKit impact. Never retry
      // if the native OS accepted but suppressed a pulse.
      if (method == 'confirmLongPress' &&
          defaultTargetPlatform == TargetPlatform.iOS) {
        try {
          await HapticFeedback.heavyImpact();
        } on MissingPluginException {
          // A headless host may not implement platform feedback at all.
        } on PlatformException {
          // Gesture actions must never fail because of incidental feedback.
        }
      }
    } on PlatformException catch (error) {
      if (kDebugMode) debugPrint('Long press haptics: ${error.code}');
    }
  }

  @override
  State<TouchLongPressFeedback> createState() => _TouchLongPressFeedbackState();
}

class _TouchLongPressFeedbackState extends State<TouchLongPressFeedback> {
  final _contact = TouchLongPressContact();

  void _perform() {
    final action = widget.onLongPress;
    if (action == null) return;
    final touch = _contact.consumeTouch();
    if (action() && touch && mounted) {
      TouchLongPressFeedback.confirm(context);
    }
  }

  @override
  void didUpdateWidget(covariant TouchLongPressFeedback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onLongPress == null) _contact.reset();
  }

  @override
  void dispose() {
    _contact.reset();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: widget.onLongPress == null
        ? null
        : (event) => _contact.down(context, event),
    onPointerMove: _contact.move,
    onPointerUp: _contact.end,
    onPointerCancel: _contact.end,
    child: widget.builder(widget.onLongPress == null ? null : _perform),
  );
}

/// Tracks which contact can earn tactile feedback, independently of the
/// long-press action. Preparing the iOS generator is silent and happens while
/// a stationary finger is still down, not at the moment we request the impact.
class TouchLongPressContact {
  int? _pointer;
  Offset? _origin;
  bool _isTouch = false;
  Timer? _preparation;

  void down(BuildContext context, PointerDownEvent event) {
    if (_pointer != null || event.buttons != kPrimaryButton) return;
    _pointer = event.pointer;
    _isTouch = event.kind == PointerDeviceKind.touch && !event.synthesized;
    if (!_isTouch ||
        defaultTargetPlatform != TargetPlatform.iOS ||
        !TouchLongPressFeedback._isSupported(context)) {
      return;
    }
    _origin = event.position;
    _preparation = Timer(kLongPressTimeout ~/ 2, () {
      _preparation = null;
      if (context.mounted && TouchLongPressFeedback._isSupported(context)) {
        unawaited(TouchLongPressFeedback._request('prepareLongPress'));
      }
    });
  }

  void move(PointerMoveEvent event) {
    final origin = _origin;
    if (_pointer == event.pointer &&
        origin != null &&
        (event.position - origin).distance > kTouchSlop) {
      _cancelPreparation();
    }
  }

  void end(PointerEvent event) {
    if (_pointer == event.pointer) reset();
  }

  bool consumeTouch() {
    _cancelPreparation();
    final touch = _isTouch;
    _isTouch = false;
    return touch;
  }

  void reset() {
    _cancelPreparation();
    _pointer = null;
    _isTouch = false;
  }

  void _cancelPreparation() {
    _preparation?.cancel();
    _preparation = null;
    _origin = null;
  }
}

/// Material selection surface. Replace the platform's implicit long-press
/// feedback, which on Android would otherwise queue a second vibration.
/// Preserve the normal Material tap sound, splash, focus, and semantics.
class TouchLongPressInkWell extends StatelessWidget {
  const TouchLongPressInkWell({
    super.key,
    required this.onLongPress,
    required this.child,
    this.onTap,
    this.focusNode,
    this.borderRadius,
  });

  final bool Function()? onLongPress;
  final VoidCallback? onTap;
  final FocusNode? focusNode;
  final BorderRadius? borderRadius;
  final Widget child;

  @override
  Widget build(BuildContext context) => TouchLongPressFeedback(
    onLongPress: onLongPress,
    builder: (hold) {
      final tap = onTap;
      return InkWell(
        onTap: hold != null && tap != null
            ? () {
                unawaited(Feedback.forTap(context));
                tap();
              }
            : tap,
        onLongPress: hold,
        enableFeedback: hold == null,
        focusNode: focusNode,
        borderRadius: borderRadius,
        child: child,
      );
    },
  );
}

/// Non-Material selection gesture used for archive group and row surfaces.
class TouchLongPressDetector extends StatelessWidget {
  const TouchLongPressDetector({
    super.key,
    required this.onLongPress,
    required this.child,
    this.behavior,
  });

  final bool Function() onLongPress;
  final Widget child;
  final HitTestBehavior? behavior;

  @override
  Widget build(BuildContext context) => TouchLongPressFeedback(
    onLongPress: onLongPress,
    builder: (hold) => GestureDetector(
      behavior: behavior,
      onLongPress: hold,
      child: child,
    ),
  );
}
