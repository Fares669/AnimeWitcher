import 'dart:io';
import 'dart:ui' as ui show ImageByteFormat;
import 'dart:ui' show Tristate;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_bottom_sheets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

part 'playback_speed_surface_cases.dart';
part 'playback_speed_label_cases.dart';

Future<List<double>> _openSpeed(
  WidgetTester tester, {
  Size size = const Size(926, 428),
  double scale = 1,
  double rate = 1.25,
  double maxRate = 2,
  bool reduceMotion = false,
  FocusNode? opener,
  GlobalKey? capture,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final changes = <double>[];
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      theme: AppTheme.createDarkTheme(null),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(scale),
          disableAnimations: reduceMotion,
        ),
        child: capture == null
            ? child!
            : RepaintBoundary(key: capture, child: child),
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              focusNode: opener,
              onPressed: () => PlayerBottomSheets.showSpeedSelection(
                context: context,
                currentSpeed: rate,
                maxSpeed: maxRate,
                onSpeedSelected: changes.add,
              ),
              child: const Text('اختيار السرعة'),
            ),
          ),
        ),
      ),
    ),
  );
  if (opener == null) {
    await tester.tap(find.text('اختيار السرعة'));
  } else {
    opener.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  }
  await tester.pumpAndSettle();
  return changes;
}

