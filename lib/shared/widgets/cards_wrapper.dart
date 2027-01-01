import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'card_flight.dart';
import 'touch_long_press_feedback.dart';

class CardsWrapper extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  /// Optional override for physical touch only. Other pointer types, remote
  /// repeats and keyboard actions still use [onLongPress].
  final VoidCallback? onTouchLongPress;
  final VoidCallback? onSecondaryTap;

  /// An optional focused-card action on Context Menu or Shift+F10.
  final VoidCallback? onKeyboardContextAction;
  final double scaleFactor;
  final bool openWithCardFlight;

  /// Keep an existing image and Hero mounted while scaling the card.
  /// Opt in by card type: some cards initialize separate hover effects
  /// when their first ScaleTransition is installed.
  final bool retainChildOnScale;
  final bool autoFocus;
  final BorderRadius? borderRadius;
  final FocusNode? focusNode;
  final CardFlightSourceRegistry? flightSourceRegistry;
  final Object? flightSourceIdentity;

  const CardsWrapper({
    super.key,
    required this.child,
    required this.onTap,
    this.onLongPress,
    this.onTouchLongPress,
    this.onSecondaryTap,
    this.onKeyboardContextAction,
    this.scaleFactor = 1.03,
    this.openWithCardFlight = true,
    this.retainChildOnScale = false,
    this.autoFocus = false,
    this.borderRadius,
    this.focusNode,
    this.flightSourceRegistry,
    this.flightSourceIdentity,
  });

  @override
  State<CardsWrapper> createState() => _CardsWrapperState();
}

