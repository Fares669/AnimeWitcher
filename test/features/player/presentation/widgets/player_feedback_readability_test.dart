import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/features/player/presentation/player_gesture_handler.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_control_components.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_osd_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const output = String.fromEnvironment('ANIMEWITCHER_FEEDBACK_PNG');
  const font = 'PlayerReadex';
  const size = Size(568, 260);
  const safe = EdgeInsets.fromLTRB(48, 0, 48, 18);
  const target = '2:08:05 [-1:00]';
  final key = GlobalKey();

  Future<void> start(
    WidgetTester tester, {
    double scale = 1,
    bool rail = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.runAsync(() async {
      final text = FontLoader(font);
      for (final weight in ['Regular', 'SemiBold', 'Bold']) {
        text.addFont(
          rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
        );
      }
      await text.load();
      final icons = FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      await icons.load();
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final handler = container.read(playerGestureHandlerProvider.notifier);
    handler.getPosition = () =>
        const Duration(hours: 2, minutes: 9, seconds: 5);
    handler.getDuration = () => const Duration(hours: 4);
    handler.canSeek = () => true;
    if (rail) {
      handler.syncDeviceVolume(.58);
    } else {
      const point = Offset(410, 112);
      await handler.handleHorizontalDragStart(
        DragStartDetails(globalPosition: point),
        false,
        size.width,
        size.height,
        safe.bottom,
      );
      // A single right-to-left swipe moves back by exactly one minute.
      handler.handleHorizontalDragUpdate(
        DragUpdateDetails(
          globalPosition: point,
          delta: const Offset(-300, 0),
          primaryDelta: -300,
        ),
      );
    }
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS, fontFamily: font),
          home: Scaffold(
            body: RepaintBoundary(
              key: key,
              child: MediaQuery(
                data: MediaQueryData(
                  size: size,
                  padding: safe,
                  viewPadding: safe,
                  textScaler: TextScaler.linear(scale),
                ),
                child: PlayerLtr(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              Color(0xFFFFFFFF),
                              Color(0xFFF9FCFF),
                              Color(0xFFBDDAF1),
                            ],
                          ),
                        ),
                      ),
                      PlayerOSDVolumeOverlay(
                        getDuration: handler.getDuration!,
                        formatDuration: formatPlayerDuration,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> capture(WidgetTester tester, String name) async {
    if (output.isEmpty) return;
    final box = tester.renderObject<RenderRepaintBoundary>(find.byKey(key));
    await tester.runAsync(() async {
      final image = await box.toImage(pixelRatio: 2);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File('$output-$name.png')
            .writeAsBytes(bytes.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  }

  double whiteContrast(WidgetTester tester, Finder child) {
    final backdrops = tester.widgetList<DecoratedBox>(
      find.ancestor(of: child, matching: find.byType(DecoratedBox)),
    );
    final colors = backdrops
        .map((box) => box.decoration)
        .whereType<BoxDecoration>()
        .map((box) => box.color)
        .whereType<Color>();
    final background = colors.fold<Color>(
      Colors.white,
      (background, color) => Color.alphaBlend(color, background),
    );
    return 1.05 / (background.computeLuminance() + .05);
  }

  testWidgets(
    '92 a phone swipe keeps the complete target and adjustment at 300%',
    (tester) async {
      await start(tester, scale: 3);
      await capture(tester, 'seek');
      final clock = find.text(target);
      final paragraph = tester.renderObject<RenderParagraph>(clock);
      final bounds = tester.getRect(clock);
      debugPrint(
        'FEEDBACK92 clipped=${paragraph.didExceedMaxLines} bounds=$bounds',
      );
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(bounds.left, greaterThanOrEqualTo(safe.left));
      expect(bounds.right, lessThanOrEqualTo(size.width - safe.right));
    },
  );

  testWidgets('93 the white seek clock stays readable over a flash frame', (
    tester,
  ) async {
    await start(tester);
    final ratio = whiteContrast(tester, find.text(target));
    debugPrint('FEEDBACK93 contrast=$ratio');
    expect(ratio, greaterThanOrEqualTo(4.5));
  });

  testWidgets(
    '94 seeking back exposes a named destination and direction to TalkBack',
    (tester) async {
      await start(tester);
      final node = tester.getSemantics(find.bySemanticsLabel('موضع التشغيل'));
      final value = node.getSemanticsData().value;
      expect(value, contains('2:08:05'));
      expect(value, contains('رجوع'));
      expect(value, contains('1:00'));
    },
  );

  testWidgets('95 the volume symbol is visible over bright footage', (
    tester,
  ) async {
    await start(tester, rail: true);
    await capture(tester, 'volume');
    final contrast = whiteContrast(tester, find.byIcon(Icons.volume_down));
    debugPrint('FEEDBACK95 contrast=$contrast');
    expect(contrast, greaterThanOrEqualTo(3));
  });

  testWidgets(
    '96 hardware volume shows the exact step without needing speech',
    (tester) async {
      await start(tester, rail: true, scale: 2.4);
      expect(find.text('58%'), findsOneWidget);
      expect(tester.takeException(), isNull);
      final node = tester.getSemantics(find.bySemanticsLabel('مستوى الصوت'));
      expect(node.getSemanticsData().value, '58%');
    },
  );
}
