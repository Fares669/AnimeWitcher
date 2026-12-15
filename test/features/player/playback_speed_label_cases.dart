part of 'playback_speed_dialog_test.dart';

void _registerSpeedLabels() {
  final slider = find.semantics.byPredicate(
    (node) =>
        !node.isMergedIntoParent &&
        node.getSemanticsData().flagsCollection.isSlider,
  );
  SemanticsData announcement() => slider.evaluate().single.getSemanticsData();

  testWidgets('P565 announces the actual saved speed between slider ticks', (
    tester,
  ) async {
    final changes = await _openSpeed(tester, rate: 1.22);

    expect(find.text('1.22x'), findsOneWidget);
    expect(changes, isEmpty);
    final data = announcement();
    debugPrint('RATE_P565 slider name="${data.label}", value=${data.value}');
    expect((data.label, data.value), ('سرعة التشغيل', '1.22x'));
  });

  testWidgets('P566 reset has a single announced 1x preset', (tester) async {
    final changes = await _openSpeed(tester, rate: 1.35);
    final reset = find.widgetWithText(InkWell, '1x');
    await tester.ensureVisible(reset);
    await tester.pumpAndSettle();
    await tester.tap(reset);
    await tester.pumpAndSettle();

    expect(changes, [1.0]);
    // The readout still paints, but only the preset is a bare 1x label.
    expect(find.text('1x'), findsNWidgets(2));
    expect(
      tester.getSemantics(reset).flagsCollection.isSelected,
      Tristate.isTrue,
    );
    final tree = tester.semantics.simulatedAccessibilityTraversal();
    final count = tree.where((node) => node.label == '1x').length;
    final value = announcement().value;
    debugPrint('RATE_P566 1x label stops=$count slider value=$value');
    expect((count, value), (1, '1x'));
  });

  testWidgets('P567 assistive slider actions still change and report speed', (
    tester,
  ) async {
    final changes = await _openSpeed(tester, rate: 1.25);
    final data = announcement();
    expect((data.increasedValue, data.decreasedValue), ('1.3x', '1.2x'));

    tester.semantics.increase(slider);
    await tester.pumpAndSettle();
    expect(announcement().value, '1.3x');
    tester.semantics.decrease(slider);
    await tester.pumpAndSettle();
    debugPrint('RATE_P567 assistive writes=$changes');
    expect(changes, [1.3, 1.25]);
    expect(announcement().value, '1.25x');
  });
}