class _CardsWrapperState extends State<CardsWrapper>
    with SingleTickerProviderStateMixin {
  // Lazily-built. Hundreds of cards live offscreen in long rails and never
  // get focused or hovered — creating an AnimationController for each one
  // up front wastes vsync registrations and Tween allocations.
  AnimationController? _controller;
  Animation<double>? _scaleAnimation;
  bool _isFocused = false;
  bool _isHovered = false;
  bool _focusRevealScheduled = false;
  late FocusNode _node;

  /// Whether the select/enter key is currently held down.
  bool _selectKeyDown = false;

  /// Set to true once the first KeyRepeatEvent fires (OS-level long press).
  bool _longPressTriggered = false;
  TouchLongPressContact? _holdContact;

  void _onPointerDown(PointerDownEvent event) =>
      (_holdContact ??= TouchLongPressContact()).down(context, event);

  void _pointerLongPress() {
    if (_holdContact?.consumeTouch() == true && widget.onTouchLongPress != null) {
      widget.onTouchLongPress!();
    } else {
      widget.onLongPress?.call();
    }
  }

  @override
  void initState() {
    super.initState();
    _node = widget.focusNode ?? FocusNode();

    if (widget.autoFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _node.requestFocus();
      });
    }
  }

  @override
  void didUpdateWidget(covariant CardsWrapper oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onTouchLongPress == null) _holdContact?.reset();
    if (widget.focusNode != oldWidget.focusNode) {
      if (oldWidget.focusNode == null) _node.dispose();
      _node = widget.focusNode ?? FocusNode();
    }
  }

  @override
  void dispose() {
    _holdContact?.reset();
    _controller?.dispose();
    if (widget.focusNode == null) {
      _node.dispose();
    } else {
      if (widget.focusNode!.hasFocus) {
        widget.focusNode!.unfocus();
      }
    }
    super.dispose();
  }

  void _ensureController() {
    if (_controller != null) return;
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
    );
    _scaleAnimation = Tween<double>(
      begin: 1.0,
      end: widget.scaleFactor,
    ).animate(CurvedAnimation(parent: _controller!, curve: Curves.easeInOut));
  }

  void _updateAnimation() {
    // In D-pad/keyboard mode the border+glow is the focus indicator; skip scale
    // to prevent edge items from overflowing the viewport.
    final isDpad =
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    final shouldScale = _isHovered || (_isFocused && !isDpad);
    // Fixed-size banners still pause on hover. Inserting a no-op scale
    // transition here would remount their Play button on first entry.
    if (shouldScale && widget.scaleFactor != 1) {
      _ensureController();
      _controller!.forward();
    } else {
      _controller?.reverse();
    }
  }

  void _onFocusChange(bool hasFocus) {
    if (!hasFocus) {
      _selectKeyDown = false;
      _longPressTriggered = false;
    }
    setState(() {
      _isFocused = hasFocus;
    });
    _updateAnimation();
    if (hasFocus && !_focusRevealScheduled) {
      _focusRevealScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _focusRevealScheduled = false;
        // Multiple D-pad/focus changes can arrive before the next frame.
        // Reveal only the card that still owns focus (including a descendant)
        // and coalesce a loss/regain by this same card into one scroll.
        if (!mounted || !_node.hasFocus) return;
        final ro = context.findRenderObject();
        if (ro is! RenderBox || !ro.hasSize) return;
        const duration = Duration(milliseconds: 380);
        const curve = Curves.fastOutSlowIn;

        // Horizontal: always center the focused card inside its row so the
        // active card stays in the middle of the screen as the user walks
        // along the row.
        Scrollable.maybeOf(
          context,
          axis: Axis.horizontal,
        )?.position.ensureVisible(
          ro,
          alignment: 0.5,
          duration: duration,
          curve: curve,
        );

        // Vertical: only scroll if the row is actually clipped. Target the
        // horizontal parent scrollable row's RenderObject to prevent
        // horizontal animation coordinate mutations from fighting with
        // vertical scrolling, which causes screen jitter/jumping.
        final vScroll = Scrollable.maybeOf(context, axis: Axis.vertical);
        if (vScroll != null) {
          final scrollBox = vScroll.context.findRenderObject();
          if (scrollBox is RenderBox && scrollBox.hasSize) {
            final hScroll = Scrollable.maybeOf(context, axis: Axis.horizontal);
            final targetContext = hScroll?.context ?? context;
            final targetRo = targetContext.findRenderObject();
            if (targetRo is RenderBox && targetRo.hasSize) {
              final top = targetRo
                  .localToGlobal(Offset.zero, ancestor: scrollBox)
                  .dy;
              final bottom = top + targetRo.size.height;
              final viewportH = scrollBox.size.height;
              if (top < 0 || bottom > viewportH) {
                vScroll.position.ensureVisible(
                  targetRo,
                  alignment: 0.5,
                  duration: duration,
                  curve: curve,
                );
              }
            }
          }
        }
      });
    }
  }

  void _activate() {
    if (widget.openWithCardFlight) {
      CardFlight.run(context, widget.onTap, identity: widget.key);
    } else {
      widget.onTap();
    }
  }

  void _onHover(bool isHovered) {
    // A fixed banner has no hover chrome; still refresh a focused card's
    // keyboard border or let an existing transition return to rest.
    if (widget.scaleFactor == 1 && !_isFocused && _controller == null) {
      _isHovered = isHovered;
      return;
    }
    setState(() {
      _isHovered = isHovered;
    });
    _updateAnimation();
  }

  BoxDecoration _decoration(BuildContext context) => BoxDecoration(
    borderRadius:
        widget.borderRadius ?? const BorderRadius.all(Radius.circular(12)),
    border:
        _isFocused &&
            FocusManager.instance.highlightMode ==
                FocusHighlightMode.traditional
        ? Border.all(color: Theme.of(context).colorScheme.primary, width: 2)
        : null,
  );

  Widget _buildCard(BuildContext context) {
    final card = Container(
      decoration: _decoration(context),
      child: widget.child,
    );
    final animation = _scaleAnimation;
    if (animation == null) return card;
    return ScaleTransition(scale: animation, child: card);
  }

  @override
  Widget build(BuildContext context) {
    final gesture = GestureDetector(
      onTap: _activate,
      onLongPress: widget.onLongPress == null && widget.onTouchLongPress == null
          ? null
          : _pointerLongPress,
      onSecondaryTap: widget.onSecondaryTap,
      child: widget.retainChildOnScale
          ? _CardFace(
              animation: _scaleAnimation,
              decoration: _decoration(context),
              child: widget.child,
            )
          : Builder(builder: _buildCard),
    );
    final controls = Focus(
      focusNode: _node,
      onFocusChange: _onFocusChange,
      onKeyEvent: (node, event) {
        final contextAction = widget.onKeyboardContextAction;
        if (contextAction != null) {
          final shortcut = switch (event.logicalKey) {
            LogicalKeyboardKey.contextMenu => const SingleActivator(
              LogicalKeyboardKey.contextMenu,
              includeRepeats: false,
            ),
            LogicalKeyboardKey.f10 => const SingleActivator(
              LogicalKeyboardKey.f10,
              shift: true,
              includeRepeats: false,
            ),
            _ => null,
          };
          if (shortcut?.accepts(event, HardwareKeyboard.instance) ?? false) {
            contextAction();
            return KeyEventResult.handled;
          }
        }
        if (event.logicalKey == LogicalKeyboardKey.select ||
            event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.space) {
          if (event is KeyDownEvent) {
            if (widget.onLongPress == null) {
              // No long-press handler — fire tap immediately.
              _activate();
              return KeyEventResult.handled;
            }
            // Start tracking the press; don't fire anything yet.
            _selectKeyDown = true;
            _longPressTriggered = false;
            return KeyEventResult.handled;
          } else if (event is KeyRepeatEvent) {
            // The OS fires KeyRepeatEvent after the platform key-repeat
            // delay (~500 ms). Treat the first repeat as a long press.
            if (_selectKeyDown &&
                !_longPressTriggered &&
                widget.onLongPress != null) {
              _longPressTriggered = true;
              widget.onLongPress!();
            }
            return KeyEventResult.handled;
          } else if (event is KeyUpEvent) {
            // Short press: no repeat was received before release → tap.
            if (_selectKeyDown && !_longPressTriggered) {
              _activate();
            }
            _selectKeyDown = false;
            _longPressTriggered = false;
            return KeyEventResult.handled;
          }
        }
        return KeyEventResult.ignored;
      },
      child: MouseRegion(
        onEnter: (_) => _onHover(true),
        onExit: (_) => _onHover(false),
        child: widget.onTouchLongPress == null
            ? gesture
            : Listener(
                onPointerDown: _onPointerDown,
                onPointerMove: (event) => _holdContact?.move(event),
                onPointerUp: (event) => _holdContact?.end(event),
                onPointerCancel: (event) => _holdContact?.end(event),
                child: gesture,
              ),
      ),
    );
    return CardFlightSource(
      registry: widget.flightSourceRegistry,
      identity: widget.flightSourceIdentity,
      child: controls,
    );
  }
}

