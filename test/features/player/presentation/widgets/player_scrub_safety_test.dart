import 'dart:async';
import 'dart:ui' show ImageByteFormat, PointerDeviceKind, SemanticsAction;

import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_control_components.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_stream_widgets.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as mk;

part 'player_clock_preference_cases.dart';
part 'player_scrub_focus_cases.dart';
part 'player_live_status_cases.dart';

void main() {
  group('scrub journey', _registerScrubJourneys);
  group('live status presentation', _registerLiveStatus);
  group('clock preference feedback', _registerClockPreferenceFeedback);
  testWidgets('portrait rail seeks across the full bottom edge', (
    tester,
  ) async {
    final fixture = await _mount(tester, edgeAligned: true);
    final footer = tester.getRect(find.byType(PlayerBottomBar));
    final track = tester.getRect(fixture.track);

    expect(track.left, footer.left);
    expect(track.right, footer.right);
    expect(track.bottom, footer.bottom);
    final clock = tester.getRect(find.text('0:05 / 2:00'));
    expect(clock.bottom, lessThan(track.bottom - 4));
    expect(clock.left, lessThanOrEqualTo(footer.left + 16));
    await tester.tapAt(
      Offset(track.left + track.width * .75, track.bottom - 1),
    );
    await tester.pump();
    expect(fixture.controller.seeks, [const Duration(seconds: 90)]);
    await fixture.unmount();
  });

  testWidgets('904 a slow scrub begins without seeking on tentative press', (
    tester,
  ) async {
    final fixture = await _mount(tester);
    final track = fixture.track;
    final rect = tester.getRect(track);
    final drag = await tester.startGesture(
      Offset(rect.left + 40, rect.center.dy),
    );
    await tester.pump(const Duration(milliseconds: 150));
    final beforeMove = List<Duration>.of(fixture.controller.seeks);
    await drag.moveBy(const Offset(80, 0));
    await tester.pump();
    await drag.moveBy(const Offset(40, 0));
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();
    expect(beforeMove, isEmpty);
    expect(fixture.controller.seeks, hasLength(1));
    expect(fixture.ends, 1);
    await fixture.unmount();
  });

  testWidgets('clamped pointer scrubs keep the clock configuration stable', (
    tester,
  ) async {
    final fixture = await _mount(tester);
    // Exercise both endpoints. The raw pointer moves on every sample, but
    // the fixed seek target, painted time and tooltip remain the same.
    for (final right in [true, false]) {
      final rect = tester.getRect(fixture.track);
      final outward = right ? 1.0 : -1.0;
      final edge = right ? rect.right : rect.left;
      final endpoint = right ? '2:00' : '0:00';
      final drag = await tester.startGesture(rect.center);
      await drag.moveBy(Offset(40 * outward, 0));
      await tester.pump();
      await drag.moveTo(Offset(edge + 30 * outward, rect.center.dy));
      await tester.pumpAndSettle();
      expect(find.text('$endpoint / 2:00'), findsOneWidget);
      final tooltip = find.text(endpoint);
      expect(tooltip, findsOneWidget);
      final tooltipRect = tester.getRect(tooltip);
      // _ProgressClock is constructed directly in PlayerProgressBar.build.
      // Count actual config replacements, independent of debug callback flags.
      final clockConfig = find.ancestor(
        of: fixture.track,
        matching: find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == '_ProgressClock',
        ),
      );
      expect(clockConfig, findsOneWidget);
      var clock = tester.widget(clockConfig);
      var parentConfigs = 0;
      var rawUpdates = 0;
      var track = tester.widget(fixture.track);
      final seeksBefore = fixture.controller.seeks.length;
      final endsBefore = fixture.ends;
      for (var i = 0; i < 12; i++) {
        await drag.moveTo(Offset(
          edge + (34 + i * 3) * outward,
          rect.center.dy,
        ));
        await tester.pump(const Duration(milliseconds: 16));
        final next = tester.widget(fixture.track);
        if (!identical(track, next)) rawUpdates++;
        track = next;
        final nextClock = tester.widget(clockConfig);
        if (!identical(clock, nextClock)) parentConfigs++;
        clock = nextClock;
        expect(find.text('$endpoint / 2:00'), findsOneWidget);
        expect(tester.getRect(tooltip), tooltipRect);
      }
      // ignore: avoid_print
      print('clamped ${right ? 'right' : 'left'} scrub: '
          'parent_configs=$parentConfigs raw_updates=$rawUpdates');
      expect(parentConfigs,
          const bool.fromEnvironment('CYCLE15_CLAMPED_SCRUB_BASELINE') ? 12 : 0);
      expect(rawUpdates, 12);
      expect(fixture.controller.seeks, hasLength(seeksBefore));
      expect(fixture.ends, endsBefore);
      await tester.pump(const Duration(milliseconds: 600));
      expect(fixture.controller.seeks, hasLength(seeksBefore));

      // Reversal updates the exact preview; final seek commits only that target.
      await drag.moveTo(rect.center);
      await tester.pump();
      expect(find.text('1:00 / 2:00'), findsOneWidget);
      expect(tester.widget(clockConfig), isNot(same(clock)));
      expect(fixture.controller.seeks, hasLength(seeksBefore));
      await drag.up();
      await tester.pumpAndSettle();
      expect(fixture.controller.seeks, hasLength(seeksBefore + 1));
      expect(fixture.controller.seeks.last, const Duration(minutes: 1));
      expect(fixture.ends, endsBefore + 1);
    }
    expect(tester.takeException(), isNull);
    await fixture.unmount();
  });

  testWidgets('905 canceled pointer scrub restores live time without seeking', (
    tester,
  ) async {
    final fixture = await _mount(tester);
    final drag = await tester.startGesture(tester.getCenter(fixture.track));
    await drag.moveBy(const Offset(40, 0));
    await tester.pump();
    await drag.moveBy(const Offset(80, 0));
    await tester.pumpAndSettle();
    expect(find.text('0:05 / 2:00'), findsNothing);
    await drag.cancel();
    await tester.pumpAndSettle();
    expect(find.text('0:05 / 2:00'), findsOneWidget);
    expect(fixture.controller.seeks, isEmpty);
    expect(fixture.ends, 1);
    await fixture.unmount();
  });

  testWidgets(
    '906 prior-source drag cannot seek the replacement at same index',
    (tester) async {
      final fixture = await _mount(tester);
      final drag = await tester.startGesture(tester.getCenter(fixture.track));
      await drag.moveBy(const Offset(40, 0));
      await tester.pump();
      await drag.moveBy(const Offset(80, 0));
      await tester.pumpAndSettle();
      fixture.controller.switchSource();
      await tester.pump();
      await drag.moveBy(const Offset(-60, 0));
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();
      expect(find.text('0:05 / 2:00'), findsOneWidget);
      expect(fixture.controller.seeks, isEmpty);
      expect(fixture.ends, 1);
      await fixture.unmount();
    },
  );

  testWidgets('907 old delayed D-pad seek is canceled when source changes', (
    tester,
  ) async {
    final fixture = await _mount(tester, tv: true);
    fixture.focus.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(fixture.controller.seeks, isEmpty);
    fixture.controller.switchSource();
    await tester.pump(const Duration(milliseconds: 600));
    expect(fixture.controller.seeks, isEmpty);
    expect(fixture.focus.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 600));
    expect(fixture.controller.seeks, [const Duration(seconds: 35)]);
    await fixture.unmount();
  });

  testWidgets('908 a pointer tap takes ownership from a pending D-pad seek', (
    tester,
  ) async {
    final fixture = await _mount(tester, tv: true);
    fixture.focus.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.tap(fixture.track);
    await tester.pump(const Duration(milliseconds: 600));
    expect(fixture.controller.seeks, [const Duration(seconds: 60)]);
    await fixture.unmount();
  });

  testWidgets('909 tapping an unknown duration does not seek fraction zero', (
    tester,
  ) async {
    final fixture = await _mount(tester, duration: Duration.zero);
    final bar = find.byType(PlayerProgressBar);
    await tester.tapAt(tester.getBottomLeft(bar) + const Offset(100, -15));
    await tester.pumpAndSettle();
    expect(fixture.controller.seeks, isEmpty);
    fixture.media.publishDuration(const Duration(minutes: 2));
    await tester.pumpAndSettle();
    await tester.tap(fixture.track);
    await tester.pumpAndSettle();
    expect(fixture.controller.seeks, [const Duration(seconds: 60)]);
    await fixture.unmount();
  });

  testWidgets('910 elapsed readout has a labeled keyboard-operable toggle', (
    tester,
  ) async {
    final fixture = await _mount(tester);
    final action = find.bySemanticsLabel(RegExp('الوقت المتبقي'));
    expect(action, findsOneWidget);
    final node = tester.getSemantics(action);
    expect(node.getSemanticsData().label, contains('الوقت المتبقي'));
    Focus.of(tester.element(find.text('0:05 / 2:00'))).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('-1:55 / 2:00'), findsOneWidget);
    await fixture.unmount();
  });

  testWidgets('911 live badge contains the Arabic text at 250 percent', (
    tester,
  ) async {
    final fixture = await _mount(tester, live: true, textScale: 2.5);
    final text = find.text('مباشر');
    final bounds = tester.getRect(text);
    final pill = find
        .ancestor(of: text, matching: find.byType(Container))
        .first;
    expect(tester.getRect(pill).contains(bounds.topLeft), isTrue);
    expect(tester.getRect(pill).bottom, greaterThanOrEqualTo(bounds.bottom));
    expect(tester.getSize(pill).height, greaterThanOrEqualTo(2.5 * 11));
    expect(tester.takeException(), isNull);
    await fixture.unmount();
  });
  testWidgets('934 duration loss cancels a held seek and the preview time', (
    tester,
  ) async {
    final fixture = await _mount(tester);
    final drag = await tester.startGesture(tester.getCenter(fixture.track));
    await drag.moveBy(const Offset(35, 0));
    await tester.pump();
    await drag.moveBy(const Offset(75, 0));
    await tester.pumpAndSettle();
    expect(find.text('0:05 / 2:00'), findsNothing);
    fixture.media.publishDuration(Duration.zero);
    await tester.pumpAndSettle();
    expect(find.text('0:05 / 0:00'), findsOneWidget);
    expect(fixture.ends, 1);
    await drag.up();
    await tester.pumpAndSettle();
    expect(fixture.controller.seeks, isEmpty);
    fixture.media.publishDuration(const Duration(minutes: 2));
    await tester.pumpAndSettle();
    expect(find.text('0:05 / 2:00'), findsOneWidget);
    await fixture.unmount();
  });

  testWidgets('935 deferred TV scrub is clamped if duration shrinks', (
    tester,
  ) async {
    final fixture = await _mount(tester, tv: true);
    fixture.focus.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    fixture.media.publishDuration(const Duration(seconds: 8));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(fixture.controller.seeks, [const Duration(seconds: 8)]);
    await fixture.unmount();
  });
  testWidgets('943 replacing the backend cancels an active touch scrub', (
    tester,
  ) async {
    final fixture = await _mount(tester);
    final drag = await tester.startGesture(tester.getCenter(fixture.track));
    await drag.moveBy(const Offset(35, 0));
    await tester.pump();
    await drag.moveBy(const Offset(72, 0));
    await tester.pump();
    expect(find.text('0:05 / 2:00'), findsNothing);
    fixture.replaceBackend();
    await tester.pumpAndSettle();
    expect(find.text('0:18 / 1:00'), findsOneWidget);
    expect(fixture.ends, 1);
    await drag.up();
    await tester.pumpAndSettle();
    expect(fixture.controller.seeks, isEmpty);
    await fixture.unmount();
  });

  testWidgets('944 replacing the backend drops a queued TV seek', (
    tester,
  ) async {
    final fixture = await _mount(tester, tv: true);
    fixture.focus.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    fixture.replaceBackend();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(fixture.controller.seeks, isEmpty);
    expect(fixture.focus.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 600));
    expect(fixture.controller.seeks, [const Duration(seconds: 48)]);
    await fixture.unmount();
  });

  testWidgets('945 same backend duration refresh preserves a valid DVR drag', (
    tester,
  ) async {
    final fixture = await _mount(tester);
    final drag = await tester.startGesture(tester.getCenter(fixture.track));
    await drag.moveBy(const Offset(42, 0));
    await tester.pump();
    fixture.media.publishDuration(const Duration(minutes: 4));
    await tester.pump();
    expect(fixture.ends, 0);
    expect(find.text('0:05 / 4:00'), findsNothing);
    await drag.up();
    await tester.pumpAndSettle();
    expect(fixture.controller.seeks, hasLength(1));
    expect(fixture.ends, 1);
    await fixture.unmount();
  });

  testWidgets('946 large text readout fits all digits in a long episode', (
    tester,
  ) async {
    final fixture = await _mount(
      tester,
      textScale: 2.6,
      duration: const Duration(hours: 22, minutes: 24, seconds: 7),
      position: const Duration(hours: 1, minutes: 2, seconds: 3),
    );
    final clock = _clockText(tester, '1:02:03 / 22:24:07');
    expect(clock.lines, hasLength(2));
    expect(clock.fits, isTrue);
    await fixture.unmount();
  });

  testWidgets(
    '947 remaining-time mode keeps its sign and final digit visible',
    (tester) async {
      final fixture = await _mount(
        tester,
        textScale: 2.6,
        duration: const Duration(hours: 22, minutes: 24, seconds: 7),
        position: const Duration(hours: 1, minutes: 2, seconds: 3),
      );
      await tester.tap(find.text('1:02:03 / 22:24:07').hitTestable());
      await tester.pumpAndSettle();
      final clock = _clockText(tester, '-21:22:04 / 22:24:07');
      expect(clock.lines, hasLength(2));
      expect(clock.fits, isTrue);
      await fixture.unmount();
    },
  );

  testWidgets('948 normal text remains a one-line full long-episode readout', (
    tester,
  ) async {
    final fixture = await _mount(
      tester,
      duration: const Duration(hours: 22, minutes: 24, seconds: 7),
      position: const Duration(hours: 1, minutes: 2, seconds: 3),
    );
    final clock = _clockText(tester, '1:02:03 / 22:24:07');
    expect(clock.lines, hasLength(1));
    expect(clock.fits, isTrue);
    await fixture.unmount();
  });
}

