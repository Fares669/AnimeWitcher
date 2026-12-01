import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/player/presentation/player_screen.dart';
import 'package:animewitcher/features/player/presentation/player_startup_watchdog.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final _tick = NotifierProvider<_Tick, int>(_Tick.new);

class _Tick extends Notifier<int> {
  @override
  int build() => 0;

  void advance() => state++;
}

final class _Witness {
  final container = ProviderContainer();
  bool confirmed = false;
  int listenerCalls = 0;
  int unsubscribes = 0;
  int expired = 0;

  PlayerStartupWatchdog watch() => PlayerStartupWatchdog(
    listen: (onChange) {
      final subscription = container.listen(_tick, (_, _) {
        listenerCalls++;
        onChange();
      });
      return () {
        unsubscribes++;
        subscription.close();
      };
    },
    hasConfirmed: () => confirmed,
    onTimeout: () => expired++,
  );

  void publish() => container.read(_tick.notifier).advance();
}

void main() {
  testWidgets('confirmed playback stops observing routine runtime events', (
    tester,
  ) async {
    // Compile the actual screen that owns the tested startup deadline.
    final screen = PlayerScreen(
      item: MultimediaItem(title: 'Local', url: '/local', posterUrl: ''),
      videoUrl: '/local',
    );
    expect(screen.videoUrl, '/local');

    const baseline = bool.fromEnvironment('PLAYBACK_MEASURE_0930_BASELINE');
    final witness = _Witness();
    addTearDown(witness.container.dispose);
    final watch = witness.watch();
    addTearDown(watch.close);
    witness.publish();
    witness.confirmed = true;
    witness.publish();
    final ready = witness.listenerCalls;
    for (var index = 0; index < 32; index++) {
      witness.publish();
    }
    final afterConfirmation = witness.listenerCalls - ready;
    debugPrintSynchronously(
      'PLAYBACK0930 RUNTIME_CALLBACKS $afterConfirmation',
    );
    expect(afterConfirmation, baseline ? 32 : 0);
    expect(witness.unsubscribes, baseline ? 0 : 1);
    await tester.pump(const Duration(seconds: 45));
    expect(witness.expired, 0);
    watch.close();
    expect(witness.unsubscribes, 1);
  });

  testWidgets('deadline without a frame detaches and expires only once', (
    tester,
  ) async {
    final witness = _Witness();
    addTearDown(witness.container.dispose);
    final watch = witness.watch();
    addTearDown(watch.close);
    await tester.pump(const Duration(seconds: 29));
    expect(witness.expired, 0);
    await tester.pump(const Duration(seconds: 1));
    expect(witness.expired, 1);
    expect(witness.unsubscribes, 1);
    witness.confirmed = true;
    witness.publish();
    await tester.pump(const Duration(seconds: 30));
    expect(witness.listenerCalls, 0);
    expect(witness.expired, 1);
    watch.close();
    expect(witness.unsubscribes, 1);
  });

  testWidgets('route exit before first frame releases the deadline', (
    tester,
  ) async {
    final witness = _Witness();
    addTearDown(witness.container.dispose);
    final watch = witness.watch();
    watch.close();
    watch.close();
    witness.publish();
    await tester.pump(const Duration(seconds: 31));
    expect(witness.unsubscribes, 1);
    expect(witness.listenerCalls, 0);
    expect(witness.expired, 0);
  });

  testWidgets('already confirmed value emitted during listen never leaks', (
    tester,
  ) async {
    int stops = 0;
    int expired = 0;
    final watch = PlayerStartupWatchdog(
      listen: (notify) {
        notify();
        return () => stops++;
      },
      hasConfirmed: () => true,
      onTimeout: () => expired++,
    );
    await tester.pump(const Duration(seconds: 41));
    watch.close();
    expect(stops, 1);
    expect(expired, 0);
  });
}
