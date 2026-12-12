import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_subtitle_overlay.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as media;
import 'package:media_kit_video/media_kit_video.dart';

import '../../../support/memory_storage_service.dart';

part 'player_caption_fit_cases.dart';
part 'player_caption_direction_cases.dart';

class _MemorySettings extends MemoryStorageService {
  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      (settings[key] as T?) ?? defaultValue;

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    settings[key] = value;
  }
}

class _AppPlayer extends PlayerController {
  @override
  PlayerState build() => const PlayerState();

  void setVideoView(bool enabled) =>
      state = state.copyWith(useExoPlayer: enabled);
}

class _MediaPlayer extends Fake implements media.Player {
  _MediaPlayer(List<String> first)
    : _state = media.PlayerState(subtitle: first);

  final cues = StreamController<List<String>>.broadcast(sync: true);
  media.PlayerState _state;

  @override
  media.PlayerState get state => _state;
  int streamReads = 0;

  @override
  media.PlayerStream get stream {
    streamReads++;
    return _MediaStreams(cues.stream);
  }

  void emit(List<String> lines) {
    _state = _state.copyWith(subtitle: lines);
    cues.add(lines);
  }
}

class _MediaStreams extends Fake implements media.PlayerStream {
  _MediaStreams(this.subtitle);

  @override
  final Stream<List<String>> subtitle;
}

class _VideoController extends Fake implements VideoController {
  _VideoController(this.player);

  @override
  final media.Player player;
}

