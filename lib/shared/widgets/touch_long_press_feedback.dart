import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/platform/platform_capabilities.dart';
import '../../core/providers/device_info_provider.dart';
import '../../core/utils/responsive_breakpoints.dart';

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
    final platform = defaultTargetPlatform;
    final capabilities = PlatformCapabilities.current;
    if (capabilities.isWeb ||
        capabilities.isTv ||
        capabilities.isTizen ||
        (platform != TargetPlatform.iOS && platform != TargetPlatform.android) ||
        MediaQuery.maybeNavigationModeOf(context) == NavigationMode.directional) {
      return;
    }

    if (platform == TargetPlatform.android) {
      // The app already detects Android TV using the device's Leanback
      // feature. Prefer that result over the layout heuristic, which can
      // mistake a rotated phone with hidden status bar for a television.
      bool? isTv;
      try {
        final container = ProviderScope.containerOf(context, listen: false);
        isTv = container.read(deviceProfileProvider).asData?.value?.isTv;
      } catch (_) {
        // Standalone widgets may lack the app's provider scope.
      }
      if (isTv ?? context.isTv) return;
    }
    unawaited(HapticFeedback.mediumImpact());
  }

  @override
  State<TouchLongPressFeedback> createState() => _TouchLongPressFeedbackState();
}

class _TouchLongPressFeedbackState extends State<TouchLongPressFeedback> {
  int? _pointer;
  PointerDeviceKind? _kind;

  void _down(PointerDownEvent event) {
    if (_pointer != null || event.buttons != kPrimaryButton) return;
    _pointer = event.pointer;
    _kind = event.kind;
  }

  void _clear(PointerEvent event) {
    if (_pointer != event.pointer) return;
    _pointer = null;
    _kind = null;
  }

  void _perform() {
    final action = widget.onLongPress;
    if (action == null) return;
    final touch = _kind == PointerDeviceKind.touch;
    _kind = null;
    if (action() && touch && mounted) {
      TouchLongPressFeedback.confirm(context);
    }
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: widget.onLongPress == null ? null : _down,
    onPointerUp: _clear,
    onPointerCancel: _clear,
    child: widget.builder(widget.onLongPress == null ? null : _perform),
  );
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
