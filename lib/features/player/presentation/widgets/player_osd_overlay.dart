import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show Bidi;

import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/app_back_button.dart';
import '../player_gesture_handler.dart';
import 'hotstar_edge_rail.dart';

/// Rebuilds only when [PlayerGestureHandler] notifies (OSD/volume state).
/// Use this instead of listening to the handler in the full controls to avoid
/// rebuilding the entire player UI on every OSD change.
class PlayerOSDVolumeOverlay extends ConsumerWidget {
  const PlayerOSDVolumeOverlay({
    super.key,
    required this.getDuration,
    required this.formatDuration,
    this.inlinePortrait = false,
  });

  final bool inlinePortrait;
  final Duration Function() getDuration;
  final String Function(Duration) formatDuration;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final seek = ref.watch(
      playerGestureHandlerProvider.select((state) {
        final target = state.swipeSeekValue;
        if (target == null) return null;
        final delta = target - (state.swipeSeekStartValue ?? target);
        // Keep the millisecond target in the gesture handler for the seek.
        // This label displays only whole seconds and the original sign.
        return (
          targetSeconds: target.inSeconds,
          deltaSeconds: delta.abs().inSeconds,
          negative: delta.isNegative,
        );
      }),
    );

    if (seek != null) {
      final size = MediaQuery.sizeOf(context);
      final seekFontSize = size.shortestSide < 600 ? 24.0 : 32.0;
      final target = formatDuration(Duration(seconds: seek.targetSeconds));
      final delta = formatDuration(Duration(seconds: seek.deltaSeconds));
      final sign = seek.negative ? '-' : '+';
      final isEnglish = appUsesEnglish(context);
      final direction = seek.negative
          ? appText(context, english: 'Back', arabic: 'رجوع')
          : appText(context, english: 'Forward', arabic: 'تقديم');
      final separator = isEnglish ? ',' : '،';
      final safe = MediaQuery.viewPaddingOf(context);
      // The clock is an indivisible numeric unit. Respect the viewer's text
      // size until the full target and signed delta would exceed the safe area.
      return IgnorePointer(
        child: Padding(
          padding:
              safe + const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Center(
            key: const ValueKey('swipe-seek-target'),
            child: Semantics(
              container: true,
              excludeSemantics: true,
              textDirection: isEnglish ? TextDirection.ltr : TextDirection.rtl,
              label: appText(
                context,
                english: 'Playback position',
                arabic: 'موضع التشغيل',
              ),
              value: seek.deltaSeconds == 0
                  ? target
                  : '$target$separator $direction $delta',
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: .72),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '$target [$sign$delta]',
                      maxLines: 1,
                      textDirection: TextDirection.ltr,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: seekFontSize,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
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

    final state = ref.watch(playerGestureHandlerProvider);
    final handler = ref.read(playerGestureHandlerProvider.notifier);
    return Stack(
      children: [
        PlayerOsdOverlay(
          inlinePortrait: inlinePortrait,
          showOSD: state.showOSD,
          osdValue: state.osdValue,
          osdLabel: state.osdLabel,
          osdIcon: state.osdIcon,
          osdAlignment: state.osdAlignment,
          supportsVolumeBoost: handler.supportsVolumeBoost,
        ),
      ],
    );
  }
}

class PlayerOsdOverlay extends StatelessWidget {
  final bool inlinePortrait;
  final bool showOSD;
  final double? osdValue;
  final String osdLabel;
  final IconData osdIcon;
  final Alignment osdAlignment;
  final bool supportsVolumeBoost;

  const PlayerOsdOverlay({
    super.key,
    this.inlinePortrait = false,
    required this.showOSD,
    required this.osdValue,
    required this.osdLabel,
    required this.osdIcon,
    required this.osdAlignment,
    required this.supportsVolumeBoost,
  });

  @override
  Widget build(BuildContext context) {
    if (!showOSD) return const SizedBox.shrink();
    final safe = MediaQuery.viewPaddingOf(context);
    final isBrightness = osdLabel == 'Brightness' || osdLabel == 'Auto';
    final value = osdValue;

    if (value != null) {
      final level = value.isFinite
          ? value
                .clamp(0, isBrightness || !supportsVolumeBoost ? 1 : 2)
                .toDouble()
          : 0.0;
      // The player shell stays physically LTR; spoken copy follows the app.
      final isEnglish = appUsesEnglish(context);
      final label = isEnglish
          ? (isBrightness ? 'Brightness level' : 'Volume level')
          : (isBrightness ? 'مستوى السطوع' : 'مستوى الصوت');
      // Inline rails share the header's physical edges. Keep them between
      // the header and the bottom clock/gear row, never over the buttons.
      final edge = inlinePortrait ? AppBackButton.artworkInset : 42.0;
      return IgnorePointer(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            math.max(edge, safe.left),
            inlinePortrait ? math.max(kToolbarHeight, safe.top) : safe.top,
            math.max(edge, safe.right),
            inlinePortrait ? math.max(68.0, safe.bottom) : safe.bottom,
          ),
          child: Align(
            alignment: isBrightness
                ? Alignment.centerRight
                : Alignment.centerLeft,
            child: Semantics(
              label: label,
              value: '${(level * 100).round()}%',
              textDirection: isEnglish ? TextDirection.ltr : TextDirection.rtl,
              child: ExcludeSemantics(
                // Keep live level paints off the stationary controls. The
                // layer is only as large as the rail and leaves with it.
                child: RepaintBoundary(
                  child: HotstarEdgeRail(
                    inlinePortrait: inlinePortrait,
                    icon: osdIcon,
                    value: level,
                    label: osdLabel,
                    isBoosted: !isBrightness && level > 1,
                    supportsVolumeBoost: supportsVolumeBoost,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return IgnorePointer(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          math.max(24, safe.left),
          math.max(32, safe.top),
          math.max(24, safe.right),
          math.max(32, safe.bottom),
        ),
        child: Align(
          alignment: osdAlignment,
          child: Semantics(
            liveRegion: true,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.8),
                borderRadius: BorderRadius.circular(30),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(osdIcon, color: Colors.white, size: 24),
                  const SizedBox(width: 12),
                  Flexible(
                    child: LayoutBuilder(
                      builder: (context, bounds) => FittedBox(
                        fit: BoxFit.scaleDown,
                        // Wrap at the available width first. Only fit the
                        // text down if the short player would clip its end.
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: bounds.maxWidth,
                          ),
                          child: Text(
                            osdLabel,
                            textDirection: Bidi.startsWithRtl(osdLabel)
                                ? TextDirection.rtl
                                : TextDirection.ltr,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
