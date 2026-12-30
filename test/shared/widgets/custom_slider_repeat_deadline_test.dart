import 'dart:async';

import 'package:animewitcher/shared/widgets/custom_widgets.dart';
import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _coalesced = bool.fromEnvironment(
  'AW_DPAD_COMMIT_COALESCE',
  defaultValue: true,
);

class _TimerTrace {
  final timers = <Timer>[];
  int fired = 0;
  late Stopwatch time;

  int get active => timers.where((timer) => timer.isActive).length;

  Future<void> watch(Future<void> Function() body) => runZoned(
    () async {
      time = clock.stopwatch()..start();
      await body();
    },
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) {
        final stack = StackTrace.current.toString();
        // Compare actual CustomSlider timers in both the stock and optimized
        // implementation, not unrelated focus, input or Slider animations.
        if (!stack.contains('_CustomSliderState._handleDpadSeek') &&
            !stack.contains('_CustomSliderState._wakeDpadCommit')) {
          return parent.createTimer(zone, duration, callback);
        }
        final timer = parent.createTimer(zone, duration, () {
          fired++;
          callback();
        });
        timers.add(timer);
        return timer;
      },
    ),
  );
}

class _Fixture {
  _Fixture(
    this.trace, {
    required this.value,
    this.min = 0,
    required this.max,
    this.direction = TextDirection.ltr,
  });

  final _TimerTrace trace;
  final node = FocusNode();
  final double min;
  final double max;
  final TextDirection direction;
  double value;
  bool enabled = true;
  int revision = 1;
  late StateSetter rebuild;
  final events = <(String, double)>[];
  final commits = <(double, int, Duration)>[];

  Widget app() => MaterialApp(
    home: Scaffold(
      body: Directionality(
        textDirection: direction,
        child: StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            final callbackRevision = revision;
            return Center(
              child: CustomSlider(
                value: value,
                min: min,
                max: max,
                step: 1,
                divisions: (max - min).round(),
                focusNode: node,
                focusable: enabled,
                onChanged: enabled
                    ? (value) {
                        events.add(('change', value));
                        setState(() => this.value = value);
                      }
                    : null,
                onChangeStart: (value) => events.add(('start', value)),
                onChangeEnd: (value) {
                  events.add(('end', value));
                  commits.add((value, callbackRevision, trace.time.elapsed));
                },
              ),
            );
          },
        ),
      ),
    ),
  );

  Future<void> mount(WidgetTester tester) async {
    addTearDown(node.dispose);
    await tester.pumpWidget(app());
    node.requestFocus();
    await tester.pump();
    expect(node.hasPrimaryFocus, isTrue);
  }

  Future<void> press(
    WidgetTester tester,
    LogicalKeyboardKey key,
  ) async {
    await tester.sendKeyDownEvent(key, platform: 'android');
    await tester.pump();
  }

  Future<void> repeat(
    WidgetTester tester,
    LogicalKeyboardKey key,
    Duration interval,
  ) async {
    await tester.pump(interval);
    await tester.sendKeyRepeatEvent(key, platform: 'android');
    await tester.pump();
  }

  Future<void> release(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyUpEvent(key, platform: 'android');
    await tester.pump();
  }
}

