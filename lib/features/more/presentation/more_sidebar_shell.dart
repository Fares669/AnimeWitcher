/// The More screen as two panes: what there is, and the one being read.
///
/// On a phone these destinations are a list you tap through, one screen at a
/// time. A desktop window has room to keep the list on screen while you read
/// a destination, which is how a settings window has worked since settings
/// windows existed — and it opens on the account rather than on nothing.
library;

import 'package:flutter/material.dart';

import '../../../core/utils/account_profile_avatar.dart';
import '../../../core/utils/localized_text.dart';
import '../../../core/utils/window_controls_inset.dart';
import '../../../shared/widgets/app_back_button.dart';
import '../../../shared/widgets/app_page_header.dart';
import '../../../shared/widgets/apple_liquid_glass.dart';
import '../../../shared/widgets/desktop_sidebar_row.dart';
import '../../../shared/widgets/underline_segment_tabs.dart';

/// Marks the subtree as a pane inside [MoreSidebarShell].
///
/// The screens shown here are the same ones a handset pushes as full routes,
/// and they carry a back button for that case. In a pane there is nothing to
/// go back to — the sidebar beside them is how you leave — so they ask this
/// whether to draw one.
class MorePaneScope extends InheritedWidget {
  const MorePaneScope({super.key, required super.child});

  /// True when the screen is embedded in the More sidebar rather than pushed.
  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MorePaneScope>() != null;

  @override
  bool updateShouldNotify(MorePaneScope oldWidget) => false;
}

