import 'package:animewitcher/features/player/presentation/player_gesture_handler.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_control_components.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_osd_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('swipe OSD repaints only when the displayed clock changes', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final handler = container.read(playerGestureHandlerProvider.notifier);
    handler.getPosition = () => const Duration(seconds: 9);
    handler.getDuration = () => const Duration(seconds: 30);
    handler.canSeek = () => true;
    final seeks = <Duration>[];
    handler.onSeekTo = (position) async => seeks.add(position);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: PlayerOSDVolumeOverlay(
              getDuration: handler.getDuration!,
              formatDuration: formatPlayerDuration,
            ),
          ),
        ),
      ),
    );
    await handler.handleHorizontalDragStart(
      DragStartDetails(globalPosition: const Offset(150, 100)),
      false,
      600,
      400,
      0,
    );
    await tester.pumpAndSettle();
    expect(find.text('0:09 [+0:00]'), findsOneWidget);

    void move(double delta) {
      handler.handleHorizontalDragUpdate(
        DragUpdateDetails(
          globalPosition: const Offset(150, 100),
          delta: Offset(delta, 0),
          primaryDelta: delta,
        ),
      );
    }

    var builds = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      if (element.widget is PlayerOSDVolumeOverlay) builds++;
    };
    try {
      for (var i = 0; i < 30; i++) {
        move(0.1);
        await tester.pump();
      }
      expect(find.text('0:09 [+0:00]'), findsOneWidget);
      debugPrint('PLAYBACK0841_SWIPE_OSD_BUILDS $builds');
      expect(builds, 0);
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }

    move(2.5);
    await tester.pump();
    expect(find.text('0:10 [+0:01]'), findsOneWidget);
    move(-6.25);
    await tester.pump();
    expect(find.text('0:08 [-0:00]'), findsOneWidget);
    handler.handleHorizontalDragEnd(DragEndDetails());
    await tester.pumpAndSettle();
    expect(find.text('0:08 [-0:00]'), findsNothing);
    expect(seeks, [const Duration(milliseconds: 8850)]);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
