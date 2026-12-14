import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show debugOnProfilePaint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
