import 'dart:ui' show Tristate;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_bottom_sheets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<List<double>> _openSpeed(
  WidgetTester tester, {
  Size size = const Size(926, 428),
  double scale = 1,
  double rate = 1.25,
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
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => PlayerBottomSheets.showSpeedSelection(
                context: context,
                currentSpeed: rate,
                maxSpeed: 2,
                onSpeedSelected: changes.add,
              ),
              child: const Text('اختيار السرعة'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('اختيار السرعة'));
  await tester.pumpAndSettle();
  return changes;
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await (FontLoader(AppTheme.appFontFamily)..addFont(
          rootBundle.load('assets/fonts/readex_pro/ReadexPro-Regular.ttf'),
        ))
        .load();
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
