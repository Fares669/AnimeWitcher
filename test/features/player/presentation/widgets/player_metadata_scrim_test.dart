import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_metadata_scrim.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously, FlutterMemoryAllocations, ObjectCreated, ObjectDisposed, ObjectEvent;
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

  for (final reduce in [false, true]) {
    testWidgets('metadata motion is created only on first actual show: reduce=$reduce', (
      tester,
    ) async {
      const stock = bool.fromEnvironment('CYCLE11_SCRIM_EAGER_BASELINE');
      final platform = tester.view.platformDispatcher;
      platform.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: reduce);
      addTearDown(platform.clearAccessibilityFeaturesTestValue);
      final first = MultimediaItem(
        title: 'First paused story',
        url: 'fixture:first',
        posterUrl: '',
        contentType: MultimediaContentType.movie,
      );
      final second = MultimediaItem(
        title: 'Second paused story',
        url: 'fixture:second',
        posterUrl: '',
        contentType: MultimediaContentType.movie,
      );
      final present = ValueNotifier(false);
      final playback = ValueNotifier((paused: false, chrome: true, item: first));
      addTearDown(present.dispose);
      addTearDown(playback.dispose);
      var hides = 0;
      var taps = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: Stack(children: [
          Positioned.fill(child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => taps++,
            child: const ColoredBox(color: Colors.black),
          )),
          ValueListenableBuilder<bool>(
            valueListenable: present,
            builder: (_, show, _) => !show
                ? const SizedBox.shrink()
                : ValueListenableBuilder(valueListenable: playback,
                    builder: (_, input, _) => PlayerMetadataScrim(
                      item: input.item,
                      isPaused: input.paused,
                      controlsVisible: input.chrome,
                      isTv: true,
                      onHidePlayerUI: () => hides++,
                    ),
                  ),
          ),
        ])),
      ));
      await tester.pumpAndSettle();

      final made = <AnimationController>[];
      final released = <AnimationController>[];
      void meter(ObjectEvent event) {
        final object = event.object;
        if (object is! AnimationController) return;
        if (event is ObjectCreated) made.add(object);
        if (event is ObjectDisposed && made.contains(object)) released.add(object);
      }
      final allocations = FlutterMemoryAllocations.instance;
      allocations.addListener(meter);
      final scrim = find.byType(PlayerMetadataScrim);
      final firstTitle = find.text(first.title);
      final secondTitle = find.text(second.title);
      Opacity painted() => tester.widget<Opacity>(find.descendant(
        of: scrim, matching: find.byType(Opacity),
      ));
      double slide() => (painted().child as Transform).transform.storage[13];
      void update(bool paused, bool chrome, {MultimediaItem? item}) {
        playback.value = (paused: paused, chrome: chrome, item: item ?? playback.value.item);
      }

      try {
        present.value = true;
        await tester.pump();
        final state = tester.state<PlayerMetadataScrimState>(scrim);
        expect(MediaQuery.disableAnimationsOf(tester.element(scrim)), reduce);
        final atMount = made.length;
        expect(atMount, stock ? 2 : 0);
        for (final chrome in [false, true, false, true]) {
          update(false, chrome);
          await tester.pump();
          expect(firstTitle, findsNothing);
        }
        update(true, true);
        await tester.pump();
        state.beginInput();
        await tester.pump(const Duration(seconds: 9));
        expect(firstTitle, findsNothing);
        expect(made, hasLength(atMount));
        expect(hides, 0);

        state.endInput();
        await tester.pump(const Duration(milliseconds: 7999));
        expect(firstTitle, findsNothing);
        expect(made, hasLength(atMount));
        await tester.pump(const Duration(milliseconds: 1));
        await tester.pump();
        expect(firstTitle, findsOneWidget);
        expect(made, hasLength(2));
        if (reduce) {
          expect(painted().opacity, 1);
          expect(slide(), 0);
        } else {
          await tester.pump(const Duration(milliseconds: 100));
          expect(painted().opacity, inExclusiveRange(0.0, 1.0));
          expect(slide(), inExclusiveRange(0.0, 20.0));
        }
        await tester.pumpAndSettle();
        expect(hides, 1);
        expect(find.bySemanticsLabel(first.title), findsOneWidget);
        await tester.tapAt(tester.getCenter(firstTitle));
        expect(taps, 1, reason: 'Metadata must not consume picture input.');

        update(true, true, item: second);
        await tester.pump();
        expect(firstTitle, findsNothing);
        expect(secondTitle, findsNothing);
        await tester.pump(const Duration(milliseconds: 7999));
        expect(secondTitle, findsNothing);
        await tester.pump(const Duration(milliseconds: 1));
        await tester.pumpAndSettle();
        expect(secondTitle, findsOneWidget);
        expect(hides, 2);
        expect(made, hasLength(2));
        expect(tester.state(scrim), same(state));

        platform.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures();
        await tester.pump();
        update(false, true);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(painted().opacity, inExclusiveRange(0.0, 1.0));
        present.value = false;
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(released, unorderedEquals(made));

        present.value = true;
        await tester.pump();
        expect(made, hasLength(stock ? 4 : 2));
        present.value = false;
        await tester.pump();
        expect(released, unorderedEquals(made));
        expect(tester.takeException(), isNull);
        debugPrintSynchronously('CYCLE11_SCRIM_ALLOC reduce=$reduce mount=$atMount first_show=2 unused_mount=${made.length - 2}');
      } finally {
        allocations.removeListener(meter);
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });
  }
}
