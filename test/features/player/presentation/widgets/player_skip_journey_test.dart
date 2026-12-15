import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/widgets/skip_segment_overlay.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/skip/data/skip_service.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:video_view/video_view.dart' as vv;

part 'player_skip_authority_cases.dart';

final _intro = SkipSegment(startTime: 3, endTime: 10, type: SkipType.intro);
final _recap = SkipSegment(startTime: 12, endTime: 16, type: SkipType.recap);

void main() {
  _registerSkipAuthorityCases();

  testWidgets('an expired cue animates out alone and releases its fade layer', (
    tester,
  ) async {
    final fixture = _Fixture(tester);
    await fixture.mount();
    final overlay = find.byType(SkipSegmentOverlay);
    final fade = find.descendant(
      of: overlay,
      matching: find.byType(FadeTransition),
    );
    expect(fade, findsNothing);
    await fixture.tick(5000);
    final active = tester.widget<FadeTransition>(fade).opacity;
    expect(active.value, 1);
    final ink = find.descendant(of: overlay, matching: find.byType(InkWell));
    await fixture.tick(11000, settle: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(fade, findsOneWidget);
    expect(tester.widget<FadeTransition>(fade).opacity, same(active));
    expect(active.value, inExclusiveRange(0, 1));
    expect(ink.hitTestable(), findsNothing);
    await tester.pump(const Duration(milliseconds: 181));
    await tester.pump();
    expect(fade, findsNothing);
    expect(fixture.controller.seeks, isEmpty);
    await fixture.unmount();
  });

  testWidgets('893 paused playback inside intro shows Skip without a tick', (
    tester,
  ) async {
    final fixture = _Fixture(tester, position: 5000);
    await fixture.mount();
    expect(find.text(fixture.labels.skipIntro), findsOneWidget);
    expect(fixture.active, [true]);
    expect(fixture.controller.seeks, isEmpty);
    await fixture.unmount();
  });

  testWidgets('894 repeat press inside same segment dispatches one seek', (
    tester,
  ) async {
    final fixture = _Fixture(tester);
    await fixture.mount();
    await fixture.tick(5000);
    final skip = find.text(fixture.labels.skipIntro);
    await tester.tap(skip);
    await tester.pump();
    await tester.tap(skip, warnIfMissed: false);
    await tester.pump();
    expect(fixture.controller.seeks, [const Duration(seconds: 10)]);
    await fixture.unmount();
  });

  testWidgets('895 outgoing skip cannot seek during fading after a seek', (
    tester,
  ) async {
    final fixture = _Fixture(tester);
    await fixture.mount();
    await fixture.tick(5000);
    final center = tester.getCenter(find.text(fixture.labels.skipIntro));
    await fixture.tick(11000, settle: false);
    await tester.tapAt(center);
    await tester.pump();
    expect(fixture.controller.seeks, isEmpty);
    expect(fixture.active, [true, false]);
    await fixture.unmount();
  });

  testWidgets('896 skip disappears as backend crosses the end while paused', (
    tester,
  ) async {
    final fixture = _Fixture(tester);
    await fixture.mount();
    await fixture.tick(5000);
    await tester.tap(find.text(fixture.labels.skipIntro));
    await tester.pump();
    await fixture.tick(10200);
    expect(find.text(fixture.labels.skipIntro), findsNothing);
    expect(fixture.active, [true, false]);
    expect(fixture.controller.seeks, [const Duration(seconds: 10)]);
    await fixture.unmount();
  });

  testWidgets('897 same-controller MediaKit to VideoView rebinds skip', (
    tester,
  ) async {
    final fixture = _Fixture(tester, videoView: true);
    await fixture.mount();
    await fixture.tick(5000);
    expect(find.text(fixture.labels.skipIntro), findsOneWidget);
    fixture.controller.useVideoView(true);
    await tester.pump();
    await fixture.nativeTick(13000);
    expect(find.text(fixture.labels.skipIntro), findsNothing);
    expect(find.text(fixture.labels.skipRecap), findsOneWidget);
    // An event from the previous clock must not recategorize the pill.
    await fixture.tick(5000);
    expect(find.text(fixture.labels.skipRecap), findsOneWidget);
    await fixture.unmount();
  });

  testWidgets('898 same-controller VideoView to MediaKit drops old listener', (
    tester,
  ) async {
    final fixture = _Fixture(tester, videoView: true, startNative: true);
    await fixture.mount();
    await fixture.nativeTick(5000);
    expect(find.text(fixture.labels.skipIntro), findsOneWidget);
    fixture.controller.useVideoView(false);
    await tester.pump();
    await fixture.tick(13000);
    expect(find.text(fixture.labels.skipRecap), findsOneWidget);
    await fixture.nativeTick(5000);
    expect(find.text(fixture.labels.skipRecap), findsOneWidget);
    await fixture.unmount();
  });

  testWidgets('899 a different active segment can be skipped during cooldown', (
    tester,
  ) async {
    final fixture = _Fixture(tester);
    await fixture.mount();
    await fixture.tick(5000);
    await tester.tap(find.text(fixture.labels.skipIntro));
    await tester.pump();
    await fixture.tick(13000);
    final recap = find.text(fixture.labels.skipRecap);
    expect(recap, findsOneWidget);
    await tester.tap(recap);
    await tester.pump();
    expect(fixture.controller.seeks, [
      const Duration(seconds: 10),
      const Duration(seconds: 16),
    ]);
    await fixture.unmount();
  });

  testWidgets('900 returning to same intro never repeats automatic seeking', (
    tester,
  ) async {
    final fixture = _Fixture(tester, autoSkip: true);
    await fixture.mount();
    await fixture.tick(5000);
    expect(fixture.controller.seeks, [const Duration(seconds: 10)]);
    await tester.pump(const Duration(seconds: 3));
    await fixture.tick(11000);
    await fixture.tick(5000);
    expect(fixture.controller.seeks, [const Duration(seconds: 10)]);
    expect(find.text(fixture.labels.skipIntro), findsOneWidget);
    await tester.tap(find.text(fixture.labels.skipIntro));
    await tester.pump();
    expect(
      fixture.controller.seeks,
      List.filled(2, const Duration(seconds: 10)),
    );
    await fixture.unmount();
  });

  testWidgets('1008 same intro can auto-skip again in the following episode', (
    t,
  ) async {
    final f = _Fixture(t, autoSkip: true);
    await f.mount();
    await f.tick(5000);
    f.controller.episodeChanged();
    await f.tick(6000);
    expect(f.controller.seeks, List.filled(2, const Duration(seconds: 10)));
    await f.unmount();
  });

  testWidgets(
    '1009 episode replacement clears the stale segment before a fresh clock',
    (t) async {
      final f = _Fixture(t, autoSkip: true);
      await f.mount();
      await f.tick(5000);
      f.controller.episodeChanged();
      f.segments.value = [
        SkipSegment(startTime: 0, endTime: 8, type: SkipType.recap),
      ];
      await t.pumpAndSettle();
      expect(find.text(f.labels.skipIntro).hitTestable(), findsNothing);
      expect(find.text(f.labels.skipRecap).hitTestable(), findsNothing);
      expect(f.controller.seeks, [const Duration(seconds: 10)]);
      await f.tick(3000);
      expect(f.controller.seeks, [
        const Duration(seconds: 10),
        const Duration(seconds: 8),
      ]);
      await f.unmount();
    },
  );

  testWidgets('1010 manual skip cooldown does not carry into another episode', (
    t,
  ) async {
    final f = _Fixture(t);
    await f.mount();
    await f.tick(5000);
    await t.tap(find.text(f.labels.skipIntro));
    await t.pump();
    f.controller.episodeChanged();
    await f.tick(6000);
    await t.tap(find.text(f.labels.skipIntro));
    await t.pump();
    expect(f.controller.seeks, List.filled(2, const Duration(seconds: 10)));
    await f.unmount();
  });

  testWidgets(
    '1011 same episode rendition refresh preserves autoskip history',
    (t) async {
      final f = _Fixture(t, autoSkip: true);
      await f.mount();
      await f.tick(5000);
      f.controller.sourceChanged();
      f.segments.value = [
        SkipSegment(startTime: 3, endTime: 10, type: SkipType.intro),
      ];
      await f.tick(6000);
      expect(f.controller.seeks, [const Duration(seconds: 10)]);
      await f.unmount();
    },
  );

  testWidgets('1012 distinct same-second intervals do not share cooldown', (
    t,
  ) async {
    final f = _Fixture(t);
    f.segments.value = [
      SkipSegment(startTime: 3.1, endTime: 3.19, type: SkipType.intro),
      SkipSegment(startTime: 3.2, endTime: 3.31, type: SkipType.intro),
    ];
    await f.mount();
    await f.tick(3150);
    await t.tap(find.text(f.labels.skipIntro));
    await f.tick(3250);
    await t.tap(find.text(f.labels.skipIntro));
    await t.pump();
    expect(f.controller.seeks, [
      const Duration(milliseconds: 3190),
      const Duration(milliseconds: 3310),
    ]);
    await f.unmount();
  });

  testWidgets(
    '1013 enabling auto credits without auto intro prompts the next episode once',
    (t) async {
      final f = _Fixture(t, autoCredits: true);
      f.segments.value = [
        _intro,
        SkipSegment(startTime: 20, endTime: 24, type: SkipType.outro),
      ];
      await f.mount();
      await f.tick(5000);
      expect(f.controller.seeks, isEmpty);
      await f.tick(21000);
      expect(f.controller.seeks, [const Duration(seconds: 24)]);
      expect(f.controller.nextOverlayRequests, 1);
      await f.unmount();
    },
  );

  testWidgets(
    '1014 unknown segments never auto-skip and offer a neutral action',
    (t) async {
      final f = _Fixture(t, autoSkip: true, autoCredits: true);
      f.segments.value = [
        SkipSegment(startTime: 3, endTime: 10, type: SkipType.unknown),
      ];
      await f.mount();
      await f.tick(5000);
      expect(f.controller.seeks, isEmpty);
      await t.tap(find.text(f.labels.skip));
      await t.pump();
      expect(f.controller.seeks, [const Duration(seconds: 10)]);
      expect(f.controller.nextOverlayRequests, 0);
      await f.unmount();
    },
  );

  testWidgets('1015 manual-only verified mark is not consumed by auto intro', (
    t,
  ) async {
    final f = _Fixture(t, autoSkip: true);
    f.segments.value = [
      SkipSegment(
        startTime: 3,
        endTime: 10,
        type: SkipType.intro,
        allowAutoSkip: false,
      ),
    ];
    await f.mount();
    await f.tick(5000);
    expect(f.controller.seeks, isEmpty);
    await t.tap(find.text(f.labels.skipIntro));
    await t.pump();
    expect(f.controller.seeks, [const Duration(seconds: 10)]);
    await f.unmount();
  });

  testWidgets(
    '1016 focused skip respects the system reduce-motion preference',
    (t) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      final f = _Fixture(t, disableAnimations: true, focus: node);
      await f.mount();
      await f.tick(5000);
      node.requestFocus();
      await t.pumpAndSettle();
      final pill = find.byType(SkipPill);
      final scale = t.widget<AnimatedScale>(
        find.descendant(of: pill, matching: find.byType(AnimatedScale)),
      );
      final border = t.widget<AnimatedContainer>(
        find.descendant(of: pill, matching: find.byType(AnimatedContainer)),
      );
      expect(scale.duration, Duration.zero);
      expect(border.duration, Duration.zero);
      await f.unmount();
    },
  );

  testWidgets('1017 skip has one keyboard stop and Enter activates only it', (
    t,
  ) async {
    final node = FocusNode();
    final after = FocusNode();
    addTearDown(node.dispose);
    addTearDown(after.dispose);
    final f = _Fixture(t, focus: node, focusAfter: after);
    await f.mount();
    await f.tick(5000);
    node.requestFocus();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump();
    expect(f.controller.seeks, [const Duration(seconds: 10)]);
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    expect(after.hasPrimaryFocus, isTrue);
    await f.unmount();
  });
}

