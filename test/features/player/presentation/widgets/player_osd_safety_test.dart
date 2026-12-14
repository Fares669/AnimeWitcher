import 'dart:ui' as ui;

import 'package:animewitcher/features/player/presentation/widgets/hotstar_edge_rail.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_osd_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
