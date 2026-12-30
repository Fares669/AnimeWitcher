import 'dart:async';

import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';

import '../../../../core/utils/localized_text.dart';

import '../../../../shared/widgets/custom_widgets.dart';
import '../player_shortcuts.dart' show minPlaybackSpeed, playbackSpeedLabel;
import 'hotstar_player_style.dart';
import 'player_ltr.dart';

class PlayerBottomSheets {
  static Future<void> showSpeedSelection({
    required BuildContext context,
    required double currentSpeed,
    required double maxSpeed,
    required void Function(double) onSpeedSelected,
    double minSpeed = minPlaybackSpeed,
    Future<void>? invalidated,
  }) async {
    if (!minSpeed.isFinite ||
        !maxSpeed.isFinite ||
        minSpeed < minPlaybackSpeed ||
        minSpeed >= 3 ||
        maxSpeed <= minSpeed) {
      return;
    }
    final l10n = AppLocalizations.of(context)!;
    final sliderMax = maxSpeed < 3.0 ? maxSpeed : 3.0;
    final speeds = [
      minSpeed,
      1.0,
      1.25,
      1.5,
      2.0,
    ].where((speed) => speed <= sliderMax).toList();
    final sliderDivisions = ((sliderMax - minSpeed) / 0.05).round();
    var selectedSpeed = (currentSpeed.isFinite ? currentSpeed : 1.0)
        .clamp(minSpeed, sliderMax)
        .toDouble();

    bool trackingRoute = false;
    await showPlayerDialog<void>(
      context: context,
      builder: (ctx) {
        final rateRoute = ModalRoute.of(ctx);
        if (invalidated != null && !trackingRoute) {
          trackingRoute = true;
          unawaited(
            invalidated.then((_) {
              // Remove only this dialog, even if another route is above it.
              if (rateRoute != null && rateRoute.isActive) {
                rateRoute.navigator?.removeRoute(rateRoute);
              }
            }),
          );
        }
        // The shell depends on inherited theme and viewport, not the
        // current rate. Rebuild only the controls that display or edit it.
        return Builder(
          builder: (context) {
            bool active() => context.mounted && rateRoute?.isCurrent == true;

            final outerTheme = Theme.of(context);
            final primary = outerTheme.colorScheme.primary;
            final size = MediaQuery.sizeOf(context);
            final isCompact = size.shortestSide < 600;
            final compactWidth = (size.width - 32)
                .clamp(280.0, 360.0)
                .toDouble();
            final maxWidth = isCompact
                ? compactWidth
                : (size.width >= 900 ? 520.0 : compactWidth);
            final verticalInsets = isCompact ? 32.0 : 48.0;
            final availableHeight = (size.height - verticalInsets)
                .clamp(120.0, isCompact ? 340.0 : 420.0)
                .toDouble();

            return HotstarPlayerStyle.dialogFrame(
              compact: isCompact,
              radius: isCompact ? 14 : 20,
              size: Size(maxWidth, availableHeight),
              body: Theme(
                data: outerTheme.copyWith(
                  brightness: Brightness.dark,
                  colorScheme: ColorScheme.dark(
                    primary: primary,
                    surface: HotstarPlayerStyle.background,
                    onSurface: HotstarPlayerStyle.primaryText,
                  ),
                  chipTheme: ChipThemeData(
                    backgroundColor: Colors.white.withValues(alpha: 0.06),
                    selectedColor: primary
                        .withValues(alpha: 0.22),
                    disabledColor: Colors.white.withValues(alpha: 0.04),
                    labelStyle: const TextStyle(
                      color: HotstarPlayerStyle.secondaryText,
                    ),
                    secondaryLabelStyle: const TextStyle(
                      color: HotstarPlayerStyle.primaryText,
                    ),
                    side: BorderSide.none,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                ),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    isCompact ? 16 : 24,
                    isCompact ? 12 : 18,
                    isCompact ? 16 : 24,
                    isCompact ? 16 : 24,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Semantics(
                              header: true,
                              container: true,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxHeight: 48,
                                ),
                                child: LayoutBuilder(
                                  builder: (context, bounds) {
                                    // Keep Arabic reading direction independent from the LTR transport.
                                    final fontSize = isCompact ? 15.0 : 18.0;
                                    final minTitleWidth =
                                        MediaQuery.textScalerOf(context)
                                            .scale(fontSize) *
                                        4.6;
                                    return FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.centerRight,
                                      child: SizedBox(
                                        width: bounds.maxWidth < minTitleWidth
                                            ? minTitleWidth
                                            : bounds.maxWidth,
                                        child: Text(
                                          l10n.playbackSpeed,
                                          textDirection: TextDirection.rtl,
                                          maxLines: 2,
                                          style: TextStyle(
                                            color:
                                                HotstarPlayerStyle.primaryText,
                                            fontSize: fontSize,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: () {
                              if (active()) Navigator.pop(ctx);
                            },
                            tooltip: MaterialLocalizations.of(context)
                                .closeButtonTooltip,
                            icon: const Icon(Icons.close),
                            color: HotstarPlayerStyle.secondaryText,
                            autofocus: true,
                          ),
                        ],
                      ),
                      Flexible(
                        child: SingleChildScrollView(
                          child: StatefulBuilder(
                            builder: (rateContext, setState) {
                              void setSpeed(double value) {
                                if (!rateContext.mounted || !active() || !value.isFinite) {
                                  return;
                                }
                                final bounded = value.clamp(minSpeed, sliderMax).toDouble();
                                // Canonicalize tenth-step drift, but don't round off a decoder's exact cap.
                                final clean = (bounded * 100).round() / 100;
                                final next = (bounded - clean).abs() < 1e-10 ? clean : bounded;
                                if ((next - selectedSpeed).abs() < 0.00001) return;
                                setState(() => selectedSpeed = next);
                                onSpeedSelected(next);
                              }

                              final displayedSpeed = _formatSpeed(selectedSpeed);

                              return Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SizedBox(height: isCompact ? 10 : 20),
                                  ExcludeSemantics(
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        displayedSpeed,
                                        maxLines: 1,
                                        softWrap: false,
                                        style: TextStyle(
                                          color: HotstarPlayerStyle.primaryText,
                                          fontSize: isCompact ? 23 : 28,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                  ),
                                  SizedBox(height: isCompact ? 14 : 24),
                                  _speedRail(
                                    compact: isCompact,
                                    decrease: selectedSpeed <= minSpeed + 0.00001
                                        ? null
                                        : () => setSpeed(selectedSpeed - 0.1),
                                    increase: selectedSpeed >= sliderMax - 0.00001
                                        ? null
                                        : () => setSpeed(selectedSpeed + 0.1),
                                    sliderLabel: l10n.playbackSpeed,
                                    sliderValue: displayedSpeed,
                                    slider: SliderTheme(
                                      data: SliderThemeData(
                                        trackHeight: isCompact ? 10 : 18,
                                        activeTrackColor: primary,
                                        inactiveTrackColor: primary
                                            .withValues(alpha: 0.20),
                                        thumbColor: primary,
                                        overlayColor: primary
                                            .withValues(alpha: 0.12),
                                        thumbShape: const RoundSliderThumbShape(
                                          enabledThumbRadius: 4,
                                        ),
                                        trackShape:
                                            const RoundedRectSliderTrackShape(),
                                      ),
                                      child: CustomSlider(
                                        value: selectedSpeed,
                                        min: minSpeed,
                                        max: sliderMax,
                                        step: 0.05,
                                        divisions: sliderDivisions > 0
                                            ? sliderDivisions
                                            : null,
                                        // Pure visual indicator on TV — the −/+
                                        // buttons adjust it. Keeping it out of focus
                                        // traversal means D-pad Up/Down isn't trapped
                                        // and moves between the buttons and presets.
                                        focusable: false,
                                        semanticFormatterCallback:
                                            playbackSpeedLabel,
                                        onChanged: setSpeed,
                                      ),
                                    ),
                                  ),
                                  SizedBox(height: isCompact ? 14 : 24),
                                  Wrap(
                                    alignment: WrapAlignment.center,
                                    spacing: isCompact ? 7 : 10,
                                    runSpacing: isCompact ? 7 : 10,
                                    children: speeds.map((speed) {
                                      final isSelected =
                                          selectedSpeed.toStringAsFixed(2) ==
                                          speed.toStringAsFixed(2);
                                      return _SpeedPresetChip(
                                        speed: speed,
                                        isSelected: isSelected,
                                        isCompact: isCompact,
                                        onTap: () => setSpeed(speed),
                                      );
                                    }).toList(),
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  static String _formatSpeed(double speed) => playbackSpeedLabel(speed);

  static Widget _speedRail({
    required bool compact,
    required VoidCallback? decrease,
    required VoidCallback? increase,
    required String sliderLabel,
    required String sliderValue,
    required Widget slider,
  }) {
    // A discrete Slider rounds its semantic value to the nearest tick. Speak
    // the same selected rate as the readout without replacing the slider's
    // native accessibility increase/decrease actions or its keyboard policy.
    final namedSlider = MergeSemantics(
      child: Semantics(label: sliderLabel, value: sliderValue, child: slider),
    );
    final minus = _SpeedStepButton(
      icon: Icons.remove,
      onPressed: decrease,
      compact: compact,
    );
    final plus = _SpeedStepButton(
      icon: Icons.add,
      onPressed: increase,
      compact: compact,
    );
    return LayoutBuilder(
      builder: (_, bounds) {
        // Narrow split windows must keep a real drag surface and two full-size buttons.
        if (bounds.maxWidth < 248) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              namedSlider,
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                children: [minus, plus],
              ),
            ],
          );
        }
        final gap = SizedBox(width: compact ? 10 : 18);
        return Row(
          children: [
            minus,
            gap,
            Expanded(child: namedSlider),
            gap,
            plus,
          ],
        );
      },
    );
  }
}

class _SpeedPresetChip extends StatefulWidget {
  final double speed;
  final bool isSelected;
  final bool isCompact;
  final VoidCallback onTap;

  const _SpeedPresetChip({
    required this.speed,
    required this.isSelected,
    required this.isCompact,
    required this.onTap,
  });

  @override
  State<_SpeedPresetChip> createState() => _SpeedPresetChipState();
}

class _SpeedPresetChipState extends State<_SpeedPresetChip> {
  bool _isFocused = false;
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    final showHighlight = _isHovered || _isFocused;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Semantics(
      button: true,
      selected: widget.isSelected,
      inMutuallyExclusiveGroup: true,
      child: InkWell(
        onFocusChange: (v) => setState(() => _isFocused = v),
        onHover: (v) => setState(() => _isHovered = v),
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(6),
        child: AnimatedScale(
          scale: !reduceMotion && _isFocused ? 1.05 : 1.0,
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 150),
          curve: Curves.easeOut,
          child: AnimatedContainer(
            duration: reduceMotion
                ? Duration.zero
                : HotstarPlayerStyle.fastMotionDuration,
            constraints: BoxConstraints(
              minWidth: widget.isCompact ? 76 : 104,
              minHeight: 48,
            ),
            padding: EdgeInsets.symmetric(
              horizontal: 10,
              vertical: widget.isCompact ? 10 : 14,
            ),
            decoration: BoxDecoration(
              color: widget.isSelected
                  ? Theme.of(context).colorScheme.primary
                        .withValues(alpha: 0.22)
                  : (showHighlight
                        ? Colors.white.withValues(alpha: 0.12)
                        : Colors.white.withValues(alpha: 0.06)),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: _isFocused
                    ? Theme.of(context).colorScheme.primary
                    : Colors.transparent,
                width: 1.5,
              ),
              boxShadow: _isFocused
                  ? [
                      BoxShadow(
                        color: Theme.of(context).colorScheme.primary
                            .withValues(alpha: 0.25),
                        blurRadius: 8,
                        spreadRadius: 1,
                      ),
                    ]
                  : null,
            ),
            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  PlayerBottomSheets._formatSpeed(widget.speed),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  style: TextStyle(
                    color: widget.isSelected
                        ? HotstarPlayerStyle.primaryText
                        : HotstarPlayerStyle.secondaryText,
                    fontSize: widget.isCompact ? 13 : 15,
                    fontWeight: FontWeight.w800,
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

class _SpeedStepButton extends StatefulWidget {
  final IconData icon;
  final VoidCallback? onPressed;
  final bool compact;

  const _SpeedStepButton({
    required this.icon,
    required this.onPressed,
    required this.compact,
  });

  @override
  State<_SpeedStepButton> createState() => _SpeedStepButtonState();
}

class _SpeedStepButtonState extends State<_SpeedStepButton> {
  bool _isFocused = false;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (v) => setState(() => _isFocused = v),
      child: AnimatedScale(
        scale: !reduceMotion && _isFocused ? 1.08 : 1.0,
        duration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 150),
        curve: Curves.easeOut,
        child: IconButton(
          tooltip: widget.icon == Icons.add
              ? appText(
                  context,
                  english: 'Increase playback speed',
                  arabic: 'زيادة سرعة التشغيل',
                )
              : appText(
                  context,
                  english: 'Decrease playback speed',
                  arabic: 'تقليل سرعة التشغيل',
                ),
          onPressed: widget.onPressed,
          icon: Icon(widget.icon, size: widget.compact ? 20 : 24),
          color: HotstarPlayerStyle.primaryText,
          style: IconButton.styleFrom(
            backgroundColor: _isFocused
                ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.22)
                : Colors.white.withValues(alpha: 0.06),
            fixedSize: Size(widget.compact ? 42 : 56, widget.compact ? 42 : 56),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(widget.compact ? 10 : 14),
              side: BorderSide(
                color: _isFocused
                    ? Theme.of(context).colorScheme.primary
                    : Colors.transparent,
                width: 1.5,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