class _Player extends PlayerController {
  _Player(this.native, this.seekable);
  final bool native;
  final bool seekable;
  final seeks = <Duration>[];
  int nextOverlayRequests = 0;

  void episodeChanged() =>
      state = state.copyWith(activeEpisodeUrl: 'fixture:2');
  void sourceChanged() =>
      state = state.copyWith(sourceSessionId: state.sourceSessionId + 1);

  @override
  void forceNextEpisodeOverlay() => nextOverlayRequests++;

  @override
  PlayerState build() => PlayerState(
    useExoPlayer: native,
    isSeekable: seekable,
    activeEpisodeUrl: 'fixture:1',
  );

  void useVideoView(bool value) => state = state.copyWith(useExoPlayer: value);
  void setSeekable(bool value) => state = state.copyWith(isSeekable: value);

  @override
  Future<void> seekTo(Duration position, {bool fast = false}) async {
    seeks.add(position);
  }
}

class _Settings extends PlayerSettingsNotifier {
  _Settings(this.autoSkip, this.autoCredits);
  final bool autoSkip;
  final bool autoCredits;
  @override
  Future<PlayerSettings> build() async =>
      PlayerSettings(autoSkipIntro: autoSkip, autoSkipCredits: autoCredits);
}

class _MediaKit extends mk.PlatformPlayer {
  _MediaKit(int initialMs)
    : super(configuration: const mk.PlayerConfiguration()) {
    state = state.copyWith(position: Duration(milliseconds: initialMs));
  }

