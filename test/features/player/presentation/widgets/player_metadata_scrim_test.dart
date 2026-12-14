import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_metadata_scrim.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('hidden metadata does not tick on chrome toggles', (
    tester,
  ) async {
    const title = 'Paused metadata fixture';
    final item = MultimediaItem(
      title: title,
      url: 'https://catalog.test/metadata',
      posterUrl: '',
      contentType: MultimediaContentType.movie,
    );
    final playback = ValueNotifier((paused: false, controlsVisible: true));
    addTearDown(playback.dispose);
    var hides = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              ValueListenableBuilder<({bool paused, bool controlsVisible})>(
                valueListenable: playback,
                builder: (_, state, _) => PlayerMetadataScrim(
                  item: item,
                  isPaused: state.paused,
                  controlsVisible: state.controlsVisible,
                  isTv: true,
                  onHidePlayerUI: () => hides++,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    var groupsWithTicks = 0;
    final titleFinder = find.text(title);
    for (var i = 0; i < 24; i++) {
      playback.value = (paused: false, controlsVisible: i.isOdd);
      await tester.pump();
      if (tester.binding.transientCallbackCount > 0) groupsWithTicks++;
      expect(titleFinder, findsNothing);
      await tester.pumpAndSettle();
    }
    expect(hides, 0);
    debugPrintSynchronously(
      'PLAYBACK_RESUME06_HIDDEN_SCRIM_TICK_GROUPS $groupsWithTicks',
    );
    const stock = bool.fromEnvironment('PLAYBACK_RESUME06_BASELINE');
    expect(groupsWithTicks, stock ? 24 : 0);

    // Pausing still needs the deadline, but there's nothing to slide
    // while the panel waits to appear. Each toggle restarts the full wait.
    for (final visible in [false, true, false]) {
      playback.value = (paused: true, controlsVisible: visible);
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0);
      await tester.pump(const Duration(milliseconds: 7999));
      expect(titleFinder, findsNothing);
    }
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pumpAndSettle();
    expect(titleFinder, findsOneWidget);
    expect(hides, 1);

    // Resume while the caption is visible: the existing partly transparent
    // dismissal frame still paints. Only the already hidden state can snap.
    playback.value = (paused: false, controlsVisible: true);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(titleFinder, findsOneWidget);
    final opacity = tester.widget<Opacity>(
      find.descendant(
        of: find.byType(PlayerMetadataScrim),
        matching: find.byType(Opacity),
      ),
    );
    expect(opacity.opacity, allOf(greaterThan(0.0), lessThan(1.0)));
    await tester.pumpAndSettle();
    expect(titleFinder, findsNothing);
    expect(hides, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
