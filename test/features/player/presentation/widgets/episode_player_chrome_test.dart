import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/window_controls_inset.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/player_gesture_handler.dart';
import 'package:animewitcher/features/player/presentation/player_platform_service.dart';
import 'package:animewitcher/features/player/presentation/widgets/animewitcher_player_controls.dart';
import 'package:animewitcher/features/player/presentation/widgets/episode_watch_page.dart';
import 'package:animewitcher/features/player/presentation/widgets/hotstar_edge_rail.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_control_components.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_settings_panel.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_stream_widgets.dart';
import 'package:animewitcher/features/player/presentation/widgets/skip_segment_overlay.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/skip/data/skip_service.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:animewitcher/shared/widgets/source_picker_skeleton.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons_200.dart';
import 'package:media_kit/media_kit.dart' as mk;

import '../../../../support/arabic_surface_capture.dart';
import '../../../../support/debug_shots.dart';
import '../../../../support/memory_storage_service.dart';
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

  void tick(int seconds) {
    final position = Duration(seconds: seconds);
    state = state.copyWith(
      duration: const Duration(minutes: 2),
      position: position,
    );
    positionController.add(position);
  }
}

class _LocalSettings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();

  @override
  Future<void> setShowRotate(bool val) async {
    state = AsyncData(state.requireValue.copyWith(showRotate: val));
  }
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

// A middle episode has the widest toolbar: both neighbors and the picker.
class _Series extends _Phases {
  @override
  bool get isSeries => true;

  @override
  final MultimediaItem multimediaItem = MultimediaItem(
    title: 'مدينة النجوم',
    url: 'fixture:anime',
    posterUrl: '',
    contentType: MultimediaContentType.anime,
    episodes: [
      for (var n = 1; n <= 3; n++)
        Episode(url: 'fixture:episode-$n', name: 'الحلقة $n', episode: n),
    ],
  );

  @override
  Episode get currentEpisode => multimediaItem.episodes![1];

  @override
  String get currentEpisodeUrl => currentEpisode.url;
}

class _SeekSpy extends _Series {
  final jumps = <int>[];
  final skips = <Duration>[];

  void showCues() {
    state = state.copyWith(
      skipSegments: [
        SkipSegment(startTime: 30, endTime: 60, type: SkipType.recap),
        SkipSegment(startTime: 60, endTime: 80, type: SkipType.intro),
      ],
    );
  }

  @override
  Future<void> seekTo(Duration position, {bool fast = false}) async {
    skips.add(position);
  }

  @override
  PlayerState build() =>
      const PlayerState(isSeekable: true, uiPhase: PlaybackUiPhase.idle());