  void tick(int ms) {
    final position = Duration(milliseconds: ms);
    state = state.copyWith(position: position);
    positionController.add(position);
  }
}

class _VideoView extends vv.VideoController {
  _VideoView() : super.create();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  void tick(int ms) {
    // ignore: invalid_use_of_protected_member
    position.value = ms;
  }
}

class _Fixture {
  _Fixture(
    this.tester, {
    int position = 0,
    bool startNative = false,
    bool videoView = false,
    bool seekable = true,
    this.autoSkip = false,
    this.autoCredits = false,
    this.disableAnimations = false,
    FocusNode? focus,
    this.focusAfter,
  }) : controller = _Player(startNative, seekable),
       native = videoView ? _VideoView() : null,
       media = _MediaKit(position) {
    player = mk.Player(platformPlayer: media);
    visibleRenderer = ValueNotifier(native);
    focusTarget = ValueNotifier(focus);
    overlayChanges = Listenable.merge([segments, visibleRenderer, focusTarget]);
    addTearDown(player.dispose);
    addTearDown(segments.dispose);
    addTearDown(visibleRenderer.dispose);
    addTearDown(focusTarget.dispose);
  }

  final WidgetTester tester;
  final _Player controller;
  final _VideoView? native;
  final _MediaKit media;
  final bool autoSkip;
  final bool autoCredits;
  final bool disableAnimations;
  final FocusNode? focusAfter;
  final segments = ValueNotifier<List<SkipSegment>>([_intro, _recap]);
  late final ValueNotifier<vv.VideoController?> visibleRenderer;
  late final ValueNotifier<FocusNode?> focusTarget;
  late final Listenable overlayChanges;
  late final mk.Player player;
  final active = <bool>[];

