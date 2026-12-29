import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/shared/widgets/touch_long_press_feedback.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/haptic_probe.dart';

void main() {
  testWidgets(
    'one native impact only for an accepted touch hold, not mouse or semantics',
    (tester) async {
      final haptics = recordHapticVibrations();
      var accepts = false;
      var actions = 0;
      final surface = find.byKey(const ValueKey('selection-surface'));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: TouchLongPressInkWell(
                key: const ValueKey('selection-surface'),
                onLongPress: () {
                  actions++;
                  return accepts;
                },
                child: const SizedBox(width: 160, height: 80),
              ),
            ),
          ),
        ),
      );
      final point = tester.getCenter(surface);

      final cancelled = await tester.startGesture(point);
      await tester.pump(const Duration(milliseconds: 100));
      await cancelled.cancel();
      await tester.pump(kLongPressTimeout);
      expect(actions, 0);
      expect(haptics, isEmpty);

      await tester.longPress(surface);
      expect(actions, 1);
      expect(haptics, isEmpty);

      accepts = true;
      final touch = await tester.startGesture(point);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 15));
      expect(actions, 2);
      expect(haptics, [nativeLongPressImpact]);
      await tester.pump(const Duration(seconds: 1));
      await touch.up();
      await tester.pumpAndSettle();
      expect(actions, 2);
      expect(haptics, [nativeLongPressImpact]);

      final mouse = await tester.startGesture(
        point,
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryButton,
      );
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 15));
      await mouse.up();
      await tester.pumpAndSettle();
      expect(actions, 3);
      expect(haptics, [nativeLongPressImpact]);

      // InkWell's semantics action uses this callback without a pointer.
      tester.widget<InkWell>(find.byType(InkWell)).onLongPress!();
      expect(actions, 4);
      expect(haptics, [nativeLongPressImpact]);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  testWidgets(
    'iOS prepares during a still touch without vibrating on a cancelled hold',
    (tester) async {
      final nativeCalls = <String>[];
      final haptics = recordHapticVibrations(nativeCalls: nativeCalls);
      var actions = 0;
      final surface = find.byType(TouchLongPressInkWell);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: TouchLongPressInkWell(
                onLongPress: () {
                  actions++;
                  return true;
                },
                child: const SizedBox(width: 160, height: 80),
              ),
            ),
          ),
        ),
      );
      final center = tester.getCenter(surface);

      final scroll = await tester.startGesture(center);
      await tester.pump(const Duration(milliseconds: 100));
      await scroll.moveBy(const Offset(0, -50));
      await tester.pump(kLongPressTimeout);
      await scroll.up();
      expect(nativeCalls, isEmpty);

      final cancelled = await tester.startGesture(center);
      await tester.pump(kLongPressTimeout ~/ 2);
      expect(nativeCalls, ['prepareLongPress']);
      expect(haptics, isEmpty);
      await cancelled.cancel();
      await tester.pump(kLongPressTimeout);
      expect(actions, 0);
      expect(haptics, isEmpty);

      final accepted = await tester.startGesture(center);
      await tester.pump(kLongPressTimeout ~/ 2);
      expect(nativeCalls, ['prepareLongPress', 'prepareLongPress']);
      expect(haptics, isEmpty);
      await tester.pump(kLongPressTimeout ~/ 2);
      expect(actions, 1);
      expect(haptics, [nativeLongPressImpact]);
      await accepted.up();
      await tester.pumpAndSettle();
      expect(nativeCalls, [
        'prepareLongPress',
        'prepareLongPress',
        nativeLongPressImpact,
      ]);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'the Android TV profile preserves selection but suppresses touch haptics',
    (tester) async {
      final haptics = recordHapticVibrations();
      var actions = 0;
      final scope = ProviderContainer(
        overrides: [
          deviceProfileProvider.overrideWith(
            (_) async => const DeviceProfile(isTv: true),
          ),
        ],
      );
      addTearDown(scope.dispose);
      final profile = scope.listen(deviceProfileProvider, (_, _) {});
      addTearDown(profile.close);
      await scope.read(deviceProfileProvider.future);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: scope,
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: TouchLongPressInkWell(
                  onLongPress: () {
                    actions++;
                    return true;
                  },
                  child: const SizedBox(width: 80, height: 50),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.longPress(find.byType(TouchLongPressInkWell));
      await tester.pumpAndSettle();
      expect(actions, 1);
      expect(haptics, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