// Inserting a ScaleTransition on first hover would replace the whole
// card, including its Hero and image state. Scale the existing decoration
// instead, with no transform widget or animation on untouched cards.
class _CardFace extends DecoratedBox {
  _CardFace({
    required this.animation,
    required BoxDecoration decoration,
    required Widget child,
  }) : super(
         decoration: decoration,
         child: Padding(padding: decoration.padding, child: child),
       );

  final Animation<double>? animation;

  @override
  _RenderCardFace createRenderObject(BuildContext context) => _RenderCardFace(
    decoration: decoration,
    configuration: createLocalImageConfiguration(context),
    animation: animation,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderCardFace renderObject,
  ) {
    super.updateRenderObject(context, renderObject);
    renderObject.animation = animation;
  }
}

// Retain only the currently active finite pose. The holder survives changes
// within the scale animation, but each new matrix is a fresh value.
class _CardFacePose {
  _CardFacePose(this.size, this.scale, this.matrix);

  Size size;
  double scale;
  Matrix4 matrix;
}

class _RenderCardFace extends RenderDecoratedBox {
  _RenderCardFace({
    required super.decoration,
    required super.configuration,
    required this._animation,
  });

  Animation<double>? _animation;
  double _scale = 1;
  _CardFacePose? _pose;

  set animation(Animation<double>? value) {
    if (identical(_animation, value)) return;
    if (attached) _animation?.removeListener(_tick);
    _animation = value;
    if (attached) _listen();
  }

  void _listen() {
    _animation?.addListener(_tick);
    _tick();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    if (_animation != null) _listen();
  }

  @override
  void detach() {
    _animation?.removeListener(_tick);
    _pose = null;
    super.detach();
  }

  void _tick() {
    final next = _animation?.value ?? 1.0;
    if (next == _scale) return;
    _scale = next;
    if (next == 1 || next == 0 || !next.isFinite) _pose = null;
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  Matrix4? _transform({required bool reusable}) {
    if (_scale == 1) return null;
    final extent = size;
    final scale = _scale;
    if (!extent.isFinite) _pose = null;
    final cacheable = reusable && attached &&
        extent.isFinite && scale.isFinite && scale != 0;
    final pose = cacheable ? _pose : null;
    if (pose != null && pose.size == extent && pose.scale == scale) {
      return pose.matrix;
    }
    final center = extent.center(Offset.zero);
    final matrix = Matrix4.translationValues(center.dx, center.dy, 0)
      ..scaleByDouble(scale, scale, 1, 1)
      ..translateByDouble(-center.dx, -center.dy, 0, 1);
    if (cacheable) {
      if (pose == null) {
        _pose = _CardFacePose(extent, scale, matrix);
      } else {
        pose
          ..size = extent
          ..scale = scale
          ..matrix = matrix;
      }
    }
    return matrix;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    // PaintingContext builds a separate effective matrix for its layer.
    // A custom context still receives a fresh matrix, as before.
    final matrix = _transform(reusable: context.runtimeType == PaintingContext);
    if (matrix == null) {
      layer = null;
      super.paint(context, offset);
    } else if (_scale == 0 || !_scale.isFinite) {
      layer = null;
    } else {
      layer = context.pushTransform(
        needsCompositing,
        offset,
        matrix,
        super.paint,
        oldLayer: layer as TransformLayer?,
      );
    }
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    // Matrix4.multiply changes the receiver, not its right operand.
    final matrix = _transform(reusable: transform.runtimeType == Matrix4);
    if (matrix != null) transform.multiply(matrix);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (_scale == 1) return super.hitTest(result, position: position);
    return result.addWithPaintTransform(
      // The stock hit-test helper clones the forward transform before
      // removing perspective and inverting it. Keep custom results isolated.
      transform: _transform(reusable: result.runtimeType == BoxHitTestResult),
      position: position,
      hitTest: (result, local) => super.hitTest(result, position: local),
    );
  }
}
