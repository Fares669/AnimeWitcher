import 'package:animewitcher/features/more/presentation/more_sidebar_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
