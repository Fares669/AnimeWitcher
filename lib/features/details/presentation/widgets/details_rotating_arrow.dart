import 'package:flutter/material.dart';

/// A separate paint transition so flipping the arrow doesn't rebuild its row.
class DetailsRotatingArrow extends StatefulWidget {
  const DetailsRotatingArrow({
    super.key,
    required this.icon,
    required this.flipped,
    this.size,
  });

  final IconData icon;
  final bool flipped;
  final double? size;

  @override
  State<DetailsRotatingArrow> createState() => _DetailsRotatingArrowState();
}

class _DetailsRotatingArrowState extends State<DetailsRotatingArrow>
    with SingleTickerProviderStateMixin {
  // Match ExpansionTile's native chevron, including the reversed easing when
  // closing. Reversing the same controller also handles a tap mid-animation.
  static final _halfTurn = Tween<double>(
    begin: 0,
    end: 0.5,
  ).chain(CurveTween(curve: Curves.easeIn));

  late final _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
    value: widget.flipped ? 1 : 0,
  );
  late final _turns = _animation.drive(_halfTurn);
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion) _animation.value = widget.flipped ? 1 : 0;
  }

  @override
  void didUpdateWidget(covariant DetailsRotatingArrow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.flipped == oldWidget.flipped) return;
    if (_reduceMotion) {
      _animation.value = widget.flipped ? 1 : 0;
    } else if (widget.flipped) {
      _animation.forward();
    } else {
      _animation.reverse();
    }
  }

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RotationTransition(
    turns: _turns,
    child: Icon(
      widget.icon,
      size: widget.size,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    ),
  );
}
