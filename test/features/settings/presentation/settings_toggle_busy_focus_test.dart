import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _first = ValueKey<String>('first-toggle');
const _second = ValueKey<String>('second-toggle');

class _Controls {
  final start = FocusNode(debugLabel: 'initial keyboard control');
  final held = Completer<void>();
  final firstChanges = <bool>[];
  final secondChanges = <bool>[];
  bool firstValue = false;
  bool secondValue = false;
}

Future<_Controls> _open(WidgetTester tester, {bool disabled = false}) async {
  tester.view.physicalSize = const Size(440, 520);
  tester.view.devicePixelRatio = 1;
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  final controls = _Controls();
  addTearDown(() {
    tester.view.reset();
    debugDefaultTargetPlatformOverride = null;
    controls.start.dispose();
    if (!controls.held.isCompleted) controls.held.complete();
  });
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(navigationMode: NavigationMode.traditional),
        child: child!,
      ),
      home: Scaffold(
        body: Directionality(
          textDirection: TextDirection.rtl,
          child: StatefulBuilder(
            builder: (context, setState) => Column(
              children: [
                TextButton(
                  focusNode: controls.start,
                  onPressed: () {},
                  child: const Text('بدء التركيز'),
                ),
                SettingsToggleTile(
                  key: _first,
                  icon: Icons.settings_outlined,
                  title: 'خيار تجريبي أول',
                  value: controls.firstValue,
                  onChanged: disabled
                      ? null
                      : (value) async {
                          controls.firstChanges.add(value);
                          await controls.held.future;
                          if (context.mounted) {
                            setState(() => controls.firstValue = value);
                          }
                        },
                ),
                SettingsToggleTile(
                  key: _second,
                  icon: Icons.settings_outlined,
                  title: 'خيار تجريبي ثان',
                  value: controls.secondValue,
                  onChanged: (value) async {
                    controls.secondChanges.add(value);
                    setState(() => controls.secondValue = value);
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  controls.start.requestFocus();
  await tester.pumpAndSettle();
  return controls;
}

bool _focusedIn(WidgetTester tester, Key key) {
  final scope = tester.element(find.byKey(key));
  var found = false;
  FocusManager.instance.primaryFocus?.context?.visitAncestorElements((parent) {
    found = found || identical(parent, scope);
    return !found;
  });
  return found;
}

Finder _switch(Key owner) =>
    find.descendant(of: find.byKey(owner), matching: find.byType(Switch));

void main() {
  testWidgets(
    'F10K-016 a busy Settings toggle keeps keyboard focus without another action',
    (tester) async {
      final controls = await _open(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(_focusedIn(tester, _first), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(controls.firstChanges, [true]);
      expect(find.text('جارٍ الحفظ…'), findsOneWidget);
      expect(
        _focusedIn(tester, _first),
        isTrue,
        reason: 'A pending choice must not reset the Tab position.',
      );
      expect(tester.widget<Switch>(_switch(_first)).onChanged, isNull);
      expect(
        tester
            .getSemantics(_switch(_first))
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isFalse,
        reason: 'Keeping keyboard focus must not announce an actionable busy switch.',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.tapAt(tester.getCenter(_switch(_first)));
      await tester.pumpAndSettle();
      expect(controls.firstChanges, [true]);

      controls.held.complete();
      await tester.pumpAndSettle();
      expect(_focusedIn(tester, _first), isTrue);
      expect(tester.widget<Switch>(_switch(_first)).value, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(_focusedIn(tester, _second), isTrue);
      expect(controls.secondChanges, isEmpty);
    },
  );

  testWidgets(
    'F10K-017 a permanently unavailable setting is still skipped by Tab',
    (tester) async {
      final controls = await _open(tester, disabled: true);
      expect(controls.start.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(_focusedIn(tester, _first), isFalse);
      expect(_focusedIn(tester, _second), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(controls.firstChanges, isEmpty);
      expect(controls.secondChanges, [true]);
    },
  );
}
