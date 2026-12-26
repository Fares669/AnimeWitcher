part of 'player_scrub_safety_test.dart';

class _ClockWriteSettings extends _Settings {
  final values = <bool>[];
  final pending = <Completer<void>>[];

  @override
  Future<void> setShowRemainingTime(bool value) async {
    values.add(value);
    final write = Completer<void>();
    pending.add(write);
    await write.future;
    await super.setShowRemainingTime(value);
  }

  void releasePending() {
    for (final write in pending) {
      if (!write.isCompleted) write.complete();
    }
  }
}

void _registerClockPreferenceFeedback() {
  const elapsedTime = '0:05 / 2:00';
  const remainingTime = '-1:55 / 2:00';
  const saveError = 'تعذّر حفظ طريقة عرض الوقت. حاول مرة أخرى.';

  Future<void> tapClock(WidgetTester tester, String readout) async {
    await tester.tap(find.text(readout).hitTestable());
    await tester.pump();
  }

  testWidgets('P574 local save failure preserves readout and offers a retry', (
    tester,
  ) async {
    final settings = _ClockWriteSettings();
    final fixture = await _mount(tester, createSettings: () => settings);
    try {
      await tapClock(tester, elapsedTime);
      expect(settings.values, [true]);
      expect(find.text(elapsedTime), findsOneWidget);
      settings.pending.single.completeError(
        StateError('fixture save rejected'),
      );
      await tester.pumpAndSettle();
      final messageCount = find.text(saveError).evaluate().length;
      debugPrint('CLOCK574 save failure messages=$messageCount');
      expect(tester.takeException(), isNull);
      expect(messageCount, 1);
      expect(find.byType(SnackBar), findsNothing);
      final context = tester.element(find.byType(M3ToastOverlay));
      final notices = notificationServiceOf(context).toasts;
      expect(notices.single.type, ToastType.error);
      expect(find.text(elapsedTime), findsOneWidget);
      expect(find.text(remainingTime), findsNothing);

      await tapClock(tester, elapsedTime);
      expect(settings.values, [true, true]);
      settings.pending.last.complete();
      await tester.pumpAndSettle();
      expect(find.text(remainingTime), findsOneWidget);
      expect(fixture.controller.seeks, isEmpty);
    } finally {
      settings.releasePending();
      await tester.pump();
      await fixture.unmount();
    }
  });

  testWidgets('P575 repeated requests during one save write only once', (
    tester,
  ) async {
    final settings = _ClockWriteSettings();
    final fixture = await _mount(tester, createSettings: () => settings);
    try {
      await tapClock(tester, elapsedTime);
      await tapClock(tester, elapsedTime);
      await tapClock(tester, elapsedTime);
      final count = settings.values.length;
      debugPrint('CLOCK575 pending writes=$count');
      settings.releasePending();
      await tester.pumpAndSettle();
      expect(count, 1);
      expect(settings.values, [true]);
      expect(find.text(remainingTime), findsOneWidget);
      expect(find.text(saveError), findsNothing);
      expect(fixture.controller.seeks, isEmpty);
    } finally {
      settings.releasePending();
      await tester.pump();
      await fixture.unmount();
    }
  });

  testWidgets(
    'P576 completed saves still switch the readout in both directions',
    (tester) async {
      final settings = _ClockWriteSettings();
      final fixture = await _mount(tester, createSettings: () => settings);
      try {
        await tapClock(tester, elapsedTime);
        settings.pending.single.complete();
        await tester.pumpAndSettle();
        expect(find.text(remainingTime), findsOneWidget);

        final elapsedAction = find.text(remainingTime);
        Focus.of(tester.element(elapsedAction)).requestFocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(settings.values, [true, false]);
        settings.pending.last.complete();
        await tester.pumpAndSettle();
        expect(find.text(elapsedTime), findsOneWidget);
        expect(find.text(saveError), findsNothing);
        expect(fixture.controller.seeks, isEmpty);
        expect(tester.takeException(), isNull);
      } finally {
        settings.releasePending();
        await tester.pump();
        await fixture.unmount();
      }
    },
  );
}