({Set<double> lines, bool fits}) _clockText(WidgetTester tester, String label) {
  final object = tester.renderObject<RenderParagraph>(find.text(label));
  // The text engine includes invisible trailing space in whole-line boxes.
  // Check visible characters and allow subpixel glyph overhang, not clipping.
  final boxes = [
    for (var index = 0; index < label.length; index++)
      if (label[index] != ' ')
        ...object.getBoxesForSelection(
          TextSelection(baseOffset: index, extentOffset: index + 1),
        ),
  ];
  expect(boxes, hasLength(label.replaceAll(' ', '').length));
  return (
    lines: boxes.map((part) => part.top).toSet(),
    fits:
        !object.didExceedMaxLines &&
        boxes.every((part) => part.right <= object.size.width + 0.5),
  );
}

class _Controller extends PlayerController {
  _Controller(this.live);
  final bool live;
  final seeks = <Duration>[];

  @override
  PlayerState build() => PlayerState(isLive: live, sourceSessionId: 1);

  void publishEpisodeChange() =>
      state = state.copyWith(activeEpisodeUrl: 'new');

  void switchSource() =>
      state = state.copyWith(sourceSessionId: state.sourceSessionId + 1);

  @override
  Future<void> seekTo(Duration position, {bool fast = false}) async {
    seeks.add(position);
  }
}

