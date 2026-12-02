import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/details/presentation/widgets/next_airing_chip.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The wait is said in the largest unit that still has a whole number in it:
/// six days, then five, then — inside a day — hours, then minutes.
void main() {
  String ar(Duration duration) => formatNextAiringWait(duration);

  test('days, while there is more than one left', () {
    expect(ar(const Duration(days: 6, hours: 3)), '6 أيام');
    expect(ar(const Duration(days: 1, hours: 2)), 'يوم');
    expect(ar(const Duration(days: 6)), '6 أيام');
    expect(ar(const Duration(days: 1, hours: 5)), 'يوم');
    expect(ar(const Duration(days: 2, hours: 5)), 'يومين');
    expect(ar(const Duration(days: 11)), '11 يومًا');
  });

  test('hours, once it is under a day', () {
    expect(ar(const Duration(hours: 18, minutes: 40)), '18 ساعة');
    expect(ar(const Duration(hours: 18)), '18 ساعة');
    expect(ar(const Duration(hours: 2, minutes: 10)), 'ساعتين');
    // 23:59 is still hours, not "a day".
    expect(ar(const Duration(hours: 23, minutes: 59)), '23 ساعة');
  });

  test('minutes, in the last hour', () {
    expect(ar(const Duration(minutes: 40)), '40 دقيقة');
    expect(ar(const Duration(minutes: 3)), '3 دقائق');
    expect(ar(const Duration(seconds: 30)), 'أقل من دقيقة');
    expect(ar(Duration.zero), 'الآن');
  });

  testWidgets('airing chip tracks replacement schedules and releases timers', (
    tester,
  ) async {
    final now = DateTime.now();
    Widget airingAt(DateTime airing) => MaterialApp(
      home: Center(
        child: NextAiringChip(
          nextAiring: NextAiring(
            episode: 2,
            unixTime: airing.millisecondsSinceEpoch ~/ 1000,
          ),
        ),
      ),
    );
    final tomorrow = now.add(const Duration(days: 1, hours: 2));
    await tester.pumpWidget(airingAt(tomorrow));
    expect(find.text('الحلقة القادمة بعد يوم'), findsOneWidget);
    for (var poll = 0; poll < 4; poll++) {
      await tester.pump(const Duration(seconds: 30));
      expect(find.text('الحلقة القادمة بعد يوم'), findsOneWidget);
    }

    await tester.pumpWidget(airingAt(now.subtract(const Duration(days: 1))));
    expect(find.text('الحلقة القادمة متاحة'), findsOneWidget);
    await tester.pump(const Duration(seconds: 30));
    expect(find.text('الحلقة القادمة متاحة'), findsOneWidget);

    await tester.pumpWidget(airingAt(tomorrow));
    expect(find.text('الحلقة القادمة بعد يوم'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(find.byKey(kNextAiringChipKey), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
