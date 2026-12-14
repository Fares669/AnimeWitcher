import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../manga_reader_settings.dart';

class MangaZoomNavigationController extends ChangeNotifier {
  _MangaZoomablePageState? _state;

  /// A retained picture must not carry a pending zoom or wheel gesture
  /// back into view when the user immediately turns the other way.
  bool get canLeaveAtRest {
    final state = _state;
    return state != null &&
        state._controller.value.isIdentity() &&
        state._animationController?.isAnimating != true &&
        state._lastWheelTurn == null &&
        state._doubleTapDetails == null;
  }

  bool tryPan({required bool forward, required bool rtl}) {
    final state = _state;
    if (state == null) return false;
    return state._tryPan(forward: forward, rtl: rtl);
  }

  void _attach(_MangaZoomablePageState state) => _state = state;

  void _detach(_MangaZoomablePageState state) {
    if (identical(_state, state)) _state = null;
  }

  @override
  void dispose() {
    _state = null;
    super.dispose();
  }
}

class MangaZoomablePage extends StatefulWidget {
  const MangaZoomablePage({
    super.key,
    required this.child,
    this.transformationController,
    this.navigationController,
    this.minScale = 1,
    this.maxScale = 4,
    this.doubleTapScale = 2.5,
    this.settings = const MangaReaderSettings(),
    this.onDoubleTap,
    this.continuous = false,
    this.contentSize,
    this.rtl = false,
    this.onWheelPage,
  });

  final Widget child;
  final TransformationController? transformationController;
  final MangaZoomNavigationController? navigationController;
  final double minScale;
  final double maxScale;
  final double doubleTapScale;
  final MangaReaderSettings settings;
  final VoidCallback? onDoubleTap;
  final bool continuous;
  final Size? contentSize;
  final bool rtl;

  /// Turns the page for a mouse wheel: forward for a scroll down. A wheel
  /// over a page scrolls it when zoomed in and turns it otherwise; only
  /// Ctrl held with the wheel zooms, as in a browser or an image viewer.
  /// Null leaves the wheel to the zoom, as before.
  final ValueChanged<bool>? onWheelPage;

  @override
  State<MangaZoomablePage> createState() => _MangaZoomablePageState();
}

