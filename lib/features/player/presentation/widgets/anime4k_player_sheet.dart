import 'package:flutter/material.dart';

import 'package:animewitcher/core/utils/localized_text.dart';

import '../../data/adaptive_line_source.dart';
import '../../data/anime4k.dart';
import '../upscaling_labels.dart';
import 'hotstar_player_style.dart';
import 'player_ltr.dart';

typedef _EnhancementChoice = ({
  Anime4kMode? mode,
  AdaptiveLines? lines,
});

/// Original in-player Anime4K mode list, plus independent line strength.
/// Shader folders, network sizes and the comparison still live in settings.
class Anime4kPlayerSheet {
  const Anime4kPlayerSheet._();

  static Future<void> show({
    required BuildContext context,
    required Anime4kMode currentMode,
    required ValueChanged<Anime4kMode> onModeSelected,
    AdaptiveLines? lineStrength,
    ValueChanged<AdaptiveLines>? onLineStrengthSelected,
  }) async {
    var closing = false;
    final choice = await showPlayerDialog<_EnhancementChoice>(
      context: context,
      builder: (ctx) {
        void finish([_EnhancementChoice? result]) {
          // A queued activation from the outgoing or covered sheet must
          // not change settings or pop the route that took its place.
          if (closing || !ctx.mounted || ModalRoute.of(ctx)?.isCurrent != true) {
            return;
          }
          closing = true;
          Navigator.of(ctx).pop<_EnhancementChoice>(result);
        }

        final size = MediaQuery.sizeOf(ctx);
        final compact = size.shortestSide < 600;
        final maxWidth = compact
            ? (size.width - 32).clamp(260.0, 340.0).toDouble()
            : 360.0;
        return HotstarPlayerStyle.dialogFrame(
          compact: compact,
          radius: compact ? 14 : 16,
          size: Size(maxWidth, size.height * 0.8),
          body: Directionality(
            textDirection: TextDirection.rtl,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: 18,
                      end: 6,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Semantics(
                            header: true,
                            child: const Text(
                              'ANIME4K',
                              style: TextStyle(
                                color: HotstarPlayerStyle.secondaryText,
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 1.2,
                              ),
                            ),
                          ),
                        ),
                        IconButton(
                          constraints: const BoxConstraints(
                            minWidth: 48,
                            minHeight: 48,
                          ),
                          visualDensity: VisualDensity.standard,
                          tooltip: MaterialLocalizations.of(ctx)
                              .closeButtonTooltip,
                          onPressed: finish,
                          icon: const Icon(Icons.close_rounded),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
                            child: Text(
                              currentMode == Anime4kMode.off &&
                                      lineStrength != null &&
                                      lineStrength != AdaptiveLines.off
                                  ? appText(
                                      ctx,
                                      english: 'Anime4K is off. Independent line darkening is on.',
                                      arabic: 'Anime4K متوقف. تدكين الخطوط مفعّل بشكل مستقل.',
                                    )
                                  : anime4kModeHint(ctx, currentMode),
                              style: const TextStyle(
                                color: HotstarPlayerStyle.secondaryText,
                                fontSize: 12,
                                height: 1.35,
                              ),
                            ),
                          ),
                          Semantics(
                            label: appText(
                              ctx,
                              english: 'Modes',
                              arabic: 'الأوضاع',
                            ),
                            container: true,
                            explicitChildNodes: true,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final value in Anime4kMode.values)
                                  _ModeRow(
                                    label: value == Anime4kMode.off
                                        ? appText(
                                            ctx,
                                            english: 'Off',
                                            arabic: 'إيقاف',
                                          )
                                        : '${appText(ctx, english: 'Mode', arabic: 'النمط')} ${value.label}',
                                    selected: currentMode == value,
                                    onTap: () =>
                                        finish((mode: value, lines: null)),
                                  ),
                              ],
                            ),
                          ),
                          if (lineStrength != null &&
                              onLineStrengthSelected != null)
                            Semantics(
                              label: adaptiveLineTitle(ctx),
                              container: true,
                              explicitChildNodes: true,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  ExcludeSemantics(
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        18,
                                        12,
                                        18,
                                        4,
                                      ),
                                      child: Align(
                                        alignment:
                                            AlignmentDirectional.centerStart,
                                        child: Text(
                                          adaptiveLineTitle(ctx),
                                          style: const TextStyle(
                                            color: HotstarPlayerStyle
                                                .secondaryText,
                                            fontSize: 12,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  for (final level in AdaptiveLines.values)
                                    _ModeRow(
                                      label: level.label(ctx),
                                      selected: level == lineStrength,
                                      onTap: () =>
                                          finish((mode: null, lines: level)),
                                    ),
                                ],
                              ),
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
    // The chosen handler can present another page. Deliver the result only
    // after this dialog has popped itself, never pop after that callback.
    if (!context.mounted || choice == null) return;
    if (choice.mode case final mode?) {
      onModeSelected(mode);
    } else if (choice.lines case final lines?) {
      onLineStrengthSelected?.call(lines);
    }
  }
}

/// One row of the list, highlighted when it is the running mode.
class _ModeRow extends StatelessWidget {
  const _ModeRow({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final font = Theme.of(context).textTheme.labelLarge;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      child: Material(
        color: selected
            ? Colors.white.withValues(alpha: 0.08)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: Semantics(
          selected: selected,
          button: true,
          inMutuallyExclusiveGroup: true,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: selected
                      ? Colors.white.withValues(alpha: 0.18)
                      : Colors.transparent,
                ),
              ),
              child: Row(
                textDirection: TextDirection.rtl,
                children: [
                  Expanded(
                    child: Text(
                      label,
                      textAlign: TextAlign.start,
                      textDirection: TextDirection.rtl,
                      style: TextStyle(
                        color: HotstarPlayerStyle.primaryText,
                        fontFamily: font?.fontFamily,
                        fontFamilyFallback: font?.fontFamilyFallback,
                        fontSize: 14,
                        fontWeight: selected
                            ? FontWeight.w800
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                  if (selected)
                    const Padding(
                      padding: EdgeInsets.only(right: 8),
                      child: Icon(
                        Icons.check_rounded,
                        size: 18,
                        color: HotstarPlayerStyle.primaryText,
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

/// What each mode is for, in one line.
String anime4kModeHint(BuildContext context, Anime4kMode mode) {
  return switch (mode) {
    Anime4kMode.off => appText(
      context,
      english: 'The picture is left as the source made it.',
      arabic: 'تُترك الصورة كما هي من المصدر.',
    ),
    Anime4kMode.a => appText(
      context,
      english: 'Restore + upscale. The best all-rounder for most anime.',
      arabic: 'ترميم للصورة، مع التكبير عند الحاجة. مناسب لأغلب الأنميات.',
    ),
    Anime4kMode.b => appText(
      context,
      english: 'Softer restore. Kinder to compressed or noisy sources.',
      arabic: 'ترميم أخف. ألطف مع المصادر المضغوطة أو المشوّشة.',
    ),
    Anime4kMode.c => appText(
      context,
      english: 'Denoise while upscaling, for sources already clean.',
      arabic: 'إزالة تشويش مع التكبير، للمصادر النظيفة أصلًا.',
    ),
    Anime4kMode.aa => appText(
      context,
      english: 'Mode A may add a restore after upscaling, depending on model size and display resolution.',
      arabic:
          'ترميم A. قد تُضاف تمريرة بعد التكبير، حسب حجم النموذج ودقة العرض.',
    ),
    Anime4kMode.bb => appText(
      context,
      english: 'A second soft restore may follow upscaling, depending on model size and display resolution.',
      arabic:
          'ترميم أخف. قد تُضاف تمريرة بعد التكبير، حسب حجم النموذج ودقة العرض.',
    ),
    Anime4kMode.ca => appText(
      context,
      english: 'Mode C followed by a restore pass.',
      arabic: 'النمط C يتبعه ترميم.',
    ),
  };
}
