import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:animewitcher/core/navigation/app_layout_style.dart';
import 'package:animewitcher/core/navigation/home_tab_reselection.dart';
import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/news/presentation/open_news.dart';
import 'package:animewitcher/features/onboarding/first_run_setup_screen.dart';
import 'package:animewitcher/features/library/presentation/library_provider.dart';
import 'package:animewitcher/shared/widgets/account_avatar_button.dart';
import 'package:animewitcher/shared/widgets/app_navigation_bars.dart';
import 'package:animewitcher/shared/widgets/app_side_menu.dart';
import 'package:animewitcher/shared/widgets/phone_fixed_side_menu.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:animewitcher/shared/widgets/custom_bottom_nav.dart';

import '../../core/utils/responsive_breakpoints.dart';
import '../../features/settings/presentation/general_settings_provider.dart';

/// Whether a back press is allowed to pop the shell route itself.
///
/// Backing out of the app is Android's gesture and still belongs there. On a
/// desktop window there is nothing underneath this route, so the pop tears the
/// view down and leaves an empty black window with only the caption buttons —
/// which is what a stray back press looked like.
bool shellBackLeavesApp({
  required bool isAtDefaultHome,
  required bool isDesktopPlatform,
}) => isAtDefaultHome && !isDesktopPlatform;

// Keep navigation independent of unrelated settings such as download limits.
final _shellNavigationProvider = Provider((ref) {
  final (:defaultHomeScreen, :taskbarOrder, :hiddenTaskbarItems) = ref.watch(
    generalSettingsProvider.select(
      (settings) => (
        defaultHomeScreen: settings.defaultHomeScreen,
        taskbarOrder: settings.taskbarOrder,
        hiddenTaskbarItems: settings.hiddenTaskbarItems,
      ),
    ),
  );
  return (
    defaultIndex:
        taskbarDestinationForRoute(defaultHomeScreen)?.branchIndex ??
        TaskbarDestination.home.branchIndex,
    destinations: visibleTaskbarDestinations(taskbarOrder, hiddenTaskbarItems),
  );
});

class AppScaffold extends ConsumerStatefulWidget {
  final StatefulNavigationShell navigationShell;
  const AppScaffold({super.key, required this.navigationShell});

  /// Keeps each branch's viewport independent of which tab is selected.
  static Widget buildBranchContainer(
    BuildContext context,
    StatefulNavigationShell shell,
    List<Widget> children,
  ) =>
      _AppBranchViewports(currentIndex: shell.currentIndex, children: children);

  @override
  ConsumerState<AppScaffold> createState() => _AppScaffoldState();
}

class _TopBarBranchInset extends InheritedWidget {
  const _TopBarBranchInset({required this.top, required super.child});

  final double top;

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_TopBarBranchInset>()?.top ??
      0;

  @override
  bool updateShouldNotify(_TopBarBranchInset oldWidget) => oldWidget.top != top;
}

class _AppBranchViewports extends StatefulWidget {
  const _AppBranchViewports({
    required this.currentIndex,
    required this.children,
  });

  final int currentIndex;
  final List<Widget> children;

  @override
  State<_AppBranchViewports> createState() => _AppBranchViewportsState();
}

class _AppBranchViewportsState extends State<_AppBranchViewports> {
  IndexedStack? _viewports;
  double _top = 0;

  @override
  Widget build(BuildContext context) {
    final top = _TopBarBranchInset.of(context);
    final currentIndex = widget.currentIndex;
    final count = widget.children.length;
    var viewports = _viewports;
    // A push or pop on this tab needs new pages, not a new stack of focus,
    // visibility and ticker gates around every retained navigator.
    if (viewports == null ||
        viewports.index != currentIndex ||
        viewports.children.length != count ||
        _top != top) {
      _top = top;
      viewports = _viewports = _buildViewports(currentIndex, count, top);
    }
    return _BranchPages(pages: widget.children, child: viewports);
  }

