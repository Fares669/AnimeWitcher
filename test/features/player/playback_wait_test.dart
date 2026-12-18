import 'dart:async';

import 'package:animewitcher/features/player/presentation/playback_chrome_deadline.dart';
import 'package:animewitcher/features/player/presentation/playback_resume.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('chrome deadline coalesces mouse motion with exact trailing expiry', () {
    fakeAsync((clock) {
      var timerAllocations = 0;
      final expiredAt = <Duration>[];
      runZoned(
        () {
          final deadline = PlaybackChromeDeadline(
            () => expiredAt.add(clock.elapsed),
            const Duration(seconds: 3),
          );
          for (var i = 0; i < 180; i++) {
            deadline.restart();
            clock.elapse(const Duration(milliseconds: 10));
          }
          clock.elapse(const Duration(milliseconds: 2989));
          expect(expiredAt, isEmpty);
          clock.elapse(const Duration(milliseconds: 1));
          expect(expiredAt, [const Duration(milliseconds: 4790)]);
          debugPrintSynchronously('PLAYBACK0865_TIMERS $timerAllocations');
          expect(timerAllocations, 2);
          deadline.restart();
          deadline.cancel();
          clock.elapse(const Duration(seconds: 4));
          expect(expiredAt, hasLength(1));
          expect(clock.nonPeriodicTimerCount, 0);
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, delay, callback) {
            timerAllocations++;
            return parent.createTimer(zone, delay, callback);
          },
        ),
      );
    });
  });

  test('duration timeout ignores zero events and releases listeners', () {
    fakeAsync((clock) {
      final durations = StreamController<Duration>.broadcast(sync: true);
      var timedOut = 0;
      for (var i = 0; i < 4; i++) {
        waitForKnownPlaybackDuration(
          durations.stream,
          const Duration(milliseconds: 100),
        ).then<void>(
          (_) => fail('unexpected duration'),
          onError: (Object error) {
            expect(error, isA<TimeoutException>());
            timedOut++;
          },
        );
      }
      clock.elapse(const Duration(milliseconds: 99));
      durations.add(Duration.zero);
      expect(timedOut, 0);
      expect(durations.hasListener, isTrue);
      clock.elapse(const Duration(milliseconds: 1));
      expect(timedOut, 4);
      debugPrintSynchronously(
        'PLAYBACK0867_RETAINED_DURATION_LISTENER ${durations.hasListener}',
      );
      expect(durations.hasListener, isFalse);

      Duration? result;
      waitForKnownPlaybackDuration(
        durations.stream,
        const Duration(milliseconds: 100),
      ).then((duration) => result = duration);
      durations.add(Duration.zero);
      durations.add(const Duration(seconds: 24));
      clock.flushMicrotasks();
      expect(result, const Duration(seconds: 24));
      expect(durations.hasListener, isFalse);
      unawaited(durations.close());
    });
  });

  test('short resume settles only after zero resets and stale seek echoes', () {
    fakeAsync((clock) {
      final positions = StreamController<Duration>.broadcast(sync: true);
      var snapshot = Duration.zero;
      bool? result;
      unawaited(
        waitForPlaybackSeekToSettle(
          positions: positions.stream,
          readPosition: () => snapshot,
          isCurrent: () => true,
          targetMs: 4000,
        ).then((value) => result = value),
      );
      clock.flushMicrotasks();
      expect(result, isNull);
      positions.add(Duration.zero);
      // The late event alone cannot confirm a near landing while the
      // current source snapshot is still at its initial reset.
      positions.add(const Duration(seconds: 4));
      clock.elapse(const Duration(milliseconds: 50));
      expect(result, isNull);
      snapshot = const Duration(milliseconds: 3800);
      positions.add(snapshot);
      clock.flushMicrotasks();
      expect(result, isTrue);
      expect(positions.hasListener, isFalse);
      expect(clock.periodicTimerCount, 0);
      expect(clock.nonPeriodicTimerCount, 0);
      unawaited(positions.close());
    });
  });

  test('a resume clamped to a short clip accepts its positive endpoint', () {
    fakeAsync((clock) {
      final positions = StreamController<Duration>.broadcast(sync: true);
      var snapshot = Duration.zero;
      bool? result;
      unawaited(
        waitForPlaybackSeekToSettle(
          positions: positions.stream,
          readPosition: () => snapshot,
          isCurrent: () => true,
          targetMs: 600,
        ).then((value) => result = value),
      );
      clock.flushMicrotasks();
      expect(result, isNull);
      snapshot = const Duration(milliseconds: 600);
      positions.add(snapshot);
      clock.flushMicrotasks();
      expect(result, isTrue);
      expect(positions.hasListener, isFalse);
      unawaited(positions.close());
    });
  });

  test(
    'resume settles on a real position event before the next snapshot poll',
    () {
      fakeAsync((clock) {
        final positions = StreamController<Duration>.broadcast(sync: true);
        var current = Duration.zero;
        bool? result;
        Duration? completed;
        Future<void> start() =>
            waitForPlaybackSeekToSettle(
              positions: positions.stream,
              readPosition: () => current,
              isCurrent: () => true,
              targetMs: 90000,
            ).then((value) {
              result = value;
              completed = clock.elapsed;
            });

        unawaited(start());
        clock.elapse(const Duration(milliseconds: 17));
        positions.add(
          const Duration(seconds: 90),
        ); // stale, state is still zero
        clock.flushMicrotasks();
        expect(result, isNull);
        clock.elapse(const Duration(milliseconds: 1));
        current = const Duration(seconds: 90);
        positions.add(current);
        clock.flushMicrotasks();
        expect(result, isTrue);
        expect(completed, const Duration(milliseconds: 18));
        debugPrintSynchronously(
          'PLAYBACK0869_SETTLE_MS ${completed!.inMilliseconds}',
        );
        expect(positions.hasListener, isFalse);
        expect(clock.periodicTimerCount, 0);
        expect(clock.nonPeriodicTimerCount, 0);

        // Quiet backends still settle when their next snapshot is read.
        result = null;
        current = Duration.zero;
        unawaited(start());
        clock.elapse(const Duration(milliseconds: 18));
        current = const Duration(seconds: 89);
        clock.elapse(const Duration(milliseconds: 32));
        expect(result, isTrue);
        expect(completed, const Duration(milliseconds: 68));
        expect(positions.hasListener, isFalse);

        final cancelledAt = clock.elapsed;
        result = null;
        current = Duration.zero;
        var active = true;
        waitForPlaybackSeekToSettle(
          positions: positions.stream,
          readPosition: () => current,
          isCurrent: () => active,
          targetMs: 90000,
        ).then((value) {
          result = value;
          completed = clock.elapsed;
        });
        active = false;
        current = const Duration(seconds: 90);
        positions.add(current);
        clock.flushMicrotasks();
        expect(result, isFalse);
        expect(completed, cancelledAt);
        expect(positions.hasListener, isFalse);
        unawaited(positions.close());
      });
    },
  );
}
