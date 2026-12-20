/// The actions that sit over the banner on a desktop details page.
///
/// One filled pill carries the thing a viewer came to do — start the episode
/// they are up to — and everything else is a glass capsule beside it, so the
/// row reads as one action and a set of options rather than a wall of equal
/// buttons.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../shared/widgets/apple_liquid_glass.dart';
import '../../../../shared/widgets/card_flight.dart';
import '../details_controller.dart';
import 'details_layout_widgets.dart';

/// Height shared by every control in the row, so they sit on one line.
const double kDetailsHeroActionHeight = 46;

/// Bare report flag over the Details header, separate from the glass actions.
SizedBox buildDetailsTopReportButton({
  required String tooltip,
  required Color foregroundColor,
  required VoidCallback onPressed,
}) => SizedBox.square(
  dimension: 46,
  child: IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    style: IconButton.styleFrom(
      backgroundColor: Colors.transparent,
      foregroundColor: foregroundColor,
      padding: EdgeInsets.zero,
    ),
    icon: Icon(
      Icons.flag_outlined,
      size: 24,
      color: foregroundColor,
      shadows: const <Shadow>[Shadow(color: Color(0x66000000), blurRadius: 6)],
    ),
  ),
);

/// What the glass falls back to where the system has none of its own.
///
/// The pill and the round buttons beside it were reaching for different
/// colours — a pale surface tint against a dark one — so the row read as two
/// kinds of control rather than one. Dark and translucent, so the artwork
/// behind carries the colour.
const Color kDetailsHeroGlassFallback = Color(0x73000000);

const _membershipLabelStyle = TextStyle(
  fontSize: 14.0,
  fontWeight: FontWeight.w500,
);
const _membershipPadding = 7.0;
const _membershipIconWidth = 18.0;
const _membershipIconGap = 3.0;
const kDetailsHeroPillTrailingSize = 18.0;
const _membershipWidthWithoutTrailing =
    2 * _membershipPadding + _membershipIconWidth + _membershipIconGap + 2;
const _membershipTrailingSpace =
    kDetailsHeroPillTrailingSize + _membershipIconGap;

final Map<Object, double> _membershipLabelWidthCache = <Object, double>{};
final RegExp _membershipWhitespace = RegExp(r'\s+');

double _membershipLabelWidth(BuildContext context, String text) {
  final style = DefaultTextStyle.of(context).style.merge(_membershipLabelStyle);
  final locale = Localizations.maybeLocaleOf(context);
  final direction = Directionality.of(context);
  final scaler = MediaQuery.textScalerOf(context);
  final cacheKey = (
    text,
    locale,
    direction,
    scaler,
    style.fontFamily,
    style.fontSize,
    style.fontWeight,
    style.letterSpacing,
    style.height,
  );
  final cached = _membershipLabelWidthCache[cacheKey];
  if (cached != null) return cached;
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    locale: locale,
    textDirection: direction,
    textScaler: scaler,
  )..layout();
  final width = painter.maxIntrinsicWidth.ceilToDouble();
  painter.dispose();
  if (_membershipLabelWidthCache.length >= 64) {
    _membershipLabelWidthCache.remove(_membershipLabelWidthCache.keys.first);
  }
  _membershipLabelWidthCache[cacheKey] = width;
  return width;
}

double _longestMembershipWordWidth(BuildContext context, List<String> labels) {
  final words = <String>{
    for (final label in labels)
      for (final word in label.split(_membershipWhitespace))
        if (word.isNotEmpty) word,
  };
  if (words.isEmpty) return 0;
  return _membershipLabelWidth(context, words.join('\n'));
}

/// Keep the list and utility actions on one line when there is room.
class DetailsHeroActionRow extends StatelessWidget {
  const DetailsHeroActionRow({
    super.key,
    required this.children,
    this.readablePrimaryLabels = const [],
  });

  final List<Widget> children;

  /// States that share one primary pill width. Empty retains compact ellipsis.
  final List<String> readablePrimaryLabels;

