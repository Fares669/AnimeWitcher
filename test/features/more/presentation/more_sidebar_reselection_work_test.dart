import 'package:animewitcher/features/more/presentation/more_sidebar_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'different sidebar panes update just the old and new selected rows',
    (tester) async {
      tester.view.physicalSize = const Size(1260, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final seen = <int>[];
      final labels = [for (var row = 0; row < 12; row++) 'Destination $row'];
      final groups = [
        for (var group = 0; group < 2; group++)
          MoreDestinationGroup(
            heading: 'Group $group',
            items: [
              for (var row = group * 6; row < (group + 1) * 6; row++)
                MoreDestination(
                  icon: Icons.settings,
                  label: labels[row],
                  builder: (_) {
                    seen.add(row);
                    return Text('Panel content $row');
                  },
                ),
            ],
          ),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MoreSidebarShell(
              groups: groups,
              header: const Text('Account'),
            ),
          ),
        ),
      );
      List<Text> snapshot() => [
        for (final label in labels) tester.widget<Text>(find.text(label)),
      ];
      var previous = snapshot();
      var replacements = 0;
      for (final destination in [3, 7, 0]) {
        await tester.tap(find.text(labels[destination]).hitTestable());
        await tester.pumpAndSettle();
        final current = snapshot();
        for (var index = 0; index < current.length; index++) {
          if (!identical(previous[index], current[index])) replacements++;
        }
        expect(find.text('Panel content $destination'), findsOneWidget);
        previous = current;
      }
      debugPrint(
        'NAV0755 terminal_switches=3 row_replacements=$replacements pane_builds=${seen.length}',
      );
      expect(seen, [0, 3, 7, 0]);
      expect(replacements, 6);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the selected sidebar pane does not rebuild on reselection', (
    tester,
  ) async {
    final paneBuilds = [0, 0];
    const editingKey = ValueKey('persisted-pane-editing');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MoreSidebarShell(
            header: const Text('My account'),
            groups: [
              MoreDestinationGroup(
                heading: 'Browse',
                items: [
                  MoreDestination(
                    icon: Icons.schedule,
                    label: 'Schedule',
                    builder: (_) {
                      paneBuilds[0]++;
                      return const Column(
                        children: [
                          Text('Schedule pane'),
                          TextField(key: editingKey),
                        ],
                      );
                    },
                  ),
                  MoreDestination(
                    icon: Icons.calendar_month,
                    label: 'Seasons',
                    builder: (_) {
                      paneBuilds[1]++;
                      return const Text('Seasons pane');
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    expect(paneBuilds, [1, 0]);
    final editing = find.byKey(editingKey);
    await tester.enterText(editing, 'kept on selected tap');
    await tester.pump();
    final initial = paneBuilds[0];
    for (var index = 0; index < 4; index++) {
      await tester.tap(find.text('Schedule'));
      await tester.pump();
    }
    final repeatedBuilds = paneBuilds[0] - initial;
    debugPrint('NAV0720 reselect_taps=4 selected_pane_builds=$repeatedBuilds');
    expect(find.text('kept on selected tap'), findsOneWidget);
    await tester.tap(find.text('Seasons'));
    await tester.pump();
    expect(find.text('Seasons pane'), findsOneWidget);
    expect(find.text('Schedule pane'), findsNothing);
    expect(paneBuilds[1], 1);
    expect(repeatedBuilds, 0);
  });
}
