import 'dart:async';

import 'package:animewitcher/features/player/presentation/player_gesture_handler.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ProviderContainer container;
  late PlayerGestureHandler gestures;
  late List<Duration> seeks;
  late Duration duration;
  late bool seekable;
  const point = Offset(410, 140);
  PlayerGestureState read() => container.read(playerGestureHandlerProvider);
  Future<void> startSeek() => gestures.handleHorizontalDragStart(
    DragStartDetails(globalPosition: point),
    false,
    600,
    400,
    0,
  );
  Future<void> startVolume() => gestures.handleDragStart(
    DragStartDetails(globalPosition: point),
    600,
    400,
  );
  void move({double dx = 0, double dy = 0}) {
    final details = DragUpdateDetails(
      globalPosition: point,
      delta: Offset(dx, dy),
      primaryDelta: dx == 0 ? dy : dx,
    );
    if (dx != 0) {
      gestures.handleHorizontalDragUpdate(details);
    } else {
      gestures.handleDragUpdate(details);
    }
  }

  setUp(() {
    seeks = [];
    duration = const Duration(minutes: 2);
    seekable = true;
    container = ProviderContainer();
    gestures = container.read(playerGestureHandlerProvider.notifier);
    gestures.isDesktop = false;
    gestures.isTv = false;
    gestures.getDuration = () => duration;
    gestures.canSeek = () => seekable;
    gestures.getPosition = () => const Duration(seconds: 45);
    gestures.getVolumeLevel = () async => .25;
    gestures.setVolumeLevel = (value) async => value;
    gestures.getSettings = () async => const PlayerSettings();
    gestures.onSeekRelative = (value) async => seeks.add(value);
    gestures.onSeekTo = (value) async => seeks.add(value);
  });
  tearDown(() => container.dispose());

  test('68 negative source duration does not start a seek preview', () async {
    duration = const Duration(milliseconds: -1);
    await startSeek();
    expect(read().swipeSeekValue, isNull);
    expect(read().activeDragMode, PlayerDragMode.none);
  });

  test('69 release without displacement does not restart playback', () async {
    await startSeek();
    gestures.handleHorizontalDragEnd(DragEndDetails());
    expect(read().swipeSeekValue, isNull);
    expect(seeks, isEmpty);
  });

  test('70 release clamps to a recently shortened live window', () async {
    await startSeek();
    move(dx: 100);
    expect(read().swipeSeekValue, const Duration(seconds: 65));
    duration = const Duration(seconds: 60);
    gestures.handleHorizontalDragEnd(DragEndDetails());
    expect(seeks, [duration]);
  });

  test('71 losing seek permission dismisses an active swipe', () async {
    await startSeek();
    move(dx: 100);
    seekable = false;
    move(dx: 5);
    expect(read().swipeSeekValue, isNull);
    gestures.handleHorizontalDragEnd(DragEndDetails());
    expect(seeks, isEmpty);
  });

  test('72 late volume read failure cannot replace a newer message', () async {
    final level = Completer<double>();
    gestures.getVolumeLevel = () => level.future;
    final start = startVolume();
    gestures.handleDragEnd(DragEndDetails());
    gestures.showToast('Fit', Icons.fit_screen);
    level.completeError(StateError('reader was already closed'));
    await start;
    expect(read().osdLabel, 'Fit');
  });

  test('73 a pending system read cannot hijack a seek swipe', () async {
    final level = Completer<double>();
    gestures.getVolumeLevel = () => level.future;
    final start = startVolume();
    await startSeek();
    move(dx: -50);
    level.complete(.3);
    await start;
    expect(read().activeDragMode, PlayerDragMode.horizontal);
    gestures.handleHorizontalDragEnd(DragEndDetails());
    expect(seeks, [const Duration(seconds: 35)]);
  });

  test('74 an older volume read cannot corrupt a newer drag release', () async {
    final first = Completer<double>();
    gestures.getVolumeLevel = () => first.future;
    final start = startVolume();
    gestures.handleDragEnd(DragEndDetails());
    gestures.getVolumeLevel = () async => .6;
    await startVolume();
    first.complete(.2);
    await start;
    gestures.handleDragEnd(DragEndDetails());
    expect(read().osdValue, .6);
  });

  test(
    '75 volume release keeps the applied level without an OS echo',
    () async {
      await startVolume();
      move(dy: -30);
      await Future<void>.delayed(Duration.zero);
      gestures.handleDragEnd(DragEndDetails());
      expect(read().osdValue, closeTo(.35, .001));
    },
  );

  test('76 a stale volume failure cannot discard the next seek', () async {
    final write = Completer<double>();
    gestures.setVolumeLevel = (_) => write.future;
    await startVolume();
    move(dy: -30);
    gestures.handleDragEnd(DragEndDetails());
    await startSeek();
    move(dx: -50);
    write.completeError(StateError('interrupted'));
    await Future<void>.delayed(Duration.zero);
    gestures.handleHorizontalDragEnd(DragEndDetails());
    expect(seeks, [const Duration(seconds: 35)]);
    expect(read().swipeSeekValue, isNull);
  });

  test('77 unseekable media does not flash double-tap seek feedback', () async {
    var flashes = 0;
    seekable = false;
    gestures.onDoubleTapAnimationStart = (_, _, _) => flashes++;
    await gestures.handleDoubleTap(point, 600);
    expect(flashes, 0);
    expect(seeks, isEmpty);
  });

  test('78 settings read failure does not leak a double-tap error', () async {
    gestures.getSettings = () async => throw StateError('unavailable');
    await gestures.handleDoubleTap(point, 600);
    expect(seeks, isEmpty);
  });

  test(
    '79 delayed volume acknowledgement cannot replace a newer Fit hint',
    () async {
      final write = Completer<double>();
      gestures.setVolumeLevel = (_) => write.future;
      await startVolume();
      move(dy: -30);
      gestures.handleDragEnd(DragEndDetails());
      gestures.showToast('Fit', Icons.fit_screen);
      write.complete(.35);
      await Future<void>.delayed(Duration.zero);
      expect(read().osdLabel, 'Fit');
    },
  );
}