class _MediaKit extends mk.PlatformPlayer {
  _MediaKit(Duration duration, {Duration position = const Duration(seconds: 5)})
    : super(configuration: const mk.PlayerConfiguration()) {
    state = state.copyWith(duration: duration, position: position);
  }

  void publishPosition(Duration position) {
    state = state.copyWith(position: position);
    positionController.add(position);
  }

  void publishDuration(Duration duration) {
    state = state.copyWith(duration: duration);
    durationController.add(duration);
  }
}

class _Settings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();

  @override
  Future<void> setShowRemainingTime(bool value) async {
    state = AsyncData(state.requireValue.copyWith(showRemainingTime: value));
  }
}

class _Fixture {
  _Fixture(this.tester, this.controller, this.media, this.backend);
  final WidgetTester tester;
  final _Controller controller;
  final _MediaKit media;
  final ValueNotifier<mk.Player> backend;

  void replaceBackend() {
    final player = mk.Player(
      platformPlayer: _MediaKit(
        const Duration(minutes: 1),
        position: const Duration(seconds: 18),
      ),
    );
    addTearDown(player.dispose);
    backend.value = player;
  }

  final focus = FocusNode();
  late final ValueNotifier<FocusNode?> focusOwner;
  late final ValueNotifier<bool> mode;
  int ends = 0;

