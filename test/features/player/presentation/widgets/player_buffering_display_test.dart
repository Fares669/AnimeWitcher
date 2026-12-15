import 'dart:ui' as ui;

import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_stream_widgets.dart';
// Use the same Flutter Material widgets as the player.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _LocalPhase extends PlayerController {
  @override
  PlayerState build() {
    // The real playback screen retains its controller while a touch
    // spinner is suppressed. Preserve that lifetime in this isolated view.
    ref.keepAlive();
    return const PlayerState(
      uiPhase: PlaybackUiPhase(kind: PlaybackUiPhaseKind.bufferingRuntime),
    );
  }

  void publish(PlaybackUiPhaseKind phase) {
    state = state.copyWith(uiPhase: PlaybackUiPhase(kind: phase));
  }
}

class _LocalPicture {
  _LocalPicture({required bool reduce, required this.isTouch})
    : reduce = ValueNotifier(reduce);

  final bool isTouch;
  final _LocalPhase controller = _LocalPhase();
  final ValueNotifier<bool> reduce;
  final chrome = ValueNotifier(false);
  final picture = GlobalKey();
  int pictureTaps = 0;

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [playerControllerProvider.overrideWith(() => controller)],
        child: MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: reduce,
              child: RepaintBoundary(
                key: picture,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => pictureTaps++,
                      child: const ColoredBox(color: Colors.white),
                    ),
                    ValueListenableBuilder<bool>(
                      valueListenable: chrome,
                      builder: (_, visible, _) => PlayerBufferingIndicator(
                        isTouch: isTouch,
                        isVisible: visible,
                      ),
                    ),
                  ],
                ),
              ),
              builder: (context, reduce, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(disableAnimations: reduce),
                child: child!,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<Color> sampleCenter(WidgetTester tester) async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(picture),
    );
    final color = await tester.runAsync(() async {
      final image = await boundary.toImage();
      try {
        final data = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        final i = ((image.height ~/ 2) * image.width + (image.width ~/ 2)) * 4;
        return Color.fromARGB(
          data.getUint8(i + 3),
          data.getUint8(i),
          data.getUint8(i + 1),
          data.getUint8(i + 2),
        );
      } finally {
        image.dispose();
      }
    });
    return color!;
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    reduce.dispose();
    chrome.dispose();
  }
}

void main() {
  const label = 'جارٍ التخزين المؤقت';
  final status = find.semantics.byLabel(label);
  final spinner = find.byType(CircularProgressIndicator);
  final still = find.byIcon(Icons.hourglass_empty_rounded);

  group('buffering display', () {
    for (final (code, scenario) in [
      (
        'P531',
        'reduced motion still signals a playback stall without a ticker',
      ),
      ('P532', 'changing motion settings during a stall applies immediately'),
      ('P533', 'centered buffering announces a single named live status'),
      ('P534', 'live status stays stable in a stall and clears on recovery'),
      ('P535', 'the buffering glyph has contrast over a bright video frame'),
      ('P536', 'regular motion still animates when buffering'),
      ('P537', 'the hidden touch chrome only owns one centered spinner'),
      ('P538', 'the centered buffering marker never takes a picture tap'),
      ('P539', 'initial loading and idle do not show runtime status'),
    ]) {
      testWidgets('$code $scenario', (tester) async {
        final fixture = _LocalPicture(
          reduce: code == 'P531',
          isTouch: code == 'P537',
        );
        final semantics = tester.ensureSemantics();
        try {
          await fixture.mount(tester);
          switch (code) {
            case 'P531':
              await tester.pump(const Duration(milliseconds: 300));
              debugPrint(
                'BUFFER531 spinners=${spinner.evaluate().length} '
                'tickers=${tester.binding.transientCallbackCount}',
              );
              expect(still, findsOneWidget);
              expect(spinner, findsNothing);
              expect(tester.binding.transientCallbackCount, 0);
            case 'P532':
              expect(spinner, findsOneWidget);
              expect(tester.binding.transientCallbackCount, greaterThan(0));
              fixture.reduce.value = true;
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 250));
              debugPrint(
                'BUFFER532 after toggle tickers=${tester.binding.transientCallbackCount}',
              );
              expect(tester.binding.transientCallbackCount, 0);
              expect(still, findsOneWidget);
              fixture.reduce.value = false;
              await tester.pump();
              expect(spinner, findsOneWidget);
              expect(tester.binding.transientCallbackCount, greaterThan(0));
            case 'P533':
              debugPrint('BUFFER533 live nodes=${status.evaluate().length}');
              expect(status, findsOne);
              expect(
                status.evaluate().single.flagsCollection.isLiveRegion,
                isTrue,
              );
            case 'P534':
              final initial = status.evaluate().firstOrNull;
              fixture.controller.publish(PlaybackUiPhaseKind.bufferingRuntime);
              await tester.pump(const Duration(milliseconds: 250));
              final during = status.evaluate().firstOrNull;
              fixture.controller.publish(PlaybackUiPhaseKind.idle);
              await tester.pump();
              expect(status, findsNothing);
              expect(spinner, findsNothing);
              debugPrint(
                'BUFFER534 stable node=${initial != null && initial == during}',
              );
              expect(initial, isNotNull);
              expect(during, same(initial));
              fixture.controller.publish(PlaybackUiPhaseKind.bufferingRuntime);
              await tester.pump();
              expect(status, findsOne);
              expect(status.evaluate().single.id, isNot(initial!.id));
            case 'P535':
              await tester.pump(const Duration(milliseconds: 100));
              expect(
                tester.widget<CircularProgressIndicator>(spinner).color,
                Colors.white,
              );
              final background = await fixture.sampleCenter(tester);
              final ratio = 1.05 / (background.computeLuminance() + 0.05);
              debugPrint('BUFFER535 background=$background contrast=$ratio');
              expect(ratio, greaterThanOrEqualTo(4.5));
            case 'P536':
              expect(spinner, findsOneWidget);
              await tester.pump(const Duration(milliseconds: 250));
              expect(spinner, findsOneWidget);
              expect(still, findsNothing);
              expect(tester.binding.transientCallbackCount, greaterThan(0));
            case 'P537':
              expect(spinner, findsOneWidget);
              fixture.chrome.value = true;
              await tester.pump();
              expect(spinner, findsNothing);
              expect(status, findsNothing);
              fixture.chrome.value = false;
              await tester.pump();
              expect(spinner, findsOneWidget);
            case 'P538':
              await tester.tapAt(tester.getCenter(spinner));
              expect(fixture.pictureTaps, 1);
            case 'P539':
              for (final phase in [
                PlaybackUiPhaseKind.bufferingInitial,
                PlaybackUiPhaseKind.openingSource,
                PlaybackUiPhaseKind.error,
                PlaybackUiPhaseKind.idle,
              ]) {
                fixture.controller.publish(phase);
                await tester.pump();
                expect(spinner, findsNothing);
                expect(status, findsNothing);
              }
          }
        } finally {
          await fixture.unmount(tester);
          semantics.dispose();
        }
      });
    }
  });
}
