import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/account/account_providers.dart';
import '../../core/navigation/taskbar_destination.dart';
import '../../core/utils/account_profile_cover.dart';
import '../../l10n/generated/app_localizations.dart';
import 'account_avatar_button.dart';
import 'account_notifications_button.dart';

const double _sideMenuMaxWidth = 320;
const _sideMenuAccountInset = EdgeInsets.fromLTRB(8, 8, 12, 8);

/// A cover photo keeps its fetch and error behavior, but only decodes the
/// physical pixels needed for the drawer. The drawer's closed/Offstage state
/// still lays out (and warms) this image before its opening animation.
class _SideMenuCover extends StatefulWidget {
  const _SideMenuCover({required this.uid, required this.url});

  final String uid;

  final String url;

  @override
  State<_SideMenuCover> createState() => _SideMenuCoverState();
}

class _SideMenuCoverState extends State<_SideMenuCover> {
  late ImageProvider<Object> _source = accountProfileCover(
    widget.uid,
    widget.url,
  );
  _SideMenuCoverImage? _sized;

  @override
  void didUpdateWidget(_SideMenuCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.uid != oldWidget.uid || widget.url != oldWidget.url) {
      _source = accountProfileCover(widget.uid, widget.url);
      _sized = null;
    }
  }

  ImageProvider<Object> _sizedFor(Size target) {
    final width = target.width.ceil();
    final height = target.height.ceil();
    final cached = _sized;
    if (cached != null && cached.width == width && cached.height == height) {
      return cached;
    }
    return _sized = _SideMenuCoverImage(_source, width, height);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final layout = constraints.biggest;
      // The ordinary drawer keeps its cover decode across window resizes and
      // rotations at the same DPR. Standalone panels can still be wider.
      final coverSize =
          Size(
            math.max(
              layout.width,
              _sideMenuMaxWidth - _sideMenuAccountInset.horizontal,
            ),
            layout.height,
          ) *
          (dpr * 1.25);
      return Image(
        key: const ValueKey<String>('app-side-menu-account-cover'),
        image:
            !kIsWeb && layout.isFinite && !layout.isEmpty && coverSize.isFinite
            ? _sizedFor(coverSize)
            : _source,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      );
    },
  );
}

/// An aspect-preserving BoxFit.cover decode. A wide source needs enough
/// decoded height, while a portrait source needs enough width; choose one
/// limiting dimension rather than distorting it or losing crop resolution.
@immutable
class _SideMenuCoverImage extends ImageProvider<_SideMenuCoverImage> {
  const _SideMenuCoverImage(this.source, this.width, this.height);

  // Both sources returned by accountProfileCover use themselves as keys.
  final ImageProvider<Object> source;
  final int width;
  final int height;

  @override
  Future<_SideMenuCoverImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _SideMenuCoverImage key,
    ImageDecoderCallback decode,
  ) {
    final source = key.source;
    final stream = source.loadImage(
      source,
      (buffer, {getTargetSize}) => decode(
        buffer,
        getTargetSize: (sourceWidth, sourceHeight) =>
            key.width * sourceHeight >= key.height * sourceWidth
            ? ui.TargetImageSize(width: math.min(key.width, sourceWidth))
            : ui.TargetImageSize(height: math.min(key.height, sourceHeight)),
      ),
    );
    stream.addEphemeralErrorListener(
      (_, _) => scheduleMicrotask(() => imageCache.evict(key)),
    );
    return stream;
  }

  @override
  bool operator ==(Object other) =>
      other is _SideMenuCoverImage &&
      source == other.source &&
      width == other.width &&
      height == other.height;

  @override
  int get hashCode => Object.hash(source, width, height);
}

/// A row of the side menu that is not a tab: one of the pages the More tab
/// used to hold, opened over the app.
class AppSideMenuEntry {
  const AppSideMenuEntry({
    required this.id,
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
    this.dividerBefore = false,
  });

  final String id;
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// Marks the row when it represents the page/search domain currently open.
  final bool selected;

  /// Starts a new fixed menu group with the same divider used after account.
  final bool dividerBefore;
}

/// Shares the side-menu action and page-button visibility with each layout.
class AppSideMenuScope extends InheritedWidget {
  const AppSideMenuScope({
    super.key,
    required this.open,
    this.showPageButtons = true,
    required super.child,
  });

