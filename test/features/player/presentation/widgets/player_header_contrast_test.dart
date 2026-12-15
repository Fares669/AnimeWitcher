import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/features/player/presentation/widgets/player_control_components.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/player_ui_fonts.dart';

const _viewport = Size(760, 360);
const _title = 'رحلة إلى البحر';
const _episode = 'الحلقة ١٨';
const _rasterScale = 2.0;
const _surface = ValueKey('white-frame-player-header');

Future<void> _mountHeader(
  WidgetTester tester,
  VoidCallback onBack, {
  bool showScrim = true,
}) async {
  tester.view.physicalSize = _viewport;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await loadPlayerUiFonts(tester);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(
        platform: TargetPlatform.iOS,
        brightness: Brightness.dark,
        fontFamily: 'Readex Pro',
      ),
      home: Scaffold(
        body: RepaintBoundary(
          key: _surface,
          child: PlayerLtr(
            child: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: Colors.white),
                Align(
                  alignment: Alignment.topCenter,
                  child: PlayerTopBar(
                    title: showScrim ? _title : '',
                    episodeLabel: showScrim ? _episode : null,
                    onBack: onBack,
                    showScrim: showScrim,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

List<Rect> _glyphRegion(WidgetTester tester, String part) {
  final paragraph = tester.renderObject<RenderParagraph>(find.text(_episode));
  final start = _episode.indexOf(part);
  return paragraph
      .getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: start + part.length),
      )
      .map((box) {
        final local = box.toRect();
        return Rect.fromPoints(
          paragraph.localToGlobal(local.topLeft),
          paragraph.localToGlobal(local.bottomRight),
        );
      })
      .toList();
}

class _Capture {
  const _Capture(this.width, this.height, this.bytes);

  final int width;
  final int height;
  final ByteData bytes;

  Color atPixel(int x, int y) {
    final first = (width * y + x) * 4;
    return Color.fromARGB(
      bytes.getUint8(first + 3),
      bytes.getUint8(first),
      bytes.getUint8(first + 1),
      bytes.getUint8(first + 2),
    );
  }

  Color atPoint(double x, double y) =>
      atPixel((x * _rasterScale).floor(), (y * _rasterScale).floor());

  ({double ratio, Color ink, Color backing}) strongestCore(List<Rect> glyphs) {
    var best = (ratio: 1.0, ink: Colors.white, backing: Colors.white);
    // Compare actual bright ink samples with the actual undisturbed painted
    // scrim at the same y. Do not select anti-aliased edges or compute the
    // colors from the intended style. Shadows still contribute to the sample.
    for (final rect in glyphs) {
      final left = (rect.left * _rasterScale)
          .floor()
          .clamp(0, width - 1)
          .toInt();
      final right = (rect.right * _rasterScale).ceil().clamp(0, width).toInt();
      final top = (rect.top * _rasterScale)
          .floor()
          .clamp(0, height - 1)
          .toInt();
      final bottom = (rect.bottom * _rasterScale)
          .ceil()
          .clamp(0, height)
          .toInt();
      for (var y = top; y < bottom; y++) {
        final backing = atPixel(width - 8, y);
        final lum = backing.computeLuminance();
        for (var x = left; x < right; x++) {
          final ink = atPixel(x, y);
          final ratio = (ink.computeLuminance() + .05) / (lum + .05);
          if (ratio > best.ratio) {
            best = (ratio: ratio, ink: ink, backing: backing);
          }
        }
      }
    }
    return best;
  }
}

Future<_Capture> _pixels(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_surface),
  );
  final capture = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: _rasterScale);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return _Capture(image.width, image.height, bytes!);
    } finally {
      image.dispose();
    }
  });
  return capture!;
}

void main() {
  testWidgets('P579 small episode text stays readable on a white frame', (
    tester,
  ) async {
    await _mountHeader(tester, () {});
    final label = find.text(_episode);
    expect(tester.widget<Text>(label).style!.fontSize, 13);
    final words = _glyphRegion(tester, 'الحلقة');
    final digits = _glyphRegion(tester, '١٨');
    expect(words, isNotEmpty);
    expect(digits, isNotEmpty);
    final capture = await _pixels(tester);
    final word = capture.strongestCore(words);
    final number = capture.strongestCore(digits);
    debugPrint('TOP579 word=$word number=$number');
    expect(word.ratio, greaterThanOrEqualTo(4.5));
    expect(number.ratio, greaterThanOrEqualTo(4.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'the portrait header leaves the picture clear around its controls',
    (tester) async {
      var backCount = 0;
      await _mountHeader(tester, () => backCount++, showScrim: false);
      final back = find.byType(AppBackButton);
      final capture = await _pixels(tester);
      expect(capture.atPoint(_viewport.width / 2, 24), Colors.white);
      expect(capture.atPoint(_viewport.width / 2, 72), Colors.white);
      expect(capture.atPoint(tester.getRect(back).left + 11, 24), Colors.white);
      await tester.tap(back);
      expect(backCount, 1);
    },
  );

  testWidgets('P580 header keeps Back and RTL labels over a smooth fade', (
    tester,
  ) async {
    var backs = 0;
    await _mountHeader(tester, () => backs++);
    final title = find.text(_title);
    final episode = find.text(_episode);
    final back = find.byType(AppBackButton);
    final body = tester.getRect(find.byType(PlayerTopBar));
    expect(
      tester.renderObject<RenderParagraph>(title).textDirection,
      TextDirection.rtl,
    );
    expect(
      tester.renderObject<RenderParagraph>(episode).textDirection,
      TextDirection.rtl,
    );
    expect(tester.getRect(back).right, lessThan(tester.getRect(title).left));
    expect(tester.getRect(title).bottom, lessThan(tester.getRect(episode).top));
    final capture = await _pixels(tester);
    final x = _viewport.width - 4;
    final aboveEdge = capture.atPoint(x, body.bottom - 1).r;
    final belowEdge = capture.atPoint(x, body.bottom + 1).r;
    expect(belowEdge, greaterThan(aboveEdge));
    expect(belowEdge, closeTo(aboveEdge, 12 / 255));
    expect(belowEdge, lessThan(230 / 255));
    expect(capture.atPoint(x, body.bottom + 50), Colors.white);
    debugPrint(
      'TOP580 header=$body back=${tester.getRect(back)} '
      'title=${tester.getRect(title)} episode=${tester.getRect(episode)}',
    );
    await tester.tap(back);
    expect(backs, 1);
    expect(tester.takeException(), isNull);
  });
}
