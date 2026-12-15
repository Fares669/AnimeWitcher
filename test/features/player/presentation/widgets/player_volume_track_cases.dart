part of 'player_device_volume_widget_test.dart';

class _GatedDevice extends _DeviceVolume {
  final gate = Completer<void>();
  double? reported;
  @override
  Future<double> setVolumeLevel(double value) async {
    writes.add(value);
    if (writes.length == 1) await gate.future;
    device = reported ?? value;
    return device;
  }
}

void _registerVolumeTrackJourneys(
  Future<void> Function(WidgetTester, _DeviceVolume) mount,
  Future<void> Function(WidgetTester, double) tapLevel,
) {
  final track = find.byWidgetPredicate(
    (widget) =>
        widget is GestureDetector && widget.onHorizontalDragUpdate != null,
  );
  Future<TestGesture> start(WidgetTester tester, double level) {
    final box = tester.getRect(track);
    return tester.startGesture(
      Offset(box.left + box.width * level, box.center.dy),
    );
  }

  Future<void> move(WidgetTester tester, TestGesture pointer, double level) {
    final box = tester.getRect(track);
    return pointer.moveTo(Offset(box.left + box.width * level, box.center.dy));
  }

  Future<void> focus(WidgetTester tester) async {
    // Mute then the volume track. Directionality must not swap level order.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }

  testWidgets('P054 an aborted press does not change device volume', (
    tester,
  ) async {
    final c = _DeviceVolume();
    await mount(tester, c);
    final pointer = await start(tester, .95);
    await tester.pump(const Duration(milliseconds: 150));
    await pointer.cancel();
    await tester.pumpAndSettle();
    expect(c.writes, isEmpty);
    expect(find.byTooltip('20%'), findsOneWidget);
  });

  testWidgets('P055 crossing the drag threshold immediately adjusts sound', (
    tester,
  ) async {
    final c = _DeviceVolume();
    await mount(tester, c);
    final pointer = await start(tester, .20);
    await move(tester, pointer, .68);
    await tester.pump();
    expect(c.device, closeTo(.68, .001));
    await pointer.up();
    await tester.pumpAndSettle();
    expect(find.byTooltip('68%'), findsOneWidget);
  });

  testWidgets('P056 releasing before another frame commits the final level', (
    tester,
  ) async {
    final c = _DeviceVolume();
    await mount(tester, c);
    final pointer = await start(tester, .20);
    await move(tester, pointer, .52);
    await move(tester, pointer, .91);
    await pointer.up();
    await tester.pumpAndSettle();
    expect(c.device, closeTo(.91, .001));
    expect(find.byTooltip('91%'), findsOneWidget);
  });

  testWidgets(
    'P057 release reconciles coarse device steps without another write',
    (tester) async {
      final c = _GatedDevice()..reported = .75;
      c.gate.complete();
      await mount(tester, c);
      final pointer = await start(tester, .20);
      await move(tester, pointer, .54);
      await tester.pump();
      await move(tester, pointer, .77);
      await tester.pump();
      final count = c.writes.length;
      expect(c.writes.last, closeTo(.77, .001));
      await pointer.up();
      await tester.pumpAndSettle();
      expect(c.writes.length, count);
      expect(find.byTooltip('75%'), findsOneWidget);
    },
  );

  testWidgets('P058 moving beyond full volume does not flood the platform', (
    tester,
  ) async {
    final c = _DeviceVolume();
    await mount(tester, c);
    final pointer = await start(tester, .20);
    await move(tester, pointer, .55);
    await tester.pump();
    for (final level in [1.01, 1.05, 1.08, 1.21, 1.40]) {
      await move(tester, pointer, level);
      await tester.pump();
    }
    await pointer.up();
    await tester.pumpAndSettle();
    expect(c.writes.where((value) => value == 1), hasLength(1));
    expect(find.byTooltip('100%'), findsOneWidget);
  });

  testWidgets('P059 a rejected first write cannot discard a queued mute', (
    tester,
  ) async {
    final c = _GatedDevice();
    await mount(tester, c);
    await tapLevel(tester, .84);
    await tester.tap(find.byTooltip('كتم الصوت'));
    await tester.pump();
    c.gate.completeError(StateError('Earlier value failed'));
    await tester.pumpAndSettle();
    expect(c.writes.last, 0);
    expect(c.device, 0);
    expect(find.byTooltip('0%'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets(
    'P060 a repeated tap at the same value does not wake the device again',
    (tester) async {
      final c = _DeviceVolume();
      await mount(tester, c);
      await tapLevel(tester, .75);
      await tapLevel(tester, .75);
      expect(c.writes, [closeTo(.75, .001)]);
      expect(c.readCount, 2);
    },
  );

  testWidgets('P061 a non-finite read cannot make the volume look full', (
    tester,
  ) async {
    final c = _DeviceVolume();
    await mount(tester, c);
    final read = Completer<double>();
    c.readGate = read;
    await tapLevel(tester, .35);
    read.complete(double.nan);
    await tester.idle();
    await tester.pump();
    expect(find.byTooltip('35%'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'P062 screen reader can adjust a named volume level and stop at either end',
    (tester) async {
      final c = _DeviceVolume()..device = .97;
      await mount(tester, c);
      final target = find.bySemanticsLabel('مستوى الصوت');
      final slider = find.semantics.byLabel('مستوى الصوت');
      final first = tester.getSemantics(target).getSemanticsData();
      expect(first.value, '97%');
      expect(first.increasedValue, '100%');
      expect(first.decreasedValue, '92%');
      tester.semantics.increase(slider);
      await tester.pumpAndSettle();
      final last = tester.getSemantics(target).getSemanticsData();
      expect(last.hasAction(SemanticsAction.increase), isFalse);
      expect(c.device, 1);
      tester.semantics.decrease(slider);
      await tester.pumpAndSettle();
      expect(c.device, closeTo(.95, .001));
    },
  );

  testWidgets('P063 tab and arrows reach the level separately from mute', (
    tester,
  ) async {
    final c = _DeviceVolume();
    await mount(tester, c);
    await focus(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.byTooltip('25%'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.byTooltip('20%'), findsOneWidget);
    expect(c.writes.length, 2);
  });

  testWidgets('P064 Home and End take the focused level to its bounds once', (
    tester,
  ) async {
    final c = _DeviceVolume();
    await mount(tester, c);
    await focus(tester);
    for (final key in [
      LogicalKeyboardKey.home,
      LogicalKeyboardKey.home,
      LogicalKeyboardKey.end,
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }
    expect(c.writes, [0.0, 1.0]);
  });

  testWidgets('P065 the space beside the narrow bar is a usable touch target', (
    tester,
  ) async {
    final c = _DeviceVolume();
    await mount(tester, c);
    final center = tester.getCenter(track);
    await tester.tapAt(center + const Offset(0, 19));
    await tester.pumpAndSettle();
    expect(c.device, closeTo(.5, .001));
    expect(tester.getSize(track).height, greaterThanOrEqualTo(44));
  });
}
