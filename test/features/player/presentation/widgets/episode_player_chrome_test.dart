import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/window_controls_inset.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/player_gesture_handler.dart';
import 'package:animewitcher/features/player/presentation/player_platform_service.dart';
import 'package:animewitcher/features/player/presentation/widgets/animewitcher_player_controls.dart';
import 'package:animewitcher/features/player/presentation/widgets/hotstar_edge_rail.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_settings_panel.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_stream_widgets.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons_200.dart';
import 'package:media_kit/media_kit.dart' as mk;

import '../../../../support/arabic_surface_capture.dart';
import '../../../../support/player_ui_fonts.dart';

const _gear = ValueKey('playerSettingsButton');
const _candidate = StreamResult(
  url: 'fixture:server-B',
  source: 'Backup',
  quality: '720p',
);
const _frame = ValueKey('inert-episode-frame');
const _fullscreen = ValueKey('episode-fullscreen');
const _still = Color(0xff6d5973);

class _InertPlayer extends mk.PlatformPlayer {
  _InertPlayer() : super(configuration: const mk.PlayerConfiguration());
}

class _LocalSettings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();
}

class _LevelDisplay extends PlayerGestureHandler {
  void showLevel(bool brightness) {
    state = PlayerGestureState(
      showOSD: true,
      osdValue: .48,
      osdLabel: brightness ? 'Brightness' : 'Volume',
      osdIcon: brightness ? Icons.brightness_6 : Icons.volume_up,
      osdAlignment: brightness ? Alignment.centerRight : Alignment.centerLeft,
    );
  }
}

class _Phases extends PlayerController {
  bool eligible = true;
  int lookups = 0;
  var inventory = Completer<List<StreamResult>>();
  final selected = <StreamResult>[];

  @override
  bool get canChooseEpisodeSource => eligible;

  @override
  Future<List<StreamResult>> episodeSources() {
    lookups++;
    return inventory.future;
  }

  @override
  Future<bool> switchToSource(StreamResult source) async {
    selected.add(source);
    state = PlayerState(
      currentStream: source,
      uiPhase: const PlaybackUiPhase.idle(),
    );
    return true;
  }

  void autoSucceeded() {
    state = const PlayerState(
      currentStream: StreamResult(
        url: 'fixture:auto-A',
        source: 'Primary',
        quality: '1080p',
      ),
      uiPhase: PlaybackUiPhase.idle(),
    );
  }

  @override
  PlayerState build() => const PlayerState(uiPhase: PlaybackUiPhase.idle());

  @override
  Episode? get currentEpisode => null;

  @override
  String? get currentEpisodeUrl => null;

  @override
  Future<double> getVolumeLevel() async => .25;

  void show(PlaybackUiPhaseKind phase) {
    state = state.copyWith(
      uiPhase: PlaybackUiPhase(
        kind: phase,
        fullscreenBlocking: phase != PlaybackUiPhaseKind.bufferingRuntime,
      ),
    );
  }
}

Future<Color> _sample(WidgetTester tester, Offset point) async {
  final frame = tester.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  final local = frame.globalToLocal(point);
  final sample = await tester.runAsync(() async {
    final image = await frame.toImage();
    try {
      final rgba = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final start = (local.dy.floor() * image.width + local.dx.floor()) * 4;
      return Color.fromARGB(
        rgba.getUint8(start + 3),
        rgba.getUint8(start),
        rgba.getUint8(start + 1),
        rgba.getUint8(start + 2),
      );
    } finally {
      image.dispose();
    }
  });
  return sample!;
}

Future<void> _prepare(WidgetTester tester) async {
  tester.view
    ..physicalSize = const Size(428, 926)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  debugWindowControlsInsetOverride = 0;
  addTearDown(() => debugWindowControlsInsetOverride = null);
  await loadPlayerUiFonts(tester);
  await tester.runAsync(() async {
    await (FontLoader('packages/lucide_icons_flutter/Lucide200')..addFont(
          rootBundle.load(
            'packages/lucide_icons_flutter/assets/build_font/LucideVariable-w200.ttf',
          ),
        ))
        .load();
  });
  final messenger = tester.binding.defaultBinaryMessenger;
  for (final channel in const [
    MethodChannel('com.yosemiteyss.flutter_volume_controller/method'),
    MethodChannel('com.yosemiteyss.flutter_volume_controller/event'),
  ]) {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }
}

