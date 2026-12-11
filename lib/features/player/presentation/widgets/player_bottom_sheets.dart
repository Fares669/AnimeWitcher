import 'dart:async';

import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';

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
        if (invalidated != null && !trackingRoute) {
          trackingRoute = true;
          final rateRoute = ModalRoute.of(ctx);
          unawaited(
            invalidated.then((_) {
              // Remove only this dialog, even if another route is above it.
              if (rateRoute != null && rateRoute.isActive) {
                rateRoute.navigator?.removeRoute(rateRoute);
              }
            }),
          );
        }
        return StatefulBuilder(
          builder: (context, setState) {
            void setSpeed(double value) {
              if (!context.mounted || !value.isFinite) return;
              final next = value.clamp(minSpeed, sliderMax).toDouble();
              if ((next - selectedSpeed).abs() < 0.00001) return;
              setState(() => selectedSpeed = next);
              onSpeedSelected(next);
            }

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
                data: Theme.of(context).copyWith(
                  brightness: Brightness.dark,
                  colorScheme: ColorScheme.dark(
                    primary: Theme.of(context).colorScheme.primary,
                    surface: HotstarPlayerStyle.background,
                    onSurface: HotstarPlayerStyle.primaryText,
                  ),
                  chipTheme: ChipThemeData(
                    backgroundColor: Colors.white.withValues(alpha: 0.06),
                    selectedColor: Theme.of(context).colorScheme.primary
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
                            child: Text(
                              l10n.playbackSpeed,
                              style: TextStyle(
                                color: HotstarPlayerStyle.primaryText,
                                fontSize: isCompact ? 15 : 18,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: () => Navigator.pop(ctx),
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
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(height: isCompact ? 10 : 20),
                              Text(
                                _formatSpeed(selectedSpeed),
                                style: TextStyle(
                                  color: HotstarPlayerStyle.primaryText,
                                  fontSize: isCompact ? 23 : 28,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              SizedBox(height: isCompact ? 14 : 24),
                              Row(
                                children: [
                                  _speedStepButton(
                                    icon: Icons.remove,
                                    onPressed: selectedSpeed <= minSpeed + 0.00001
                                        ? null
                                        : () => setSpeed(selectedSpeed - 0.1),
                                    compact: isCompact,
                                  ),
                                  SizedBox(width: isCompact ? 10 : 18),
                                  Expanded(
                                    child: SliderTheme(
                                      data: SliderThemeData(
                                        trackHeight: isCompact ? 10 : 18,
                                        activeTrackColor: Theme.of(context)
                                            .colorScheme
                                            .primary,
                                        inactiveTrackColor: Theme.of(context)
                                            .colorScheme
                                            .primary
                                            .withValues(alpha: 0.20),
                                        thumbColor: Theme.of(context)
                                            .colorScheme
                                            .primary,
                                        overlayColor: Theme.of(context)
                                            .colorScheme
                                            .primary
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
                                  SizedBox(width: isCompact ? 10 : 18),
                                  _speedStepButton(
                                    icon: Icons.add,
                                    onPressed:
                                        selectedSpeed >= sliderMax - 0.00001
                                        ? null
                                        : () => setSpeed(selectedSpeed + 0.1),
                                    compact: isCompact,
                                  ),
                                ],
                              ),
                              SizedBox(height: isCompact ? 14 : 24),
                              Wrap(
                                alignment: WrapAlignment.center,
                                spacing: isCompact ? 7 : 10,
                                runSpacing: isCompact ? 7 : 10,
                                children: speeds.map((speed) {
                                  final isSelected =
                                      (selectedSpeed - speed).abs() < 0.01;
                                  return _SpeedPresetChip(
                                    speed: speed,
                                    isSelected: isSelected,
                                    isCompact: isCompact,
                                    onTap: () => setSpeed(speed),
                                  );
                                }).toList(),
                              ),
                            ],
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

  static Widget _speedStepButton({
    required IconData icon,
    required VoidCallback? onPressed,
    bool compact = false,
  }) {
    return _SpeedStepButton(icon: icon, onPressed: onPressed, compact: compact);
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
              ? 'زيادة سرعة التشغيل'
              : 'تقليل سرعة التشغيل',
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