  Widget _readableRow(BuildContext context, double width) {
    final fullLabelPrimaryWidth =
        _membershipLabelWidth(context, readablePrimaryLabels.join('\n')) +
        _membershipWidthWithoutTrailing;
    final preferredPrimaryWidth =
        fullLabelPrimaryWidth + _membershipTrailingSpace;
    final minimumPrimaryWidth = math.max(
      96.0,
      _longestMembershipWordWidth(context, readablePrimaryLabels) +
          _membershipWidthWithoutTrailing,
    );

    const minTarget = 44.0;
    const minGap = 4.0;
    final count = children.length - 1;
    if (width < minimumPrimaryWidth + count * (minTarget + minGap)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: math.min(width, preferredPrimaryWidth),
            child: children.first,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: children.skip(1).toList(growable: false),
          ),
        ],
      );
    }

    final iconWidth =
        width <
            preferredPrimaryWidth + count * (kDetailsHeroActionHeight + minGap)
        ? minTarget
        : kDetailsHeroActionHeight;
    final primaryWidth = math.min(
      preferredPrimaryWidth,
      width - count * (iconWidth + minGap),
    );
    final gap = ((width - primaryWidth - count * iconWidth) / count).clamp(
      minGap,
      12.0,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: primaryWidth, child: children.first),
        for (final action in children.skip(1)) ...[
          SizedBox(width: gap),
          SizedBox(width: iconWidth, child: action),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (children.isEmpty) return const SizedBox.shrink();
      if (children.length == 1) return children.first;
      final count = children.length - 1;
      final width = constraints.maxWidth;
      if (width.isFinite && readablePrimaryLabels.isNotEmpty) {
        return _readableRow(context, width);
      }
      const minTarget = 44.0;
      const minGap = 4.0;
      final minWidth = children.length * minTarget + count * minGap;
      if (!width.isFinite || width < minWidth) {
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i != 0) const SizedBox(width: minGap),
                children[i],
              ],
            ],
          ),
        );
      }

      final iconWidth =
          width >= kDetailsHeroActionHeight * count + count * minGap + 64
          ? kDetailsHeroActionHeight
          : minTarget;
      final gap = ((width - count * iconWidth - 128) / count).clamp(
        minGap,
        12.0,
      );
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: children.first),
          for (final action in children.skip(1)) ...[
            SizedBox(width: gap),
            SizedBox(width: iconWidth, child: action),
          ],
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
}) => CardFlightSource(
  child: Semantics(
    button: true,
    enabled: onTap != null,
    label: label,
    child: Material(
      key: materialKey,
      color: onTap != null ? background : background.withValues(alpha: 0.38),
      borderRadius: BorderRadius.circular(kDetailsHeroActionHeight / 2),
      clipBehavior: Clip.antiAlias,
      child: Builder(
        builder: (context) => InkWell(
          onTap: onTap == null
              ? null
              : () => CardFlight.run(context, onTap, identity: materialKey),
          child: SizedBox(
            height: kDetailsHeroActionHeight,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22),
              // The full caption already names the button. Keep InkWell's
              // focus and activation semantics, not a second copy of the text.
              child: ExcludeSemantics(child: child),
            ),
          ),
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
    this.readableLabel = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool readableLabel;

  /// Fills the glyph and tints it, the way a chosen row in a menu is marked.
  final bool selected;

  final Widget? trailing;
  final String? tooltip;

  /// The glass fill to use where the system draws none of its own.
  final Color? fallbackColor;

  Color _foreground(ThemeData theme, Color surface) {
    final colors = theme.colorScheme;
    if (!selected) return colors.onSurface;
    if (!readableLabel) return colors.primary;
    // As with other unfilled actions, use darker amber ink on a light theme.
    // Fall back to the theme's neutral ink if a custom accent is too dim.
    final accent = theme.brightness == Brightness.light
        ? colors.onPrimaryFixedVariant
        : colors.primary;
    final bg = Color.alphaBlend(surface, theme.scaffoldBackgroundColor);
    final a = accent.computeLuminance();
    final b = bg.computeLuminance();
    return (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05) >= 4.5
        ? accent
        : colors.onSurface;
  }

  Widget _buildReadableLabel(Color foreground, {required bool showTrailing}) =>
      ConstrainedBox(
        constraints: const BoxConstraints(minHeight: kDetailsHeroActionHeight),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: _membershipPadding,
            vertical: 6,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: _membershipIconWidth, color: foreground),
              const SizedBox(width: _membershipIconGap),
              Flexible(
                child: Text(
                  label,
                  style: _membershipLabelStyle.copyWith(color: foreground),
                ),
              ),
              if (showTrailing) ...[
                const SizedBox(width: _membershipIconGap),
                IconTheme(
                  data: IconThemeData(color: foreground),
                  child: trailing!,
                ),
              ],
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final surface = fallbackColor ?? kDetailsHeroGlassFallback;
    final foreground = _foreground(theme, surface);

    final pill = AppleLiquidGlassSurface(
      borderRadius: BorderRadius.circular(kDetailsHeroActionHeight / 2),
      interactive: onPressed != null,
      // Five of these sit side by side on the hero and each blur is its own
      // per-frame layer. The fill is 45% black over a hero that is already
      // scrimmed, so it carries the look without one.
      fallbackBlur: false,
      fallbackColor: surface,
      fallbackBorder: BorderSide(
        color: colors.onSurfaceVariant.withValues(alpha: 0.12),
      ),
      child: SizedBox(
        height: readableLabel ? null : kDetailsHeroActionHeight,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            if (readableLabel) {
              final showTrailing =
                  trailing != null &&
                  width >=
                      _membershipLabelWidth(context, label) +
                          _membershipWidthWithoutTrailing +
                          _membershipTrailingSpace;
              return _buildReadableLabel(
                foreground,
                showTrailing: showTrailing,
              );
            }
            if (width < 64) {
              return Semantics(
                label: label,
                child: SizedBox.square(
                  dimension: kDetailsHeroActionHeight,
                  child: Icon(icon, size: 19, color: foreground),
                ),
              );
            }
            final showTrailing = trailing != null && width >= 120;
            final compact = width < 150;
            return Padding(
              padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 16),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 19, color: foreground),
                  SizedBox(width: compact ? 4 : 8),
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
                  if (showTrailing) ...[const SizedBox(width: 4), trailing!],
                ],
              ),
            );
          },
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
  final VoidCallback? onPressed;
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
        interactive: onPressed != null,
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