void main() {
  for (final short in [true, false]) {
    testWidgets(
      'D-pad ${short ? 'short RTL' : 'long LTR'} hold commits exact last value',
      (tester) async {
        final trace = _TimerTrace();
        await trace.watch(() async {
          // Long range is the actual numeric buffer-depth setting's shape
          // (1...20). Short range models a six-step settings slider.
          final count = short ? 5 : 19;
          final interval = Duration(milliseconds: short ? 60 : 80);
          final fixture = _Fixture(
            trace,
            value: 1,
            min: short ? 0 : 1,
            max: short ? 6 : 20,
            direction: short ? TextDirection.rtl : TextDirection.ltr,
          );
          await fixture.mount(tester);
          final key = short
              ? LogicalKeyboardKey.arrowLeft
              : LogicalKeyboardKey.arrowRight;
          final began = trace.time.elapsed;
          await fixture.press(tester, key);
          for (var i = 1; i < count; i++) {
            await fixture.repeat(tester, key, interval);
          }
          final latest = trace.time.elapsed;
          expect(latest - began, interval * (count - 1));
          expect(fixture.value, (count + 1).toDouble());
          expect(
            fixture.events,
            [
              ('start', 2.0),
              for (var i = 2; i <= count + 1; i++)
                ('change', i.toDouble()),
            ],
          );
          await fixture.release(tester, key);
          expect(trace.active, 1);
          // A key-up itself must not commit yet.
          await tester.pump(const Duration(milliseconds: 499));
          expect(fixture.commits, isEmpty);
          await tester.pump(const Duration(milliseconds: 1));
          expect(
            fixture.commits,
            [
              (
                (count + 1).toDouble(),
                1,
                latest + const Duration(milliseconds: 500),
              ),
            ],
          );
          expect(fixture.events.last, ('end', (count + 1).toDouble()));
          final allocated = trace.timers.length;
          final wakes = trace.fired;
          // Fewer allocations/cancellations, not fewer callbacks: a retained
          // timer can wake early to check its moved deadline.
          expect(allocated, _coalesced ? (short ? 2 : 4) : count);
          expect(wakes, _coalesced ? (short ? 2 : 4) : 1);
          expect(trace.active, 0);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 1));
          expect(fixture.commits, hasLength(1));
          expect(tester.takeException(), isNull);
          debugPrintSynchronously(
            'DPAD_COMMIT_TIMERS accepted=$count allocated=$allocated '
            'wakes=$wakes commitAfterMs=500',
          );
        });
      },
      timeout: const Timeout(Duration(seconds: 30)),
    );
  }

  testWidgets(
    'saturation ignores repeats, callbacks update, disposal cancels pending',
    (tester) async {
      final trace = _TimerTrace();
      await trace.watch(() async {
        final fixture = _Fixture(trace, value: 3, max: 5);
        await fixture.mount(tester);
        const right = LogicalKeyboardKey.arrowRight;
        const interval = Duration(milliseconds: 80);
        final began = trace.time.elapsed;
        await fixture.press(tester, right);
        await fixture.repeat(tester, right, interval);
        final accepted = trace.time.elapsed;
        expect(accepted - began, interval);
        for (var i = 0; i < 5; i++) {
          await fixture.repeat(tester, right, interval);
        }
        expect(trace.time.elapsed - began, const Duration(milliseconds: 480));
        expect(fixture.events, [
          ('start', 4.0),
          ('change', 4.0),
          ('change', 5.0),
        ]);
        expect(fixture.commits, isEmpty);

        // A pending gesture retains stock semantics even if the widget's
        // callback changes or the setting disables focus while saving.
        fixture.rebuild(() {
          fixture.revision = 2;
          fixture.enabled = false;
        });
        await tester.pump();
        await tester.sendKeyRepeatEvent(right, platform: 'android');
        await tester.pump(const Duration(milliseconds: 99));
        expect(fixture.commits, isEmpty);
        expect(fixture.value, 5);
        await tester.pump(const Duration(milliseconds: 1));
        expect(
          fixture.commits,
          [(5.0, 2, accepted + const Duration(milliseconds: 500))],
        );
        expect(trace.timers, hasLength(2));
        expect(trace.fired, _coalesced ? 2 : 1);
        expect(trace.active, 0);
        await fixture.release(tester, right);

        // New focus and a fresh D-pad gesture after the earlier commit.
        fixture.rebuild(() => fixture.enabled = true);
        await tester.pump();
        fixture.node.requestFocus();
        await tester.pump();
        expect(fixture.node.hasPrimaryFocus, isTrue);
        const left = LogicalKeyboardKey.arrowLeft;
        await fixture.press(tester, left);
        expect(fixture.events.sublist(fixture.events.length - 2), [
          ('start', 4.0),
          ('change', 4.0),
        ]);
        await fixture.release(tester, left);
        expect(trace.active, 1);
        final beforeDispose = trace.fired;
        await tester.pumpWidget(const SizedBox.shrink());
        expect(trace.active, 0);
        await tester.pump(const Duration(seconds: 1));
        expect(trace.fired, beforeDispose);
        expect(fixture.commits, hasLength(1));
        expect(tester.takeException(), isNull);
      });
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  testWidgets('touch slider keeps its ordinary commit without D-pad timers', (
    tester,
  ) async {
    final trace = _TimerTrace();
    await trace.watch(() async {
      final fixture = _Fixture(trace, value: 1, max: 20);
      await fixture.mount(tester);
      await tester.tap(find.byType(Slider));
      await tester.pump();
      expect(fixture.events.first.$1, 'start');
      expect(fixture.events.last.$1, 'end');
      expect(fixture.commits, hasLength(1));
      expect(fixture.commits.single.$1, fixture.value);
      expect(fixture.value, greaterThan(1));
      expect(trace.timers, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });
  }, timeout: const Timeout(Duration(seconds: 30)));
}
