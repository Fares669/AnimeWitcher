import 'dart:ui' show SemanticsAction;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_stream_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as mk;

import '../../../../support/arabic_surface_capture.dart';

const _capture = ValueKey('touch-transport-buffering-preview');
const _reduceMotionGlyph = Icons.hourglass_empty_rounded;

class _InertClock extends mk.PlatformPlayer {
  _InertClock() : super(configuration: const mk.PlayerConfiguration()) {
    state = state.copyWith(playing: true);
  }

  void pauseSample() {
    state = state.copyWith(playing: false);
    playingController.add(false);
  }
}

class _Phase extends PlayerController {
  @override
  PlayerState build() {
    ref.keepAlive();
    return const PlayerState();
  }

  void buffer(bool active) {
    state = state.copyWith(
      uiPhase: PlaybackUiPhase(
        kind: active
            ? PlaybackUiPhaseKind.bufferingRuntime
            : PlaybackUiPhaseKind.idle,
      ),
    );
  }
}

/// Mounts the two real widgets used by the player when touch chrome owns
/// the centered Play/Pause circle. All playback events are in memory.
class _Fixture {
  final _Phase phase = _Phase();
  final _InertClock clock = _InertClock();
  late final mk.Player player = mk.Player(platformPlayer: clock);
  final chrome = ValueNotifier(true);
  int actions = 0;

  Future<void> mount(WidgetTester tester, String language) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = language == 'ar'
          ? const Size(390, 320)
          : const Size(840, 400);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [playerControllerProvider.overrideWith(() => phase)],
        child: MaterialApp(
          locale: Locale(language),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: AppTheme.createDarkTheme(null),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(language == 'ar' ? 2 : 1),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: Scaffold(
            body: PlayerLtr(
              child: RepaintBoundary(
                key: _capture,
                child: ColoredBox(
                  color: const Color(0xffd8d8e8),
                  child: ValueListenableBuilder(
                    valueListenable: chrome,
                    builder: (context, visible, _) => Stack(
                      fit: StackFit.expand,
                      children: [
                        if (visible)
                          Center(
                            child: PlayerPlayPauseButton(
                              player: player,
                              onPressed: () => actions++,
                            ),
                          ),
                        PlayerBufferingIndicator(
                          isTouch: true,
                          isVisible: visible,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    chrome.dispose();
    await player.dispose();
  }
}

void main() {
  setUpAll(loadArabicSurfaceFonts);

  for (final language in ['ar', 'en']) {
    final buffering = language == 'ar' ? 'جارٍ التخزين المؤقت' : 'Buffering';
    final pause = language == 'ar' ? 'إيقاف مؤقت' : 'Pause';
    final play = language == 'ar' ? 'تشغيل' : 'Play';
    final direction = language == 'ar' ? TextDirection.rtl : TextDirection.ltr;
    final status = find.semantics.byLabel(buffering);

    testWidgets('P593 visible touch buffering names the stall in $language', (
      tester,
    ) async {
      final f = _Fixture();
      try {
        await f.mount(tester, language);
        expect(status, findsNothing);

        f.phase.buffer(true);
        await tester.pumpAndSettle();
        expect(find.byIcon(_reduceMotionGlyph), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        await captureArabicSurface(tester, _capture, 'touch-stall-$language');

        SemanticsNode action() =>
            tester.semantics.simulatedAccessibilityTraversal().singleWhere(
              (node) => node.getSemanticsData().hasAction(SemanticsAction.tap),
            );
        final stalledAction = action();
        debugPrint(
          'BUFFER593 $language live=${status.evaluate().length} '
          'action=${stalledAction.label} '
          'direction=${stalledAction.getSemanticsData().textDirection}',
        );
        expect(status, findsOne);
        final first = status.evaluate().single;
        final spoken = first.getSemanticsData();
        expect(spoken.flagsCollection.isLiveRegion, isTrue);
        expect(spoken.hasAction(SemanticsAction.tap), isFalse);
        expect(spoken.textDirection, direction);
        expect(stalledAction.label, pause);
        expect(stalledAction.getSemanticsData().textDirection, direction);
        expect(stalledAction.flagsCollection.isButton, isTrue);
        tester.semantics.tap(find.semantics.byLabel(pause));
        await tester.pump();
        expect(f.actions, 1);
        await tester.tap(find.byType(PlayerPlayPauseButton));
        await tester.pumpAndSettle();
        expect(f.actions, 2);

        // A repeated runtime sample must not re-insert the live region.
        f.phase.buffer(true);
        await tester.pumpAndSettle();
        expect(status.evaluate().single, same(first));

        f.clock.pauseSample();
        await tester.pumpAndSettle();
        expect(action().label, play);
        expect(status.evaluate().single, same(first));

        f.phase.buffer(false);
        await tester.pumpAndSettle();
        expect(status, findsNothing);
        expect(action().label, play);
        expect(tester.takeException(), isNull);
      } finally {
        await f.close(tester);
      }
    });

    testWidgets('Touch buffering control hidden chrome still names $language', (
      tester,
    ) async {
      final f = _Fixture();
      try {
        await f.mount(tester, language);
        f.chrome.value = false;
        f.phase.buffer(true);
        await tester.pumpAndSettle();
        expect(find.byType(PlayerPlayPauseButton), findsNothing);
        expect(find.byIcon(_reduceMotionGlyph), findsOneWidget);
        expect(status, findsOne);
        final spoken = status.evaluate().single.getSemanticsData();
        expect(spoken.flagsCollection.isLiveRegion, isTrue);
        expect(spoken.hasAction(SemanticsAction.tap), isFalse);
        await captureArabicSurface(tester, _capture, 'hidden-stall-$language');
      } finally {
        await f.close(tester);
      }
    });
  }
}
