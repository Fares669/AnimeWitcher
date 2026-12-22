import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show debugOnProfilePaint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'failure stays in the bottom toast and expires without changing the page',
    (tester) async {
      final notifications = NotificationService();
      addTearDown(notifications.dispose);
      await _mountFailureFixture(tester, notifications);

      notifications.showError(
        'Could not load',
        duration: const Duration(seconds: 4),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));

      final failure = find.text('Could not load');
      expect(failure.hitTestable(), findsOneWidget);
      expect(tester.getCenter(failure).dy, greaterThan(450));
      expect(find.text('Episode grid'), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(SnackBar), findsNothing);

      await tester.pump(const Duration(seconds: 4));
      expect(failure, findsNothing);
      expect(find.text('Episode grid'), findsOneWidget);
    },
  );

  testWidgets(
    'existing Retry invokes its action from the temporary error toast',
    (tester) async {
      final notifications = NotificationService();
      addTearDown(notifications.dispose);
      await _mountFailureFixture(tester, notifications);

      var retries = 0;
      notifications.showToast(
        message: 'Could not refresh',
        type: ToastType.error,
        duration: const Duration(seconds: 6),
        actionLabel: 'Retry',
        onAction: () => retries++,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(retries, 1);
      expect(find.text('Could not refresh'), findsNothing);
      expect(find.text('Episode grid'), findsOneWidget);
    },
  );

  testWidgets('toast motion leaves the navigator paint alone', (tester) async {
    final notifications = NotificationService();
    addTearDown(notifications.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notificationServiceProvider.overrideWithValue(notifications),
          deviceProfileProvider.overrideWith(
            (_) async => const DeviceProfile(),
          ),
        ],
        child: MaterialApp(
          builder: (_, child) => M3ToastOverlay(child: child!),
          home: const Scaffold(body: Text('Episodes')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final navigator = tester.renderObject(find.byType(Navigator));
    final idleLayers = tester.layers.length;
    final painted = <RenderObject>{};
    Future<void> checkMotion() async {
      final label = find.text('Added');
      final before = tester.getCenter(label);
      final previous = debugOnProfilePaint;
      painted.clear();
      debugOnProfilePaint = painted.add;
      try {
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
      } finally {
        debugOnProfilePaint = previous;
      }
      expect(tester.getCenter(label), isNot(before));
      expect(painted, isNotEmpty);
      expect(painted, isNot(contains(navigator)));
    }

    var undo = 0;
    notifications.showToast(
      message: 'Added',
      actionLabel: 'Undo',
      onAction: () => undo++,
    );
    await tester.pump();
    await checkMotion();
    await tester.pump(const Duration(milliseconds: 420));
    await tester.tap(find.text('Undo'));
    expect(undo, 1);
    await tester.pump();
    await checkMotion();
    await tester.pumpAndSettle();
    expect(notifications.toasts, isEmpty);
    expect(find.text('Added'), findsNothing);
    expect(tester.layers.length, idleLayers);
  });
}

Future<void> _mountFailureFixture(
  WidgetTester tester,
  NotificationService notifications,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        notificationServiceProvider.overrideWithValue(notifications),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      ],
      child: MaterialApp(
        builder: (_, child) => M3ToastOverlay(child: child!),
        home: const Scaffold(body: Center(child: Text('Episode grid'))),
      ),
    ),
  );
  await tester.pumpAndSettle();
}