  Finder get track => find.descendant(
    of: find.byType(PlayerProgressBar),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is GestureDetector && widget.onHorizontalDragStart != null,
    ),
  );

  Future<void> unmount() => tester.pumpWidget(const SizedBox.shrink());
}

Future<_Fixture> _mount(
  WidgetTester tester, {
  bool tv = false,
  bool external = true,
  bool edgeAligned = false,
  double width = 430,
  bool live = false,
  double textScale = 1,
  Color? liveBackdrop,
  Key? paintKey,
  Duration duration = const Duration(minutes: 2),
  Duration position = const Duration(seconds: 5),
  PlayerSettingsNotifier Function() createSettings = _Settings.new,
}) async {
  final media = _MediaKit(duration, position: position);
  final player = mk.Player(platformPlayer: media);
  final backend = ValueNotifier(player);
  final fixture = _Fixture(tester, _Controller(live), media, backend);
  fixture.focusOwner = ValueNotifier(external ? fixture.focus : null);
  fixture.mode = ValueNotifier(tv);
  addTearDown(fixture.focusOwner.dispose);
  addTearDown(fixture.mode.dispose);
  addTearDown(backend.dispose);
  addTearDown(player.dispose);
  addTearDown(fixture.focus.dispose);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
        playerControllerProvider.overrideWith(() => fixture.controller),
        playerSettingsProvider.overrideWith(createSettings),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (_, child) => M3ToastOverlay(child: child!),
        theme: ThemeData(
          platform: TargetPlatform.iOS,
          brightness: Brightness.dark,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              final bar = ListenableBuilder(
                listenable: Listenable.merge([
                  backend,
                  fixture.mode,
                  fixture.focusOwner,
                ]),
                builder: (_, _) => PlayerProgressBar(
                  player: backend.value,
                  isTv: fixture.mode.value,
                  focusNode: fixture.focusOwner.value,
                  onSeekEnd: () => fixture.ends++,
                  edgeActions: edgeAligned
                      ? const [SizedBox(width: 48, height: 48)]
                      : null,
                ),
              );
              final frame = Center(
                child: SizedBox(
                  width: width,
                  child: liveBackdrop == null && !edgeAligned
                      ? bar
                      : PlayerBottomBar(
                          isTv: tv,
                          compactPortrait: edgeAligned,
                          progressBar: bar,
                          // The normal transport row's height, with no
                          // interactive button or backend in the visual probe.
                          leading: const [SizedBox(width: 48, height: 44)],
                        ),
                ),
              );
              return MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(textScale)),
                child: PlayerLtr(
                  child: liveBackdrop == null
                      ? frame
                      : RepaintBoundary(
                          key: paintKey,
                          child: ColoredBox(color: liveBackdrop, child: frame),
                        ),
                ),
              );
            },
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return fixture;
}
