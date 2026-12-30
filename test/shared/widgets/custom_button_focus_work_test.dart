import 'package:animewitcher/shared/widgets/custom_widgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _TraceFocusNode extends FocusNode {
  bool get hasAttachedListeners => hasListeners;

  void notifyUnchangedFocus() => notifyListeners();
}

void main() {
  testWidgets('only visible focused button chrome rebuilds on input mode changes', (
    tester,
  ) async {
    final manager = FocusManager.instance;
    final previousStrategy = manager.highlightStrategy;
    final previousPlatform = debugDefaultTargetPlatformOverride;
    manager.highlightStrategy = FocusHighlightStrategy.alwaysTouch;
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() {
      manager.highlightStrategy = previousStrategy;
      debugDefaultTargetPlatformOverride = previousPlatform;
    });

    final nodes = List.generate(8, (_) => _TraceFocusNode());
    final keys = List.generate(8, (index) => ValueKey('button-$index'));
    final lastHighlight = ValueNotifier(false);
    final pressed = <int>[];
    addTearDown(lastHighlight.dispose);
    for (final node in nodes) {
      addTearDown(node.dispose);
    }

    Widget button(int index, {bool showHighlight = true}) => CustomButton(
      key: keys[index],
      focusNode: nodes[index],
      isPrimary: index == 2,
      showFocusHighlight: showHighlight,
      onPressed: () => pressed.add(index),
      child: Text('زر $index'),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Directionality(
            textDirection: TextDirection.rtl,
            child: Wrap(
              children: [
                for (var i = 0; i < 7; i++) button(i),
                ValueListenableBuilder<bool>(
                  valueListenable: lastHighlight,
                  builder: (_, highlight, _) =>
                      button(7, showHighlight: highlight),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // The AnimatedContainer is the actual outer widget returned by
    // CustomButton.build, not a synthetic counter inside its child.
    AnimatedContainer chrome(int index) {
      final element = tester.element(find.byKey(keys[index]));
      final children = <Widget>[];
      element.visitChildElements((child) => children.add(child.widget));
      return children.single as AnimatedContainer;
    }

    List<AnimatedContainer> snapshot() => [
      for (var i = 0; i < nodes.length; i++) chrome(i),
    ];

    List<int> changedFrom(List<AnimatedContainer> previous) => [
      for (var i = 0; i < nodes.length; i++)
        if (!identical(chrome(i), previous[i])) i,
    ];

    bool ring(int index) =>
        (chrome(index).decoration! as BoxDecoration).border != null;

    Color? foreground(int index) => tester
        .widget<TextButton>(
          find.descendant(
            of: find.byKey(keys[index]),
            matching: find.byType(TextButton),
          ),
        )
        .style
        ?.foregroundColor
        ?.resolve(const <WidgetState>{});

    Color? primaryFill() => tester
        .widget<FilledButton>(
          find.descendant(
            of: find.byKey(keys[2]),
            matching: find.byType(FilledButton),
          ),
        )
        .style
        ?.backgroundColor
        ?.resolve(const <WidgetState>{});

    final colors = Theme.of(tester.element(find.byKey(keys.first))).colorScheme;
    expect(
      Directionality.of(tester.element(find.byKey(keys.first))),
      TextDirection.rtl,
    );

    Future<void> focus(int index) async {
      nodes[index].requestFocus();
      manager.applyFocusChangesIfNeeded();
      await tester.pumpAndSettle();
      expect(manager.primaryFocus, same(nodes[index]));
    }

    Future<void> setMode(FocusHighlightStrategy mode) async {
      manager.highlightStrategy = mode;
      await tester.pumpAndSettle();
    }

    await focus(0);
    expect(ring(0), isFalse);
    expect(foreground(0), colors.onSurface);
    expect(foreground(1), colors.onSurfaceVariant);

    var before = snapshot();
    await setMode(FocusHighlightStrategy.alwaysTraditional);
    expect(changedFrom(before), [0]);
    expect(ring(0), isTrue);
    expect(foreground(0), colors.onSurface);
    for (var i = 1; i < nodes.length; i++) {
      expect(ring(i), isFalse);
    }

    before = snapshot();
    await setMode(FocusHighlightStrategy.alwaysTouch);
    expect(changedFrom(before), [0]);
    expect(ring(0), isFalse);
    expect(foreground(0), colors.onSurface);

    // An unfocused button skipped both rebuilds, but must remember keyboard
    // mode for its next real focus gain, including foreground contrast.
    await setMode(FocusHighlightStrategy.alwaysTraditional);
    await focus(1);
    expect(ring(0), isFalse);
    expect(ring(1), isTrue);
    expect(foreground(0), colors.onSurfaceVariant);
    expect(foreground(1), colors.onSurface);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(pressed, [1]);

    await focus(2);
    expect(ring(2), isTrue);
    expect(primaryFill(), Color.lerp(colors.primary, Colors.white, .18));
    before = snapshot();
    await setMode(FocusHighlightStrategy.alwaysTouch);
    expect(changedFrom(before), [2]);
    expect(ring(2), isFalse);
    expect(primaryFill(), colors.primary);

    // Duplicate focus notifications have no presentation effect, even for
    // a focused button whose actual focus/color state has been retained.
    before = snapshot();
    for (final node in nodes) {
      node.notifyUnchangedFocus();
    }
    await tester.pumpAndSettle();
    expect(changedFrom(before), isEmpty);

    await focus(7);
    expect(ring(7), isFalse);
    expect(foreground(7), colors.onSurface);
    before = snapshot();
    await setMode(FocusHighlightStrategy.alwaysTraditional);
    expect(changedFrom(before), isEmpty);
    expect(ring(7), isFalse);
    expect(foreground(7), colors.onSurface);

    before = snapshot();
    await setMode(FocusHighlightStrategy.alwaysTouch);
    expect(changedFrom(before), isEmpty);
    await setMode(FocusHighlightStrategy.alwaysTraditional);
    expect(changedFrom(before), isEmpty);
    lastHighlight.value = true;
    await tester.pumpAndSettle();
    // Changing highlight eligibility sees the latest mode without another
    // focus or mode change.
    expect(ring(7), isTrue);
    expect(manager.primaryFocus, same(nodes[7]));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    for (final node in nodes) {
      expect(node.hasAttachedListeners, isFalse);
    }
    await setMode(FocusHighlightStrategy.alwaysTouch);
    expect(tester.takeException(), isNull);
  });
}