  AppLocalizations get labels =>
      AppLocalizations.of(tester.element(find.byType(SkipSegmentOverlay)))!;

  Future<void> mount() async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playerControllerProvider.overrideWith(() => controller),
          playerSettingsProvider.overrideWith(
            () => _Settings(autoSkip, autoCredits),
          ),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(disableAnimations: disableAnimations),
            child: child!,
          ),
          home: Scaffold(
            body: Stack(
              children: [
                // Initialize the exact production settings provider as the
                // real parent route does; the fixture only stubs persistence.
                Consumer(
                  builder: (_, ref, _) {
                    ref.watch(playerSettingsProvider);
                    return ListenableBuilder(
                      listenable: overlayChanges,
                      builder: (_, _) => SkipSegmentOverlay(
                        player: player,
                        videoViewController: visibleRenderer.value,
                        skipSegments: segments.value,
                        focusNode: focusTarget.value,
                        controlsVisible: focusTarget.value != null,
                        onFocusReturned: focusAfter?.requestFocus,
                        onActiveSegmentChanged: active.add,
                      ),
                    );
                  },
                ),
                if (focusAfter != null)
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: TextButton(
                      focusNode: focusAfter,
                      onPressed: () {},
                      child: const Text('After player skip'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tick(int ms, {bool settle = true}) async {
    media.tick(ms);
    await tester.pump();
    if (settle) await tester.pumpAndSettle();
  }

  Future<void> nativeTick(int ms) async {
    native!.tick(ms);
    await tester.pumpAndSettle();
  }

  Future<void> unmount() => tester.pumpWidget(const SizedBox.shrink());
}
