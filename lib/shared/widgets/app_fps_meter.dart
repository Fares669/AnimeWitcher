import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' show FontFeature, FramePhase, FrameTiming;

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
  static const _updateInterval = Duration(seconds: 1);
  // Release-mode engine timing reports can be batched a second at a time.
  static const _idleAfter = Duration(seconds: 2);

  final _binding = WidgetsBinding.instance;
  final _window = _FrameWindow();
  final _meterFrames = <int>{};
  bool _listening = false;
  int _lastFrameNumber = -1;
  int? _reading;
  bool _excludeNextBuild = false;
  Timer? _updateGate;
  Timer? _idleTimer;

  @override
  void initState() {
    super.initState();
    _binding.addObserver(this);
    final lifecycle = _binding.lifecycleState;
    if (lifecycle == null || lifecycle == AppLifecycleState.resumed) {
      _start();
    }
  }

  void _start() {
    if (_listening) return;
    // The engine may still have pre-enable/background frames in its buffer.
    _lastFrameNumber = _binding.platformDispatcher.frameData.frameNumber;
    _listening = true;
    _binding.addTimingsCallback(_onTimings);
  }

  void _stop() {
    if (_listening) {
      _listening = false;
      _binding.removeTimingsCallback(_onTimings);
    }
    _excludeNextBuild = false;
    _updateGate?.cancel();
    _updateGate = null;
    _idleTimer?.cancel();
    _idleTimer = null;
    _window.clear();
    _meterFrames.clear();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _start();
    } else {
      _stop();
      if (_reading != null) setState(() => _reading = null);
    }
  }

  @override
  void dispose() {
    _stop();
    _binding.removeObserver(this);
    super.dispose();
  }

  void _onTimings(List<FrameTiming> timings) {
    if (!_listening || timings.isEmpty) return;
    var accepted = false;
    for (final timing in timings) {
      final number = timing.frameNumber;
      if (number <= _lastFrameNumber) continue;
      _lastFrameNumber = number;
      // The engine gives reused layer trees (e.g. texture-only updates) no
      // build duration. This meter measures only new Flutter UI renders.
      if (_meterFrames.remove(number) ||
          timing.buildDuration == Duration.zero) {
        continue;
      }
      if (_window.add(
        timing.timestampInMicroseconds(FramePhase.rasterFinish),
      )) {
        accepted = true;
      }
    }
    _meterFrames.removeWhere((number) => number <= _lastFrameNumber);
    if (!accepted) return;
    final rate = _window.framesPerSecond;
    if (rate == null) return;
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleAfter, _expireReading);
    if (_updateGate != null || _reading == rate) return;
    _updateGate = Timer(_updateInterval, () => _updateGate = null);
    _show(rate);
  }

  void _expireReading() {
    _idleTimer = null;
    _lastFrameNumber = math.max(
      _binding.platformDispatcher.frameData.frameNumber,
      _lastFrameNumber,
    );
    _window.clear();
    _show(null);
  }

  void _show(int? rate) {
    if (rate == _reading) return;
    // Reuse a scheduled application frame if present. If this badge asks
    // for a frame, its own build will mark the ID without a frame callback.
    final phase = _binding.schedulerPhase;
    _excludeNextBuild |=
        !_binding.hasScheduledFrame &&
        (phase == SchedulerPhase.idle ||
            phase == SchedulerPhase.postFrameCallbacks);
    setState(() => _reading = rate);
  }

  @override
  Widget build(BuildContext context) {
    if (_excludeNextBuild) {
      _excludeNextBuild = false;
      // During build the engine has published this frame's identity. The
      // raw begin-frame timestamp is a target, not a FrameTiming buildStart.
      _meterFrames.add(_binding.platformDispatcher.frameData.frameNumber);
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final rate = _reading;
    return Semantics(
      container: true,
      label: appText(
        context,
        english: 'App rendering rate',
        arabic: 'معدل رسم واجهة التطبيق',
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

/// The latest second of acknowledged Flutter frames. Count actual arrivals,
/// not the gaps in frame numbers, the vsync signal, or a render's duration.
class _FrameWindow {
  static const _second = Duration.microsecondsPerSecond;
  final _completions = Queue<int>();

  void clear() => _completions.clear();

  bool add(int end) {
    if (_completions.isNotEmpty) {
      final gap = end - _completions.last;
      if (gap <= 0) return false;
      if (gap > _second ~/ 2) clear();
    }
    _completions.addLast(end);
    final cutoff = end - _second;
    while (_completions.first < cutoff) {
      _completions.removeFirst();
    }
    return true;
  }

  int? get framesPerSecond {
    if (_completions.length < 3) return null;
    final elapsed = _completions.last - _completions.first;
    // Don't extrapolate a single tap or a pair of very close frames.
    if (elapsed < 50000) return null;
    return ((_completions.length - 1) * _second / elapsed).round();
  }
}