class _MangaZoomablePageState extends State<MangaZoomablePage>
    with SingleTickerProviderStateMixin {
  late final TransformationController _controller;
  late final bool _ownsController;
  AnimationController? _animationController;
  late final Animation<double> _zoomProgress;
  Animation<Matrix4>? _animation;
  TapDownDetails? _doubleTapDetails;
  bool _panEnabled = false;
  bool _landscapeZoomApplied = false;
  bool _landscapeZoomScheduled = false;
  Duration? _lastWheelTurn;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.transformationController == null;
    _controller = widget.transformationController ?? TransformationController();
    _controller.addListener(_onTransformChanged);
    widget.navigationController?._attach(this);
    _onTransformChanged();
  }

  Duration get _animationDuration => mangaReaderDoubleTapAnimationDuration(
    widget.settings.doubleTapAnimationSpeed,
  );

  @override
  void didUpdateWidget(covariant MangaZoomablePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(
      oldWidget.navigationController,
      widget.navigationController,
    )) {
      oldWidget.navigationController?._detach(this);
      widget.navigationController?._attach(this);
    }
    if (oldWidget.contentSize != widget.contentSize ||
        oldWidget.settings.landscapeZoom != widget.settings.landscapeZoom ||
        oldWidget.settings.zoomStartPosition !=
            widget.settings.zoomStartPosition ||
        oldWidget.settings.scaleType != widget.settings.scaleType) {
      _landscapeZoomApplied = false;
      _scheduleLandscapeZoom();
    }
  }

  Matrix4 _zoomMatrix({required double scale, required Offset focalPoint}) {
    final matrix = Matrix4.identity();
    matrix
      ..setEntry(0, 0, scale)
      ..setEntry(1, 1, scale)
      ..setTranslationRaw(
        -focalPoint.dx * (scale - 1),
        -focalPoint.dy * (scale - 1),
        0,
      );
    return matrix;
  }

  void _scheduleLandscapeZoom() {
    final contentSize = widget.contentSize;
    if (_landscapeZoomApplied ||
        _landscapeZoomScheduled ||
        !widget.settings.landscapeZoom ||
        widget.settings.scaleType != MangaReaderScaleType.fitScreen ||
        contentSize == null ||
        contentSize.width <= contentSize.height ||
        contentSize.height <= 0) {
      return;
    }
    // An update and its build can both request this check. Use the latest
    // settings and dimensions once the viewport for this frame is laid out.
    _landscapeZoomScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _landscapeZoomScheduled = false;
      if (!mounted || _landscapeZoomApplied) return;
      final viewport = context.size;
      final contentSize = widget.contentSize;
      if (viewport == null || contentSize == null) return;
      final target = mangaReaderLandscapeZoomTarget(
        settings: widget.settings,
        imageSize: contentSize,
        viewport: viewport,
      );
      if (target == null) return;
      _landscapeZoomApplied = true;
      final scale = target.scale;
      final focal = target.focalPoint;
      _animate(_zoomMatrix(scale: scale, focalPoint: focal));
    });
  }

  @override
  void dispose() {
    widget.navigationController?._detach(this);
    _controller.removeListener(_onTransformChanged);
    _animationController?.dispose();
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  void _onTransformChanged() {
    final enabled = _controller.value.getMaxScaleOnAxis() > 1.01;
    if (enabled == _panEnabled || !mounted) return;
    setState(() => _panEnabled = enabled);
  }

  // PageView also mounts neighbors that may never be zoomed. Keep the
  // transformation available for pinch, pan and instantaneous zoom without
  // registering a ticker until the first timed transition.
  AnimationController _createZoomController() {
    final controller = AnimationController(vsync: this)
      ..addListener(() {
        final animation = _animation;
        if (animation != null) _controller.value = animation.value;
      });
    _zoomProgress = controller.drive(CurveTween(curve: Curves.easeOutCubic));
    return controller;
  }

  void _animate(Matrix4 target) {
    _animationController?.stop();
    // Honor Apple Reduce Motion without removing the explicit zoom action.
    final transition = MediaQuery.maybeReduceMotionOf(context) == true
        ? Duration.zero
        : _animationDuration;
    if (transition == Duration.zero) {
      _controller.value = target;
      return;
    }
    final controller = _animationController ??= _createZoomController();
    controller.duration = transition;
    _animation = _PageZoomTween(
      begin: Matrix4.copy(_controller.value),
      end: target,
    ).animate(_zoomProgress);
    controller.forward(from: 0);
  }

  void _handleDoubleTap() {
    if (widget.continuous && !widget.settings.webtoonDoubleTapZoomEnabled) {
      return;
    }
    final currentScale = _controller.value.getMaxScaleOnAxis();
    if (currentScale > 1.01) {
      _animate(Matrix4.identity());
      return;
    }

    final position = _doubleTapDetails?.localPosition ?? Offset.zero;
    final targetScale = widget.doubleTapScale
        .clamp(widget.minScale, widget.maxScale)
        .toDouble();
    _animate(_zoomMatrix(scale: targetScale, focalPoint: position));
  }

  bool _tryPan({required bool forward, required bool rtl}) {
    final scale = _controller.value.getMaxScaleOnAxis();
    final viewport = context.size;
    if (scale <= 1.01 || viewport == null || viewport.width <= 0) return false;

    const edgeSlack = 15.0;
    final translation = _controller.value.getTranslation();
    final minX = viewport.width - (viewport.width * scale);
    final towardPositive = forward ? rtl : !rtl;
    final currentX = translation.x;

    final double targetX;
    if (towardPositive) {
      if (currentX >= -edgeSlack) return false;
      targetX = (currentX + viewport.width).clamp(minX, 0).toDouble();
    } else {
      if (currentX <= minX + edgeSlack) return false;
      targetX = (currentX - viewport.width).clamp(minX, 0).toDouble();
    }

    final next = Matrix4.copy(_controller.value)
      ..setTranslationRaw(targetX, translation.y, translation.z);
    _controller.value = next;
    return true;
  }

  /// Ctrl+wheel: zoom about the mouse, within the page's own limits.
  void _wheelZoom(PointerScrollEvent event) {
    final delta = event.scrollDelta.dy;
    if (delta == 0) return;
    final current = _controller.value.getMaxScaleOnAxis();
    final minScale = widget.continuous && !widget.settings.webtoonDisableZoomOut
        ? 0.5
        : widget.minScale;
    final maxScale = widget.continuous ? 5.0 : widget.maxScale;
    final target = (current * math.exp(-delta / 200))
        .clamp(minScale, maxScale)
        .toDouble();
    if ((target - current).abs() < 0.001) return;
    if (target <= 1.01 && minScale >= 1) {
      _controller.value = Matrix4.identity();
      return;
    }
    final factor = target / current;
    final focal = event.localPosition;
    _controller.value = Matrix4.copy(_controller.value)
      ..translateByDouble(focal.dx, focal.dy, 0, 1)
      ..scaleByDouble(factor, factor, 1, 1)
      ..translateByDouble(-focal.dx, -focal.dy, 0, 1);
  }

  /// A plain wheel: scroll a zoomed page, then turn to the next or previous  /// one at its edge. One turn per flick: a wheel sends a burst of events.
  void _handleWheel(PointerScrollEvent event) {
    final delta = event.scrollDelta.dy != 0
        ? event.scrollDelta.dy
        : event.scrollDelta.dx;
    if (delta == 0) return;
    final forward = delta > 0;
    final scale = _controller.value.getMaxScaleOnAxis();
    final viewport = context.size;
    if (scale > 1.01 && viewport != null) {
      final translation = _controller.value.getTranslation();
      final minY = viewport.height - viewport.height * scale;
      final targetY = (translation.y - delta).clamp(minY, 0.0).toDouble();
      if ((targetY - translation.y).abs() > 0.5) {
        _controller.value = Matrix4.copy(_controller.value)
          ..setTranslationRaw(translation.x, targetY, translation.z);
        return;
      }
    }
    // Timed by the events themselves, which a burst from one flick shares.
    final stamp = event.timeStamp;
    final last = _lastWheelTurn;
    if (last != null && stamp - last < const Duration(milliseconds: 280)) {
      return;
    }
    _lastWheelTurn = stamp;
    widget.onWheelPage?.call(forward);
  }

  @override
  Widget build(BuildContext context) {
    _scheduleLandscapeZoom();
    final minScale = widget.continuous && !widget.settings.webtoonDisableZoomOut
        ? 0.5
        : widget.minScale;
    final maxScale = widget.continuous ? 5.0 : widget.maxScale;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onDoubleTapDown: widget.onDoubleTap == null
          ? (details) => _doubleTapDetails = details
          : null,
      onDoubleTap: widget.onDoubleTap ?? _handleDoubleTap,
      child: InteractiveViewer(
        transformationController: _controller,
        minScale: minScale,
        maxScale: maxScale,
        panEnabled: _panEnabled,
        scaleEnabled: true,
        // The viewer's own wheel zoom is off where the wheel turns pages:
        // left on, it zoomed as well as turning. Ctrl+wheel zooms below.
        scaleFactor: widget.onWheelPage == null
            ? kDefaultMouseScrollToScaleFactor
            : double.infinity,
        // Inside the viewer, so it hears the wheel before the viewer does
        // and can keep a plain wheel from zooming.
        child: widget.onWheelPage == null
            ? widget.child
            : Listener(
                onPointerSignal: (event) {
                  if (event is! PointerScrollEvent) return;
                  final keys = HardwareKeyboard.instance;
                  final zoom = keys.isControlPressed || keys.isMetaPressed;
                  GestureBinding.instance.pointerSignalResolver.register(
                    event,
                    (resolved) => zoom
                        ? _wheelZoom(resolved as PointerScrollEvent)
                        : _handleWheel(resolved as PointerScrollEvent),
                  );
                },
                child: widget.child,
              ),
      ),
    );
  }
}

/// Double-tap and fit-height animations normally change only a scale and
/// a 2D translation. Keep Matrix4Tween for pinches with depth or external
/// controllers that also supply rotation, perspective or other transforms.
class _PageZoomTween extends Matrix4Tween {
  _PageZoomTween({required Matrix4 begin, required Matrix4 end})
    : super(begin: begin, end: end);

  static bool _isZoom(Matrix4 m) => switch (m.storage) {
    [var sx, 0, 0, 0, 0, var sy, 0, 0, 0, 0, 1, 0, var dx, var dy, 0, 1] =>
      sx == sy && sx > 0 && sx.isFinite && dx.isFinite && dy.isFinite,
    _ => false,
  };

  @override
  Matrix4 lerp(double t) {
    final from = begin!;
    final to = end!;
    if (!_isZoom(from) || !_isZoom(to)) return super.lerp(t);

    final a = from.storage;
    final b = to.storage;
    final u = 1 - t;
    final scale = a[0] * u + b[0] * t;
    return Matrix4.diagonal3Values(scale, scale, 1)
      ..setTranslationRaw(a[12] * u + b[12] * t, a[13] * u + b[13] * t, 0);
  }
}
