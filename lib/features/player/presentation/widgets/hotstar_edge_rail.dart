import 'package:flutter/material.dart';

import '../../../../shared/widgets/app_back_button.dart';
import 'hotstar_player_style.dart';

class HotstarEdgeRail extends StatefulWidget {
  final bool inlinePortrait;
  final IconData icon;
  final double value;
  final String label;
  final bool isBoosted;
  final bool supportsVolumeBoost;

  const HotstarEdgeRail({
    super.key,
    this.inlinePortrait = false,
    required this.icon,
    required this.value,
    required this.label,
    required this.isBoosted,
    required this.supportsVolumeBoost,
  });

  @override
  State<HotstarEdgeRail> createState() => _HotstarEdgeRailState();
}

class _HotstarEdgeRailState extends State<HotstarEdgeRail> {
  ({int percent, bool compact, Widget child})? _readout;
  ({IconData icon, double size, Widget child})? _glyph;

  // Gesture/device samples must keep their exact fractional paint, but the
  // displayed percentage and glyph usually stay unchanged for several of
  // those samples. Reuse only these immutable leaves, not the fill or rail.
  // Text and Icon still respond to their own inherited theme/text scaling.
  Widget _readoutFor(int percent, bool compact) {
    final cached = _readout;
    if (cached != null &&
        cached.percent == percent &&
        cached.compact == compact) {
      return cached.child;
    }
    final child = FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        '$percent%',
        maxLines: 1,
        textDirection: TextDirection.ltr,
        style: TextStyle(
          color: Colors.white,
          fontSize: compact ? 13 : 16,
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
    _readout = (percent: percent, compact: compact, child: child);
    return child;
  }

  Widget _glyphFor(IconData icon, double size) {
    final cached = _glyph;
    if (cached != null && cached.icon == icon && cached.size == size) {
      return cached.child;
    }
    final child = Icon(icon, color: Colors.white, size: size);
    _glyph = (icon: icon, size: size, child: child);
    return child;
  }

  @override
  Widget build(BuildContext context) {
    final value = widget.value;
    final inlinePortrait = widget.inlinePortrait;
    final icon = widget.icon;
    final isBoosted = widget.isBoosted;
    final isBrightness = widget.label == "Brightness" || widget.label == "Auto";
    final level = value.isFinite
        ? value.clamp(0.0, isBrightness || !widget.supportsVolumeBoost ? 1.0 : 2.0)
        : 0.0;
    final railValue = level.clamp(0.0, 1.0);
    final size = MediaQuery.sizeOf(context);
    final isCompact = size.shortestSide < 600;
    final railWidth = inlinePortrait
        ? (size.width < 360 ? 32.0 : AppBackButton.defaultSize)
        : isCompact
        ? 54.0
        : 68.0;
    final railHeight = isCompact ? 196.0 : 264.0;
    final iconSize = isCompact ? 22.0 : 28.0;
    final gap = inlinePortrait
        ? 4.0
        : isCompact
        ? 8.0
        : 12.0;
    final fillWidth = isCompact ? 3.5 : 4.5;
    final fillRadius = isCompact ? 4.0 : 6.0;

    return SizedBox(
      width: railWidth,
      height: railHeight,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: .72),
          borderRadius: BorderRadius.circular(railWidth / 2),
        ),
        child: Padding(
          padding: inlinePortrait
              ? const EdgeInsets.symmetric(horizontal: 4, vertical: 8)
              : const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final percent = _readoutFor((level * 100).round(), isCompact);
              if (constraints.maxHeight < (inlinePortrait ? 64 : 92)) {
                return Center(child: percent);
              }
              return Column(
                children: [
                  _glyphFor(icon, iconSize),
                  SizedBox(height: gap),
                  Expanded(
                    child: Center(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(fillRadius),
                        child: SizedBox(
                          width: fillWidth,
                          height: double.infinity,
                          child: CustomPaint(
                            painter: _RailFill(isBoosted ? level : railValue),
                          ),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(height: gap),
                  SizedBox(height: isCompact ? 22 : 28, child: percent),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

// The shape is fixed; only the two bottom-aligned levels change. Keep
// fractions here even when the visible and spoken percentage hasn't changed.
class _RailFill extends CustomPainter {
  const _RailFill(this.level);

  final double level;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final paint = Paint()
      ..color = HotstarPlayerStyle.track.withValues(alpha: .36);
    canvas.drawRect(Offset.zero & size, paint);

    void fill(double fraction, Color color) {
      final height = fraction * size.height;
      canvas.drawRect(
        Rect.fromLTWH(0, size.height - height, size.width, height),
        paint..color = color,
      );
    }

    if (level > 0) fill(level.clamp(0.0, 1.0), Colors.white);
    if (level > 1) fill(level - 1, Colors.orange);
  }

  @override
  bool shouldRepaint(_RailFill oldDelegate) => oldDelegate.level != level;
}
