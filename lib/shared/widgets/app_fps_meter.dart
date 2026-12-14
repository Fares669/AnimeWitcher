import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/display_fps_provider.dart';
import '../../core/utils/layout_constants.dart';
import '../../core/utils/localized_text.dart';
import '../../core/utils/window_controls_inset.dart';

/// A single app-level layer, above the Navigator even during fullscreen.
class AppFpsLayer extends StatelessWidget {
  const AppFpsLayer({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.passthrough,
    children: [child, const _OptionalFpsBadge()],
  );
}

class _OptionalFpsBadge extends ConsumerWidget {
  const _OptionalFpsBadge();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(displayFpsProvider)) return const SizedBox.shrink();
    final safe = MediaQuery.viewPaddingOf(context);
    // Keep the meter in the physical top-right in either language, away
    // from Back and the Windows caption buttons. Do not follow player chrome.
    final captionHeight = windowControlsTrailingInset > 0
        ? LayoutConstants.dashboardHeaderHeight
        : 0.0;
    return Positioned(
      top: math.max(safe.top, captionHeight) + 6,
      right: safe.right + 8,
      child: const IgnorePointer(child: RepaintBoundary(child: _FpsBadge())),
    );
  }
}

class _FpsBadge extends StatefulWidget {
  const _FpsBadge();

  @override
  State<_FpsBadge> createState() => _FpsBadgeState();
}

class _FpsBadgeState extends State<_FpsBadge> with WidgetsBindingObserver {
  static const _idleAfter = Duration(milliseconds: 350);

  final _binding = WidgetsBinding.instance;
  final _window = _FrameWindow();
  late final FrameCallback _sampleFrame = _onFrame;
  int? _callbackId;
  int? _reading;
  int _activity = 0;
  bool _expiryFrame = false;
  Timer? _idleTimer;

  @override
  void initState() {
    super.initState();
    _binding.addObserver(this);
    final lifecycle = _binding.lifecycleState;
    if (lifecycle == null || lifecycle == AppLifecycleState.resumed) {
      _listen();
    }
  }

  void _listen({bool rescheduling = false}) {
    // Listen before the build of an already-requested frame. Unlike a ticker
    // this does not ask the engine for another frame.
    _callbackId ??= _binding.scheduleFrameCallback(
      _sampleFrame,
      rescheduling: rescheduling,
      scheduleNewFrame: false,
    );
  }

  void _stop() {
    final id = _callbackId;
    if (id != null) {
      _binding.cancelFrameCallbackWithId(id);
      _callbackId = null;
    }
    _expiryFrame = false;
    _idleTimer?.cancel();
    _idleTimer = null;
    _window.clear();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _listen();
    } else {
      _stop();
      _show(null);
    }
  }

  @override
  void dispose() {
    _stop();
    _binding.removeObserver(this);
    super.dispose();
  }

  void _onFrame(Duration _) {
    _callbackId = null;
    _listen(rescheduling: true);
    if (_expiryFrame) {
      _expiryFrame = false;
      return;
    }
    if (!_binding.sendFramesToEngine ||
        !_window.add(_binding.currentSystemFrameTimeStamp.inMicroseconds)) {
      return;
    }
    final rate = _window.framesPerSecond;
    if (rate == null) {
      _idleTimer?.cancel();
      _idleTimer = null;
    } else {
      ++_activity;
      _idleTimer ??= _armIdleCheck();
    }
    // A transient callback runs before build. Flutter can paint the new value
    // in the frame it was already going to draw, without requesting a frame.
    _show(rate);
  }

  Timer _armIdleCheck() {
    final activity = _activity;
    return Timer(_idleAfter, () {
      if (_activity != activity) {
        _idleTimer = _armIdleCheck();
        return;
      }
      _idleTimer = null;
      _window.clear();
      // This is the only change allowed to request a frame itself. Display a
      // dash once at idle and exclude that redraw from the next measurement.
      _expiryFrame = !_binding.hasScheduledFrame;
      _show(null);
    });
  }

  void _show(int? rate) {
    if (rate != _reading) setState(() => _reading = rate);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final rate = _reading;
    return Semantics(
      container: true,
      label: appText(
        context,
        english: 'Flutter UI frame rate',
        arabic: 'معدل إطارات واجهة التطبيق',
      ),
      value: rate == null
          ? appText(
              context,
              english: 'No current sample',
              arabic: 'لا توجد قراءة حاليًا',
            )
          : '$rate FPS',
      excludeSemantics: true,
      child: DecoratedBox(
        key: const ValueKey('app-fps-badge'),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(LayoutConstants.radiusSm),
          border: Border.all(color: colors.outlineVariant),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 54),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            child: Text(
              '${rate ?? '–'} FPS',
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.center,
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.onSurface,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Cadence of Flutter UI frame starts, not display refresh, video FPS, or
/// finished GPU renders. A small sample follows motion without holding a
/// reading for a second or conflating one old frame with a new animation.
class _FrameWindow {
  static const _second = Duration.microsecondsPerSecond;
  static const _maxSamples = 7; // Six frame intervals.
  static const _maxGap = 250000; // Microseconds.

  final _starts = Queue<int>();

  void clear() => _starts.clear();

  bool add(int start) {
    if (_starts.isNotEmpty) {
      final gap = start - _starts.last;
      if (gap <= 0) return false;
      if (gap > _maxGap) clear();
    }
    _starts.addLast(start);
    if (_starts.length > _maxSamples) _starts.removeFirst();
    return true;
  }

  int? get framesPerSecond {
    if (_starts.length < 3) return null;
    return ((_starts.length - 1) * _second / (_starts.last - _starts.first))
        .round();
  }
}
