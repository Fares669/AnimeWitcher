import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _Panes {
  final start = FocusNode(debugLabel: 'initial keyboard target');
  final row = FocusNode(debugLabel: 'setting focus observer');
  final other = FocusNode(debugLabel: 'inert target in a neighboring pane');
  final settingsScroll = ScrollController();
  final otherScroll = ScrollController();
  int activations = 0;

  void dispose() {
    start.dispose();
    row.dispose();
    other.dispose();
    settingsScroll.dispose();
    otherScroll.dispose();
  }
}

Future<_Panes> _open(WidgetTester tester) async {
  tester.view.physicalSize = const Size(760, 260);
  tester.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  final panes = _Panes();
  addTearDown(() {
    tester.view.reset();
    debugDefaultTargetPlatformOverride = null;
    panes.dispose();
  });
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Directionality(
          textDirection: TextDirection.rtl,
          child: Row(
            children: [
              Expanded(
                child: FocusTraversalGroup(
                  child: SingleChildScrollView(
                    controller: panes.settingsScroll,
                    child: Column(
                      children: [
                        TextButton(
                          focusNode: panes.start,
                          onPressed: () {},
                          child: const Text('بدء التركيز'),
                        ),
                        const SizedBox(height: 124),
                        SettingsTile(
                          icon: Icons.settings_outlined,
                          title: 'إعداد العرض',
                          focusNode: panes.row,
                          onTap: () => panes.activations++,
                        ),
                        const SizedBox(height: 400),
                      ],
                    ),
                  ),
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  controller: panes.otherScroll,
                  child: Column(
                    children: [
                      const SizedBox(height: 530),
                      Focus(
                        focusNode: panes.other,
                        skipTraversal: true,
                        child: const SizedBox(
                          height: 56,
                          child: Text('عنصر في الجزء الآخر'),
                        ),
                      ),
                      const SizedBox(height: 530),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  return panes;
}

void main() {
  testWidgets(
    'F10K-014 a retired setting focus does not scroll the next pane',
    (tester) async {
      final panes = await _open(tester);
      final settingsTarget = panes.row.descendants.firstWhere(
        (node) => node.canRequestFocus && !node.skipTraversal,
      );
      final manager = FocusManager.instance;
      // Emulate two focus changes before paint, without a traversal policy
      // requesting a second scroll. Only the row queues a deferred centering.
      settingsTarget.requestFocus();
      manager.applyFocusChangesIfNeeded();
      expect(panes.row.hasFocus, isTrue);
      panes.other.requestFocus();
      manager.applyFocusChangesIfNeeded();
      expect(panes.row.hasFocus, isFalse);
      expect(panes.other.hasPrimaryFocus, isTrue);
      await tester.pumpAndSettle();
      expect(panes.otherScroll.offset, 0);
      expect(panes.settingsScroll.offset, 0);
      expect(panes.activations, 0);
    },
  );

  testWidgets(
    'F10K-015 Tab still centers a current row and Enter activates once',
    (tester) async {
      final panes = await _open(tester);
      panes.start.requestFocus();
      await tester.pumpAndSettle();
      expect(panes.start.hasPrimaryFocus, isTrue);
      expect(panes.settingsScroll.offset, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(panes.row.hasFocus, isTrue);
      expect(panes.settingsScroll.offset, greaterThan(0));
      expect(panes.otherScroll.offset, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(panes.activations, 1);
    },
  );
}
