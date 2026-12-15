import 'package:animewitcher/features/player/presentation/player_gesture_handler.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_control_components.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_osd_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/player_ui_fonts.dart';

// The real permission notice, injected directly in the presentation
// notifier. No brightness plugin, OS permission, media or device is used.
const _notice = 'اسمح بتعديل إعدادات النظام، ثم اسحب لتغيير السطوع مجددًا';
const _tail = 'مجددًا';
const _viewport = Size(568, 213);
const _safe = EdgeInsets.fromLTRB(48, 0, 48, 24);

Future<PlayerGestureHandler> _showNotice(
  WidgetTester tester, {
  required double scale,
  required VoidCallback onPictureTap,
}) async {
  tester.view.physicalSize = _viewport;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await loadPlayerUiFonts(tester);
  final container = ProviderContainer();
  addTearDown(container.dispose);
  final handler = container.read(playerGestureHandlerProvider.notifier);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('ar'),
        theme: ThemeData(
          platform: TargetPlatform.android,
          brightness: Brightness.dark,
          fontFamily: 'Readex Pro',
        ),
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(
              size: _viewport,
              viewPadding: _safe,
              textScaler: TextScaler.linear(scale),
            ),
            child: PlayerLtr(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  GestureDetector(
                    onTap: onPictureTap,
                    behavior: HitTestBehavior.opaque,
                    child: const ColoredBox(color: Color(0xFF202039)),
                  ),
                  PlayerOSDVolumeOverlay(
                    getDuration: () => Duration.zero,
                    formatDuration: formatPlayerDuration,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  handler.showToast(_notice, Icons.error_outline);
  await tester.pump();
  return handler;
}

({Rect text, Rect card, List<Rect> glyphs, Size intrinsic}) _geometry(
  WidgetTester tester,
) {
  final label = find.text(_notice);
  final paragraph = tester.renderObject<RenderParagraph>(label);
  final card = find
      .ancestor(
        of: label,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is DecoratedBox &&
              widget.decoration is BoxDecoration &&
              (widget.decoration as BoxDecoration).borderRadius != null,
        ),
      )
      .first;
  final glyphs = paragraph
      .getBoxesForSelection(
        TextSelection(
          baseOffset: _notice.lastIndexOf(_tail),
          extentOffset: _notice.length,
        ),
      )
      .map((box) {
        final local = box.toRect();
        // Transform FontPainter line boxes through any real visual fit.
        return Rect.fromPoints(
          paragraph.localToGlobal(local.topLeft),
          paragraph.localToGlobal(local.bottomRight),
        );
      })
      .toList();
  return (
    text: tester.getRect(label),
    card: tester.getRect(card),
    glyphs: glyphs,
    intrinsic: paragraph.size,
  );
}

void _expectTailVisible(
  ({Rect text, Rect card, List<Rect> glyphs, Size intrinsic}) geometry,
) {
  expect(geometry.glyphs, isNotEmpty);
  for (final glyph in geometry.glyphs) {
    // The full line stays inside both the text paint region and the card.
    expect(geometry.text.inflate(.25).contains(glyph.topLeft), isTrue);
    expect(geometry.text.inflate(.25).contains(glyph.bottomRight), isTrue);
    expect(geometry.card.inflate(.25).contains(glyph.topLeft), isTrue);
    expect(geometry.card.inflate(.25).contains(glyph.bottomRight), isTrue);
  }
  expect(geometry.card.top, greaterThanOrEqualTo(_safe.top));
  expect(geometry.card.left, greaterThanOrEqualTo(_safe.left));
  expect(geometry.card.right, lessThanOrEqualTo(_viewport.width - _safe.right));
  expect(
    geometry.card.bottom,
    lessThanOrEqualTo(_viewport.height - _safe.bottom),
  );
}

void main() {
  testWidgets('P577 short player shows the end of the enlarged Arabic notice', (
    tester,
  ) async {
    final handler = await _showNotice(tester, scale: 3.2, onPictureTap: () {});
    try {
      final geometry = _geometry(tester);
      debugPrint(
        'OSD577 text=${geometry.text} card=${geometry.card} '
        'tail=${geometry.glyphs}',
      );
      _expectTailVisible(geometry);
      expect(tester.takeException(), isNull);
    } finally {
      handler.dismissOSD();
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('P578 normal notice stays natural-sized, passive and temporary', (
    tester,
  ) async {
    var taps = 0;
    final handler = await _showNotice(
      tester,
      scale: 1,
      onPictureTap: () => taps++,
    );
    try {
      final geometry = _geometry(tester);
      debugPrint(
        'OSD578 text=${geometry.text} intrinsic=${geometry.intrinsic} '
        'card=${geometry.card}',
      );
      _expectTailVisible(geometry);
      expect(geometry.text.width, closeTo(geometry.intrinsic.width, .01));
      expect(geometry.text.height, closeTo(geometry.intrinsic.height, .01));
      await tester.tapAt(geometry.text.center);
      expect(taps, 1);
      await tester.pump(const Duration(milliseconds: 1999));
      expect(find.text(_notice), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.text(_notice), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      handler.dismissOSD();
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}
