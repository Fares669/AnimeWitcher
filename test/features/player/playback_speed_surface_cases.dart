part of 'playback_speed_dialog_test.dart';

void _registerSpeedSurface() {
  Future<void> snapshot(WidgetTester t, GlobalKey key) async {
    const prefix = String.fromEnvironment('AW_RATE_OUTPUT');
    if (prefix.isEmpty) return;
    final box = t.renderObject<RenderRepaintBoundary>(find.byKey(key));
    await t.runAsync(() async {
      final image = await box.toImage(pixelRatio: 2);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File('$prefix-rate.png').writeAsBytes(bytes.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  }

  Finder getHeader() => find.text('سرعة التشغيل');
  Finder getStep(IconData icon) => find.widgetWithIcon(IconButton, icon);

  testWidgets(
    'P404 Arabic title has a native paragraph direction without flipping the rate rail',
    (t) async {
      await _openSpeed(t);
      final heading = t.renderObject<RenderParagraph>(getHeader());
      expect(heading.textDirection, TextDirection.rtl);
      expect(
        t.getCenter(getStep(Icons.remove)).dx,
        lessThan(t.getCenter(getStep(Icons.add)).dx),
      );
    },
  );
  testWidgets('P405 speed title is a navigable accessibility heading', (
    t,
  ) async {
    await _openSpeed(t);
    expect(t.getSemantics(getHeader()).flagsCollection.isHeader, isTrue);
  });
  testWidgets(
    'P406 small landscape retains speed and close with enlarged text',
    (t) async {
      final changes = await _openSpeed(
        t,
        size: const Size(302, 166),
        scale: 3.2,
      );
      expect(t.takeException(), isNull);
      final plus = getStep(Icons.add);
      await t.ensureVisible(plus);
      await t.pumpAndSettle();
      expect(plus.hitTestable(), findsOneWidget);
      await t.tap(plus);
      await t.pumpAndSettle();
      expect(changes.single, closeTo(1.35, .00001));
      expect(getStep(Icons.close).hitTestable(), findsOneWidget);
    },
  );
  testWidgets('P407 a narrow sheet keeps the formatted rate on one line', (
    t,
  ) async {
    await _openSpeed(t, size: const Size(214, 460), scale: 3.2, rate: 1.35);
    final paragraph = t.renderObject<RenderParagraph>(find.text('1.35x'));
    final boxes = paragraph.getBoxesForSelection(
      const TextSelection(baseOffset: 0, extentOffset: 5),
    );
    expect(boxes.map((b) => b.top).toSet(), hasLength(1));
    expect(paragraph.didExceedMaxLines, isFalse);
  });
  testWidgets('P408 chip visual selection agrees with a custom speed readout', (
    t,
  ) async {
    await _openSpeed(t, rate: 1.242);
    expect(find.text('1.24x'), findsOneWidget);
    final chip = find.widgetWithText(InkWell, '1.25x').last;
    expect(t.getSemantics(chip).flagsCollection.isSelected, Tristate.isFalse);
  });
  testWidgets('P409 repeated tenth steps cannot persist binary decimal tails', (
    t,
  ) async {
    final edits = await _openSpeed(t, rate: 1);
    for (var n = 0; n < 3; n++) {
      await t.tap(getStep(Icons.add));
      await t.pumpAndSettle();
    }
    expect(edits, [1.1, 1.2, 1.3]);
  });
  testWidgets(
    'P410 slider end still honors a hardware cap between two hundredths',
    (t) async {
      final edits = await _openSpeed(t, rate: 1.2, maxRate: 1.245);
      await t.tap(getStep(Icons.add));
      await t.pumpAndSettle();
      expect(edits, [1.245]);
      expect(t.widget<IconButton>(getStep(Icons.add)).onPressed, isNull);
    },
  );
  testWidgets(
    'P411 two close activations cannot dismiss the underlying player',
    (t) async {
      final edits = await _openSpeed(t);
      final close = t.widget<IconButton>(getStep(Icons.close)).onPressed!;
      close();
      close();
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('اختيار السرعة').hitTestable(), findsOneWidget);
      expect(edits, isEmpty);
    },
  );
  testWidgets('P412 a covered close callback must not pop an unrelated modal', (
    t,
  ) async {
    await _openSpeed(t);
    final close = t.widget<IconButton>(getStep(Icons.close)).onPressed!;
    final context = t.element(getHeader());
    final other = showDialog<void>(
      context: context,
      builder: (c) => const Dialog(child: Text('تنبيه جديد')),
    );
    await t.pumpAndSettle();
    close();
    await t.pumpAndSettle();
    expect(find.text('تنبيه جديد'), findsOneWidget);
    Navigator.pop(t.element(find.text('تنبيه جديد')));
    await t.pumpAndSettle();
    await other;
    expect(getHeader(), findsOneWidget);
  });
  testWidgets('P413 release while picker is closing cannot change speed', (
    t,
  ) async {
    final edits = await _openSpeed(t);
    final onChanged = t.widget<Slider>(find.byType(Slider)).onChanged!;
    t.widget<IconButton>(getStep(Icons.close)).onPressed!();
    onChanged(1.5);
    await t.pumpAndSettle();
    expect(edits, isEmpty);
  });
  testWidgets('P414 a covered preset cannot dispatch through another dialog', (
    t,
  ) async {
    final edits = await _openSpeed(t);
    final press = t
        .widget<InkWell>(find.widgetWithText(InkWell, '1x').last)
        .onTap!;
    final other = showDialog<void>(
      context: t.element(getHeader()),
      builder: (c) => const Dialog(child: Text('تنبيه جديد')),
    );
    await t.pumpAndSettle();
    press();
    Navigator.pop(t.element(find.text('تنبيه جديد')));
    await t.pumpAndSettle();
    await other;
    expect(edits, isEmpty);
    expect(t.widget<Slider>(find.byType(Slider)).value, 1.25);
  });
  testWidgets('P415 an old close callback cannot consult a disposed context', (
    t,
  ) async {
    await _openSpeed(t);
    final close = t.widget<IconButton>(getStep(Icons.close)).onPressed!;
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    close();
    await t.pumpAndSettle();
    expect(find.text('اختيار السرعة'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'P416 compact steppers accept touches near the edge of a 48 point target',
    (t) async {
      final edits = await _openSpeed(t, rate: 1);
      final plus = getStep(Icons.add);
      final target = t.getSize(plus);
      debugPrint('DIALOG_STEP ${target.width}x${target.height}');
      expect(target.width, greaterThanOrEqualTo(48));
      expect(target.height, greaterThanOrEqualTo(48));
      await t.tapAt(t.getCenter(plus) + const Offset(22, 0));
      await t.pumpAndSettle();
      expect(edits, [1.1]);
    },
  );
  testWidgets('P417 184-wide split pane retains a tappable slider track', (
    t,
  ) async {
    final key = GlobalKey();
    final edits = await _openSpeed(t, size: const Size(184, 520), capture: key);
    await snapshot(t, key);
    expect(t.takeException(), isNull);
    final slider = find.byType(Slider);
    final track = t.getRect(slider);
    debugPrint('DIALOG_TRACK ${track.width}');
    expect(track.width, greaterThanOrEqualTo(96));
    await t.tapAt(Offset(track.center.dx + 12, track.center.dy));
    await t.pumpAndSettle();
    expect(edits, isNotEmpty);
    expect(edits.last, greaterThan(1.25));
  });
  testWidgets('P418 long numeric preset fits a narrow split screen', (t) async {
    await _openSpeed(t, size: const Size(164, 520), scale: 3.2, rate: 1);
    final preset = find.widgetWithText(InkWell, '1.25x').last;
    await t.ensureVisible(preset);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(
      t.renderObject<RenderParagraph>(find.text('1.25x')).didExceedMaxLines,
      isFalse,
    );
    expect(preset.hitTestable(), findsOneWidget);
  });
}