  /// Slides the page aside and shows the menu.
  final VoidCallback open;

  /// The top bar supplies its own menu control instead of page buttons.
  final bool showPageButtons;

  static AppSideMenuScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppSideMenuScope>();

  @override
  bool updateShouldNotify(AppSideMenuScope oldWidget) =>
      open != oldWidget.open || showPageButtons != oldWidget.showPageButtons;
}

/// The round menu button a page puts in its top-left corner, the way the
/// side menu comes from that side. Page controls hide when the top bar
/// supplies the menu button.
class AppSideMenuButton extends StatelessWidget {
  const AppSideMenuButton({
    super.key,
    this.overArtwork = false,
    this.padding = EdgeInsets.zero,
    this.inNavigationBar = false,
  });

  /// White on dark glass, for home's artwork.
  final bool overArtwork;

  /// Room around the button, kept only when there is a button.
  final EdgeInsetsGeometry padding;

  /// Keeps the navigation bar's control available when page buttons are hidden.
  final bool inNavigationBar;

  static const double size = 40;

  @override
  Widget build(BuildContext context) {
    final scope = AppSideMenuScope.maybeOf(context);
    if (scope == null || (!scope.showPageButtons && !inNavigationBar)) {
      return const SizedBox.shrink();
    }
    final colors = Theme.of(context).colorScheme;
    final foreground = overArtwork ? Colors.white : colors.onSurface;
    return Padding(
      padding: padding,
      child: Tooltip(
        message: 'القائمة',
        child: Material(
          color: overArtwork
              ? Colors.black.withValues(alpha: 0.35)
              : colors.surfaceContainerHighest.withValues(alpha: 0.7),
          shape: CircleBorder(
            side: BorderSide(color: foreground.withValues(alpha: 0.12)),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: const ValueKey<String>('app-side-menu-button'),
            onTap: scope.open,
            child: SizedBox.square(
              dimension: size,
              child: Icon(Icons.menu_rounded, size: 22, color: foreground),
            ),
          ),
        ),
      ),
    );
  }
}

typedef AppSideMenuEntriesBuilder = List<AppSideMenuEntry> Function(
  BuildContext context,
  WidgetRef ref,
  bool menuVisible,
);

/// The phone layout without a bar: the pages fill the screen, and pulling
/// one to the right — or its menu button — slides it aside to uncover a menu
/// on the left, the account at its head and the pages under it, as ChatGPT
/// keeps its chats. The ✕ in the menu's top-left corner, a tap on the page
/// peeking out beside it, a pull back to the left or the back button close
/// it again.
class AppSideMenuShell extends StatefulWidget {
  const AppSideMenuShell({
    super.key,
    required this.destinations,
    required this.currentBranchIndex,
    required this.onDestination,
    required this.onAccount,
    required this.canOpen,
    required this.canPopWhenClosed,
    required this.onBackWhenClosed,
    required this.child,
    this.entries = const <AppSideMenuEntry>[],
    this.entriesBuilder,
    this.showPageMenuButtons = true,
  });

  /// The pages under the tabs, after a divider.
  final List<AppSideMenuEntry> entries;

  /// Supplies dynamic entries instead of [entries]. Their providers can be
  /// observed without rebuilding the page or waking a fully closed drawer.
  final AppSideMenuEntriesBuilder? entriesBuilder;

  final List<TaskbarDestination> destinations;
  final int currentBranchIndex;
  final ValueChanged<TaskbarDestination> onDestination;
  final VoidCallback onAccount;

  /// Whether a pull may open the menu: not over a page pushed inside a tab,
  /// where the same pull is how one goes back.
  final bool Function() canOpen;

  /// What the back button does with the menu shut: leave the app, or...
  final bool canPopWhenClosed;

  /// ...go back to the start tab.
  final VoidCallback onBackWhenClosed;

  final Widget child;

  final bool showPageMenuButtons;

  /// The menu's width: most of a phone, never more than a comfortable column.
  static double menuWidthFor(double screenWidth) =>
      math.min(screenWidth * 0.8, _sideMenuMaxWidth);

  @override
  State<AppSideMenuShell> createState() => _AppSideMenuShellState();
}