  @override
  Future<void> seekRelative(Duration amount, {bool fast = false}) async {
    jumps.add(amount.inSeconds);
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
  ValueNotifier<bool>? expanded,
  ValueChanged<BoxFit>? onResize,
  String? error,
  bool waiting = false,
  bool fullscreen = false,
  Locale locale = const Locale('ar'),
  _LevelDisplay? levels,
  ui.Image? artwork,
}) async {
  final theme = AppTheme.createDarkTheme(null);
  final service = PlayerPlatformService(nativePip: false);
  if (expanded != null) {
    service.setEpisodePageOrientation(fullscreen: expanded.value);
  }
  Widget frame(bool full) {
    final chrome = PlayerLtr(
      child: AnimeWitcherPlayerControls(
        player: player,
        title: expanded != null ? 'مدينة النجوم' : null,
        platformService: service,
        episodePlaybackError: error,
        waitingForEpisodeFrame: waiting,
        episodeFullscreen: full,
        onBackPointer: onBack ?? () {},
        onResize: onResize,
        onToggleEpisodeFullscreen: () {
          onToggle?.call();
          if (expanded != null) {
            expanded.value = !full;
            service.setEpisodePageOrientation(fullscreen: !full);
          }
        },
      ),
    );
    return RepaintBoundary(
      key: _frame,
      child: ColoredBox(
        color: artwork == null ? _still : Colors.black,
        child: artwork == null
            ? chrome
            : Stack(
                fit: StackFit.expand,
                children: [
                  Center(
                    child: AspectRatio(
                      aspectRatio: 16 / 9,
                      child: RawImage(image: artwork, fit: BoxFit.cover),
                    ),
                  ),
                  chrome,
                ],
              ),
      ),
    );
  }

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        playerControllerProvider.overrideWith(() => phases),
        if (expanded != null)
          storageServiceProvider.overrideWithValue(MemoryStorageService()),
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
        home: expanded == null
            ? Scaffold(
                body: AspectRatio(
                  aspectRatio: fullscreen
                      ? tester.view.physicalSize.aspectRatio
                      : 16 / 9,
                  child: frame(fullscreen),
                ),
              )
            : ValueListenableBuilder<bool>(
                valueListenable: expanded,
                builder: (_, full, _) => EpisodeWatchPage(
                  item: MultimediaItem(
                    title: 'مدينة النجوم',
                    url: 'fixture:anime',
                    posterUrl: '',
                  ),
                  episodes: const [],
                  current: null,
                  expanded: full,
                  player: frame(full),
                  onPlay: (_) {},
                ),
              ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _tabToEpisodeControl(WidgetTester tester, FocusNode node) async {
  for (var i = 0; i < 32 && !node.hasPrimaryFocus; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump(const Duration(milliseconds: 40));
  }
  expect(node.hasPrimaryFocus, isTrue, reason: 'Tab reaches the control');
}

FocusNode _episodeGearFocus(WidgetTester tester, Finder gear) => Focus.of(
  tester.element(find.descendant(of: gear, matching: find.byType(Icon)).first),
);

bool _focusIsInSettings() =>
    FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<PlayerSettingsPanel>() !=
    null;

void main() {
  for (final locale in [const Locale('ar'), const Locale('en')]) {
    testWidgets('the inline intro matches the fullscreen pill ($locale)', (
      tester,
    ) async {
      await _prepare(tester);
      const size = Size(428, 926);
      const insets = FakeViewPadding(top: 47, bottom: 34);
      tester.view
        ..physicalSize = size
        ..padding = insets
        ..viewPadding = insets;

      final backend = _InertPlayer()..tick(18);
      final player = mk.Player(platformPlayer: backend);
      final spy = _SeekSpy();
      final expanded = ValueNotifier(false);
      final levels = _LevelDisplay();
      addTearDown(expanded.dispose);
      final artwork = debugShotDirectory() == null
          ? null
          : await tester.runAsync(() async {
              final bytes = await File(
                'assets/images/subtitles_preview_background.jpg',
              ).readAsBytes();
              final codec = await ui.instantiateImageCodec(
                bytes,
                targetWidth: 860,
              );
              try {
                return (await codec.getNextFrame()).image;
              } finally {
                codec.dispose();
              }
            });
      try {
        await _mount(
          tester,
          player,
          spy,
          expanded: expanded,
          levels: levels,
          locale: locale,
          artwork: artwork,
        );
        spy.autoSucceeded();
        spy.showCues();
        await tester.pump();
        final controls = tester.state<AnimeWitcherPlayerControlsState>(
          find.byType(AnimeWitcherPlayerControls),
        );
        controls.showControls();
        await tester.pumpAndSettle();
        backend.tick(65);
        await tester.pump();
        await tester.pump();
        await tester.pumpAndSettle();

        final skip = find.byType(SkipPill);
        Rect assertTargets() {
          final cue = tester.getRect(skip);
          final frame = tester.getRect(find.byKey(_frame));
          final footer = tester.getRect(find.byType(PlayerProgressBar));
          expect(skip.hitTestable(), findsOneWidget);
          expect(cue.intersect(frame), cue);
          expect(cue.right, inInclusiveRange(size.width - 30, size.width - 8));
          expect(cue.height, greaterThanOrEqualTo(48));
          expect(cue.bottom, lessThanOrEqualTo(footer.top + 1));
          for (final other in [
            find.byType(AppBackButton),
            find.byType(PlayerPlayPauseButton),
            find.byType(PlayerSeekButton).first,
            find.byType(PlayerSeekButton).last,
            find.byKey(_fullscreen),
            find.byKey(_gear),
          ]) {
            expect(
              cue.overlaps(tester.getRect(other)),
              isFalse,
              reason: '$other',
            );
          }
          return cue;
        }

        final skipIcon = find.descendant(
          of: skip,
          matching: find.byIcon(Icons.skip_next_rounded),
        );
        final skipLabel = find.descendant(
          of: skip,
          matching: find.byType(Text),
        );
        final inline = assertTargets();
        final skipTarget = find.descendant(
          of: skip,
          matching: find.byType(InkWell),
        );
        expect(skipTarget.hitTestable(), findsOneWidget);
        expect(tester.getSize(skipTarget).height, greaterThanOrEqualTo(48));
        final inlineIconCount = skipIcon.evaluate().length;
        final inlineLabel = tester.widget<Text>(skipLabel).data;
        final focus = tester.widget<SkipPill>(skip).focusNode;
        await captureArabicSurface(
          tester,
          _frame,
          'skip-inline-${locale.languageCode}',
        );
        controls.hideControls();
        await tester.pumpAndSettle();
        expect(skip.hitTestable(), findsOneWidget);
        expect(tester.getRect(skip), inline);
        controls.showControls();
        await tester.pumpAndSettle();

        levels.showLevel(true);
        await tester.pump();
        expect(find.byType(HotstarEdgeRail), findsOneWidget);
        expect(skip.hitTestable(), findsNothing);
        levels.dismissOSD();
        await tester.pumpAndSettle();
        expect(assertTargets(), inline);

        await tester.tap(find.byKey(_fullscreen).hitTestable());
        await tester.pump();
        for (final ms in [0, 16, 16, 32, 32, 64, 250]) {
          await tester.pump(Duration(milliseconds: ms));
          assertTargets();
        }
        final full = assertTargets();
        debugPrint('SKIP_TARGETS $locale inline=$inline full=$full');
        expect(full.top, greaterThan((size.height + size.width * 9 / 16) / 2));
        await captureArabicSurface(
          tester,
          _frame,
          'skip-full-${locale.languageCode}',
        );
        final label = AppLocalizations.of(tester.element(skip))!.skipIntro;
        expect(tester.widget<Text>(skipLabel).data, label);
        expect(skipIcon.hitTestable(), findsOneWidget);
        expect(inlineLabel, label);
        expect(inlineIconCount, 1);
        expect(inline.width, closeTo(full.width, .01));
        expect(inline.height, full.height);
        expect(tester.widget<SkipPill>(skip).focusNode, same(focus));
        await tester.tap(skip);
        await tester.pump();
        expect(spy.skips, [const Duration(seconds: 80)]);

        await tester.tap(find.byKey(_fullscreen).hitTestable());
        await tester.pumpAndSettle();
        expect(assertTargets(), inline);
        await tester.pump(const Duration(seconds: 2));
        await tester.tap(skip.hitTestable());
        await tester.pump();
        expect(spy.skips, List.filled(2, const Duration(seconds: 80)));
        expect(spy.jumps, isEmpty);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
        artwork?.dispose();
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  for (final size in [const Size(844, 390), const Size(390, 844)]) {
    testWidgets('the expanded skip cue never takes the seek line at $size', (
      tester,
    ) async {
      await _prepare(tester);
      final insets = size.width > size.height
          ? const FakeViewPadding(left: 44, right: 44, bottom: 12)
          : const FakeViewPadding(top: 24, bottom: 16);
      tester.view
        ..physicalSize = size
        ..padding = insets
        ..viewPadding = insets;

      final backend = _InertPlayer()..tick(18);
      final player = mk.Player(platformPlayer: backend);
      final spy = _SeekSpy();
      final expanded = ValueNotifier(true);
      addTearDown(expanded.dispose);
      try {
        await _mount(tester, player, spy, expanded: expanded);
        spy.showCues();
        await tester.pump();
        tester
            .state<AnimeWitcherPlayerControlsState>(
              find.byType(AnimeWitcherPlayerControls),
            )
            .showControls();
        await tester.pumpAndSettle();
        final track = find.descendant(
          of: find.byType(PlayerProgressBar),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is GestureDetector &&
                widget.onHorizontalDragUpdate != null,
          ),
        );
        final lane = tester.getRect(track);
        final skip = find.byType(SkipPill);
        backend.tick(35);
        await tester.pump();
        await tester.pump();
        for (final delay in [16, 112, 180]) {
          await tester.pump(Duration(milliseconds: delay));
          final cue = tester.getRect(skip);
          expect(cue.overlaps(lane), isFalse);
          expect(cue.right, lessThanOrEqualTo(size.width - insets.right));
          expect(cue.height, greaterThanOrEqualTo(48));
          expect(skip.hitTestable(), findsOneWidget);
        }
        await tester.tapAt(Offset(lane.left + lane.width * .9, lane.center.dy));
        await tester.pump();
        expect(spy.skips.single.inMilliseconds, closeTo(108000, 1));
        await tester.tap(skip.hitTestable());
        await tester.pump();
        expect(spy.skips.last, const Duration(minutes: 1));
        expect(spy.skips, hasLength(2));
        expect(spy.jumps, isEmpty);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  testWidgets(
    'a held skip cue cannot turn into picture taps when the clock moves on',
    (tester) async {
      await _prepare(tester);
      final backend = _InertPlayer()..tick(18);
      final player = mk.Player(platformPlayer: backend);
      final spy = _SeekSpy();
      final expanded = ValueNotifier(false);
      addTearDown(expanded.dispose);
      try {
        await _mount(tester, player, spy, expanded: expanded);
        spy.showCues();
        await tester.pump();
        tester
            .state<AnimeWitcherPlayerControlsState>(
              find.byType(AnimeWitcherPlayerControls),
            )
            .showControls();
        await tester.pumpAndSettle();
        final pill = find.byType(SkipPill);
        final forward = find.byTooltip('تقديم 10 ثوانٍ').hitTestable();
        Future<void> tick(int seconds) async {
          backend.tick(seconds);
          await tester.pump();
          await tester.pump();
        }

        await tick(35);
        await tester.pump(const Duration(milliseconds: 310));
        late Offset slot;
        for (final seconds in [65, 90]) {
          expect(tester.widget<SkipPill>(pill).controlsVisible, isTrue);
          slot = tester.getCenter(pill);
          final held = await tester.startGesture(slot);
          await tick(seconds);
          await tester.pump(const Duration(milliseconds: 38));
          await held.up();
          await tester.pump();
          expect(spy.jumps, isEmpty);
          expect(spy.skips, isEmpty);
          expect(forward, findsOneWidget);
        }
        await tester.pump(const Duration(milliseconds: 310));
        expect(pill, findsNothing);
        // A new tap where the cue was belongs to the picture again.
        await tester.tapAt(slot);
        await tester.pump();
        expect(forward, findsNothing);
        expect(spy.jumps, isEmpty);
        expect(spy.skips, isEmpty);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  for (final width in [320.0, 428.0]) {
    testWidgets(
      'a live recap keeps the inline transport usable at ${width}dp',
      (tester) async {
        await _prepare(tester);
        tester.view.physicalSize = Size(width, width * 2);
        if (width == 320) {
          tester.platformDispatcher.textScaleFactorTestValue = 2;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        }
        final backend = _InertPlayer()..tick(18);
        final player = mk.Player(platformPlayer: backend);
        final spy = _SeekSpy();
        final expanded = ValueNotifier(false);
        addTearDown(expanded.dispose);
        try {
          await _mount(tester, player, spy, expanded: expanded);
          spy.showCues();
          await tester.pump();
          final controls = find.byType(AnimeWitcherPlayerControls);
          tester
              .state<AnimeWitcherPlayerControlsState>(controls)
              .showControls();
          await tester.pumpAndSettle();
          backend.tick(35);
          await tester.pump();
          await tester.pump();
          final skip = find.descendant(
            of: find.byType(SkipPill),
            matching: find.byType(InkWell),
          );
          final forward = find.byTooltip('تقديم 10 ثوانٍ');
          for (final ms in [65, 236]) {
            await tester.pump(Duration(milliseconds: ms));
            final box = tester.getRect(skip);
            final frame = tester.getRect(find.byKey(_frame));
            expect(frame.intersect(box), box);
            expect(box.height, greaterThanOrEqualTo(48));
            for (final other in [
              find.descendant(
                of: controls,
                matching: find.byType(AppBackButton),
              ),
              find.byType(PlayerPlayPauseButton),
              forward,
              find.byTooltip('إرجاع 10 ثوانٍ'),
              find.byType(PlayerProgressBar),
            ]) {
              expect(
                box.overlaps(tester.getRect(other)),
                isFalse,
                reason: other.toString(),
              );
            }
            await tester.tap(forward.hitTestable());
            await tester.pump();
          }
          expect(spy.jumps, [10, 10]);
          expect(spy.skips, isEmpty);
          await tester.tap(skip.hitTestable());
          await tester.pump();
          await tester.tap(skip.hitTestable());
          await tester.pump();
          expect(spy.skips, [const Duration(minutes: 1)]);
          expect(spy.jumps, [10, 10]);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await player.dispose();
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  testWidgets(
    'the inline seek animation passes repeated taps to both buttons',
    (tester) async {
      await _prepare(tester);
      final player = mk.Player(platformPlayer: _InertPlayer());
      final spy = _SeekSpy();
      final expanded = ValueNotifier(false);
      addTearDown(expanded.dispose);
      try {
        await _mount(tester, player, spy, expanded: expanded);
        tester
            .state<AnimeWitcherPlayerControlsState>(
              find.byType(AnimeWitcherPlayerControls),
            )
            .showControls();
        await tester.pumpAndSettle();
        const forward = 'تقديم 10 ثوانٍ';
        const rewind = 'إرجاع 10 ثوانٍ';
        expect(find.byTooltip(forward).hitTestable(), findsOneWidget);
        expect(find.byTooltip(rewind).hitTestable(), findsOneWidget);
        final offsets = <int>[];
        for (final step in [10, 10, -10, -10, -10, -10]) {
          final button = find.byTooltip(step > 0 ? forward : rewind);
          await tester.tap(button.hitTestable());
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 182));
          offsets.add(step);
          expect(spy.jumps, offsets);
          expect(find.byTooltip(forward).hitTestable(), findsOneWidget);
          expect(find.byTooltip(rewind).hitTestable(), findsOneWidget);
        }
        expect(find.text('-20'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 818));
        expect(find.text('-20'), findsNothing);
        expect(spy.jumps, offsets);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  for (final (size, cutout, locale) in const [
    (Size(300, 640), FakeViewPadding(top: 36, bottom: 20), Locale('ar')),
    (Size(320, 640), FakeViewPadding(top: 36, bottom: 20), Locale('en')),
    (Size(428, 926), FakeViewPadding(top: 48, bottom: 28), Locale('ar')),
  ]) {
    testWidgets('portrait chrome stays reachable through fullscreen at $size', (
      tester,
    ) async {
      await _prepare(tester);
      tester.view
        ..physicalSize = size
        ..viewPadding = cutout
        ..padding = cutout;
      final phases = _SeekSpy();
      final player = mk.Player(platformPlayer: _InertPlayer()..tick(18));
      final expanded = ValueNotifier(false);
      addTearDown(expanded.dispose);
      final controls = find.byType(AnimeWitcherPlayerControls);
      final toggle = find.byKey(_fullscreen);
      final gear = find.byKey(_gear);
      final back = find.byType(AppBackButton);
      final frame = find.byKey(_frame);
      final rotate = find.byType(RotateScreenIcon);
      final picker = find.byIcon(LucideIcons200.listVideo);
      final seek = find.byType(PlayerSeekButton);
      try {
        await _mount(
          tester,
          player,
          phases,
          expanded: expanded,
          locale: locale,
        );
        await tester.pump();
        final state = tester.state<AnimeWitcherPlayerControlsState>(controls)
          ..showControls();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 380));
        final inline = tester.getRect(frame);
        final picture = tester.renderObject(frame);
        final backOrigin = tester.getRect(back);

        Future<Rect> check(int ms) async {
          await tester.pump(Duration(milliseconds: ms));
          expect(tester.takeException(), isNull);
          expect(tester.renderObject(frame), same(picture));
          expect(tester.state(controls), same(state));
          expect(tester.getRect(back).top, closeTo(backOrigin.top, .01));
          expect(
            tester.getRect(gear).right,
            closeTo(tester.getRect(toggle).left, .01),
          );
          final rect = tester.getRect(frame);
          for (final target in [
            back,
            gear,
            toggle,
            seek.first,
            seek.last,
            find.byType(PlayerPlayPauseButton),
            if (expanded.value) ...[rotate, picker],
          ]) {
            expect(target.hitTestable(), findsOneWidget);
            final box = tester.getRect(target);
            expect(box.intersect(rect), box);
            expect(box.top, greaterThanOrEqualTo(cutout.top));
            expect(box.bottom, lessThanOrEqualTo(size.height - cutout.bottom));
          }
          for (final target in [
            seek.first,
            seek.last,
            find.byType(PlayerPlayPauseButton),
          ]) {
            expect(
              tester.getSize(target).shortestSide,
              greaterThanOrEqualTo(kMinInteractiveDimension),
            );
          }
          if (expanded.value) {
            expect(
              tester.getCenter(rotate).dx,
              lessThan(tester.getCenter(picker).dx),
            );
            final action = tester
                .getSemantics(
                  find
                      .ancestor(
                        of: rotate,
                        matching: find.byType(MergeSemantics),
                      )
                      .first,
                )
                .getSemanticsData();
            expect(action.hasAction(ui.SemanticsAction.tap), isTrue);
          }
          return rect;
        }

        // Exercise the real inline button, including the first short frame
        // and a reversal before the full set of actions even fits.
        await tester.tap(toggle);
        expect(await check(0), inline);
        await tester.tap(seek.last);
        final growing = await check(48);
        expect(phases.jumps, [10]);
        await tester.tap(toggle);
        expect(await check(0), growing);
        final shrinking = await check(17);
        expect(
          shrinking.height,
          inExclusiveRange(inline.height, growing.height),
        );
        await tester.tap(toggle);
        expect(await check(0), shrinking);
        final timeline = tester.state(find.byType(PlayerProgressBar));
        await check(63);
        final header = tester.renderObject(find.byType(PlayerTopBar));
        final footer = tester.renderObject(find.byType(PlayerBottomBar));
        final painted = <RenderObject>[];
        final old = debugOnProfilePaint;
        try {
          debugOnProfilePaint = painted.add;
          await check(16);
          await check(17);
        } finally {
          debugOnProfilePaint = old;
        }
        expect(painted, isNotEmpty);
        expect(painted, isNot(contains(header)));
        expect(painted, isNot(contains(footer)));
        expect(await check(320), Offset.zero & size);
        expect(tester.state(find.byType(PlayerProgressBar)), same(timeline));
        await tester.tap(seek.first);
        await check(16);
        expect(phases.jumps, [10, -10]);
        expect(
          find.byIcon(LucideIcons200.lockOpen).hitTestable(),
          findsOneWidget,
        );
        await tester.tap(toggle);
        expect(await check(0), Offset.zero & size);
        await check(16);
        await check(128);
        expect(await check(160), inline);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  testWidgets(
    'landscape fullscreen keeps the episode action strip and focus during resize',
    (tester) async {
      await _prepare(tester);
      const notch = FakeViewPadding(left: 44, right: 44, bottom: 12);
      tester.view
        ..physicalSize = const Size(844, 390)
        ..padding = notch
        ..viewPadding = notch;
      final player = mk.Player(platformPlayer: _InertPlayer());
      final phases = _Series();
      final expanded = ValueNotifier(false);
      addTearDown(expanded.dispose);
      final controls = find.byType(AnimeWitcherPlayerControls);
      final toggle = find.byKey(_fullscreen);
      final gear = find.byKey(_gear);
      final scroll = find.descendant(
        of: find.byType(PlayerBottomBar),
        matching: find.byType(SingleChildScrollView),
      );
      try {
        await _mount(tester, player, phases, expanded: expanded);
        phases.autoSucceeded();
        await tester.pump();
        tester.state<AnimeWitcherPlayerControlsState>(controls).showControls();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(toggle);
        await tester.pump();
        expect(expanded.value, isTrue);
        final original = tester.widget<SingleChildScrollView>(scroll);
        final button = find.descendant(
          of: gear,
          matching: find.byType(TextButton),
        );
        final focus = tester.widget<TextButton>(button).focusNode!;
        focus.requestFocus();
        final widths = <double>{};
        for (final ms in [17, 27, 39, 41, 50, 51, 56]) {
          await tester.pump(Duration(milliseconds: ms));
          widths.add(tester.getSize(find.byKey(_frame)).width);
          expect(tester.widget<SingleChildScrollView>(scroll), same(original));
          expect(focus.hasPrimaryFocus, isTrue);
          expect(gear.hitTestable(), findsOneWidget);
          expect(toggle.hitTestable(), findsOneWidget);
          final settings = tester.getRect(gear);
          final minimize = tester.getRect(toggle);
          expect(settings.right, closeTo(minimize.left, .01));
          expect(
            settings.width,
            greaterThanOrEqualTo(kMinInteractiveDimension),
          );
          expect(
            minimize.width,
            greaterThanOrEqualTo(kMinInteractiveDimension),
          );
        }
        expect(widths, hasLength(7));
        await tester.tap(toggle);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 270));
        expect(expanded.value, isFalse);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  for (final (platform, locale) in [
    (TargetPlatform.iOS, 'ar'),
    (TargetPlatform.android, 'en'),
  ]) {
    testWidgets('expanded episode rotates without minimizing on $platform', (
      tester,
    ) async {
      await _prepare(tester);
      final platformCalls = <List<dynamic>>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          platformCalls.add(List.of(call.arguments as List));
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final player = mk.Player(platformPlayer: _InertPlayer());
      final phases = _Series();
      final expanded = ValueNotifier(false);
      addTearDown(expanded.dispose);
      final fits = <BoxFit>[];
      var toggles = 0;
      final rotate = find.byType(RotateScreenIcon);
      final toggle = find.byKey(_fullscreen);
      final gear = find.byKey(_gear);
      final back = find.byType(AppBackButton);
      final frame = find.byKey(_frame);
      final controls = find.byType(AnimeWitcherPlayerControls);
      Future<void> resize(Size size, FakeViewPadding padding) async {
        tester.view
          ..physicalSize = size
          ..viewPadding = padding
          ..padding = padding;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }

      void checkActions(String label, {bool playing = false}) {
        expect(expanded.value, isTrue);
        expect(tester.getRect(frame), Offset.zero & tester.view.physicalSize);
        expect(rotate.hitTestable(), findsOneWidget);
        final button = find.byTooltip(label);
        expect(button.hitTestable(), findsOneWidget);
        final rect = tester.getRect(button);
        expect(rect.width, greaterThanOrEqualTo(48));
        expect(rect.height, greaterThanOrEqualTo(48));
        final settings = tester.getRect(gear);
        final minimize = tester.getRect(toggle);
        final right = tester.view.viewPadding.right;
        expect(
          tester.view.physicalSize.width - minimize.right,
          closeTo(right == 0 ? 20 : right, .01),
        );
        expect(
          minimize.bottom,
          lessThanOrEqualTo(
            tester.view.physicalSize.height - tester.view.viewPadding.bottom,
          ),
        );
        expect(settings.right, closeTo(minimize.left, .01));
        expect(rect.center.dy, closeTo(settings.center.dy, .01));
        expect(
          rect.center.dy,
          greaterThan(tester.view.physicalSize.height / 2),
        );
        if (playing) {
          final picker = find.ancestor(
            of: find.byIcon(LucideIcons200.listVideo),
            matching: find.byType(PlayerIconButton),
          );
          expect(picker.hitTestable(), findsOneWidget);
          final episodes = tester.getRect(picker);
          debugPrint(
            'Episode actions $locale: rotate=$rect episodes=$episodes gear=$settings minimize=$minimize',
          );
          expect(rect.right, closeTo(episodes.left, .01));
          expect(episodes.right, closeTo(settings.left, .01));
          expect(episodes.center.dy, closeTo(rect.center.dy, .01));
          expect(episodes.center.dy, closeTo(settings.center.dy, .01));
          for (final icon in [
            LucideIcons200.lockOpen,
            LucideIcons200.chevronsLeft,
            LucideIcons200.chevronsRight,
          ]) {
            expect(find.byIcon(icon).hitTestable(), findsOneWidget);
          }
        } else {
          // This chrome-only fixture supplies no episode recovery callback.
          expect(rect.right, closeTo(settings.left, .01));
        }
        for (final action in [back, gear, toggle]) {
          expect(action.hitTestable(), findsOneWidget);
          expect(rect.overlaps(tester.getRect(action)), isFalse);
        }
        final action = tester.getSemantics(button).getSemanticsData();
        expect(action.flagsCollection.isButton, isTrue);
        expect(action.hasAction(ui.SemanticsAction.tap), isTrue);
        expect([action.label, action.tooltip], contains(label));
      }

      const landscape = Size(844, 390);
      const notch = FakeViewPadding(left: 44, right: 44, bottom: 12);
      const portrait = Size(320, 640);
      const status = FakeViewPadding(top: 36, bottom: 20);
      final toPortrait = locale == 'ar'
          ? 'تدوير إلى الوضع العمودي'
          : 'Rotate to portrait';
      final toLandscape = locale == 'ar'
          ? 'تدوير إلى الوضع الأفقي'
          : 'Rotate to landscape';
      try {
        await _mount(
          tester,
          player,
          phases,
          locale: Locale(locale),
          expanded: expanded,
          onToggle: () => toggles++,
          onResize: fits.add,
        );
        phases.show(PlaybackUiPhaseKind.fetchingSources);
        await tester.pump();
        final initial = tester.state<AnimeWitcherPlayerControlsState>(controls);
        expect(rotate, findsNothing);
        expect(platformCalls.single, contains('DeviceOrientation.portraitUp'));
        await tester.tap(toggle);
        await resize(landscape, notch);
        expect(platformCalls.last, contains('DeviceOrientation.landscapeLeft'));
        await captureArabicSurface(tester, _frame, 'rotate-loading-$locale');
        checkActions(toPortrait);

        phases.show(PlaybackUiPhaseKind.error);
        await tester.pump();
        checkActions(toPortrait);
        await tester.tap(gear);
        await tester.pump();
        expect(find.byType(PlayerSettingsPanel), findsOneWidget);
        expect(phases.lookups, 1);
        await tester.tapAt(const Offset(4, 10));
        await tester.pump();
        phases.inventory.complete(const []);
        phases.autoSucceeded();
        initial.showControls();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          tester.widget<PlayerBottomBar>(find.byType(PlayerBottomBar)).isTouch,
          isTrue,
        );
        await captureArabicSurface(tester, _frame, 'rotate-landscape-$locale');
        checkActions(toPortrait, playing: true);
        await tester.tap(rotate);
        await resize(portrait, status);
        expect(platformCalls.last, contains('DeviceOrientation.portraitUp'));
        checkActions(toLandscape, playing: true);
        expect(tester.state(controls), same(initial));
        await captureArabicSurface(tester, _frame, 'rotate-portrait-$locale');
        await resize(const Size(428, 926), status);
        checkActions(toLandscape, playing: true);
        await captureArabicSurface(
          tester,
          _frame,
          'rotate-portrait-wide-$locale',
        );

        final container = ProviderScope.containerOf(
          tester.element(controls),
          listen: false,
        );
        final settings = container.read(playerSettingsProvider.notifier);
        await settings.setShowRotate(false);
        await tester.pump();
        expect(rotate, findsNothing);
        await settings.setShowRotate(true);
        await tester.pump();
        checkActions(toLandscape, playing: true);

        final focus = Focus.of(tester.element(rotate));
        focus.requestFocus();
        await tester.pump();
        expect(focus.hasFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await resize(landscape, notch);
        expect(platformCalls.last, contains('DeviceOrientation.landscapeLeft'));
        expect(platformCalls, hasLength(4));
        checkActions(toPortrait, playing: true);
        expect(fits, isEmpty);
        expect(toggles, 1);
        await tester.tap(toggle);
        await resize(const Size(428, 926), status);
        expect(expanded.value, isFalse);
        expect(toggles, 2);
        expect(rotate, findsNothing);
        expect(platformCalls.last, contains('DeviceOrientation.portraitUp'));
        expect(tester.state(controls), same(initial));
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    }, variant: TargetPlatformVariant.only(platform));
  }

  testWidgets('desktop expanded episode keeps window controls without Rotate', (
    tester,
  ) async {
    await _prepare(tester);
    tester.view.physicalSize = const Size(1024, 600);
    final player = mk.Player(platformPlayer: _InertPlayer());
    final phases = _Phases();
    try {
      await _mount(tester, player, phases, fullscreen: true);
      phases.show(PlaybackUiPhaseKind.fetchingSources);
      await tester.pump();
      expect(find.byType(RotateScreenIcon), findsNothing);
      phases.autoSucceeded();
      tester
          .state<AnimeWitcherPlayerControlsState>(
            find.byType(AnimeWitcherPlayerControls),
          )
          .showControls();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(RotateScreenIcon), findsNothing);
      expect(find.byKey(_fullscreen).hitTestable(), findsOneWidget);
      expect(find.byKey(_gear).hitTestable(), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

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
              expect(frame.right - right.right, 44);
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

  testWidgets('active level changes repaint the rail, not all controls', (
    tester,
  ) async {
    await _prepare(tester);
    final levels = _LevelDisplay();
    final expanded = ValueNotifier(false);
    addTearDown(expanded.dispose);
    final player = mk.Player(platformPlayer: _InertPlayer()..tick(39));
    try {
      await _mount(
        tester,
        player,
        _Phases(),
        expanded: expanded,
        levels: levels,
      );
      final controls = find.byType(AnimeWitcherPlayerControls);
      tester.state<AnimeWitcherPlayerControlsState>(controls).showControls();
      await tester.pumpAndSettle();
      final chrome = tester.renderObject(controls);
      final rail = find.byType(HotstarEdgeRail);
      for (final brightness in [false, true]) {
        levels.showLevel(brightness);
        await tester.pump();
        final surface = tester.renderObject(rail);
        final painted = <RenderObject>[];
        final previous = debugOnProfilePaint;
        try {
          debugOnProfilePaint = painted.add;
          if (brightness) {
            levels.syncDeviceBrightness(.72);
          } else {
            levels.syncDeviceVolume(.72);
          }
          await tester.pump(const Duration(milliseconds: 16));
        } finally {
          debugOnProfilePaint = previous;
        }
        expect(find.text('72%'), findsOneWidget);
        expect(painted, contains(surface));
        expect(painted, isNot(contains(chrome)));
        final local = tester.renderObject<RenderRepaintBoundary>(
          find.ancestor(of: rail, matching: find.byType(RepaintBoundary)).first,
        );
        expect(local.size, tester.getSize(rail));
        final layer = local.debugLayer!;
        expect(layer.attached, isTrue);

        levels.dismissOSD();
        await tester.pump();
        expect(rail, findsNothing);
        expect(layer.attached, isFalse);
        expect(tester.renderObject(controls), same(chrome));
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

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

  for (final recoveryCase in [
    (locale: const Locale('en'), viewport: const Size(1280, 800), failed: true),
    (locale: const Locale('ar'), viewport: const Size(350, 766), failed: false),
  ]) {
    testWidgets(
      'episode recovery moves keyboard focus to the open source picker '
      '(${recoveryCase.locale.languageCode}, error=${recoveryCase.failed})',
      (tester) async {
        await _prepare(tester);
        tester.view.physicalSize = recoveryCase.viewport;
        if (recoveryCase.locale.languageCode == 'ar') {
          tester.platformDispatcher.textScaleFactorTestValue = 2;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        }
        final player = mk.Player(platformPlayer: _InertPlayer());
        final phases = _Phases();
        final fullscreen = ValueNotifier(false);
        addTearDown(fullscreen.dispose);
        try {
          await _mount(
            tester,
            player,
            phases,
            expanded: fullscreen,
            locale: recoveryCase.locale,
          );
          phases.show(
            recoveryCase.failed
                ? PlaybackUiPhaseKind.error
                : PlaybackUiPhaseKind.fetchingSources,
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(phases.lookups, 0);
          final gear = find.byKey(_gear);
          expect(gear.hitTestable(), findsOneWidget);
          final opener = _episodeGearFocus(tester, gear);
          await _tabToEpisodeControl(tester, opener);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 150));
          final panel = find.byType(PlayerSettingsPanel);
          expect(panel, findsOneWidget);
          expect(phases.lookups, 1);
          final sourceTitle = recoveryCase.locale.languageCode == 'en'
              ? 'Server & quality'
              : 'السيرفر والجودة';
          expect(
            find.descendant(of: panel, matching: find.text(sourceTitle)),
            findsOneWidget,
          );
          final insideOnEntry = _focusIsInSettings();
          // Pressing a second Enter must activate the menu's focused action,
          // not the covered gear button that would close the entire panel.
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          debugPrint(
            'Episode recovery keyboard ${recoveryCase.locale}: '
            'insideOnEntry=$insideOnEntry panelAfterSecondEnter=${panel.evaluate().isNotEmpty}',
          );
          expect((insideOnEntry, panel.evaluate().isNotEmpty), (true, true));
          final picture = recoveryCase.locale.languageCode == 'en'
              ? 'Picture'
              : 'الصورة';
          expect(
            find.descendant(of: panel, matching: find.text(picture)),
            findsOneWidget,
          );
          expect(_focusIsInSettings(), isTrue);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 150));
          expect(panel, findsNothing);
          expect(opener.hasPrimaryFocus, isTrue);
          expect(phases.lookups, 1);
          expect(phases.selected, isEmpty);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await player.dispose();
        }
      },
    );
  }

  for (final autoFirstFrame in [false, true]) {
    testWidgets('episode recovery keyboard retries and selects a server '
        '(first frame during retry=$autoFirstFrame)', (tester) async {
      await _prepare(tester);
      tester.view.physicalSize = const Size(350, 766);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final player = mk.Player(platformPlayer: _InertPlayer());
      final phases = _Phases();
      final fullscreen = ValueNotifier(false);
      addTearDown(fullscreen.dispose);
      var exits = 0;
      try {
        await _mount(
          tester,
          player,
          phases,
          expanded: fullscreen,
          onBack: () => exits++,
        );
        phases.show(PlaybackUiPhaseKind.error);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        final gear = find.byKey(_gear).hitTestable();
        final container = ProviderScope.containerOf(tester.element(gear));
        final opener = _episodeGearFocus(tester, gear);
        await _tabToEpisodeControl(tester, opener);
        if (autoFirstFrame) {
          await tester.sendKeyEvent(
            LogicalKeyboardKey.select,
            platform: 'android',
          );
        } else {
          // A held Enter can repeat before the frame that transfers focus.
          await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
          await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));

        final panel = find.byType(PlayerSettingsPanel);
        final originalPanel = tester.element(panel);
        Finder inPanel(Finder child) =>
            find.descendant(of: panel, matching: child);
        final skeleton = inPanel(find.byType(SourcePickerSkeletonGroup));
        expect(skeleton, findsNWidgets(2));
        expect(phases.lookups, 1);
        final backNode = Focus.of(
          tester.element(inPanel(find.text('السيرفر والجودة'))),
        );
        expect(backNode.hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(backNode.hasPrimaryFocus, isTrue);
        expect(phases.selected, isEmpty);

        phases.inventory.complete(const []);
        await tester.pumpAndSettle();
        expect(skeleton, findsNothing);
        final retry = inPanel(find.text('إعادة المحاولة'));
        final retryNode = Focus.of(tester.element(retry));
        await _tabToEpisodeControl(tester, retryNode);
        expect(retry.hitTestable(), findsOneWidget);
        phases.inventory = Completer<List<StreamResult>>();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        expect(phases.lookups, 2);
        expect(skeleton, findsNWidgets(2));
        expect(retry, findsNothing);
        expect(backNode.hasPrimaryFocus, isTrue);

        if (autoFirstFrame) {
          phases.autoSucceeded();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 160));
          expect(tester.element(panel), same(originalPanel));
          expect(backNode.hasPrimaryFocus, isTrue);
          expect(phases.lookups, 2);
        }
        phases.inventory.complete(const [_candidate]);
        await tester.pumpAndSettle();
        final alternate = inPanel(find.text('Backup'));
        await _tabToEpisodeControl(tester, Focus.of(tester.element(alternate)));
        expect(alternate.hitTestable(), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(phases.selected, [_candidate]);
        expect(phases.lookups, 2);
        expect(exits, 0);
        expect(
          container.read(generalSettingsProvider).autoSelectStreamSource,
          isTrue,
        );
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    });
  }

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
        expect(_focusIsInSettings(), isFalse);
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
    'the hidden touch transport does not animate a second buffering ring',
    (tester) async {
      await _prepare(tester);
      final player = mk.Player(platformPlayer: _InertPlayer());
      final phases = _Phases();
      try {
        await _mount(tester, player, phases);
        phases.autoSucceeded();
        final controls = tester.state<AnimeWitcherPlayerControlsState>(
          find.byType(AnimeWitcherPlayerControls),
        );
        controls.showControls();
        await tester.pumpAndSettle();
        phases.show(PlaybackUiPhaseKind.bufferingRuntime);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        final play = find.byType(PlayerPlayPauseButton);
        final status = find.semantics.byLabel('جارٍ التخزين المؤقت');
        expect(play.hitTestable(), findsOneWidget);
        expect(status, findsOne);
        final visibleTicks = tester.binding.transientCallbackCount;
        expect(visibleTicks, greaterThan(0));

        controls.hideControls();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(play.hitTestable(), findsNothing);
        expect(status, findsOne);
        expect(tester.binding.transientCallbackCount, visibleTicks);

        phases.autoSucceeded();
        await tester.pumpAndSettle();
        expect(status, findsNothing);
        phases.show(PlaybackUiPhaseKind.bufferingRuntime);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(status, findsOne);
        expect(tester.binding.transientCallbackCount, visibleTicks);

        controls.showControls();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(play.hitTestable(), findsOneWidget);
        expect(status, findsOne);
        expect(tester.binding.transientCallbackCount, visibleTicks);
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
