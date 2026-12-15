import 'package:animewitcher/core/navigation/taskbar_destination.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_navigation_bars.dart';
import 'package:animewitcher/shared/widgets/custom_bottom_nav.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/memory_storage_service.dart';

const _tabs = [
  TaskbarDestination.home,
  TaskbarDestination.search,
  TaskbarDestination.library,
  TaskbarDestination.downloads,
];
Future<List<TaskbarDestination>> _open(
  WidgetTester t, {
  bool top = false,
  bool light = false,
  bool reduceMotion = false,
}) async {
  t.view.physicalSize = top ? const Size(800, 650) : const Size(390, 720);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final taps = <TaskbarDestination>[];
  var current = _tabs.first;
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: light
            ? AppTheme.createLightTheme(null)
            : AppTheme.createDarkTheme(null),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(disableAnimations: reduceMotion),
          child: child!,
        ),
        home: StatefulBuilder(
          builder: (context, setState) {
            void select(TaskbarDestination dest) {
              setState(() => current = dest);
              taps.add(dest);
            }

            return Scaffold(
              body: top
                  ? Align(
                      alignment: Alignment.topCenter,
                      child: AppTopBar(
                        destinations: _tabs,
                        currentBranchIndex: current.branchIndex,
                        overArtwork: false,
                        onTap: select,
                        onNews: () {},
                        onAccount: () {},
                      ),
                    )
                  : Center(
                      child: CustomBottomNavBar(
                        destinations: _tabs,
                        currentBranchIndex: current.branchIndex,
                        onTap: select,
                      ),
                    ),
            );
          },
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  return taps;
}

void main() {
  testWidgets(
    'Tab visits one actionable keyboard stop per RTL dock destination',
    (t) async {
      final taps = await _open(t);
      for (final destination in _tabs) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.pumpAndSettle();
        expect(taps.lastOrNull, destination);
      }
      expect(taps, _tabs);
    },
  );
  testWidgets(
    'Reduce Motion places the dock highlight on the new tab immediately',
    (t) async {
      final taps = await _open(t, reduceMotion: true);
      final target = find.byIcon(TaskbarDestination.library.icon);
      await t.tap(target);
      await t.pump();
      expect(taps.single, TaskbarDestination.library);
      final ink = find
          .descendant(
            of: find.byType(AnimatedAlign),
            matching: find.byType(DecoratedBox),
          )
          .first;
      expect(
        t.getCenter(ink).dx,
        closeTo(
          t.getCenter(find.byIcon(TaskbarDestination.library.selectedIcon)).dx,
          1,
        ),
      );
    },
  );
  testWidgets(
    'selected dock icon contrasts on the light surface without changing brand fill',
    (t) async {
      await _open(t, light: true);
      final icon = find.byIcon(TaskbarDestination.home.selectedIcon);
      final ctx = t.element(icon);
      final theme = Theme.of(ctx);
      final s = theme.colorScheme;
      final fill = Color.alphaBlend(
        s.primary.withValues(alpha: .15),
        Color.alphaBlend(
          s.surfaceContainerHighest.withValues(alpha: .5),
          theme.scaffoldBackgroundColor,
        ),
      );
      final fg = t.widget<Icon>(icon).color!;
      final a = fill.computeLuminance() + .05, b = fg.computeLuminance() + .05;
      expect(a > b ? a / b : b / a, greaterThanOrEqualTo(3));
      expect(s.primary, AppTheme.animeWitcherAccent);
    },
  );
  testWidgets(
    'tablet top-bar icon destinations offer a 48 point vertical hit target',
    (t) async {
      final taps = await _open(t, top: true);
      final search = find.byIcon(TaskbarDestination.search.icon);
      final box = t.getRect(
        find.ancestor(of: search, matching: find.byType(InkWell)).first,
      );
      expect(box.height, greaterThanOrEqualTo(48));
      await t.tapAt(Offset(box.center.dx, box.top + 1));
      await t.pumpAndSettle();
      expect(taps, [TaskbarDestination.search]);
    },
  );
}