void main() {
  group('caption fit', _registerCaptionFit);
  group('caption direction', _registerCaptionDirection);

  for (final (caseId, condition) in [
    (974, 'opacity clips to its valid endpoints'),
    (975, 'nonfinite opacity falls back without hiding the cue'),
    (976, 'invalid size returns to a readable caption'),
    (977, 'valid style updates keep the selected color and same cue'),
    (978, 'caption lettering never intercepts transport gestures'),
  ]) {
    testWidgets('$caseId subtitle $condition', (tester) async {
      final player = _MediaPlayer(['ترجمة حالية']);
      final visible = ValueNotifier(false);
      addTearDown(visible.dispose);
      addTearDown(player.cues.close);
      const ink = 0xffd0c040;
      const background = 0xff003344;
      int taps = 0;
      final overlay = PlayerSubtitleOverlay(
        controller: _VideoController(player),
        controlsVisible: visible,
      );
      await tester.pumpWidget(_captionShell(
        _MemorySettings(),
        overlay,
        onBehindTap: () => taps++,
      ));
      await tester.pumpAndSettle();
      final subtitle = find.bySubtype<SubtitleView>();
      final label = find.text('ترجمة حالية');
      final state = tester.state<SubtitleViewState>(subtitle);
      final container = ProviderScope.containerOf(tester.element(subtitle));
      final settings = container.read(playerSettingsProvider.notifier);
      TextStyle style() => tester.widget<SubtitleView>(subtitle).configuration.style;
      switch (caseId) {
        case 974:
          await settings.setSubtitleSettings(22, ink, background, 2.4);
          await tester.pump();
          expect(style().backgroundColor?.a, 1);
          await settings.setSubtitleSettings(22, ink, background, -0.5);
          await tester.pump();
          expect(style().backgroundColor?.a, 0);
        case 975:
          await settings.setSubtitleSettings(27, ink, background, double.nan);
          await tester.pump();
          expect(style().backgroundColor?.a, 0.5);
          expect(style().fontSize, 27);
        case 976:
          await settings.setSubtitleSettings(-4, ink, background, 0.7);
          await tester.pump();
          expect(style().fontSize, 22);
          await settings.setSubtitleSettings(double.infinity, ink, background, 0.7);
          await tester.pump();
          expect(style().fontSize, 22);
        case 977:
          await settings.setSubtitleSettings(30, ink, background, 0.24);
          await tester.pump();
          expect(style().fontSize, 30);
          expect(style().color, const Color(ink));
          expect(
            style().backgroundColor,
            const Color(background).withValues(alpha: 0.24),
          );
        case 978:
          await tester.tapAt(tester.getCenter(label));
          expect(taps, 1);
      }
      expect(tester.state(subtitle), same(state));
      expect(label, findsOneWidget);
      expect(player.cues.hasListener, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('901 subtitle source replacement detaches the old cue stream', (
    tester,
  ) async {
    final old = _MediaPlayer(['قديمة']);
    final next = _MediaPlayer(['جديدة']);
    final controller = ValueNotifier<VideoController>(_VideoController(old));
    final controls = ValueNotifier(false);
    addTearDown(controller.dispose);
    addTearDown(controls.dispose);
    addTearDown(old.cues.close);
    addTearDown(next.cues.close);
    await tester.pumpWidget(
      _captionShell(
        _MemorySettings(),
        ValueListenableBuilder<VideoController>(
          valueListenable: controller,
          builder: (_, video, _) => PlayerSubtitleOverlay(
            controller: video,
            controlsVisible: controls,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('قديمة'), findsOneWidget);
    final oldState = tester.state(find.bySubtype<SubtitleView>());
    // Replacing a controller wrapper for the same player is not a new
    // stream and must not drop the current caption or remount the renderer.
    controller.value = _VideoController(old);
    await tester.pumpAndSettle();
    expect(tester.state(find.bySubtype<SubtitleView>()), same(oldState));

    controller.value = _VideoController(next);
    await tester.pumpAndSettle();
    expect(old.cues.hasListener, isFalse);
    expect(next.cues.hasListener, isTrue);
    expect(find.text('قديمة'), findsNothing);
    expect(find.text('جديدة'), findsOneWidget);
    old.emit(['قديمة متأخرة']);
    await tester.pumpAndSettle();
    expect(find.text('قديمة متأخرة'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    '902 elevated multiline cue cannot move above landscape safe area',
    (tester) async {
      tester.view.physicalSize = const Size(780, 280);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      const lines = ['سطر أول للترجمة', 'سطر ثاني للترجمة', 'سطر ثالث'];
      final player = _MediaPlayer(lines);
      final controls = ValueNotifier(true);
      addTearDown(controls.dispose);
      addTearDown(player.cues.close);

      final storage = _MemorySettings();
      await storage.setPlayerSetting('player_sub_pos', 25.0);
      await storage.setPlayerSetting('player_sub_size', 28.0);
      await tester.pumpWidget(
        _captionShell(
          storage,
          PlayerSubtitleOverlay(
            controller: _VideoController(player),
            controlsVisible: controls,
          ),
          padding: const EdgeInsets.fromLTRB(48, 14, 48, 20),
        ),
      );
      await tester.pumpAndSettle();
      final rect = tester.getRect(find.text(lines.join('\n')));
      expect(rect.top, greaterThanOrEqualTo(14));
      expect(rect.bottom, lessThanOrEqualTo(280 - 132));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('903 malformed stored position keeps live cue inside viewport', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(740, 330);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final player = _MediaPlayer(['ترجمة حالية']);
    final controls = ValueNotifier(false);
    addTearDown(controls.dispose);
    addTearDown(player.cues.close);
    final storage = _MemorySettings();
    await storage.setPlayerSetting('player_sub_pos', 300.0);
    await tester.pumpWidget(
      _captionShell(
        storage,
        PlayerSubtitleOverlay(
          controller: _VideoController(player),
          controlsVisible: controls,
        ),
        padding: const EdgeInsets.only(bottom: 34),
      ),
    );
    await tester.pumpAndSettle();
    final rect = tester.getRect(find.text('ترجمة حالية'));
    expect(rect.bottom, closeTo(296, 0.1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final horizontal in [true, false]) {
    testWidgets(
      horizontal
          ? '170 subtitle line bounds clear either landscape cutout after rotation'
          : '171 captions clear the home indicator without adding its height twice to shown controls',
      (tester) async {
        const size = Size(760, 360);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final player = _MediaPlayer(['ترجمة هذه الحلقة']);
        final controls = ValueNotifier(false);
        addTearDown(controls.dispose);
        addTearDown(player.cues.close);
        final inset = ValueNotifier(
          const EdgeInsets.only(left: 64, bottom: 34),
        );
        addTearDown(inset.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              playerControllerProvider.overrideWith(_AppPlayer.new),
              settingsRepositoryProvider.overrideWithValue(
                SettingsRepository(_MemorySettings()),
              ),
            ],
            child: MaterialApp(
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: ValueListenableBuilder<EdgeInsets>(
                  valueListenable: inset,
                  builder: (context, padding, child) => MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(viewPadding: padding, padding: padding),
                    child: child!,
                  ),
                  child: PlayerLtr(
                    child: Stack(
                      children: [
                        PlayerSubtitleOverlay(
                          controller: _VideoController(player),
                          controlsVisible: controls,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final sub = find.bySubtype<SubtitleView>();
        final old = tester.state(sub);
        Rect rect() => tester.getRect(sub);
        if (horizontal) {
          debugPrint('ROUND170 first bounds=${rect()}');
          expect(rect().left, greaterThanOrEqualTo(64));
          expect(rect().right, size.width - 20);
          inset.value = const EdgeInsets.only(right: 64);
          await tester.pump();
          expect(rect().right, lessThanOrEqualTo(size.width - 64));
          expect(rect().left, 20);
        } else {
          debugPrint(
            'ROUND171 hidden bottom margin=${size.height - rect().bottom}',
          );
          expect(size.height - rect().bottom, 34);
          controls.value = true;
          await tester.pump();
          expect(size.height - rect().bottom, 132);
          controls.value = false;
          inset.value = EdgeInsets.zero;
          await tester.pump();
          expect(size.height - rect().bottom, 20);
        }
        expect(tester.state(sub), same(old));
        expect(find.text('ترجمة هذه الحلقة'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final locale in const [Locale('ar'), Locale('en')]) {
    testWidgets(
      'mounted subtitle layer updates only its changed inputs ($locale)',
      (tester) async {
        final arabic = locale.languageCode == 'ar';
        final first = arabic
            ? 'سطر الترجمة الأول\nالسطر الثاني'
            : 'First caption\nSecond line';
        final second = arabic ? 'ترجمة جديدة' : 'Another caption';
        final initialCue = [
          for (final line in first.split('\n')) ' $line ',
          ' ',
        ];
        final player = _MediaPlayer(initialCue);
        final controller = _VideoController(player);
        final visible = ValueNotifier(false);
        final storage = _MemorySettings();
        final repaint = GlobalKey();
        final appDirection = GlobalKey();
        final viewport = Size(arabic ? 420 : 700, 430);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = viewport;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const font = 'Readex Pro';
        await tester.runAsync(
          () =>
              (FontLoader(font)..addFont(
                    rootBundle.load(
                      'assets/fonts/readex_pro/ReadexPro-Regular.ttf',
                    ),
                  ))
                  .load(),
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              playerControllerProvider.overrideWith(_AppPlayer.new),
              settingsRepositoryProvider.overrideWithValue(
                SettingsRepository(storage),
              ),
            ],
            child: MaterialApp(
              locale: locale,
              // The app ships Arabic. Exercise the same renderer under a
              // Material-only English shell for the LTR comparison.
              localizationsDelegates: arabic
                  ? AppLocalizations.localizationsDelegates
                  : null,
              supportedLocales: arabic
                  ? AppLocalizations.supportedLocales
                  : const [Locale('en')],
              theme: ThemeData(fontFamily: font),
              home: Scaffold(
                body: Builder(
                  key: appDirection,
                  builder: (context) => PlayerLtr(
                    child: RepaintBoundary(
                      key: repaint,
                      child: Stack(
                        children: [
                          const Positioned.fill(
                            child: ColoredBox(color: Color(0xFF26374B)),
                          ),
                          PlayerSubtitleOverlay(
                            controller: controller,
                            controlsVisible: visible,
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

        final overlay = find.byType(PlayerSubtitleOverlay);
        final container = ProviderScope.containerOf(tester.element(overlay));
        await container.read(playerSettingsProvider.future);
        await tester.pumpAndSettle();
        final settings = container.read(playerSettingsProvider.notifier);
        final appPlayer =
            container.read(playerControllerProvider.notifier) as _AppPlayer;
        final subtitle = find.bySubtype<SubtitleView>();
        final caption = find.text(first);
        final frames = <String>[];
        Future<void> capture() async {
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(repaint),
          );
          final hash = await tester.runAsync(() async {
            final image = await boundary.toImage(pixelRatio: 1);
            try {
              final rgba = (await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              ))!;
              return sha256
                  .convert(
                    rgba.buffer.asUint8List(
                      rgba.offsetInBytes,
                      rgba.lengthInBytes,
                    ),
                  )
                  .toString();
            } finally {
              image.dispose();
            }
          });
          expect(hash, isNotNull);
          frames.add(hash!);
        }

        expect(
          Directionality.of(tester.element(find.byKey(appDirection))),
          arabic ? TextDirection.rtl : TextDirection.ltr,
        );
        expect(Directionality.of(tester.element(subtitle)), TextDirection.ltr);
        expect(caption, findsOneWidget);
        expect(player.cues.hasListener, isTrue);
        final initialY = tester.getBottomLeft(subtitle).dy;
        expect(viewport.height - initialY, closeTo(20, 0.01));
        await capture();

        var controlViews = 0, controlStyles = 0, controlTexts = 0;
        var prefViews = 0, prefStyles = 0, prefTexts = 0;
        final overlayState = tester.state<SubtitleViewState>(subtitle);
        for (var i = 0; i < 6; i++) {
          final previous = tester.widget<SubtitleView>(subtitle);
          final text = tester.widget<Text>(caption);
          visible.value = !visible.value;
          await tester.pumpAndSettle();
          final current = tester.widget<SubtitleView>(subtitle);
          if (!identical(previous, current)) controlViews++;
          if (!identical(
            previous.configuration.style,
            current.configuration.style,
          )) {
            controlStyles++;
          }
          if (!identical(text, tester.widget<Text>(caption))) controlTexts++;
          expect(tester.state(subtitle), same(overlayState));
          expect(
            tester.getBottomLeft(subtitle).dy,
            closeTo(initialY - (visible.value ? 112 : 0), 0.01),
          );
          if (i < 2) await capture();
        }
        for (var i = 0; i < 6; i++) {
          final previous = tester.widget<SubtitleView>(subtitle);
          final text = tester.widget<Text>(caption);
          await settings.setShowRemainingTime(i.isEven);
          await tester.pumpAndSettle();
          final current = tester.widget<SubtitleView>(subtitle);
          if (!identical(previous, current)) prefViews++;
          if (!identical(
            previous.configuration.style,
            current.configuration.style,
          )) {
            prefStyles++;
          }
          if (!identical(text, tester.widget<Text>(caption))) prefTexts++;
          expect(storage.settings['player_show_remaining'], i.isEven);
          expect(tester.state(subtitle), same(overlayState));
          expect(tester.getBottomLeft(subtitle).dy, closeTo(initialY, 0.01));
        }
        await capture();

        final oldStyle = tester
            .widget<SubtitleView>(subtitle)
            .configuration
            .style;
        await settings.setSubtitleSettings(28, 0xFFF7DD66, 0xFF122045, 0.6);
        await tester.pumpAndSettle();
        final newStyle = tester
            .widget<SubtitleView>(subtitle)
            .configuration
            .style;
        expect(tester.state(subtitle), same(overlayState));
        expect(newStyle, isNot(same(oldStyle)));
        expect(newStyle.fontSize, 28);
        expect(newStyle.color, const Color(0xFFF7DD66));
        expect(
          newStyle.backgroundColor,
          const Color(0xFF122045).withValues(alpha: 0.6),
        );
        expect(storage.settings['player_sub_size'], 28);
        expect(storage.settings['player_sub_color'], 0xFFF7DD66);
        expect(storage.settings['player_sub_bg'], 0xFF122045);
        expect(storage.settings['player_sub_bg_opacity'], 0.6);
        await capture();

        // A restored position uses the same persisted scale after a resize.
        await storage.setPlayerSetting('player_sub_pos', 80.0);
        container.invalidate(playerSettingsProvider);
        await container.read(playerSettingsProvider.future);
        await tester.pumpAndSettle();
        tester.view.physicalSize = Size(viewport.width + 40, 500);
        await tester.pumpAndSettle();
        expect(tester.getBottomLeft(subtitle).dy, closeTo(400, 0.01));
        expect(
          tester.widget<SubtitleView>(subtitle).configuration.style,
          newStyle,
        );
        expect(tester.state(subtitle), same(overlayState));
        await capture();

        player.emit([' $second ', '']);
        await tester.pumpAndSettle();
        expect(caption, findsNothing);
        expect(find.text(second), findsOneWidget);
        await capture();
        player.emit([' ', '']);
        await tester.pumpAndSettle();
        expect(tester.state<SubtitleViewState>(subtitle).subtitle, [' ', '']);
        expect(find.text(second), findsNothing);
        await capture();

        // ExoPlayer/AVPlayer render their own captions. No hidden MediaKit
        // subtitle subscription may survive an engine switch.
        appPlayer.setVideoView(true);
        await tester.pumpAndSettle();
        expect(subtitle, findsNothing);
        expect(player.cues.hasListener, isFalse);
        player.emit(initialCue);
        appPlayer.setVideoView(false);
        await tester.pumpAndSettle();
        expect(caption, findsOneWidget);
        expect(player.cues.hasListener, isTrue);
        expect(tester.state(subtitle), isNot(same(overlayState)));
        await capture();
        expect(frames[0], frames[2]);
        expect(frames[0], frames[3]);
        expect(frames[0], isNot(frames[1]));
        expect(frames[2], isNot(frames[4]));
        expect(frames[6], isNot(frames[7]));
        expect(tester.takeException(), isNull);
        debugPrint(
          'C21_SUBTITLE ${locale.languageCode} controls=$controlViews/$controlStyles/$controlTexts prefs=$prefViews/$prefStyles/$prefTexts rgba=${frames.join(',')}',
        );
        expect((controlViews, controlStyles, controlTexts), (0, 0, 0));
        expect((prefViews, prefStyles, prefTexts), (0, 0, 0));

        await tester.pumpWidget(const SizedBox.shrink());
        expect(player.cues.hasListener, isFalse);
        visible.dispose();
        await player.cues.close();
      },
    );
  }
}

Widget _captionShell(
  _MemorySettings storage,
  Widget overlay, {
  EdgeInsets padding = EdgeInsets.zero,
  VoidCallback? onBehindTap,
}) => ProviderScope(
  overrides: [
    playerControllerProvider.overrideWith(_AppPlayer.new),
    settingsRepositoryProvider.overrideWithValue(SettingsRepository(storage)),
  ],
  child: MaterialApp(
    locale: const Locale('ar'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    theme: ThemeData(platform: TargetPlatform.iOS),
    home: Scaffold(
      body: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(viewPadding: padding),
          child: PlayerLtr(
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (onBehindTap != null)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onBehindTap,
                  ),
                overlay,
              ],
            ),
          ),
        ),
      ),
    ),
  ),
);
