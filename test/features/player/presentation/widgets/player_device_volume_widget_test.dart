import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/player_gesture_handler.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_control_components.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_osd_overlay.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_stream_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

part 'player_volume_track_cases.dart';

class _DeviceVolume extends PlayerController {
  double device = 0.2;
  bool fail = false;
  Completer<double>? readGate;
  final writes = <double>[];
  int readCount = 0;

  @override
  PlayerState build() => const PlayerState();

  void publishSpeed(double speed) {
    state = state.copyWith(playbackSpeed: speed);
  }

  @override
  Future<double> getVolumeLevel() async {
    readCount++;
    return readGate == null ? device : await readGate!.future;
  }

  @override
  Future<double> setVolumeLevel(double value) async {
    writes.add(value);
    if (fail) throw StateError('Device rejected volume');
    device = value;
    return value;
  }
}

void main() {
  Future<void> mount(WidgetTester tester, _DeviceVolume controller) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [playerControllerProvider.overrideWith(() => controller)],
        child: const MaterialApp(
          home: Scaffold(body: Center(child: PlayerVolumeControl())),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> tapLevel(WidgetTester tester, double level) async {
    final track = find.byWidgetPredicate(
      (widget) =>
          widget is GestureDetector && widget.onHorizontalDragUpdate != null,
    );
    final rect = tester.getRect(track);
    await tester.tapAt(Offset(rect.left + rect.width * level, rect.center.dy));
    await tester.pump();
    await tester.pump();
  }

  group('level journey', () => _registerVolumeTrackJourneys(mount, tapLevel));

  Future<void> mountLocalized(
    WidgetTester tester,
    _DeviceVolume controller,
    Locale locale,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [playerControllerProvider.overrideWith(() => controller)],
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PlayerLtr(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  const Center(child: PlayerVolumeControl()),
                  PlayerOSDVolumeOverlay(
                    getDuration: () => Duration.zero,
                    formatDuration: (_) => '',
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  for (final (language, name, direction) in const [
    ('en', 'Volume level', TextDirection.ltr),
    ('ar', 'مستوى الصوت', TextDirection.rtl),
  ]) {
    testWidgets('desktop volume $language semantics keep the track LTR', (
      tester,
    ) async {
      final controller = _DeviceVolume();
      await mountLocalized(tester, controller, Locale(language));
      final control = find.byType(PlayerVolumeControl);
      expect(AppLocalizations.of(tester.element(control))?.localeName, language);
      if (language == 'en') {
        expect(find.semantics.byLabel('مستوى الصوت'), findsNothing);
      }
      final slider = find.semantics.byLabel(name);
      expect(slider, findsOne);
      final info = slider.evaluate().single.getSemanticsData();
      expect(info.textDirection, direction);
      expect(info.value, '20%');
      expect(info.hasAction(SemanticsAction.increase), isTrue);
      expect(
        Directionality.of(tester.element(find.byTooltip('20%'))),
        TextDirection.ltr,
      );
      tester.semantics.increase(slider);
      await tester.pumpAndSettle();
      expect(controller.writes, [.25]);
      expect(slider.evaluate().single.getSemanticsData().value, '25%');
    });
  }

  testWidgets('desktop volume English read failure uses the live toast', (
    tester,
  ) async {
    final pendingRead = Completer<double>();
    final controller = _DeviceVolume()..readGate = pendingRead;
    await mountLocalized(tester, controller, const Locale('en'));
    try {
      pendingRead.completeError(StateError('Device read rejected'));
      await tester.idle();
      await tester.pump();
      expect(find.text('تعذّر قراءة صوت الجهاز'), findsNothing);
      expect(find.text("Couldn't read device volume"), findsOneWidget);
      expect(controller.writes, isEmpty);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
  });

  testWidgets('desktop volume English write failure restores the level', (
    tester,
  ) async {
    final controller = _DeviceVolume()..fail = true;
    await mountLocalized(tester, controller, const Locale('en'));
    try {
      await tapLevel(tester, .8);
      await tester.idle();
      await tester.pump();
      expect(find.text('تعذّر تغيير صوت الجهاز'), findsNothing);
      expect(find.text("Couldn't change device volume"), findsOneWidget);
      expect(find.byTooltip('20%'), findsOneWidget);
      expect(controller.writes, [closeTo(.8, .001)]);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
  });

  testWidgets('a pending native read cannot restore an invented volume', (
    tester,
  ) async {
    final pendingRead = Completer<double>();
    final controller = _DeviceVolume()
      ..device = .2
      ..readGate = pendingRead;
    await mount(tester, controller);
    final speaker = find.byType(PlayerIconButton);
    expect(speaker, findsOneWidget);

    // The test double records numbers only; no native output is used.
    for (var press = 0; press < 2; press++) {
      await tester.tap(speaker, warnIfMissed: false);
      await tester.pump();
    }
    expect(controller.writes, isEmpty);
    expect(find.byTooltip('100%'), findsNothing);

    controller.readGate = null;
    pendingRead.complete(.2);
    await tester.idle();
    await tester.pumpAndSettle();
    expect(find.byTooltip('20%'), findsOneWidget);
    await tester.tap(speaker);
    await tester.pumpAndSettle();
    await tester.tap(speaker);
    await tester.pumpAndSettle();
    expect(controller.writes, [0.0, .2]);
    expect(find.byTooltip('20%'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a muted device has no invented restore level', (tester) async {
    final controller = _DeviceVolume()..device = 0;
    await mount(tester, controller);
    expect(find.byTooltip('0%'), findsOneWidget);
    final speaker = find.byType(PlayerIconButton);
    await tester.tap(speaker, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(controller.writes, isEmpty);

    await tapLevel(tester, .25);
    await tester.tap(speaker);
    await tester.pumpAndSettle();
    await tester.tap(speaker);
    await tester.pumpAndSettle();
    expect(controller.writes, [closeTo(.25, .001), 0.0, closeTo(.25, .001)]);
  });

  testWidgets('pending volume has no inferred relative adjustment', (
    tester,
  ) async {
    final pendingRead = Completer<double>();
    final controller = _DeviceVolume()..readGate = pendingRead;
    await mount(tester, controller);
    final level = find.semantics.byLabel('مستوى الصوت');
    expect(level, findsOne);
    final initial = level.evaluate().single.getSemanticsData();
    if (initial.hasAction(SemanticsAction.decrease)) {
      tester.semantics.decrease(level);
      await tester.pumpAndSettle();
    }
    expect(controller.writes, isEmpty);
    expect(initial.hasAction(SemanticsAction.decrease), isFalse);
    expect(initial.hasAction(SemanticsAction.increase), isFalse);

    controller.readGate = null;
    pendingRead.complete(.2);
    await tester.idle();
    await tester.pumpAndSettle();
    expect(level.evaluate().single.getSemanticsData().value, '20%');
    tester.semantics.decrease(level);
    await tester.pumpAndSettle();
    expect(controller.writes, [closeTo(.15, .001)]);
  });

  testWidgets('an explicit track click still works during the native read', (
    tester,
  ) async {
    final pendingRead = Completer<double>();
    final controller = _DeviceVolume()..readGate = pendingRead;
    await mount(tester, controller);
    controller.readGate = null;
    await tapLevel(tester, .4);
    pendingRead.complete(.2);
    await tester.idle();
    await tester.pumpAndSettle();
    expect(controller.writes, [closeTo(.4, .001)]);
    expect(find.byTooltip('40%'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('playback state does not redraw the unchanged device volume', (
    tester,
  ) async {
    final controller = _DeviceVolume();
    await mount(tester, controller);
    final slider = find.byTooltip('20%');
    final mute = find.byTooltip('كتم الصوت');
    expect(slider, findsOneWidget);
    expect(mute, findsOneWidget);
    final button = tester.element(mute);
    final originalBounds = tester.getRect(slider);
    var replacements = 0;
    for (var i = 1; i <= 12; i++) {
      final previous = tester.widget(slider);
      controller.publishSpeed(1 + i * .05);
      await tester.pump();
      if (!identical(previous, tester.widget(slider))) replacements++;
      expect(tester.getRect(slider), originalBounds);
      expect(tester.element(mute), same(button));
    }
    debugPrint('C23_VOLUME_WIDGETS replacements=$replacements');
    expect(replacements, 0);

    // The real slider still writes mute and restore under keyboard focus.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.context, isNotNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(controller.writes, [0.0]);
    expect(find.byTooltip('0%'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(controller.writes, [0.0, 0.2]);
    expect(find.byTooltip('20%'), findsOneWidget);
  });


  testWidgets('identical device level echoes do not replace the desktop slider', (
    tester,
  ) async {
    final controller = _DeviceVolume();
    await mount(tester, controller);
    final widget = find.byType(PlayerVolumeControl);
    final handler = ProviderScope.containerOf(
      tester.element(widget),
    ).read(playerGestureHandlerProvider.notifier);
    final slider = find.byTooltip('20%');
    expect(slider, findsOneWidget);
    var replacements = 0;
    for (var i = 0; i < 20; i++) {
      final before = tester.widget(slider);
      handler.syncDeviceVolume(0.2);
      await tester.pump();
      if (!identical(before, tester.widget(slider))) replacements++;
    }
    debugPrint('PLAYBACK0893_VOLUME_WIDGET_REPLACEMENTS $replacements');
    handler.syncDeviceVolume(0.4);
    await tester.pump();
    expect(find.byTooltip('40%'), findsOneWidget);
    expect(controller.writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    expect(replacements, 0);
  });

  testWidgets('volume readback only redraws the slider when it differs', (
    tester,
  ) async {
    const baseline = bool.fromEnvironment('PLAYBACK_RESUME07_BASELINE');
    final controller = _DeviceVolume();
    await mount(tester, controller);
    expect(find.byTooltip('20%'), findsOneWidget);
    var replacements = 0;
    for (var i = 0; i < 24; i++) {
      final level = i.isEven ? 0.7 : 0.3;
      final gate = Completer<double>();
      controller.readGate = gate;
      final previousReadCount = controller.readCount;
      await tapLevel(tester, level);
      expect(controller.readCount, previousReadCount + 1);
      final slider = find.byTooltip(i.isEven ? '70%' : '30%');
      expect(slider, findsOneWidget);
      final optimistic = tester.widget(slider);
      final bounds = tester.getRect(slider);
      expect(controller.writes.length, i + 1);
      expect(controller.writes.last, closeTo(level, 0.001));

      controller.readGate = null;
      gate.complete(controller.device);
      // A quiet test binding can flush an acknowledgement after it has
      // already decided not to draw. Flush it before observing the frame.
      await tester.idle();
      await tester.pump();
      if (!identical(optimistic, tester.widget(slider))) replacements++;
      expect(tester.getRect(slider), bounds);
    }
    debugPrint('PLAYBACK_RESUME07_ACK_SLIDER_REPLACEMENTS $replacements/24');
    expect(replacements, baseline ? 24 : 0);

    // Keep an actual correction visible and remember it for keyboard unmute.
    final coarseRead = Completer<double>();
    controller.readGate = coarseRead;
    await tapLevel(tester, 0.63);
    expect(find.byTooltip('63%'), findsOneWidget);
    controller.readGate = null;
    controller.device = 0.6;
    coarseRead.complete(controller.device);
    await tester.idle();
    await tester.pump();
    expect(find.byTooltip('63%'), findsNothing);
    expect(find.byTooltip('60%'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byTooltip('0%'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(controller.writes.skip(25), [0.0, 0.6]);
    expect(find.byTooltip('60%'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed device write restores the actual slider level', (
    tester,
  ) async {
    final controller = _DeviceVolume()..fail = true;
    await mount(tester, controller);
    expect(find.byTooltip('20%'), findsOneWidget);
    await tapLevel(tester, 0.8);
    expect(controller.writes, isNotEmpty);
    expect(find.byTooltip('20%'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('new input is committed while an earlier refresh is pending', (
    tester,
  ) async {
    final controller = _DeviceVolume();
    await mount(tester, controller);
    final oldRead = Completer<double>();
    controller.readGate = oldRead;
    await tapLevel(tester, 0.8);
    controller.readGate = null;
    await tapLevel(tester, 0.6);
    oldRead.complete(0.8);
    await tester.pump();
    expect(controller.writes.length, 2);
    expect(controller.writes.last, closeTo(0.6, 0.001));
    expect(find.byTooltip('60%'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('99 a muted speaker explains how to turn audio back on', (
    tester,
  ) async {
    final controller = _DeviceVolume();
    await mount(tester, controller);
    await tester.tap(find.byTooltip('كتم الصوت'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('0%'), findsOneWidget);
    await tester.tap(find.byTooltip('إلغاء كتم الصوت'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('20%'), findsOneWidget);
    expect(controller.writes, [0.0, 0.2]);
  });

  testWidgets('100 an older level read cannot undo a hardware key change', (
    tester,
  ) async {
    final pending = Completer<double>();
    final controller = _DeviceVolume()..readGate = pending;
    await mount(tester, controller);
    final handler = ProviderScope.containerOf(
      tester.element(find.byType(PlayerVolumeControl)),
    ).read(playerGestureHandlerProvider.notifier);
    handler.syncDeviceVolume(.67);
    await tester.pump();
    expect(find.byTooltip('67%'), findsOneWidget);
    pending.complete(.2);
    await tester.idle();
    await tester.pump();
    expect(find.byTooltip('67%'), findsOneWidget);
    expect(controller.writes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