class _AppSideMenuShellState extends State<AppSideMenuShell>
    with SingleTickerProviderStateMixin {
  late final AnimationController _menu = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
  )..addListener(_onTick);

  /// Whether the pull under way moves the menu; decided as it starts.
  bool _dragging = false;
  bool _dragStartedClosed = true;
  final _menuFocus = FocusScopeNode(debugLabel: 'AnimeWitcher side menu');

  /// Shut all the way. Read from where the menu is rather than from the
  /// animation's status, which an animation run down to nothing reports as
  /// completed.
  bool _closed = true;

  void _onTick() {
    final closed = _menu.value == 0;
    // Open or shut decides what the back button does; nothing else here
    // needs a rebuild as the menu moves.
    if (closed != _closed) setState(() => _closed = closed);
    if (_menu.value == 1 && !_menuFocus.hasFocus) {
      // The drawer can take Escape/Tab immediately without reviving the
      // keyboard focus of a search field behind it.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _menu.value == 1 && !_menuFocus.hasFocus) {
          _menuFocus.requestFocus();
        }
      });
    }
  }

  @override
  void dispose() {
    _menu.dispose();
    _menuFocus.dispose();
    super.dispose();
  }

  void _open() {
    // A search field's keyboard would otherwise stay up over the menu.
    FocusManager.instance.primaryFocus?.unfocus();
    if (MediaQuery.disableAnimationsOf(context)) {
      _menu.value = 1;
    } else {
      _menu.animateTo(1, curve: Curves.easeOutCubic);
    }
  }

  void _close() {
    if (MediaQuery.disableAnimationsOf(context)) {
      _menu.value = 0;
    } else {
      _menu.animateBack(0, curve: Curves.easeOutCubic);
    }
  }

  void _onDragStart(DragStartDetails details) {
    _dragging = !_closed || widget.canOpen();
    if (!_dragging) return;
    _dragStartedClosed = _closed;
    _menu.stop();
    if (_closed) FocusManager.instance.primaryFocus?.unfocus();
  }

  void _onDragUpdate(DragUpdateDetails details, double width) {
    if (!_dragging) return;
    // Physical right opens, whichever way the text reads: the menu is on
    // the left.
    final delta = (details.primaryDelta ?? 0) / width;
    _menu.value = (_menu.value + delta).clamp(0.0, 1.0);
  }

  void _onDragEnd(DragEndDetails details) {
    if (!_dragging) return;
    _dragging = false;
    final velocity = details.velocity.pixelsPerSecond.dx;
    if (velocity.abs() >= 365) {
      velocity > 0 ? _open() : _close();
    } else {
      _menu.value >= 0.5 ? _open() : _close();
    }
  }

  void _onDragCancel() {
    if (!_dragging) return;
    _dragging = false;
    _dragStartedClosed ? _close() : _open();
  }

  KeyEventResult _onMenuKey(FocusNode _, KeyEvent event) {
    if (_closed ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    _close();
    return KeyEventResult.handled;
  }

  void _pick(TaskbarDestination destination) {
    HapticFeedback.selectionClick();
    _close();
    widget.onDestination(destination);
  }

  void _entry(AppSideMenuEntry entry) {
    _close();
    entry.onTap();
  }

  void _account() {
    _close();
    widget.onAccount();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PopScope(
      canPop: _closed && widget.canPopWhenClosed,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (!_closed) {
          _close();
          return;
        }
        widget.onBackWhenClosed();
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = AppSideMenuShell.menuWidthFor(constraints.maxWidth);
          GestureDetector draggable({
            Key? key,
            required Widget child,
            HitTestBehavior behavior = HitTestBehavior.translucent,
            VoidCallback? onTap,
          }) => GestureDetector(
            key: key,
            behavior: behavior,
            onTap: onTap,
            onHorizontalDragStart: _onDragStart,
            onHorizontalDragUpdate: (details) => _onDragUpdate(details, width),
            onHorizontalDragEnd: _onDragEnd,
            onHorizontalDragCancel: _onDragCancel,
            child: child,
          );

          // The menu's content changes with the shell or its own providers,
          // not with the animation. Keep it mounted while translating it.
          Widget panel(List<AppSideMenuEntry> entries) => AppSideMenuPanel(
            destinations: widget.destinations,
            currentBranchIndex: widget.currentBranchIndex,
            entries: entries,
            onDestination: _pick,
            onEntry: _entry,
            onAccount: _account,
            onClose: _close,
          );

          final buildEntries = widget.entriesBuilder;
          final menuPanel = draggable(
            child: buildEntries == null
                ? panel(widget.entries)
                : Consumer(
                    builder: (context, ref, _) =>
                        panel(buildEntries(context, ref, !_closed)),
                  ),
          );

          return ColoredBox(
            color: colors.surfaceContainerLow,
            child: AnimatedBuilder(
              animation: _menu,
              // Keep the page and its drag recognizers stable while moving it.
              // A width change still updates the drag distance in LayoutBuilder.
              child: draggable(
                child: AppSideMenuScope(
                  open: _open,
                  showPageButtons: widget.showPageMenuButtons,
                  child: widget.child,
                ),
              ),
              builder: (context, page) {
                final t = _menu.value;
                final radius = 28 * t;
                return Stack(
                  children: [
                    // Under the page, sliding in a little behind it.
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      width: width,
                      child: Offstage(
                        offstage: t == 0,
                        child: ExcludeFocus(
                          excluding: t == 0,
                          child: Transform.translate(
                            offset: Offset(-(1 - t) * width * 0.3, 0),
                            child: FocusScope(
                              node: _menuFocus,
                              onKeyEvent: _onMenuKey,
                              child: menuPanel,
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: Transform.translate(
                        offset: Offset(t * width, 0),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(radius),
                            boxShadow: t == 0
                                ? null
                                : [
                                    BoxShadow(
                                      color: Colors.black.withValues(
                                        alpha: 0.35 * t,
                                      ),
                                      blurRadius: 24,
                                    ),
                                  ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(radius),
                            clipBehavior: t == 0 ? Clip.none : Clip.antiAlias,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                ExcludeFocus(
                                  excluding: t > 0,
                                  child: ExcludeSemantics(
                                    excluding: t > 0,
                                    child: page!,
                                  ),
                                ),
                                // The page peeking out is for closing the
                                // menu, not for using.
                                if (t > 0)
                                  draggable(
                                    key: const ValueKey<String>(
                                      'app-side-menu-scrim',
                                    ),
                                    behavior: HitTestBehavior.opaque,
                                    onTap: _close,
                                    child: ColoredBox(
                                      color: Colors.black.withValues(
                                        alpha: 0.3 * t,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          );
        },
      ),
    );
  }
}

/// The menu: the account across the top with ✕ in its left corner, then the
/// pages, the one showing marked.
class AppSideMenuPanel extends StatelessWidget {
  const AppSideMenuPanel({
    super.key,
    required this.destinations,
    required this.currentBranchIndex,
    required this.onDestination,
    required this.onAccount,
    required this.onClose,
    this.entries = const <AppSideMenuEntry>[],
    this.onEntry,
  });

  final List<TaskbarDestination> destinations;
  final List<AppSideMenuEntry> entries;
  final ValueChanged<AppSideMenuEntry>? onEntry;
  final int currentBranchIndex;
  final ValueChanged<TaskbarDestination> onDestination;
  final VoidCallback onAccount;
  final VoidCallback onClose;

  Widget _buildAccount(BuildContext context, WidgetRef ref, Widget? child) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (:signedIn, :uid, :userName, :cover) = ref.watch(
      animeWitcherAccountControllerProvider.select((account) {
        final profile = account.asData?.value.profile;
        final cover = profile?.coverUrl?.trim() ?? '';
        return (
          signedIn: profile != null,
          uid: cover.isEmpty ? '' : profile!.uid,
          userName: profile?.userName?.trim() ?? '',
          cover: cover,
        );
      }),
    );
    final title = signedIn
        ? (userName.isNotEmpty ? userName : 'AnimeWitcher')
        : 'تسجيل الدخول';
    final subtitle = signedIn ? '' : 'مزامنة القوائم والتقدم';

    return Padding(
      padding: _sideMenuAccountInset,
      child: InkWell(
        key: const ValueKey<String>('app-side-menu-account'),
        borderRadius: BorderRadius.circular(16),
        onTap: onAccount,
        child: ClipRRect(
          key: const ValueKey<String>('app-side-menu-account-banner'),
          borderRadius: BorderRadius.circular(16),
          child: SizedBox(
            height: 156,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(color: colors.surfaceContainerHighest),
                if (cover.isNotEmpty) _SideMenuCover(uid: uid, url: cover),
                if (cover.isNotEmpty)
                  ColoredBox(color: Colors.black.withValues(alpha: 0.38)),
                if (signedIn)
                  Positioned(
                    top: 4,
                    right: 12,
                    child: AccountNotificationsButton(
                      beforeOpen: onClose,
                      foregroundColor: cover.isNotEmpty ? Colors.white : null,
                    ),
                  ),
                Padding(
                  padding: EdgeInsets.fromLTRB(56, signedIn ? 56 : 10, 12, 10),
                  child: Row(
                    children: [
                      AccountAvatarButton(onTap: onAccount, size: 80),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleLarge?.copyWith(
                                color: cover.isNotEmpty
                                    ? Colors.white
                                    : colors.onSurface,
                                fontSize: 22,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            if (subtitle.isNotEmpty)
                              Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: cover.isNotEmpty
                                      ? Colors.white70
                                      : colors.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildClose(BuildContext context, WidgetRef ref, Widget? child) {
    final hasCover = ref.watch(
      animeWitcherAccountControllerProvider.select(
        (account) =>
            account.asData?.value.profile?.coverUrl?.trim().isNotEmpty ?? false,
      ),
    );
    return IconButton(
      key: const ValueKey<String>('app-side-menu-close'),
      tooltip: 'إغلاق',
      onPressed: onClose,
      icon: Icon(
        Icons.close_rounded,
        color: hasCover
            ? Colors.white
            : Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l10n = AppLocalizations.of(context)!;

    return Material(
      key: const ValueKey<String>('app-side-menu'),
      color: colors.surfaceContainerLow,
      child: SafeArea(
        right: false,
        child: Stack(
          children: [
            Positioned.fill(
              child: ListView(
                padding: EdgeInsets.zero,
                children: [
                  // Keep account changes from replacing the retained drawer's
                  // scroll view and navigation rows, including while closed.
                  Consumer(builder: _buildAccount),
                  Divider(
                    height: 1,
                    indent: 16,
                    endIndent: 16,
                    color: colors.outlineVariant.withValues(alpha: 0.5),
                  ),
                  const SizedBox(height: 12),
                  // Keep rows as direct lazy children. A short viewport
                  // need not build every control in one eagerly laid-out Column.
                  for (final destination in destinations)
                    _SideMenuRow(
                      key: ValueKey<String>('app-side-menu-${destination.id}'),
                      icon: destination.branchIndex == currentBranchIndex
                          ? destination.selectedIcon
                          : destination.icon,
                      label: destination.label(l10n),
                      selected: destination.branchIndex == currentBranchIndex,
                      onTap: () => onDestination(destination),
                    ),
                  if (destinations.isNotEmpty && entries.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Divider(
                        height: 1,
                        indent: 4,
                        endIndent: 4,
                        color: colors.outlineVariant.withValues(alpha: 0.5),
                      ),
                    ),
                  for (final entry in entries) ...[
                    if (entry.dividerBefore)
                      Padding(
                        key: ValueKey<String>(
                          'app-side-menu-divider-before-${entry.id}',
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        child: Divider(
                          height: 1,
                          indent: 4,
                          endIndent: 4,
                          color: colors.outlineVariant.withValues(alpha: 0.5),
                        ),
                      ),
                    _SideMenuRow(
                      key: ValueKey<String>('app-side-menu-page-${entry.id}'),
                      icon: entry.icon,
                      label: entry.label,
                      selected: entry.selected,
                      onTap: () => onEntry?.call(entry),
                    ),
                  ],
                  const SizedBox(height: 24),
                ],
              ),
            ),
            Positioned(
              left: 12,
              top: 12,
              child: Consumer(builder: _buildClose),
            ),
          ],
        ),
      ),
    );
  }
}

class _SideMenuRow extends StatelessWidget {
  const _SideMenuRow({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accent = colors.primary;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: Material(
          color: selected ? accent.withValues(alpha: 0.14) : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
              child: Row(
                children: [
                  Icon(
                    icon,
                    size: 24,
                    color: selected ? accent : colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: ExcludeSemantics(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: selected ? colors.onSurface : null,
                          fontWeight: selected
                              ? FontWeight.w700
                              : FontWeight.w500,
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