  IndexedStack _buildViewports(int currentIndex, int count, double top) {
    final home = TaskbarDestination.home.branchIndex;
    // Preserve go_router's default layout and ticker/visibility semantics.
    // Give each retained navigator a stable height: Offstage still lays out
    // its child when constraints change, even though the child doesn't paint.
    return IndexedStack(
      index: currentIndex,
      children: [
        for (var index = 0; index < count; index++)
          Offstage(
            offstage: index != currentIndex,
            child: TickerMode(
              enabled: index == currentIndex,
              child: Padding(
                padding: EdgeInsets.only(top: index == home ? 0 : top),
                child: _BranchMedia(
                  active: index == currentIndex,
                  index: index,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

// GoRouter publishes fresh navigator proxies even when the tab keys and
// selected index are unchanged. Pass every update through to the live slots.
class _BranchPages extends InheritedWidget {
  const _BranchPages({required this.pages, required super.child});
  final List<Widget> pages;

  @override
  bool updateShouldNotify(_BranchPages oldWidget) => true;
}

// An on-screen keyboard belongs to the active tab. Leave the other
// navigators at their normal bottom safe area until they are selected,
// without suppressing changes to size, theme, or accessibility settings.
class _BranchMedia extends StatelessWidget {
  const _BranchMedia({required this.active, required this.index});

  final bool active;
  final int index;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return MediaQuery(
      data: active || media.viewInsets.bottom == 0
          ? media
          : media.copyWith(
              viewInsets: media.viewInsets.copyWith(bottom: 0),
              padding: media.padding.copyWith(bottom: media.viewPadding.bottom),
            ),
      child: context
          .dependOnInheritedWidgetOfExactType<_BranchPages>()!
          .pages[index],
    );
  }
}

// The branch receives the raw, live window metrics used before the
// Scaffold adjusts its body. The configured rail and the outer side-menu
// shell do not depend on keyboard/view-inset changes.
class _SideRailScaffold extends StatelessWidget {
  const _SideRailScaffold({required this.rail, required this.child});

  final Widget rail;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Row(
        children: [
          rail,
          // Pages get the width they actually have, not the sidebar's width
          // as well. Preserve the other window metrics for the routed page.
          Expanded(
            child: MediaQuery(
              data: mq.copyWith(
                size: Size(
                  (mq.size.width - AppSideRail.width).clamp(
                    0.0,
                    double.infinity,
                  ),
                  mq.size.height,
                ),
              ),
              child: child,
            ),
          ),
        ],
      ),
    );
  }
}

// Keep the dock and side menu stable while the active branch receives IME
// and adjusted safe-area metrics. Only this viewport depends on full MediaQuery.
class _DockScaffold extends StatelessWidget {
  const _DockScaffold({required this.navigationBar, required this.child});

  final Widget navigationBar;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bottomInset = CustomBottomNavBar.bottomInsetFor(context);
    final navBarTotalHeight = CustomBottomNavBar.height + bottomInset;
    final mq = MediaQuery.of(context);
    return Scaffold(
      resizeToAvoidBottomInset: false,
      extendBody: true,
      body: MediaQuery(
        data: mq.copyWith(
          padding: mq.padding.copyWith(
            bottom: mq.padding.bottom + navBarTotalHeight,
          ),
          viewPadding: mq.viewPadding.copyWith(
            bottom: mq.viewPadding.bottom + navBarTotalHeight,
          ),
        ),
        child: child,
      ),
      bottomNavigationBar: Padding(
        padding: EdgeInsets.only(left: 24, right: 24, bottom: bottomInset),
        child: navigationBar,
      ),
    );
  }
}

// go_router supplies a new shell configuration even when a push/pop leaves
// the selected tab unchanged. Send it to the navigator slot without rebuilding
// the surrounding dock, rail and offstage menu tree on those same-tab updates.
class _BranchOutlet extends InheritedWidget {
  const _BranchOutlet({required this.shell, required super.child});

  final StatefulNavigationShell shell;

  static Widget buildBranch(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_BranchOutlet>()!.shell;

  @override
  bool updateShouldNotify(_BranchOutlet oldWidget) =>
      !identical(oldWidget.shell, shell);
}

class _AppScaffoldState extends ConsumerState<AppScaffold> {
  bool _askedForLayout = false;
  int? _previousBranchIndex;
  late Widget _navigation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _askForLayoutOnce());
  }

  /// The first launch opens the setup screen: layout, seasons bar and
  /// Anime4K on one page with a live preview.
  Future<void> _askForLayoutOnce() async {
    if (!mounted || _askedForLayout) return;
    _askedForLayout = true;
    if (FirstRunSetup.isDone(ref.read(storageServiceProvider))) return;
    await showFirstRunSetup(context);
  }

  void _onItemTapped(int index) {
    if (appleUsesPersistentLiquidGlassHeader) {
      applePersistentGlassHeaderController.setActiveBranch(index);
    }
    if (index == TaskbarDestination.home.branchIndex &&
        index == widget.navigationShell.currentIndex) {
      ref.read(homeTabReselectionProvider.notifier).reselect();
    }
    widget.navigationShell.goBranch(
      index,
      initialLocation: index == widget.navigationShell.currentIndex,
    );
  }

  /// Whether the tab showing is on its own page rather than one pushed
  /// inside it, where a pull to the right is how one goes back.
  bool _tabAtItsFirstPage() {
    final navigator =
        widget.navigationShell.shellRouteContext.navigatorKey.currentState;
    return navigator == null || !navigator.canPop();
  }

  @override
  Widget build(BuildContext context) {
    if (appleUsesPersistentLiquidGlassHeader) {
      final activeBranch = widget.navigationShell.currentIndex;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          applePersistentGlassHeaderController.setActiveBranch(activeBranch);
        }
      });
    }

    final currentIndex = widget.navigationShell.currentIndex;
    if (_previousBranchIndex != currentIndex) {
      _previousBranchIndex = currentIndex;
      // The two drawer focus gates live inside a full-window LayoutBuilder.
      // Only focus changes in this branch should require a drawer layout.
      _navigation = Focus(
        canRequestFocus: false,
        skipTraversal: true,
        includeSemantics: false,
        child: Consumer(builder: _buildNavigation),
      );
      if (currentIndex == TaskbarDestination.library.branchIndex) {
        // StatefulShellRoute retains pages across tab switches. initState()
        // on LibraryScreen runs only once, so refresh on every actual entry.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              widget.navigationShell.currentIndex ==
                  TaskbarDestination.library.branchIndex) {
            unawaited(
              ref.read(libraryProvider.notifier).refreshVisibleFromServer(),
            );
          }
        });
      }
    }

    return _BranchOutlet(shell: widget.navigationShell, child: _navigation);
  }

  Widget _buildNavigation(BuildContext context, WidgetRef ref, Widget? _) {
    final currentIndex = widget.navigationShell.currentIndex;
    const branch = Builder(builder: _BranchOutlet.buildBranch);
    final (:defaultIndex, destinations: taskbarDestinations) = ref.watch(
      _shellNavigationProvider,
    );
    final isAtDefaultHome = currentIndex == defaultIndex;

    final isDesktopPlatform = ResponsiveBreakpoints.isDesktopPlatform();
    // Desktops and tablets offer the rail and the top bar; phones have the
    // dock and the side menu together.
    final layoutsAvailable = appLayoutsAvailable(context);
    final layout = effectiveAppLayout(
      stored: ref.watch(appLayoutStyleProvider),
      isDesktopPlatform: layoutsAvailable,
    );

    void onDestination(TaskbarDestination destination) =>
        _onItemTapped(destination.branchIndex);

    // Every layout shares the same fixed browse menu, independent of the
    // customizable taskbar order and visibility.
    Widget withSideMenu(Widget child) => AppSideMenuShell(
      showPageMenuButtons: layout != AppLayoutStyle.topBar,
      destinations: const <TaskbarDestination>[],
      entriesBuilder: (context, ref, menuVisible) => phoneFixedSideMenuEntries(
        context,
        ref,
        currentBranchIndex: currentIndex,
        onDestination: onDestination,
        menuVisible: menuVisible,
      ),
      currentBranchIndex: currentIndex,
      onDestination: onDestination,
      onAccount: () => openAccountScreen(context),
      canOpen: _tabAtItsFirstPage,
      canPopWhenClosed: shellBackLeavesApp(
        isAtDefaultHome: isAtDefaultHome,
        isDesktopPlatform: isDesktopPlatform,
      ),
      onBackWhenClosed: () {
        if (!isAtDefaultHome) widget.navigationShell.goBranch(defaultIndex);
      },
      child: child,
    );

    if (layout == AppLayoutStyle.sideRail) {
      return withSideMenu(
        _SideRailScaffold(
          rail: AppSideRail(
            destinations: taskbarDestinations,
            currentBranchIndex: currentIndex,
            onTap: onDestination,
            onNews: () => openNewsScreen(context, ref),
            onAccount: () => openAccountScreen(context),
          ),
          child: branch,
        ),
      );
    }

    if (layout == AppLayoutStyle.topBar) {
      // Home runs its artwork under the bar; every other branch starts below
      // it. Reserve that inset within each navigator's viewport, not around
      // the whole shell, so switching tabs does not resize the warm branches.
      final overArtwork = currentIndex == TaskbarDestination.home.branchIndex;
      return withSideMenu(
        Scaffold(
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
          body: Stack(
            children: [
              Positioned.fill(
                child: _TopBarBranchInset(
                  top: AppTopBar.totalHeight(context),
                  child: branch,
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: AppTopBar(
                  destinations: taskbarDestinations,
                  currentBranchIndex: currentIndex,
                  overArtwork: overArtwork,
                  onTap: onDestination,
                  onNews: () => openNewsScreen(context, ref),
                  onAccount: () => openAccountScreen(context),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return withSideMenu(
      _DockScaffold(
        navigationBar: CustomBottomNavBar(
          currentBranchIndex: currentIndex,
          destinations: taskbarDestinations,
          showMenu: layoutsAvailable,
          onTap: onDestination,
          onNews: layoutsAvailable ? () => openNewsScreen(context, ref) : null,
        ),
        child: branch,
      ),
    );
  }
}