void main() {
  group('rate surface', _registerSpeedSurface);
  group('rate announcement', _registerSpeedLabels);
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
    await (FontLoader(AppTheme.appFontFamily)..addFont(
          rootBundle.load('assets/fonts/readex_pro/ReadexPro-Regular.ttf'),
        ))
        .load();
  });


  testWidgets('994 unsupported speed leaves the transport route usable', (
    tester,
  ) async {
    final opener = FocusNode();
    addTearDown(opener.dispose);
    final changes = await _openSpeed(tester, maxRate: 0, opener: opener);
    expect(tester.takeException(), isNull);
    expect(find.byType(Dialog), findsNothing);
    expect(opener.hasPrimaryFocus, isTrue);
    expect(changes, isEmpty);
  });

  testWidgets('995 nonfinite source cap cannot expose false speed choices', (
    tester,
  ) async {
    final changes = await _openSpeed(tester, maxRate: double.nan);
    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(Slider), findsNothing);
    expect(changes, isEmpty);
  });

  testWidgets('996 an oversized engine ceiling stays within the UI cap', (
    tester,
  ) async {
    final changes = await _openSpeed(tester, rate: 4.5, maxRate: 20);
    final slider = tester.widget<Slider>(find.byType(Slider));
    expect((slider.value, slider.max), (3.0, 3.0));
    expect(changes, isEmpty);
  });

  testWidgets('997 opening clamps a finite stale rate without writing settings', (
    tester,
  ) async {
    final changes = await _openSpeed(tester, rate: 1.8, maxRate: 1.3);
    final slider = tester.widget<Slider>(find.byType(Slider));
    expect((slider.value, slider.max), (1.3, 1.3));
    expect(changes, isEmpty);
  });

  testWidgets('998 missing current speed does not look like the fastest preset', (
    tester,
  ) async {
    final changes = await _openSpeed(tester, rate: double.infinity);
    final slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.value, 1.0);
    expect(changes, isEmpty);
  });

  testWidgets('999 popup never offers a preset above the exact source ceiling', (
    tester,
  ) async {
    final changes = await _openSpeed(tester, rate: 1, maxRate: 1.2495);
    expect(find.widgetWithText(InkWell, '1.25x'), findsNothing);
    expect(find.widgetWithText(InkWell, '1x'), findsOneWidget);
    expect(changes, isEmpty);
  });

  testWidgets('1000 stepping past the minimum commits it once and disables minus', (
    tester,
  ) async {
    final changes = await _openSpeed(tester, rate: 0.3);
    await tester.tap(find.byIcon(Icons.remove));
    await tester.pumpAndSettle();
    expect(changes, [0.25]);
    final minus = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.remove),
    );
    expect(minus.onPressed, isNull);
  });

  testWidgets('1001 popup readout and preset use the shared short speed label', (
    tester,
  ) async {
    final changes = await _openSpeed(tester, rate: 1.5);
    expect(find.text('1.50x'), findsNothing);
    expect(find.text('1.5x'), findsNWidgets(2));
    expect(changes, isEmpty);
  });

  testWidgets('1002 accessibility reads the actual speed, not slider percent', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await _openSpeed(tester, rate: 1.25);
      final speech = tester.semantics
          .simulatedAccessibilityTraversal()
          .map((node) => node.getSemanticsData())
          .singleWhere((item) => item.flagsCollection.isSlider);
      expect(
        (speech.value, speech.increasedValue, speech.decreasedValue),
        ('1.25x', '1.3x', '1.2x'),
      );
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('1003 reduced motion keeps both speed focus controls stable', (
    tester,
  ) async {
    await _openSpeed(tester, reduceMotion: true);
    final chip = find.widgetWithText(InkWell, '1.25x').last;
    Focus.of(tester.element(find.text('1.25x').last)).requestFocus();
    await tester.pumpAndSettle();
    final preset = tester.widget<AnimatedScale>(
      find.descendant(of: chip, matching: find.byType(AnimatedScale)).first,
    );
    expect((preset.scale, preset.duration), (1, Duration.zero));
    final add = find.byIcon(Icons.add);
    Focus.of(tester.element(add)).requestFocus();
    await tester.pumpAndSettle();
    final step = tester.widget<AnimatedScale>(
      find.ancestor(of: add, matching: find.byType(AnimatedScale)).first,
    );
    expect((step.scale, step.duration), (1, Duration.zero));
  });

  testWidgets('1004 ordinary keyboard focus still animates its selected control', (
    tester,
  ) async {
    await _openSpeed(tester);
    final chip = find.widgetWithText(InkWell, '1.25x').last;
    Focus.of(tester.element(find.text('1.25x').last)).requestFocus();
    await tester.pumpAndSettle();
    final preset = tester.widget<AnimatedScale>(
      find.descendant(of: chip, matching: find.byType(AnimatedScale)).first,
    );
    expect(preset.scale, greaterThan(1));
    expect(preset.duration, greaterThan(Duration.zero));
  });

  testWidgets('1005 Escape closes rate dialog and restores keyboard opener', (
    tester,
  ) async {
    final opener = FocusNode();
    addTearDown(opener.dispose);
    final changes = await _openSpeed(tester, opener: opener);
    expect(find.byType(Dialog), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(opener.hasPrimaryFocus, isTrue);
    expect(changes, isEmpty);
  });

  testWidgets('1006 tab wraps inside the modal without committing a speed', (
    tester,
  ) async {
    final opener = FocusNode();
    addTearDown(opener.dispose);
    final changes = await _openSpeed(tester, opener: opener);
    Focus.of(tester.element(find.text('2x').last)).requestFocus();
    await tester.pumpAndSettle();
    for (var index = 0; index < 8; index++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(opener.hasPrimaryFocus, isFalse);
    }
    expect(find.byType(Dialog), findsOneWidget);
    expect(changes, isEmpty);
  });

  testWidgets('1007 last fractional step sends the actual engine ceiling', (
    tester,
  ) async {
    final changes = await _openSpeed(tester, rate: 1, maxRate: 1.03);
    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    expect(changes, [1.03]);
    final plus = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.add),
    );
    expect(plus.onPressed, isNull);
  });

  for (final size in [const Size(768, 1024), const Size(640, 320)]) {
    testWidgets(
      'large Arabic playback speed keeps all choices and Close accessible at $size',
      (tester) async {
        final result = await _openSpeed(tester, size: size, scale: 3);
        expect(tester.takeException(), isNull);
        final last = find.widgetWithText(InkWell, '2x').last;
        await tester.ensureVisible(last);
        await tester.pumpAndSettle();
        expect(last.hitTestable(), findsOneWidget);
        await tester.tap(last);
        await tester.pumpAndSettle();
        expect(result, [2.0]);
        final close = find.byIcon(Icons.close);
        expect(close.hitTestable(), findsOneWidget);
        await tester.tap(close);
        await tester.pumpAndSettle();
        expect(find.byType(Dialog), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'speed step controls have distinct accessible names and a named dismiss',
    (tester) async {
      final result = await _openSpeed(tester, size: const Size(1000, 700));
      final plus = find.byTooltip('زيادة سرعة التشغيل');
      final minus = find.byTooltip('تقليل سرعة التشغيل');
      expect(plus, findsOneWidget);
      expect(minus, findsOneWidget);
      await tester.tap(plus);
      await tester.tap(minus);
      await tester.pumpAndSettle();
      expect(result.length, 2);
      expect(result.last, closeTo(1.25, 0.00001));
      expect(
        find.byTooltip(
          MaterialLocalizations.of(tester.element(plus)).closeButtonTooltip,
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'speed presets expose the selected speed after touching another rate',
    (tester) async {
      final result = await _openSpeed(tester, size: const Size(1000, 700));
      final one = find.widgetWithText(InkWell, '1x').last;
      expect(
        tester.getSemantics(one).flagsCollection.isSelected,
        Tristate.isFalse,
      );
      await tester.tap(one);
      await tester.pumpAndSettle();
      expect(result, [1.0]);
      expect(
        tester
            .getSemantics(find.widgetWithText(InkWell, '1x').last)
            .flagsCollection
            .isSelected,
        Tristate.isTrue,
      );
    },
  );

  testWidgets(
    'max speed and reselecting the current preset do not persist a duplicate rate',
    (tester) async {
      final result = await _openSpeed(
        tester,
        size: const Size(1000, 700),
        rate: 2,
      );
      final button = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.add),
      );
      expect(button.onPressed, isNull);
      await tester.tap(find.widgetWithText(InkWell, '2x').last);
      await tester.pumpAndSettle();
      expect(result, isEmpty);
      await tester.tap(find.byIcon(Icons.remove));
      await tester.pumpAndSettle();
      expect(result.single, closeTo(1.9, 0.00001));
      expect(
        tester
            .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.add))
            .onPressed,
        isNotNull,
      );
    },
  );

  testWidgets('large speed presets can expand to fit the full decimal speed', (
    tester,
  ) async {
    await _openSpeed(tester, size: const Size(1000, 700), scale: 3);
    final label = find.text('1.25x').last;
    final paragraph = tester.renderObject<RenderParagraph>(label);
    expect(paragraph.didExceedMaxLines, isFalse);
  });
  testWidgets(
    'keyboard traversal and directional selection reach the real speed controls',
    (tester) async {
      final result = await _openSpeed(
        tester,
        size: const Size(1000, 700),
        rate: 1.0,
      );
      // The close button is initially focused; the slider is intentionally
      // touch-adjustable but omitted from keyboard traversal.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(result.length, 1);
      expect(result.single, closeTo(0.9, 0.00001));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(result.last, closeTo(1, 0.00001));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(result.last, 0.25);
      // A TV direction/confirm pair selects the adjacent 1x preset, independent
      // of tab order within the row.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(result, [0.9, 1.0, 0.25, 1.0]);
    },
  );
}
