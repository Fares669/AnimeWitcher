import 'package:flutter/material.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';

enum TaskbarDestination {
  home,
  search,
  library,
  downloads,
  // Retained only to keep existing router branch indices and links stable.
  settings,

  /// Manga as a tab of its own. Hidden until the viewer turns it on; while
  /// it is on, manga moves off the home page onto it.
  manga;

  String get id => name;

  int get branchIndex => switch (this) {
    TaskbarDestination.home => 0,
    TaskbarDestination.search => 1,
    TaskbarDestination.library => 2,
    TaskbarDestination.downloads => 3,
    TaskbarDestination.settings => 4,
    // After the others, so no existing tab changes its branch.
    TaskbarDestination.manga => 5,
  };

  String get route => switch (this) {
    TaskbarDestination.home => '/home',
    TaskbarDestination.search => '/search',
    TaskbarDestination.library => '/library',
    TaskbarDestination.downloads => '/downloads',
    TaskbarDestination.settings => '/settings',
    TaskbarDestination.manga => '/manga',
  };

  IconData get icon => switch (this) {
    TaskbarDestination.home => Icons.home_outlined,
    TaskbarDestination.search => Icons.search_outlined,
    TaskbarDestination.library => Icons.video_library_outlined,
    TaskbarDestination.downloads => Icons.download_for_offline_outlined,
    TaskbarDestination.settings => Icons.more_horiz_rounded,
    TaskbarDestination.manga => Icons.menu_book_outlined,
  };

  IconData get selectedIcon => switch (this) {
    TaskbarDestination.home => Icons.home,
    TaskbarDestination.search => Icons.search,
    TaskbarDestination.library => Icons.video_library,
    TaskbarDestination.downloads => Icons.download_for_offline_rounded,
    TaskbarDestination.settings => Icons.more_horiz_rounded,
    TaskbarDestination.manga => Icons.menu_book_rounded,
  };

  String label(AppLocalizations l10n) => switch (this) {
    TaskbarDestination.home => l10n.home,
    TaskbarDestination.search => l10n.search,
    TaskbarDestination.library => l10n.library,
    TaskbarDestination.downloads => l10n.downloads,
    TaskbarDestination.settings => l10n.taskbarMore,
    TaskbarDestination.manga => l10n.taskbarManga,
  };
}

const List<String> defaultTaskbarOrderIds = <String>[
  'home',
  'search',
  'manga',
  'library',
  'downloads',
];

TaskbarDestination? taskbarDestinationFromId(String id) => switch (id) {
  'home' => TaskbarDestination.home,
  'search' => TaskbarDestination.search,
  'library' => TaskbarDestination.library,
  'downloads' => TaskbarDestination.downloads,
  'settings' => TaskbarDestination.settings,
  'manga' => TaskbarDestination.manga,
  _ => null,
};

TaskbarDestination? taskbarDestinationForRoute(String route) => switch (route) {
  '/home' => TaskbarDestination.home,
  '/search' => TaskbarDestination.search,
  '/library' => TaskbarDestination.library,
  '/downloads' => TaskbarDestination.downloads,
  '/settings' => TaskbarDestination.settings,
  '/manga' => TaskbarDestination.manga,
  _ => null,
};

List<TaskbarDestination> normalizeTaskbarOrder(Iterable<String> storedIds) {
  final result = <TaskbarDestination>[];
  final seen = <TaskbarDestination>{};

  for (final id in storedIds) {
    final destination = taskbarDestinationFromId(id);
    if (destination != null &&
        destination != TaskbarDestination.settings &&
        seen.add(destination)) {
      result.add(destination);
    }
  }

  for (final destination in TaskbarDestination.values) {
    if (destination != TaskbarDestination.settings && seen.add(destination)) {
      result.add(destination);
    }
  }

  return List<TaskbarDestination>.unmodifiable(result);
}

Set<String> normalizeHiddenTaskbarItems(Iterable<String> storedIds) {
  return Set<String>.unmodifiable(
    storedIds.where((id) {
      final destination = taskbarDestinationFromId(id);
      return destination != null && destination != TaskbarDestination.settings;
    }),
  );
}

List<TaskbarDestination> visibleTaskbarDestinations(
  Iterable<String> orderIds,
  Iterable<String> hiddenIds,
) {
  // The six-entry enum fits one mask. A hidden or already emitted tab
  // can be skipped in the same pass, without allocating an interim order.
  var excluded = 1 << TaskbarDestination.settings.index;
  for (final id in hiddenIds) {
    final destination = taskbarDestinationFromId(id);
    if (destination != null) excluded |= 1 << destination.index;
  }
  final visible = <TaskbarDestination>[];
  void add(TaskbarDestination destination) {
    final bit = 1 << destination.index;
    if ((excluded & bit) != 0) return;
    excluded |= bit;
    visible.add(destination);
  }

  for (final id in orderIds) {
    final destination = taskbarDestinationFromId(id);
    if (destination != null) add(destination);
  }
  for (final destination in TaskbarDestination.values) {
    add(destination);
  }
  // Older preferences could hide every tab except More.
  return visible.isEmpty
      ? const [TaskbarDestination.home]
      : visible.toList(growable: false);
}

String resolveInitialTaskbarRoute(
  String preferredRoute,
  Iterable<String> orderIds,
  Iterable<String> hiddenIds,
) {
  final visible = visibleTaskbarDestinations(orderIds, hiddenIds);
  final preferred = taskbarDestinationForRoute(preferredRoute);
  return visible.contains(preferred) ? preferred!.route : visible.first.route;
}
