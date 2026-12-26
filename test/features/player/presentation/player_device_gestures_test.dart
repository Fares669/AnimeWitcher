import 'dart:async';

import 'package:animewitcher/core/platform/platform_capabilities.dart';
import 'package:animewitcher/features/player/presentation/player_gesture_handler.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('github.com/aaassseee/screen_brightness');
  late ProviderContainer container;
  late PlayerGestureHandler handler;
  final calls = <MethodCall>[];
  var permission = true;
  Completer<void>? writeGate;
  Completer<double>? readGate;

  setUp(() {
    PlatformCapabilities.debugOverride = const PlatformCapabilities.forEnvironment(
      isWeb: false,
      operatingSystem: 'android',
    );
    calls.clear();
    permission = true;
    writeGate = null;
    readGate = null;
    container = ProviderContainer();
    handler = container.read(playerGestureHandlerProvider.notifier);
    handler.getMaxVolumeLevel = () => 1;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'getSystemScreenBrightness':
              return readGate == null ? 0.25 : await readGate!.future;
            case 'canChangeSystemBrightness':
              return permission;
            case 'setSystemScreenBrightness':
              if (!permission) throw PlatformException(code: '-1');
              await writeGate?.future;
          }
          return null;
        });
  });

  tearDown(() {
    PlatformCapabilities.debugOverride = null;
    container.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> startBrightness() => handler.handleDragStart(
    DragStartDetails(globalPosition: const Offset(150, 100)),
    600,
    400,
  );
  void drag(double delta) => handler.handleDragUpdate(
    DragUpdateDetails(
      globalPosition: const Offset(150, 100),
      delta: Offset(0, delta),
      primaryDelta: delta,
    ),
  );
  Future<void> flush() => Future<void>.delayed(Duration.zero);

  test('brightness starts at device level and writes system setting', () async {
    await startBrightness();
    expect(container.read(playerGestureHandlerProvider).osdValue, 0.25);
    expect(calls.map((call) => call.method), [
      'resetApplicationScreenBrightness',
      'getSystemScreenBrightness',
    ]);
    drag(-30);
    await flush();
    final write = calls.last;
    expect(write.method, 'setSystemScreenBrightness');
    expect(write.arguments['brightness'], closeTo(0.35, 0.0001));
  });


  test('same-level brightness echoes do not republish the release HUD', () async {
    await startBrightness();
    handler.handleDragEnd(DragEndDetails());
    var publications = 0;
    final watch = container.listen(playerGestureHandlerProvider, (_, _) {
      publications++;
    });
    try {
      for (var i = 0; i < 20; i++) {
        handler.syncDeviceBrightness(0.25);
      }
      final same = publications;
      debugPrintSynchronously('PLAYBACK0904_BRIGHTNESS_PUBLICATIONS $same');
      expect(container.read(playerGestureHandlerProvider).osdValue, 0.25);
      handler.syncDeviceBrightness(0.43);
      expect(container.read(playerGestureHandlerProvider).osdValue, 0.43);
      expect(container.read(playerGestureHandlerProvider).osdLabel, 'Brightness');
      handler.syncDeviceBrightness(double.nan);
      expect(publications, same + 1);
      expect(calls.where((call) => call.method == 'setSystemScreenBrightness'), isEmpty);
      expect(same, 0);
    } finally {
      watch.close();
    }
  });

  test('zero brightness is minimum, not an app-only auto override', () async {
    await startBrightness();
    drag(300);
    await flush();
    expect(calls.last.method, 'setSystemScreenBrightness');
    expect(calls.last.arguments['brightness'], 0.0);
    expect(container.read(playerGestureHandlerProvider).osdLabel, 'Brightness');
  });

  test(
    'dragging against the brightness limit writes the endpoint only once',
    () async {
      await startBrightness();
      drag(-300);
      await flush();
      for (var i = 0; i < 20; i++) {
        drag(-20);
        await flush();
      }
      expect(container.read(playerGestureHandlerProvider).osdValue, 1.0);
      final endpointWrites = calls
          .where((call) => call.method == 'setSystemScreenBrightness')
          .length;
      debugPrint('METRIC playback_brightness_endpoint_writes=$endpointWrites');
      expect(endpointWrites, 1);

      drag(30);
      await flush();
      expect(calls.last.arguments['brightness'], closeTo(0.9, 0.0001));
      expect(
        container.read(playerGestureHandlerProvider).osdValue,
        closeTo(0.9, 0.0001),
      );
    },
  );

  test('rapid changes keep only newest pending device write', () async {
    await startBrightness();
    writeGate = Completer<void>();
    drag(-30);
    await flush();
    drag(-30);
    drag(-30);
    expect(
      calls.where((c) => c.method == 'setSystemScreenBrightness').length,
      1,
    );
    writeGate!.complete();
    await flush();
    await flush();
    final values = calls
        .where((c) => c.method == 'setSystemScreenBrightness')
        .map((c) => c.arguments['brightness'])
        .toList();
    expect(values.length, 2);
    expect(values.last, closeTo(0.55, 0.0001));
  });

  test('a seek swipe at the endpoint publishes only real updates', () async {
    handler.isTv = false;
    handler.isDesktop = false;
    handler.getPosition = () => const Duration(seconds: 9);
    handler.getDuration = () => const Duration(seconds: 10);
    handler.canSeek = () => true;
    final seeks = <Duration>[];
    handler.onSeekTo = (target) async => seeks.add(target);
    await handler.handleHorizontalDragStart(
      DragStartDetails(globalPosition: const Offset(150, 100)),
      false,
      600,
      400,
      0,
    );
    final published = <PlayerGestureState>[];
    final listener = container.listen(
      playerGestureHandlerProvider,
      (_, next) => published.add(next),
    );
    addTearDown(listener.close);
    void move(double delta) {
      handler.handleHorizontalDragUpdate(
        DragUpdateDetails(
          globalPosition: const Offset(150, 100),
          delta: Offset(delta, 0),
          primaryDelta: delta,
        ),
      );
    }

    move(10);
    for (var i = 0; i < 60; i++) {
      move(2);
    }
    debugPrint('PLAYBACK0837_GESTURE_PUBLICATIONS ${published.length}');
    expect(published, hasLength(1));
    expect(published.single.swipeSeekValue, const Duration(seconds: 10));
    expect(published.single.swipeSeekForward, isTrue);
    move(-1);
    expect(published.last.swipeSeekValue, const Duration(milliseconds: 9800));
    expect(published.last.swipeSeekForward, isFalse);
    handler.handleHorizontalDragEnd(DragEndDetails());
    expect(seeks, [const Duration(milliseconds: 9800)]);
  });

  test('permission denial stops drag and explains required grant', () async {
    permission = false;
    await startBrightness();
    drag(-30);
    await flush();
    await flush();
    final state = container.read(playerGestureHandlerProvider);
    expect(state.activeDragMode, PlayerDragMode.none);
    expect(state.osdValue, isNull);
    expect(state.osdLabel, contains('إعدادات النظام'));
    drag(-30);
    expect(
      calls.where((c) => c.method == 'setSystemScreenBrightness').length,
      1,
    );
  });

  test('release during device read cannot resurrect a drag', () async {
    readGate = Completer<double>();
    final start = startBrightness();
    await flush();
    handler.handleDragEnd(DragEndDetails());
    readGate!.complete(0.25);
    await start;
    expect(
      container.read(playerGestureHandlerProvider).activeDragMode,
      PlayerDragMode.none,
    );
  });



  test('device level HUD retains the exact trailing expiry under repeated samples', () {
    fakeAsync((clock) {
      final timers = <Duration>[];
      runZoned(
        () {
          for (var i = 0; i < 20; i++) {
            handler.syncDeviceVolume(0.35 + i / 100);
            if (i < 19) clock.elapse(const Duration(milliseconds: 10));
          }
          clock.elapse(const Duration(milliseconds: 999));
          expect(container.read(playerGestureHandlerProvider).showOSD, isTrue);
          clock.elapse(const Duration(milliseconds: 1));
          expect(container.read(playerGestureHandlerProvider).showOSD, isFalse);
          final count = timers.length;
          debugPrintSynchronously('PLAYBACK0895_VOLUME_TIMERS $count');

          handler.syncDeviceVolume(0.6);
          clock.elapse(const Duration(milliseconds: 700));
          handler.showToast('toggle captions', Icons.subtitles);
          clock.elapse(const Duration(milliseconds: 1999));
          expect(container.read(playerGestureHandlerProvider).showOSD, isTrue);
          expect(container.read(playerGestureHandlerProvider).osdLabel, 'toggle captions');
          clock.elapse(const Duration(milliseconds: 1));
          expect(container.read(playerGestureHandlerProvider).showOSD, isFalse);
          handler.syncDeviceVolume(0.6);
          handler.detachDeviceControls();
          clock.flushMicrotasks();
          expect(clock.nonPeriodicTimerCount, 0);
          expect(container.read(playerGestureHandlerProvider).showOSD, isFalse);
          expect(count, 2);
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, delay, callback) {
            timers.add(delay);
            return parent.createTimer(zone, delay, callback);
          },
        ),
      );
    });
  });

  test('ordinary device volume HUD samples avoid volume boost capability lookups', () async {
    var reads = 0;
    handler.getMaxVolumeLevel = () {
      reads++;
      return 2.0;
    };
    for (var i = 0; i < 20; i++) {
      handler.syncDeviceVolume(0.9);
    }
    debugPrint('PLAYBACK0894_VOLUME_CAPABILITY_READS $reads');
    final normalReads = reads;
    final ordinary = container.read(playerGestureHandlerProvider);
    expect(ordinary.osdIcon, Icons.volume_up);
    expect(ordinary.osdValue, 0.9);
    expect(ordinary.osdLabel, 'Volume 90%');

    reads = 0;
    handler.onVolumeChange = (_) async => 1.4;
    await handler.changeVolume(.5);
    final boosted = container.read(playerGestureHandlerProvider);
    expect(boosted.osdIcon, Icons.campaign);
    expect(boosted.osdLabel, 'Volume 140%');
    expect(boosted.osdValue, 1.4);
    expect(normalReads, 0);
    expect(reads, 1);
  });

  test('identical hardware volume echoes still extend HUD visibility', () {
    fakeAsync((clock) {
      final updates = <PlayerGestureState>[];
      final listener = container.listen(
        playerGestureHandlerProvider,
        (_, next) => updates.add(next),
      );
      try {
        handler.syncDeviceVolume(0.45);
        expect(updates.single.osdLabel, 'Volume 45%');
        updates.clear();
        for (var i = 0; i < 20; i++) {
          clock.elapse(const Duration(milliseconds: 25));
          handler.syncDeviceVolume(0.45);
        }
        final sameLevel = updates.length;
        debugPrintSynchronously('PLAYBACK0905_VOLUME_PUBLICATIONS $sameLevel');
        clock.elapse(const Duration(milliseconds: 999));
        expect(container.read(playerGestureHandlerProvider).showOSD, isTrue);
        clock.elapse(const Duration(milliseconds: 1));
        expect(container.read(playerGestureHandlerProvider).showOSD, isFalse);
        handler.syncDeviceVolume(0.45);
        expect(container.read(playerGestureHandlerProvider).showOSD, isTrue);
        handler.syncDeviceVolume(0.65);
        expect(updates.last.osdLabel, 'Volume 65%');
        handler.showToast('Subtitles', Icons.subtitles);
        handler.syncDeviceVolume(0.65);
        expect(updates.last.osdLabel, 'Volume 65%');
        expect(calls, isEmpty);
        handler.detachDeviceControls();
        clock.flushMicrotasks();
        expect(clock.nonPeriodicTimerCount, 0);
        expect(sameLevel, 0);
      } finally {
        listener.close();
      }
    });
  });

  test('hardware volume updates UI without writing device settings', () {
    handler.syncDeviceVolume(0.4);
    expect(container.read(playerGestureHandlerProvider).osdValue, 0.4);
    expect(calls, isEmpty);
  });

  test(
    'release displays actual hardware step observed during volume drag',
    () async {
      handler.getVolumeLevel = () async => 0.2;
      handler.setVolumeLevel = (value) async => value;
      await handler.handleDragStart(
        DragStartDetails(globalPosition: const Offset(450, 100)),
        600,
        400,
      );
      drag(-45);
      await flush();
      handler.syncDeviceVolume(1 / 3);
      expect(
        container.read(playerGestureHandlerProvider).osdValue,
        closeTo(0.35, 0.001),
      );
      handler.handleDragEnd(DragEndDetails());
      expect(container.read(playerGestureHandlerProvider).osdValue, 1 / 3);
    },
  );

  test(
    'actual level is published when the final write settles after release',
    () async {
      final gate = Completer<double>();
      handler.getVolumeLevel = () async => 0.2;
      handler.setVolumeLevel = (_) => gate.future;
      await handler.handleDragStart(
        DragStartDetails(globalPosition: const Offset(450, 100)),
        600,
        400,
      );
      drag(-45);
      handler.syncDeviceVolume(1 / 3);
      handler.handleDragEnd(DragEndDetails());
      gate.complete(0.35);
      await flush();
      expect(container.read(playerGestureHandlerProvider).osdValue, 1 / 3);
    },
  );

  test('double tap awaiting settings cannot seek after detach', () async {
    final settings = Completer<PlayerSettings>();
    handler.getSettings = () => settings.future;
    handler.getDuration = () => const Duration(minutes: 3);
    var seeks = 0;
    handler.onSeekRelative = (_) async {
      seeks++;
    };

    final oldTap = handler.handleDoubleTap(const Offset(450, 100), 600);
    handler.detachDeviceControls();
    // A newly attached route can supply a different seek callback before
    // the earlier tap's settings read has returned.
    handler.onSeekRelative = (_) async {
      seeks++;
    };
    settings.complete(const PlayerSettings());
    await oldTap;
    expect(seeks, 0);
  });

  test('closing controls drops pending writes', () async {
    await startBrightness();
    writeGate = Completer<void>();
    drag(-30);
    await flush();
    drag(-30);
    handler.detachDeviceControls();
    writeGate!.complete();
    await flush();
    expect(
      calls.where((c) => c.method == 'setSystemScreenBrightness').length,
      1,
    );
    expect(container.read(playerGestureHandlerProvider).showOSD, isFalse);
  });
}
