import 'package:flutter/material.dart';

import '../../../../core/utils/layout_constants.dart';
import '../../../../core/utils/responsive_breakpoints.dart';
import '../../../../l10n/generated/app_localizations.dart';

/// Home rail header: title on the start edge (right in Arabic) and the
/// action — usually [HomeViewAllButton] — on the end edge (left).
class HomeSectionHeader extends StatelessWidget {
  const HomeSectionHeader({
    super.key,
    required this.title,
    this.action,
    this.showAccent = true,
    this.middle,
    this.topPadding,
    this.bottomPadding = LayoutConstants.spacingSm,
  });

  final String title;
  final Widget? action;
  final bool showAccent;
  final List<Widget>? middle;
  final double? topPadding;
  final double bottomPadding;

  @override
  Widget build(BuildContext context) {
    final isDesktop = context.isDesktop;
    final titleSize = isDesktop ? 24.0 : 20.0;
    final scaledTitle = MediaQuery.textScalerOf(context).scale(titleSize);
    final wrapTitle = scaledTitle > titleSize * 1.2;
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            textAlign: TextAlign.start,
            maxLines: wrapTitle ? null : (isDesktop ? 1 : 2),
            overflow: wrapTitle ? TextOverflow.visible : TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: titleSize,
              fontWeight: FontWeight.bold,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
        if (showAccent) ...[
          const SizedBox(height: 4),
          Container(
            width: isDesktop ? 30 : 20,
            height: 3,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ],
      ],
    );
    final actions = <Widget>[...?middle, ?action];
    final inline = Row(
      children: [
        Expanded(child: heading),
        ...actions,
      ],
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(
        isDesktop
            ? LayoutConstants.dashboardContentPadding
            : LayoutConstants.spacingMd,
        topPadding ?? LayoutConstants.spacingLg,
        isDesktop
            ? LayoutConstants.dashboardContentPadding
            : LayoutConstants.spacingMd,
        bottomPadding,
      ),
      child: wrapTitle && actions.isNotEmpty
          ? LayoutBuilder(
              builder: (context, slot) {
                // Reserve roughly twelve ems for an enlarged title and its
                // action. Sharing fewer made Arabic words break across lines.
                if (slot.maxWidth >= 12 * scaledTitle) return inline;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    heading,
                    Wrap(alignment: WrapAlignment.end, children: actions),
                  ],
                );
              },
            )
          : inline,
    );
  }
}

/// The same simple primary text action used by search section headings.
class HomeViewAllButton extends StatelessWidget {
  const HomeViewAllButton({super.key, required this.onTap, this.section});

  final VoidCallback onTap;
  final String? section;

  @override
  Widget build(BuildContext context) {
    final label = AppLocalizations.of(context)!.viewAll;
    return TextButton(
      onPressed: onTap,
      child: Text(
        label,
        semanticsLabel: section == null ? null : '$label، $section',
      ),
    );
  }
}
