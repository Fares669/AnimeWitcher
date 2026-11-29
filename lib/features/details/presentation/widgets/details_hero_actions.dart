/// The actions that sit over the banner on a desktop details page.
///
/// One filled pill carries the thing a viewer came to do — start the episode
/// they are up to — and everything else is a glass capsule beside it, so the
/// row reads as one action and a set of options rather than a wall of equal
/// buttons.
library;

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../shared/widgets/apple_liquid_glass.dart';
import '../details_controller.dart';
import 'details_layout_widgets.dart';

/// Height shared by every control in the row, so they sit on one line.
const double kDetailsHeroActionHeight = 46;

/// What the glass falls back to where the system has none of its own.
///
/// The pill and the round buttons beside it were reaching for different
/// colours — a pale surface tint against a dark one — so the row read as two
/// kinds of control rather than one. Dark and translucent, so the artwork
/// behind carries the colour.
const Color kDetailsHeroGlassFallback = Color(0x73000000);

/// Keep utility buttons together when the list pill cannot fit beside them.
class DetailsHeroActionRow extends StatelessWidget {
  const DetailsHeroActionRow({super.key, required this.children});

  final List<Widget> children;

  Widget _wrap(List<Widget> widgets, {double spacing = 12}) => Wrap(
    spacing: spacing,
    runSpacing: 12,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: widgets,
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth >= 410 || children.length < 5) {
        return _wrap(children);
      }
      final utilities = children.sublist(1);
      final inlineSpacing =
          (constraints.maxWidth - utilities.length * kDetailsHeroActionHeight) /
          (utilities.length - 1);
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          children.first,
          const SizedBox(height: 12),
          _wrap(utilities, spacing: inlineSpacing.clamp(0.0, 12.0).toDouble()),
        ],
      );
    },
  );
}

/// The filled frame shared by the play and read actions.
Widget buildDetailsHeroPrimaryPill({
  required String label,
  required Color background,
  required VoidCallback? onTap,
  required Widget child,
  Key? materialKey,
}) => Semantics(
  button: true,
  label: label,
  child: Material(
    key: materialKey,
    color: onTap != null ? background : background.withValues(alpha: 0.38),
    borderRadius: BorderRadius.circular(kDetailsHeroActionHeight / 2),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: SizedBox(
        height: kDetailsHeroActionHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 22),
          child: child,
        ),
      ),
    ),
  ),
);

/// The filled pill that starts playback.
class DetailsHeroPlayPill extends ConsumerWidget {
  const DetailsHeroPlayPill({
    super.key,
    required this.item,
    required this.details,
    required this.itemUrl,
  });

  final MultimediaItem item;
  final MultimediaItem? details;
  final String itemUrl;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isLaunching = ref.watch(
      detailsControllerProvider(itemUrl).select((s) => s.isLaunching),
    );
    final ready =
        details != null &&
        (details!.episodes?.isNotEmpty ?? false) &&
        !isLaunching;

    final label = detailsPlayActionLabel(
      context,
      ref,
      item: item,
      itemUrl: itemUrl,
    );

    final colors = Theme.of(context).colorScheme;
    final foreground = colors.onPrimary;

    return buildDetailsHeroPrimaryPill(
      label: label,
      background: colors.primary,
      onTap: ready
          ? () => ref
                .read(detailsControllerProvider(itemUrl).notifier)
                .handlePlayPress(context, details!)
          : null,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isLaunching)
            SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: foreground,
              ),
            )
          else
            Icon(Icons.play_arrow_rounded, size: 24, color: foreground),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: foreground,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A glass capsule carrying a label, for the options beside the play pill.
///
/// [trailing] is for a control that opens something — a chevron on a menu —
/// so the capsule says whether it acts or offers a choice.
class DetailsHeroPill extends StatelessWidget {
  const DetailsHeroPill({
    super.key,
    required this.label,
    required this.icon,
    this.onPressed,
    this.selected = false,
    this.trailing,
    this.tooltip,
    this.fallbackColor,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;

  /// Fills the glyph and tints it, the way a chosen row in a menu is marked.
  final bool selected;

  final Widget? trailing;
  final String? tooltip;

  /// The glass fill to use where the system draws none of its own.
  final Color? fallbackColor;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final foreground = selected ? colors.primary : colors.onSurface;

    final pill = AppleLiquidGlassSurface(
      borderRadius: BorderRadius.circular(kDetailsHeroActionHeight / 2),
      interactive: onPressed != null,
      // Five of these sit side by side on the hero and each blur is its own
      // per-frame layer. The fill is 45% black over a hero that is already
      // scrimmed, so it carries the look without one.
      fallbackBlur: false,
      fallbackColor: fallbackColor ?? kDetailsHeroGlassFallback,
      fallbackBorder: BorderSide(
        color: colors.onSurfaceVariant.withValues(alpha: 0.12),
      ),
      child: SizedBox(
        height: kDetailsHeroActionHeight,
        child: Padding(
          padding: EdgeInsets.only(left: 18, right: trailing == null ? 18 : 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 19, color: foreground),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: foreground,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: 4), trailing!],
            ],
          ),
        ),
      ),
    );

    final tapped = onPressed == null
        ? pill
        : Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(kDetailsHeroActionHeight / 2),
            clipBehavior: Clip.antiAlias,
            child: InkWell(onTap: onPressed, child: pill),
          );

    if (tooltip == null) return tapped;
    return Tooltip(message: tooltip!, child: tapped);
  }
}

/// A round glass button for the hero row, for actions with no label.
///
/// Each stands on its own rather than sharing a capsule: they do unrelated
/// things, and a viewer reaching for one of them is not choosing from a set.
class DetailsHeroIconButton extends StatelessWidget {
  const DetailsHeroIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.foregroundColor,
    this.fallbackColor,
    this.ratingCaption,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final Color? foregroundColor;
  final Color? fallbackColor;

  /// Optional compact score drawn directly under the star inside the same
  /// round action, e.g. 8/10. Other hero actions remain icon-only.
  final String? ratingCaption;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: AppleLiquidGlassSurface(
        borderRadius: BorderRadius.circular(kDetailsHeroActionHeight / 2),
        interactive: true,
        fallbackBlur: false,
        fallbackColor: fallbackColor ?? kDetailsHeroGlassFallback,
        fallbackBorder: BorderSide(
          color: colors.onSurfaceVariant.withValues(alpha: 0.12),
        ),
        child: Material(
          color: Colors.transparent,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: SizedBox.square(
              dimension: kDetailsHeroActionHeight,
              child: ratingCaption == null
                  ? Icon(
                      icon,
                      size: 21,
                      color: foregroundColor ?? colors.onSurface,
                    )
                  : Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          icon,
                          size: 19,
                          color: foregroundColor ?? colors.onSurface,
                        ),
                        const SizedBox(height: 1),
                        Text(
                          ratingCaption!,
                          textDirection: TextDirection.ltr,
                          style: TextStyle(
                            color: foregroundColor ?? colors.onSurface,
                            fontSize: 9,
                            fontWeight: FontWeight.w800,
                            height: 1,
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
