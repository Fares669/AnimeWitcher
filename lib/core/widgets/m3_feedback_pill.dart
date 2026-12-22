import 'dart:ui';

import 'package:flutter/material.dart';

import '../services/notification_service.dart';

/// The shared Title copied surface for transient messages and inline states.
class M3FeedbackPill extends StatelessWidget {
  const M3FeedbackPill({
    super.key,
    required this.message,
    this.title,
    this.type = ToastType.info,
    this.icon,
    this.leading,
    this.trailing,
    this.blurBackdrop = true,
    this.announce = false,
    this.badgeAnimation,
  });

  final String message;
  final String? title;
  final ToastType type;
  final IconData? icon;
  final Widget? leading;
  final Widget? trailing;

  /// Use an opaque treatment for notices that stay visible on a page.
  final bool blurBackdrop;
  final bool announce;
  final Animation<double>? badgeAnimation;

  static const double radius = 999;
  static const double maxWidth = 360;

  static Color badgeColorOf(ThemeData theme, ToastType type) => switch (type) {
    ToastType.success => const Color(0xFF81C784),
    ToastType.error => const Color(0xFFEF5350),
    ToastType.warning => const Color(0xFFFFC46B),
    ToastType.info || ToastType.progress => theme.colorScheme.primary,
  };

  IconData get _badgeIcon =>
      icon ??
      switch (type) {
        ToastType.success => Icons.check_rounded,
        ToastType.error => Icons.close_rounded,
        ToastType.warning => Icons.warning_amber_rounded,
        ToastType.info => Icons.info_rounded,
        ToastType.progress => Icons.sync_rounded,
      };

  Widget _buildBadge(ThemeData theme, {required bool reduceMotion}) {
    if (leading case final leading?) return leading;

    final badgeColor = badgeColorOf(theme, type);
    final onBadge = type == ToastType.error
        ? Colors.white
        : const Color(0xFF1B1B1F);
    return ExcludeSemantics(
      child: Container(
        width: 28,
        height: 28,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: badgeColor,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: badgeColor.withValues(alpha: 0.35),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: type == ToastType.progress && icon == null && !reduceMotion
            ? RepaintBoundary(
                child: SizedBox.square(
                  dimension: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: onBadge,
                  ),
                ),
              )
            : Icon(_badgeIcon, size: 17, color: onBadge),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final surfaceColor = isDark
        ? (blurBackdrop ? const Color(0xE61C1C1E) : const Color(0xFF1C1C1E))
        : theme.colorScheme.surfaceContainerHigh.withValues(
            alpha: blurBackdrop ? 0.92 : 1,
          );
    final borderColor = isDark
        ? const Color(0x33FFFFFF)
        : theme.colorScheme.outlineVariant.withValues(alpha: 0.40);
    final textColor = isDark
        ? const Color(0xFFF5F5F7)
        : theme.colorScheme.onSurface;
    final subtitleColor = isDark
        ? const Color(0xFFCAC4D0)
        : theme.colorScheme.onSurfaceVariant;
    final scaledUp = MediaQuery.textScalerOf(context).scale(14) > 20;
    final generousText =
        !blurBackdrop ||
        scaledUp ||
        type == ToastType.error ||
        type == ToastType.warning;
    final corner = BorderRadius.circular(generousText ? 28 : radius);
    final badge = _buildBadge(
      theme,
      reduceMotion: MediaQuery.disableAnimationsOf(context),
    );
    final animatedBadge = badgeAnimation == null
        ? badge
        : ScaleTransition(scale: badgeAnimation!, child: badge);
    final text = Semantics(
      liveRegion: announce,
      container: announce,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title case final title? when title.isNotEmpty) ...[
            Text(
              title,
              maxLines: !blurBackdrop ? null : (generousText ? 2 : 1),
              overflow: blurBackdrop ? TextOverflow.ellipsis : null,
              style: TextStyle(
                color: textColor,
                fontSize: 14,
                fontWeight: FontWeight.w600,
                height: 1.2,
              ),
            ),
            const SizedBox(height: 2),
          ],
          Text(
            message,
            maxLines: !blurBackdrop ? null : (generousText ? 3 : 2),
            overflow: blurBackdrop ? TextOverflow.ellipsis : null,
            style: title?.isNotEmpty == true
                ? TextStyle(
                    color: subtitleColor,
                    fontSize: 12,
                    fontWeight: FontWeight.w400,
                    height: 1.2,
                  )
                : TextStyle(
                    color: textColor,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    height: 1.25,
                  ),
          ),
        ],
      ),
    );
    final action = trailing;
    final stackedAction = scaledUp || MediaQuery.sizeOf(context).width < 300;
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        animatedBadge,
        const SizedBox(width: 12),
        Flexible(child: text),
        if (action != null && !stackedAction) ...[
          const SizedBox(width: 8),
          Flexible(child: action),
        ],
      ],
    );
    final content = Container(
      constraints: const BoxConstraints(minWidth: 160, maxWidth: maxWidth),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: corner,
        border: Border.all(color: borderColor, width: 1),
        gradient: isDark
            ? const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x22FFFFFF), Color(0x00000000)],
                stops: [0.0, 0.35],
              )
            : null,
      ),
      padding: const EdgeInsetsDirectional.fromSTEB(10, 10, 16, 10),
      child: action != null && stackedAction
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [row, const SizedBox(height: 4), action],
            )
          : row,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: corner,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.40 : 0.15),
            blurRadius: 18,
            spreadRadius: 0,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: corner,
        child: blurBackdrop
            ? BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                child: content,
              )
            : content,
      ),
    );
  }
}