Future<void> _mount(
  WidgetTester tester,
  mk.Player player,
  _Phases phases, {
  VoidCallback? onBack,
  VoidCallback? onToggle,
  String? error,
  bool waiting = false,
  bool fullscreen = false,
  Locale locale = const Locale('ar'),
  _LevelDisplay? levels,
}) async {
  final theme = AppTheme.createDarkTheme(null);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        playerControllerProvider.overrideWith(() => phases),
        if (levels != null)
          playerGestureHandlerProvider.overrideWith(() => levels),
        generalSettingsProvider.overrideWithValue(
          const GeneralSettings(autoSelectStreamSource: true),
        ),
        playerSettingsProvider.overrideWith(_LocalSettings.new),
        deviceProfileProvider.overrideWithValue(
          const AsyncData(DeviceProfile()),
        ),
      ],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: theme.copyWith(
          colorScheme: theme.colorScheme.copyWith(
            primary: Colors.lightBlueAccent,
          ),
        ),
        home: Scaffold(
          body: AspectRatio(
            aspectRatio: fullscreen
                ? tester.view.physicalSize.aspectRatio
                : 16 / 9,
            child: RepaintBoundary(
              key: _frame,
              child: ColoredBox(
                color: _still,
                child: PlayerLtr(
                  child: AnimeWitcherPlayerControls(
                    player: player,
                    platformService: PlayerPlatformService(nativePip: false),
                    episodePlaybackError: error,
                    waitingForEpisodeFrame: waiting,
                    episodeFullscreen: fullscreen,
                    onBackPointer: onBack ?? () {},
                    onToggleEpisodeFullscreen: onToggle ?? () {},
                  ),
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

void main() {
  for (final (locale, fullscreen) in [('ar', false), ('en', true)]) {
    testWidgets(
      'episode bottom buttons stay at the right screen edge in $locale '
      '(fullscreen=$fullscreen)',
      (tester) async {
        await _prepare(tester);
        if (fullscreen) {
          tester.view
            ..physicalSize = const Size(844, 390)
            ..viewPadding = const FakeViewPadding(
              left: 44,
              right: 44,
              bottom: 12,
            )
            ..padding = const FakeViewPadding(left: 44, right: 44, bottom: 12);
        }
        final player = mk.Player(platformPlayer: _InertPlayer());
        final phases = _Phases();
        var toggles = 0;
        try {
          await _mount(
            tester,
            player,
            phases,
            onToggle: () => toggles++,
            fullscreen: fullscreen,
            locale: Locale(locale),
          );
          final toggle = find.byKey(_fullscreen);
          final gear = find.byKey(_gear);
          final back = find.byType(AppBackButton);
          final frame = tester.getRect(find.byKey(_frame));
          Rect checkPair() {
            expect(toggle, findsOneWidget);
            expect(gear, findsOneWidget);
            final right = tester.getRect(toggle);
            final settings = tester.getRect(gear);
            expect(settings.right, closeTo(right.left, .01));
            expect(settings.center.dy, closeTo(right.center.dy, .01));
            expect(right.center.dy, greaterThan(frame.center.dy));
            expect(tester.getCenter(back).dy, lessThan(frame.center.dy));
            expect(tester.getCenter(back).dx, lessThan(frame.center.dx));
            if (fullscreen) {
              // Linux's desktop Wrap centers its narrow transport within the
              // safe width; a handset anchors the horizontal action strip.
              expect(frame.right - right.right, inInclusiveRange(44, 56));
              expect(frame.bottom - right.bottom, greaterThanOrEqualTo(12));
            } else {
              expect(frame.right - right.right, 4);
            }
            expect(
              find.descendant(
                of: toggle,
                matching: find.byIcon(
                  fullscreen
                      ? LucideIcons200.minimize
                      : LucideIcons200.maximize,
                ),
              ),
              findsOneWidget,
            );
            return right;
          }

          phases.show(PlaybackUiPhaseKind.fetchingSources);
          await tester.pump();
          final pending = checkPair();
          expect(find.byType(PlayerProgressBar), findsNothing);
          expect(toggle.hitTestable(), findsOneWidget);
          expect(gear.hitTestable(), findsOneWidget);
          await captureArabicSurface(
            tester,
            _frame,
            'bottom-actions-loading-$locale',
          );
          await tester.tap(toggle);
          expect(toggles, 1);

          phases.show(PlaybackUiPhaseKind.error);
          await tester.pump();
          expect(checkPair(), pending);
          expect(find.byType(PlayerProgressBar), findsNothing);
          await captureArabicSurface(
            tester,
            _frame,
            'bottom-actions-error-$locale',
          );

          phases.autoSucceeded();
          final controls = tester.state<AnimeWitcherPlayerControlsState>(
            find.byType(AnimeWitcherPlayerControls),
          );
          await tester.pump();
          controls.showControls();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          final playing = checkPair();
          if (!fullscreen) {
            expect(playing, pending);
            final time = find.text('0:00 / 0:00');
            expect(time, findsOneWidget);
            expect(
              tester.getRect(time).right,
              lessThanOrEqualTo(tester.getRect(gear).left),
            );
          }
          expect(find.byType(PlayerProgressBar), findsOneWidget);
          await captureArabicSurface(
            tester,
            _frame,
            'bottom-actions-playing-$locale',
          );
          await tester.tap(toggle);
          expect(toggles, 2);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await player.dispose();
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets('inline episode side rails stay clear of both chrome rows', (
    tester,
  ) async {
    await _prepare(tester);
    final levels = _LevelDisplay();
    final player = mk.Player(platformPlayer: _InertPlayer());
    final phases = _Phases();
    try {
      await _mount(tester, player, phases, levels: levels);
      final controls = tester.state<AnimeWitcherPlayerControlsState>(
        find.byType(AnimeWitcherPlayerControls),
      );
      controls.showControls();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final distances = <double>[];
      final covered = <bool>[];
      for (final brightness in [false, true]) {
        levels.showLevel(brightness);
        await tester.pump();
        final rail = tester.getRect(find.byType(HotstarEdgeRail));
        final frame = tester.getRect(find.byKey(_frame));
        distances.add(
          brightness ? frame.right - rail.right : rail.left - frame.left,
        );
        for (final control in [
          find.byKey(_fullscreen),
          find.byKey(_gear),
          find.byType(AppBackButton),
        ]) {
          covered.add(rail.overlaps(tester.getRect(control)));
        }
        expect(find.text('48%'), findsOneWidget);
        await captureArabicSurface(
          tester,
          _frame,
          brightness ? 'episode-brightness' : 'episode-volume',
        );
      }
      debugPrint('Episode rail edge insets=$distances covered=$covered');
      expect(distances, [
        AppBackButton.artworkInset,
        AppBackButton.artworkInset,
      ]);
      expect(covered, everyElement(false));
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  for (final scenario in [
    'automatic loading',
    'first frame',
    'terminal error',
  ]) {
    final failed = scenario == 'terminal error';
    testWidgets('episode settings pick another server during $scenario', (
      tester,
    ) async {
      await _prepare(tester);
      final player = mk.Player(platformPlayer: _InertPlayer());
      final phases = _Phases();
      try {
        await _mount(
          tester,
          player,
          phases,
          error: failed ? 'لم يتم العثور على مصادر تشغيل.' : null,
        );
        phases.show(
          failed
              ? PlaybackUiPhaseKind.error
              : PlaybackUiPhaseKind.fetchingSources,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(phases.lookups, 0);
        final gear = find.byKey(_gear);
        expect(gear.hitTestable(), findsOneWidget);
        if (failed) {
          await captureArabicSurface(tester, _frame, 'episode-no-sources');
        }
        final container = ProviderScope.containerOf(
          tester.element(gear),
          listen: false,
        );
        expect(
          container.read(generalSettingsProvider).autoSelectStreamSource,
          isTrue,
        );
        final route = ModalRoute.of(tester.element(gear))!;
        expect(route.popDisposition, isNot(RoutePopDisposition.doNotPop));
        await tester.tap(gear);
        await tester.pump();
        expect(route.popDisposition, RoutePopDisposition.doNotPop);
        expect(phases.lookups, 1);
        expect(find.byType(PlayerSettingsPanel), findsOneWidget);
        if (failed) {
          phases.inventory.complete(const []);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          final retry = find.text('إعادة المحاولة');
          await tester.ensureVisible(retry);
          await tester.pump();
          phases.inventory = Completer<List<StreamResult>>();
          await tester.tap(retry);
          await tester.pump();
          expect(phases.lookups, 2);
        } else if (scenario == 'first frame') {
          // A first frame must not discard the open menu or its pending request.
          phases.autoSucceeded();
          await tester.pump();
          expect(find.byType(PlayerSettingsPanel), findsOneWidget);
          expect(phases.lookups, 1);
        }
        phases.inventory.complete(const [_candidate]);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        final backup = find.text('Backup');
        await tester.ensureVisible(backup);
        await tester.pump();
        if (failed) {
          await captureArabicSurface(tester, _frame, 'episode-choose-server');
        }
        expect(route.popDisposition, RoutePopDisposition.doNotPop);
        await tester.tap(backup);
        await tester.pump();
        expect(phases.selected, [_candidate]);
        if (scenario == 'first frame') {
          // A now-playing quality change returns to the normal gear menu.
          await tester.tapAt(const Offset(4, 10));
          await tester.pump();
        }
        expect(route.popDisposition, isNot(RoutePopDisposition.doNotPop));
        expect(
          container.read(generalSettingsProvider).autoSelectStreamSource,
          isTrue,
        );
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  testWidgets(
    'episode settings are available before first frame but not for local recovery',
    (tester) async {
      await _prepare(tester);
      final player = mk.Player(platformPlayer: _InertPlayer());
      final phases = _Phases();
      try {
        await _mount(tester, player, phases, waiting: true);
        expect(find.byKey(_gear).hitTestable(), findsOneWidget);
        phases.eligible = false;
        phases.show(PlaybackUiPhaseKind.openingSource);
        await tester.pump();
        expect(find.byKey(_gear), findsNothing);
        expect(phases.lookups, 0);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'inline episode indicators leave the still visible and Back aligns with Details',
    (tester) async {
      await _prepare(tester);
      final theme = AppTheme.createDarkTheme(null);
      final back = find.byType(AppBackButton);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Builder(
            builder: (context) =>
                Scaffold(appBar: buildDesktopArtworkBackBar(context)),
          ),
        ),
      );
      final reference = tester.getCenter(back);
      var backs = 0;
      var toggles = 0;
      final player = mk.Player(platformPlayer: _InertPlayer());
      final phases = _Phases();
      try {
        await _mount(
          tester,
          player,
          phases,
          onBack: () => backs++,
          onToggle: () => toggles++,
        );
        final samples = <Color>[];
        for (final kind in [
          PlaybackUiPhaseKind.bufferingInitial,
          PlaybackUiPhaseKind.fetchingSources,
          PlaybackUiPhaseKind.openingSource,
          PlaybackUiPhaseKind.loadingNextEpisode,
        ]) {
          phases.show(kind);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          final spinner = find.byType(CircularProgressIndicator);
          expect(spinner, findsOneWidget);
          expect(find.byKey(_gear).hitTestable(), findsOneWidget);
          samples.add(await _sample(tester, tester.getCenter(spinner)));
          final status = find.byWidgetPredicate(
            (w) => w is Text && (w.data?.isNotEmpty ?? false),
          );
          expect(status, findsOneWidget);
          samples.add(
            await _sample(
              tester,
              tester.getRect(status).centerLeft - const Offset(13, 0),
            ),
          );
          await captureArabicSurface(tester, _frame, 'episode-${kind.name}');
        }
        final left = tester.getCenter(back);
        final right = tester.getCenter(find.byKey(_fullscreen));
        await tester.tap(back);
        await tester.tap(find.byKey(_fullscreen));
        expect((backs, toggles), (1, 1));
        final controls = tester.state<AnimeWitcherPlayerControlsState>(
          find.byType(AnimeWitcherPlayerControls),
        );
        controls.hideControls();
        phases.show(PlaybackUiPhaseKind.bufferingRuntime);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        final overlay = find.descendant(
          of: find.byType(PlayerBufferingIndicator),
          matching: find.byType(CircularProgressIndicator),
        );
        samples.add(await _sample(tester, tester.getCenter(overlay)));
        await captureArabicSurface(tester, _frame, 'episode-buffering');
        controls.showControls();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        final play = find.descendant(
          of: find.byType(PlayerPlayPauseButton),
          matching: find.byType(CircularProgressIndicator),
        );
        samples.add(await _sample(tester, tester.getCenter(play)));
        await captureArabicSurface(tester, _frame, 'episode-touch-buffering');
        debugPrint(
          'Episode header: Details=$reference Player=$left Fullscreen=$right; samples=$samples',
        );
        expect(overlay, findsNothing);
        expect(play, findsOneWidget);
        expect(tester.getCenter(back), reference);
        expect(left, reference);
        expect(tester.getCenter(find.byKey(_fullscreen)), right);
        expect(right.dy, greaterThan(tester.getCenter(find.byKey(_frame)).dy));
        expect(tester.getRect(find.byKey(_fullscreen)).right, 428 - 4);
        expect(samples, everyElement(_still));
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
}
