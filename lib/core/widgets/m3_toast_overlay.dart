import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderBox;
import 'package:flutter/scheduler.dart' show TickerCanceled;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/notification_service.dart';

import 'm3_feedback_pill.dart';

/// Exact Material 3 Expressive animation curves & timings.
class ToastCurves {
  /// Main entrance pop-in curve: cubic-bezier(0.38, 1.21, 0.22, 1.00)
  static const Curve expressiveDefaultSpatial = Cubic(0.38, 1.21, 0.22, 1.00);

  /// Fast snappy bounce for small icons/badges: cubic-bezier(0.42, 1.67, 0.21, 0.90)
  static const Curve expressiveFastSpatial = Cubic(0.42, 1.67, 0.21, 0.90);

  /// Exit / Dismiss curve: cubic-bezier(0.05, 0.70, 0.10, 1.00)
  static const Curve emphasizedDecel = Cubic(0.05, 0.70, 0.10, 1.00);
}

/// Global floating pill toasts, using the same surface as Title copied.
class M3ToastOverlay extends ConsumerStatefulWidget {
  final Widget child;

  const M3ToastOverlay({super.key, required this.child});

  @override
  ConsumerState<M3ToastOverlay> createState() => _M3ToastOverlayState();
}

class _M3ToastOverlayState extends ConsumerState<M3ToastOverlay> {
  final _bottomSpace = _ToastBottomSpace();

