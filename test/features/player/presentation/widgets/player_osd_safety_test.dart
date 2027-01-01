import 'dart:ui' as ui;

import 'package:animewitcher/features/player/presentation/widgets/hotstar_edge_rail.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_osd_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:animewitcher/features/player/presentation/player_gesture_handler.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('fractional level samples repaint the rail without replacing static leaves', (
    tester,
  ) async {
    const stock = bool.fromEnvironment('CYCLE12_RAIL_LEAVES_BASELINE');
    const size = Size(760, 300);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final handler = container.read(playerGestureHandlerProvider.notifier);
    final environment = ValueNotifier((viewport: size, scale: 1.0, family: 'Ahem', iconAlpha: 1.0));
    addTearDown(environment.dispose);
    var taps = 0;
    final rail = find.byType(HotstarEdgeRail);
    final track = find.descendant(of: rail, matching: find.byType(ClipRRect));
    await _mount(tester, size, onVideoTap: () => taps++, overlay: UncontrolledProviderScope(
      container: container,
      child: ValueListenableBuilder(
        valueListenable: environment,
        builder: (context, input, _) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            size: input.viewport,
            textScaler: TextScaler.linear(input.scale),
          ),
          child: DefaultTextStyle(
            style: TextStyle(fontFamily: input.family),
            child: IconTheme(
              data: IconThemeData(opacity: input.iconAlpha),
              child: PlayerOSDVolumeOverlay(
                getDuration: () => Duration.zero,
                formatDuration: (_) => '',
              ),
            ),
          ),
        ),
      ),
    ));
    handler.syncDeviceVolume(.5);
    await tester.pump();
    final text50 = find.text('50%');
    final down = find.byIcon(Icons.volume_down);
    expect(text50, findsOneWidget);
    expect(down, findsOneWidget);
    final trackBounds = tester.getRect(track);
    final railBounds = tester.getRect(rail);
    CustomPainter painter() => tester.widget<CustomPaint>(find.descendant(of: rail, matching: find.byType(CustomPaint))).painter!;
    Future<List<int>> pixels() async {
      RenderObject? node = tester.renderObject(rail);
      while (node != null && node is! RenderRepaintBoundary) { node = node.parent; }
      final boundary = node! as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 6);
        try {
          final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
          return data!.buffer.asUint8List();
        } finally {
          image.dispose();
        }
      }))!;
    }
    String? spoken() => tester.getSemantics(find.bySemanticsLabel('مستوى الصوت')).getSemanticsData().value;
    final beforePixels = await pixels();
    var percentReplacements = 0;
    var glyphReplacements = 0;
    var fillRepaints = 0;
    for (var sample = 1; sample <= 12; sample++) {
      final text = tester.widget<Text>(text50);
      final icon = tester.widget<Icon>(down);
      final previous = painter();
      handler.syncDeviceVolume(.5 + sample * .00035);
      await tester.pump();
      if (!identical(text, tester.widget<Text>(text50))) percentReplacements++;
      if (!identical(icon, tester.widget<Icon>(down))) glyphReplacements++;
      if (painter().shouldRepaint(previous)) fillRepaints++;
      expect(tester.getRect(track), trackBounds);
      expect(tester.getRect(rail), railBounds);
      expect(spoken(), '50%');
    }
    debugPrint('CYCLE12_RAIL_LEAVES percent=$percentReplacements glyph=$glyphReplacements fill=$fillRepaints');
    expect(percentReplacements, stock ? 12 : 0);
    expect(glyphReplacements, stock ? 12 : 0);
    expect(fillRepaints, 12);
    expect(listEquals<int>(beforePixels, await pixels()), isFalse, reason: 'Unrounded fill must still actually paint.');

    handler.syncDeviceVolume(.51);
    await tester.pump();
    expect(find.text('51%'), findsOneWidget);
    expect(down, findsOneWidget);
    expect(spoken(), '51%');
    handler.syncDeviceVolume(.70);
    await tester.pump();
    final text70 = find.text('70%');
    final up = find.byIcon(Icons.volume_up);
    expect(text70, findsOneWidget);
    expect(up, findsOneWidget);
    expect(down, findsNothing);
    expect(spoken(), '70%');

    final priorText = tester.widget<Text>(text70);
    final priorIcon = tester.widget<Icon>(up);
    environment.value = (viewport: size, scale: 2.0, family: 'MetricFixture', iconAlpha: .5);
    await tester.pumpAndSettle();
    if (!stock) {
      expect(tester.widget<Text>(text70), same(priorText));
      expect(tester.widget<Icon>(up), same(priorIcon));
    }
    final paragraph = tester.renderObject<RenderParagraph>(text70);
    expect(paragraph.text.style?.fontFamily, 'MetricFixture');
    expect(paragraph.textScaler.scale(13), 26);
    final iconText = tester.widget<RichText>(find.descendant(of: up, matching: find.byType(RichText)));
    expect(iconText.text.style?.color?.a, closeTo(.5, .01));
    expect(spoken(), '70%');

    const large = Size(900, 650);
    tester.view.physicalSize = large;
    environment.value = (viewport: large, scale: 2.0, family: 'MetricFixture', iconAlpha: .5);
    await tester.pumpAndSettle();
    expect(tester.getSize(rail), const Size(68, 264));
    expect(tester.widget<Text>(text70).style?.fontSize, 16);
    expect(tester.widget<Icon>(up).size, 28);
    await tester.tapAt(tester.getCenter(rail));
    expect(taps, 1);
    handler.dismissOSD();
    await tester.pump();
    expect(rail, findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('level and boost move inside one fixed, clipped track', (
    tester,
  ) async {
    const boundary = ValueKey('painted-level');
    final level = ValueNotifier(.25);
    addTearDown(level.dispose);
    await _mount(
      tester,
      const Size(844, 390),
      overlay: RepaintBoundary(
        key: boundary,
        child: ValueListenableBuilder<double>(
          valueListenable: level,
          builder: (_, value, _) => PlayerOsdOverlay(
            showOSD: true,
            osdValue: value,
            osdLabel: 'Volume',
            osdIcon: Icons.volume_up,
            osdAlignment: Alignment.centerLeft,
            supportsVolumeBoost: true,
          ),
        ),
      ),
    );
    final rail = find.byType(HotstarEdgeRail);
    final track = find.descendant(of: rail, matching: find.byType(ClipRRect));
    final node = tester.renderObject(track);
    final bounds = tester.getRect(track);
    final repaint = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(boundary),
    );
    Future<Color> middle() async {
      final point = repaint.globalToLocal(bounds.center);
      return (await tester.runAsync(() async {
        final image = await repaint.toImage();
        try {
          final data = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final offset =
              (image.width * point.dy.floor() + point.dx.floor()) * 4;
          return Color.fromARGB(
            data!.getUint8(offset + 3),
            data.getUint8(offset),
            data.getUint8(offset + 1),
            data.getUint8(offset + 2),
          );
        } finally {
          image.dispose();
        }
      }))!;
    }

    expect(await middle(), isNot(Colors.white));
    for (final (value, expected) in [
      (.75, Colors.white),
      (1.25, Colors.white),
      (1.75, Colors.orange),
      (1.0, Colors.white),
    ]) {
      final printing = debugPrintLayouts;
      final log = debugPrint;
      var layouts = 0;
      try {
        debugPrintLayouts = true;
        debugPrint = (message, {wrapWidth}) {
          if (message != null &&
              message.startsWith('Laying out (') &&
              message.contains(node.toStringShort().split(" ").first)) {
            layouts++;
          }
        };
        level.value = value;
        await tester.pump(const Duration(milliseconds: 8));
      } finally {
        debugPrintLayouts = printing;
        debugPrint = log;
      }
      expect(tester.renderObject(track), same(node));
      expect(tester.getRect(track), bounds);
      expect((await middle()).toARGB32(), expected.toARGB32());
      expect(layouts, 0);
    }
  });

  testWidgets('912 volume and brightness rails clear either landscape notch', (
    tester,
  ) async {
    const size = Size(760, 300);
    await _mount(
      tester,
      size,
      padding: const EdgeInsets.only(left: 64),
      overlay: _rail('Volume 53%'),
    );
    final rail = find.byType(HotstarEdgeRail);
    expect(tester.getRect(rail).left, greaterThanOrEqualTo(64));
    await _mount(
      tester,
      size,
      padding: const EdgeInsets.only(right: 64),
      overlay: _rail('Brightness'),
    );
    expect(tester.getRect(rail).right, lessThanOrEqualTo(760 - 64));
  });

  testWidgets('913 long video error toast wraps at accessibility text size', (
    tester,
  ) async {
    const label = 'تعذّر قراءة مستوى الجهاز، حاول من إعدادات النظام';
    await _mount(
      tester,
      const Size(320, 420),
      textScale: 2,
      overlay: _toast(label),
    );
    expect(tester.takeException(), isNull);
    final text = find.text(label);
    final paragraph = tester.renderObject<RenderParagraph>(text);
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(tester.getRect(text).right, lessThanOrEqualTo(320 - 24));
    expect(tester.getSize(text).height, greaterThan(40));
  });

  testWidgets('914 visual toast does not block the player below it', (
    tester,
  ) async {
    var taps = 0;
    await _mount(
      tester,
      const Size(430, 640),
      onVideoTap: () => taps++,
      overlay: _toast('تعذّر تغيير صوت الجهاز'),
    );
    await tester.tapAt(tester.getCenter(find.text('تعذّر تغيير صوت الجهاز')));
    expect(taps, 1);
  });

  testWidgets('915 volume rail exposes its current percentage in Arabic', (
    tester,
  ) async {
    await _mount(tester, const Size(430, 640), overlay: _rail('Volume 53%'));
    final node = tester.getSemantics(find.bySemanticsLabel('مستوى الصوت'));
    expect(node.getSemanticsData().value, '53%');
  });

  testWidgets('916 level rail fits vertically in a short player with cutouts', (
    tester,
  ) async {
    await _mount(
      tester,
      const Size(760, 213),
      padding: const EdgeInsets.only(top: 25, bottom: 40),
      overlay: _rail('Brightness'),
    );
    final bounds = tester.getRect(find.byType(HotstarEdgeRail));
    expect(bounds.top, greaterThanOrEqualTo(25));
    expect(bounds.bottom, lessThanOrEqualTo(213 - 40));
  });
}

Widget _rail(String label) => PlayerOsdOverlay(
  showOSD: true,
  osdValue: .53,
  osdLabel: label,
  osdIcon: Icons.volume_up,
  osdAlignment: Alignment.center,
  supportsVolumeBoost: false,
);

Widget _toast(String label) => PlayerOsdOverlay(
  showOSD: true,
  osdValue: null,
  osdLabel: label,
  osdIcon: Icons.error_outline,
  osdAlignment: Alignment.bottomCenter,
  supportsVolumeBoost: false,
);

Future<void> _mount(
  WidgetTester tester,
  Size viewport, {
  EdgeInsets padding = EdgeInsets.zero,
  double textScale = 1,
  VoidCallback? onVideoTap,
  required Widget overlay,
}) async {
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: TargetPlatform.iOS),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(
            size: viewport,
            viewPadding: padding,
            textScaler: TextScaler.linear(textScale),
          ),
          child: PlayerLtr(
            child: Stack(
              fit: StackFit.expand,
              children: [
                GestureDetector(
                  onTap: onVideoTap,
                  behavior: HitTestBehavior.opaque,
                  child: const ColoredBox(color: Color(0xFF202039)),
                ),
                overlay,
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}