/// The same frame for pushed and embedded More pages that show a tab group.
Widget buildMoreCatalogTabs(
  BuildContext context, {
  required String title,
  required TabController controller,
  required Iterable<String> tabLabels,
  required List<Widget> Function() tabChildren,
  bool fitTabLabelHeight = false,
  bool fitHeaderTitleHeight = false,
}) {
  final embedded = MorePaneScope.of(context);
  final canPop = !embedded && Navigator.of(context).canPop();
  void goBack() => Navigator.of(context).pop();
  Widget page(PreferredSizeWidget header) {
    final headerTop =
        MediaQuery.paddingOf(context).top + header.preferredSize.height;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: header,
      body: Padding(
        padding: EdgeInsets.only(top: headerTop),
        child: Column(
          children: [
            FilterStyleTabBar(
              controller: controller,
              tabs: [
                for (final label in tabLabels)
                  FilterStyleTab(
                    label: label,
                    fitLabelHeight: fitTabLabelHeight,
                  ),
              ],
            ),
            Expanded(
              child: TabBarView(
                controller: controller,
                children: tabChildren(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  if (!fitHeaderTitleHeight) {
    return page(AppPageAppBar(title: title, canPop: canPop, onBack: goBack));
  }
  return LayoutBuilder(
    builder: (context, pane) => page(
      _fitCatalogHeaderTitle(context, title, canPop, goBack, pane.maxWidth),
    ),
  );
}

PreferredSizeWidget _fitCatalogHeaderTitle(
  BuildContext context,
  String title,
  bool canPop,
  VoidCallback onBack,
  double paneWidth,
) {
  final theme = Theme.of(context);
  final style =
      (theme.appBarTheme.titleTextStyle ??
              theme.textTheme.titleLarge ??
              const TextStyle())
          .copyWith(
            color:
                theme.appBarTheme.foregroundColor ??
                theme.colorScheme.onSurface,
            fontWeight: FontWeight.bold,
          );
  final scaler = MediaQuery.textScalerOf(context);
  if (scaler.scale(style.fontSize ?? 22) <= 32) {
    return AppPageAppBar(title: title, canPop: canPop, onBack: onBack);
  }

  // Match the standard title's clearance so an enlarged label never enters
  // navigation controls, including when More shows the page in a side pane.
  final padding = MediaQuery.paddingOf(context).horizontal;
  final clearance = windowControlsSymmetricInset + (canPop ? 56.0 : 16.0);
  final titleWidth = (paneWidth - padding - clearance * 2).clamp(
    1.0,
    double.infinity,
  );
  final painter = TextPainter(
    text: TextSpan(text: title, style: style),
    textDirection: TextDirection.rtl,
    textAlign: TextAlign.center,
    textScaler: scaler,
    maxLines: 2,
    ellipsis: '…',
  )..layout(maxWidth: titleWidth);
  final wraps =
      painter.computeLineMetrics().length > 1 || painter.didExceedMaxLines;
  final height = (painter.height + 12).ceilToDouble().clamp(
    kToolbarHeight,
    double.infinity,
  );
  painter.dispose();
  if (!wraps) {
    return AppPageAppBar(
      title: title,
      canPop: canPop,
      onBack: onBack,
      toolbarHeight: height,
    );
  }

  // Broadcast opts into this branch only where the shared single-line
  // header cannot fit. Keep the same backdrop, physical Back and system gap.
  final leadingInset = windowControlsLeadingInset;
  final showBack = canPop && !appleUsesPersistentLiquidGlassHeader;
  return PreferredSize(
    preferredSize: Size.fromHeight(height),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: AppBar(
        toolbarHeight: height,
        automaticallyImplyLeading: false,
        centerTitle: true,
        titleSpacing: 0,
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        leadingWidth: showBack ? 56 + leadingInset : null,
        leading: showBack
            ? Padding(
                padding: EdgeInsets.only(left: leadingInset),
                child: AppBackButton(onPressed: onBack),
              )
            : null,
        actions: const [WindowControlsGap()],
        flexibleSpace: AppProgressiveHeaderBackdrop(
          foregroundColor: style.color,
        ),
        title: ApplePersistentGlassHeaderScope(
          enabled: canPop,
          onBack: onBack,
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: Semantics(
              header: true,
              child: SizedBox(
                width: titleWidth,
                child: Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  // AppBar itself caps the inherited title scaler.
                  textScaler: scaler,
                  textAlign: TextAlign.center,
                  style: style,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// One destination in the sidebar.
class MoreDestination {
  const MoreDestination({
    required this.icon,
    required this.label,
    required this.builder,
  });

  final IconData icon;
  final String label;
  final WidgetBuilder builder;
}

/// A run of destinations under one heading.
class MoreDestinationGroup {
  const MoreDestinationGroup({required this.heading, required this.items});

  final String heading;
  final List<MoreDestination> items;
}

/// The sidebar, its heading rows, and the pane beside it.
class MoreSidebarShell extends StatefulWidget {
  const MoreSidebarShell({
    super.key,
    required this.groups,
    required this.header,
    this.initialGroup = 0,
    this.initialItem = 0,
  });

  final List<MoreDestinationGroup> groups;

  /// Drawn above the first heading — the signed-in account, in practice.
  final Widget header;

  final int initialGroup;
  final int initialItem;

  @override
  State<MoreSidebarShell> createState() => _MoreSidebarShellState();
}

class _MoreSidebarShellState extends State<MoreSidebarShell> {
  late int _group = widget.initialGroup;
  late int _item = widget.initialItem;
  final _sidebarRows = <(int, int), _SidebarRow>{};

  @override
  void didUpdateWidget(covariant MoreSidebarShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.groups, widget.groups)) _sidebarRows.clear();
  }

  _SidebarRow _row(int group, int item) {
    final key = (group, item);
    final destination = widget.groups[group].items[item];
    final selected = _group == group && _item == item;
    final current = _sidebarRows[key];
    if (current != null &&
        identical(current.destination, destination) &&
        current.selected == selected) {
      return current;
    }
    return _sidebarRows[key] = _SidebarRow(
      destination: destination,
      selected: selected,
      onTap: () {
        if (_group == group && _item == item) return;
        setState(() {
          _group = group;
          _item = item;
        });
      },
    );
  }

  MoreDestination? get _selected {
    if (_group >= widget.groups.length) return null;
    final items = widget.groups[_group].items;
    if (_item >= items.length) return null;
    return items[_item];
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final selected = _selected;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 272,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 100),
            children: [
              widget.header,
              const SizedBox(height: 18),
              for (var g = 0; g < widget.groups.length; g++) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
                  child: Semantics(
                    header: true,
                    child: Text(
                      widget.groups[g].heading,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant.withValues(alpha: 0.7),
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ),
                ),
                for (var i = 0; i < widget.groups[g].items.length; i++)
                  _row(g, i),
              ],
            ],
          ),
        ),
        Expanded(
          child: selected == null
              ? const SizedBox.shrink()
              // Keyed by which destination is showing, so moving between two
              // of them builds the new one rather than handing it the last
              // one's scroll position and state.
              : KeyedSubtree(
                  key: ValueKey<String>('more-pane-${_group}-$_item'),
                  child: MorePaneScope(
                    child: Builder(builder: selected.builder),
                  ),
                ),
        ),
      ],
    );
  }
}

/// One destination in the sidebar.
class _SidebarRow extends StatefulWidget {
  const _SidebarRow({
    required this.destination,
    required this.selected,
    required this.onTap,
  });

  final MoreDestination destination;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_SidebarRow> createState() => _SidebarRowState();
}

class _SidebarRowState extends DesktopSidebarRowState<_SidebarRow> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return buildRow(
      icon: widget.destination.icon,
      label: widget.destination.label,
      selected: widget.selected,
      onTap: widget.onTap,
      verticalPadding: 11,
      accessibleSizing: true,
      accent: colors.primary,
      onSurface: colors.onSurface,
      onSurfaceVariant: colors.onSurfaceVariant,
      labelStyle: theme.textTheme.titleSmall,
    );
  }
}

/// The signed-in account, drawn at the top of the sidebar.
class MoreSidebarHeader extends StatelessWidget {
  const MoreSidebarHeader({
    super.key,
    required this.name,
    required this.subtitle,
    this.photoUrl,
  });

  final String name;
  final String subtitle;
  final String? photoUrl;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final photo = photoUrl?.trim() ?? '';
    final largeText = MediaQuery.textScalerOf(context).scale(14) >= 20;

    return AppleLiquidGlassSurface(
      borderRadius: BorderRadius.circular(14),
      fallbackColor: colors.surfaceContainerHighest.withValues(alpha: 0.4),
      fallbackBorder: BorderSide(
        color: colors.onSurfaceVariant.withValues(alpha: 0.1),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            CircleAvatar(
              radius: 20,
              backgroundColor: colors.surfaceContainerHighest,
              foregroundImage: photo.isEmpty
                  ? null
                  : AccountProfileAvatar(NetworkImage(photo)),
              onForegroundImageError: photo.isEmpty ? null : (_, _) {},
              child: Icon(
                Icons.person_rounded,
                size: 20,
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: largeText ? null : 1,
                    overflow: largeText
                        ? TextOverflow.clip
                        : TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  Text(
                    subtitle,
                    maxLines: largeText ? null : 1,
                    overflow: largeText
                        ? TextOverflow.clip
                        : TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant.withValues(alpha: 0.8),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Shared wording for the sidebar's headings.
String moreHeadingSetup(BuildContext context) =>
    appText(context, english: 'ACCOUNT', arabic: 'الحساب');

String moreHeadingBrowse(BuildContext context) =>
    appText(context, english: 'BROWSE', arabic: 'التصفح');

String moreHeadingApp(BuildContext context) =>
    appText(context, english: 'APP', arabic: 'التطبيق');