  @override
  void dispose() {
    _bottomSpace.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final notificationService = ref.watch(notificationServiceProvider);
    final profile = ref.watch(deviceProfileProvider).asData?.value;
    final isDesktopOrTv =
        (profile?.isDesktopOS ?? false) ||
        (profile?.isTv ?? false) ||
        MediaQuery.sizeOf(context).width >= 720;

    final media = MediaQuery.of(context);
    final gap = isDesktopOrTv ? 24.0 : 16.0;
    final safeLeft = media.padding.left + gap;
    final safeRight = media.size.width - media.padding.right - gap;
    final laneWidth = math.min(
      M3FeedbackPill.maxWidth,
      math.max(0.0, safeRight - safeLeft),
    );
    final laneLeft = isDesktopOrTv
        ? safeRight - laneWidth
        : (safeLeft + safeRight - laneWidth) / 2;
    return Stack(
      fit: StackFit.expand,
      children: [
        _ToastBottomScope(
          space: _bottomSpace,
          windowHeight: media.size.height,
          keyboardBottom: media.viewInsets.bottom,
          laneLeft: laneLeft,
          laneRight: laneLeft + laneWidth,
          child: widget.child,
        ),
        Positioned.fill(
          child: ListenableBuilder(
            listenable: notificationService,
            builder: (context, _) {
              final toasts = notificationService.toasts;
              if (toasts.isEmpty) {
                return const SizedBox.shrink();
              }

              // The clearance owners keep measuring even when there is
              // no toast. Subscribe to their position changes only while a
              // stack is visible: its first frame can read the latest value,
              // and inactive route/keyboard motion cannot rebuild an empty
              // overlay or copy another empty toast list.
              return ListenableBuilder(
                listenable: _bottomSpace,
                builder: (context, _) {
                  // One layer for the visible stack only. Keep the screen-space
                  // origin so the slide, glow and backdrop use the same subpixels
                  // without walking the Navigator on every animation tick.
                  return RepaintBoundary(
                    child: SafeArea(
                      bottom: false,
                      child: Align(
                        alignment: isDesktopOrTv
                            ? Alignment.bottomRight
                            : Alignment.bottomCenter,
                        child: Padding(
                          padding: EdgeInsets.only(
                            left: isDesktopOrTv ? 24 : 16,
                            right: isDesktopOrTv ? 24 : 16,
                            // Pinned controls and the keyboard are already
                            // measured from the window bottom; never add them.
                            bottom:
                                math.max(
                                  math.max(
                                    media.padding.bottom,
                                    media.viewInsets.bottom,
                                  ),
                                  _bottomSpace.value,
                                ) +
                                gap,
                          ),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              maxWidth: M3FeedbackPill.maxWidth,
                              minWidth: 160,
                            ),
                            // Keep the most recent card within reach if large
                            // text or a short viewport cannot fit all the cards.
                            child: ScrollConfiguration(
                              behavior: ScrollConfiguration.of(context)
                                  .copyWith(scrollbars: false, overscroll: false),
                              child: SingleChildScrollView(
                                primary: false,
                                reverse: true,
                                hitTestBehavior: HitTestBehavior.deferToChild,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: isDesktopOrTv
                                      ? CrossAxisAlignment.end
                                      : CrossAxisAlignment.center,
                                  children: [
                                    for (int i = 0; i < toasts.length; i++) ...[
                                      if (i > 0) const SizedBox(height: 10),
                                      _M3ToastCard(
                                        key: ValueKey(toasts[i].id),
                                        item: toasts[i],
                                        onDismiss: () => notificationService
                                            .dismissToast(toasts[i].id),
                                        onPauseTimer: () => notificationService
                                            .pauseTimer(toasts[i].id),
                                        onResumeTimer: () => notificationService
                                            .resumeTimer(toasts[i].id),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Keep the root toast above a visible control pinned to the bottom of a route.
/// Measures the control's laid-out position, including keyboard/safe area.
class M3ToastBottomClearance extends StatefulWidget {
  const M3ToastBottomClearance({
    super.key,
    required this.child,
    this.positionChanges,
  });

  final Widget child;

  /// Optional signal for translated controls, whose size does not change while
  /// they move (for example during a bottom sheet's route transition).
  final Listenable? positionChanges;

  @override
  State<M3ToastBottomClearance> createState() => _M3ToastBottomClearanceState();
}

class _M3ToastBottomClearanceState extends State<M3ToastBottomClearance> {
  _ToastBottomScope? _scope;
  bool _isCurrent = false;
  bool _scheduled = false;

  @override
  void initState() {
    super.initState();
    widget.positionChanges?.addListener(_publishAfterLayout);
  }

  @override
  void didUpdateWidget(M3ToastBottomClearance oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.positionChanges, widget.positionChanges)) return;
    oldWidget.positionChanges?.removeListener(_publishAfterLayout);
    widget.positionChanges?.addListener(_publishAfterLayout);
    _publishAfterLayout();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = context
        .dependOnInheritedWidgetOfExactType<_ToastBottomScope>();
    if (_scope?.space != next?.space) _forget(_scope?.space);
    _scope = next;
    _isCurrent = ModalRoute.isCurrentOf(context) ?? true;
    _publishAfterLayout();
  }

  void _publishAfterLayout() {
    if (_scheduled || _scope == null) return;
    _scheduled = true;
    // A descendant must not notify the root overlay during build or layout.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      final scope = _scope;
      if (!mounted || scope == null) return;
      final box = context.findRenderObject();
      double bottom = 0;
      if (_isCurrent && box is RenderBox && box.hasSize) {
        final topLeft = box.localToGlobal(Offset.zero);
        final bottomRight = box.localToGlobal(
          box.size.bottomRight(Offset.zero),
        );
        // A wide window's centered dock need not move a right-aligned toast.
        if (topLeft.isFinite &&
            bottomRight.isFinite &&
            topLeft.dx < scope.laneRight &&
            bottomRight.dx > scope.laneLeft) {
          bottom = (scope.windowHeight - topLeft.dy)
              .clamp(0.0, scope.windowHeight)
              .toDouble();
        }
      }
      scope.space.put(this, bottom);
    });
  }

  void _forget(_ToastBottomSpace? space) {
    if (space != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => space.put(this, 0));
    }
  }

  @override
  void dispose() {
    widget.positionChanges?.removeListener(_publishAfterLayout);
    _forget(_scope?.space);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<SizeChangedLayoutNotification>(
        onNotification: (_) {
          _publishAfterLayout();
          return false;
        },
        child: SizeChangedLayoutNotifier(child: widget.child),
      );
}

class _ToastBottomSpace extends ValueNotifier<double> {
  _ToastBottomSpace() : super(0);

  final _owners = <Object, double>{};
  bool _disposed = false;

  void put(Object owner, double bottom) {
    if (_disposed) return;
    if (bottom == 0) {
      if (_owners.remove(owner) == null) return;
    } else {
      if (_owners[owner] == bottom) return;
      _owners[owner] = bottom;
    }
    value = _owners.values.fold(0.0, math.max);
  }

  @override
  void dispose() {
    _disposed = true;
    _owners.clear();
    super.dispose();
  }
}

class _ToastBottomScope extends InheritedWidget {
  const _ToastBottomScope({
    required this.space,
    required this.windowHeight,
    required this.keyboardBottom,
    required this.laneLeft,
    required this.laneRight,
    required super.child,
  });

  final _ToastBottomSpace space;
  final double windowHeight;
  final double keyboardBottom;
  final double laneLeft;
  final double laneRight;

  @override
  bool updateShouldNotify(_ToastBottomScope oldWidget) =>
      !identical(space, oldWidget.space) ||
      windowHeight != oldWidget.windowHeight ||
      // Scaffold removes this metric from its body; forward the root value
      // so position-only keyboard movement still refreshes the reservation.
      keyboardBottom != oldWidget.keyboardBottom ||
      laneLeft != oldWidget.laneLeft ||
      laneRight != oldWidget.laneRight;
}

class _M3ToastCard extends StatefulWidget {
  final ToastItem item;
  final VoidCallback onDismiss;
  final VoidCallback onPauseTimer;
  final VoidCallback onResumeTimer;

  const _M3ToastCard({
    super.key,
    required this.item,
    required this.onDismiss,
    required this.onPauseTimer,
    required this.onResumeTimer,
  });

  @override
  State<_M3ToastCard> createState() => _M3ToastCardState();
}

class _M3ToastCardState extends State<_M3ToastCard>
    with TickerProviderStateMixin {
  late final AnimationController _entranceController;
  late final AnimationController _iconBounceController;
  late final Animation<double> _scaleAnimation;
  late final Animation<double> _opacityAnimation;
  late final Animation<Offset> _slideAnimation;
  late final Animation<double> _iconScaleAnimation;

  bool _isExiting = false;

  bool _pointerInside = false;
  bool _hasFocus = false;
  bool _accessibleNavigation = false;
  bool _timerPaused = false;

  bool get _isProgress => widget.item.type == ToastType.progress;

  @override
  void initState() {
    super.initState();

    _entranceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    );

    _iconBounceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );

    _scaleAnimation = Tween<double>(begin: 0.8, end: 1.0).animate(
      CurvedAnimation(
        parent: _entranceController,
        curve: ToastCurves.expressiveDefaultSpatial,
      ),
    );

    _opacityAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _entranceController,
        curve: const Interval(0.0, 0.7, curve: Curves.easeOut),
      ),
    );

    _slideAnimation =
        Tween<Offset>(begin: const Offset(0, 0.25), end: Offset.zero).animate(
          CurvedAnimation(
            parent: _entranceController,
            curve: ToastCurves.expressiveDefaultSpatial,
          ),
        );

    _iconScaleAnimation = Tween<double>(begin: 0.4, end: 1.0).animate(
      CurvedAnimation(
        parent: _iconBounceController,
        curve: ToastCurves.expressiveFastSpatial,
      ),
    );

    _entranceController.forward();
    _iconBounceController.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _accessibleNavigation = MediaQuery.accessibleNavigationOf(context);
    _applyTimerPolicy();
  }

  void _applyTimerPolicy() {
    if (_isProgress) return;
    final pause = _pointerInside || _hasFocus || _accessibleNavigation;
    if (pause == _timerPaused) return;
    _timerPaused = pause;
    if (pause) {
      widget.onPauseTimer();
    } else {
      widget.onResumeTimer();
    }
  }

  Future<void> _handleDismiss() async {
    if (_isExiting) return;
    _isExiting = true;

    _entranceController.duration = const Duration(milliseconds: 220);
    try {
      await _entranceController.reverse().orCancel;
    } on TickerCanceled {
      return;
    }
    if (mounted) widget.onDismiss();
  }

  void _runAction() {
    if (_isExiting) return;
    try {
      widget.item.onAction?.call();
    } finally {
      unawaited(_handleDismiss());
    }
  }

  @override
  void dispose() {
    _entranceController.dispose();
    _iconBounceController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final item = widget.item;
    final actionLabel = item.actionLabel;
    final actionColor = item.type == ToastType.error
        ? theme.colorScheme.error
        : theme.colorScheme.primary;

    return MouseRegion(
      onEnter: (_) {
        _pointerInside = true;
        _applyTimerPolicy();
      },
      onExit: (_) {
        _pointerInside = false;
        _applyTimerPolicy();
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (hasFocus) {
          _hasFocus = hasFocus;
          _applyTimerPolicy();
        },
        child: SlideTransition(
          position: _slideAnimation,
          child: ScaleTransition(
            scale: _scaleAnimation,
            child: FadeTransition(
              opacity: _opacityAnimation,
              child: Material(
                color: Colors.transparent,
                child: Semantics(
                  onTapHint: _isProgress
                      ? null
                      : MaterialLocalizations.of(context).closeButtonLabel,
                  child: InkWell(
                    onTap: _isProgress ? null : _handleDismiss,
                    borderRadius: BorderRadius.circular(M3FeedbackPill.radius),
                    child: M3FeedbackPill(
                      message: item.message,
                      title: item.title,
                      type: item.type,
                      icon: item.icon,
                      leading: item.leading,
                      badgeAnimation: _iconScaleAnimation,
                      announce: true,
                      trailing: actionLabel != null && item.onAction != null
                          ? TextButton(
                              onPressed: _runAction,
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                minimumSize: const Size(44, 44),
                                foregroundColor: actionColor,
                              ),
                              child: Text(
                                actionLabel,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            )
                          : null,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
