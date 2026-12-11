import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/widgets/skip_segment_overlay.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/skip/data/skip_service.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:video_view/video_view.dart' as vv;

final _intro = SkipSegment(startTime: 3, endTime: 10, type: SkipType.intro);
final _recap = SkipSegment(startTime: 12, endTime: 16, type: SkipType.recap);

void main() {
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
}

class _Player extends PlayerController {
  _Player(this.native);
  final bool native;
  final seeks = <Duration>[];

  @override
  PlayerState build() => PlayerState(useExoPlayer: native);

  void useVideoView(bool value) => state = state.copyWith(useExoPlayer: value);

  @override
  Future<void> seekTo(Duration position, {bool fast = false}) async {
    seeks.add(position);
  }
}

class _Settings extends PlayerSettingsNotifier {
  _Settings(this.autoSkip);
  final bool autoSkip;
  @override
  Future<PlayerSettings> build() async =>
      PlayerSettings(autoSkipIntro: autoSkip);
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
    this.autoSkip = false,
  }) : controller = _Player(startNative),
       native = videoView ? _VideoView() : null,
       media = _MediaKit(position) {
    player = mk.Player(platformPlayer: media);
    addTearDown(player.dispose);
  }

  final WidgetTester tester;
  final _Player controller;
  final _VideoView? native;
  final _MediaKit media;
  final bool autoSkip;
  late final mk.Player player;
  final active = <bool>[];

  AppLocalizations get labels =>
      AppLocalizations.of(tester.element(find.byType(SkipSegmentOverlay)))!;

  Future<void> mount() async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playerControllerProvider.overrideWith(() => controller),
          playerSettingsProvider.overrideWith(() => _Settings(autoSkip)),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Stack(
              children: [
                // Initialize the exact production settings provider as the
                // real parent route does; the fixture only stubs persistence.
                Consumer(
                  builder: (_, ref, _) {
                    ref.watch(playerSettingsProvider);
                    return SkipSegmentOverlay(
                      player: player,
                      videoViewController: native,
                      skipSegments: [_intro, _recap],
                      onActiveSegmentChanged: active.add,
                    );
                  },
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
