import 'dart:async';

import 'package:flutter/material.dart';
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
  @override
  Widget build(BuildContext context) {
    final notificationService = ref.watch(notificationServiceProvider);
    final profile = ref.watch(deviceProfileProvider).asData?.value;
    final isDesktopOrTv =
        (profile?.isDesktopOS ?? false) ||
        (profile?.isTv ?? false) ||
        MediaQuery.sizeOf(context).width >= 720;

    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        Positioned.fill(
          child: ListenableBuilder(
            listenable: notificationService,
            builder: (context, _) {
              final toasts = notificationService.toasts;
              if (toasts.isEmpty) {
                return const SizedBox.shrink();
              }

              // One layer for the visible stack only. Keep the screen-space
              // origin so the slide, glow and backdrop use the same subpixels
              // without walking the Navigator on every animation tick.
              return RepaintBoundary(
                child: SafeArea(
                  child: Align(
                    alignment: isDesktopOrTv
                        ? Alignment.bottomRight
                        : Alignment.bottomCenter,
                    child: Padding(
                      padding: EdgeInsets.only(
                        left: isDesktopOrTv ? 24 : 16,
                        right: isDesktopOrTv ? 24 : 16,
                        bottom: isDesktopOrTv ? 24 : 16,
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
          ),
        ),
      ],
    );
  }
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
