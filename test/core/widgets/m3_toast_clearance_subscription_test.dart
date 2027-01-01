import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/widgets/m3_feedback_pill.dart';
import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _visibleOnly = bool.fromEnvironment(
  'AW_TOAST_CLEARANCE_VISIBLE_ONLY',
  defaultValue: true,
);

class _CountedNotifications extends NotificationService {
  int listReads = 0;

  @override
  List<ToastItem> get toasts {
    listReads++;
    return super.toasts;
  }
}

class _CountedPosition extends ValueNotifier<double> {
  _CountedPosition() : super(0);

  int listeners = 0;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    listeners++;
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    listeners--;
  }
}

void main() {
  for (final tv in [false, true]) {
    testWidgets(
      'position-only events preserve latest toast clearance (TV: $tv)',
      (tester) async {
        final size = tv ? const Size(960, 720) : const Size(390, 844);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final service = _CountedNotifications();
        final position = _CountedPosition();
        addTearDown(service.dispose);
        addTearDown(position.dispose);
        const dock = ValueKey('translated-dock');
        final gap = tv ? 24.0 : 16.0;

        // The actual root overlay and clearance owner. This mimics the
        // position-only notifications of a translating route/sheet, without
        // changing its size, the MediaQuery, or the underlying Navigator.
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              notificationServiceProvider.overrideWithValue(service),
              deviceProfileProvider.overrideWith(
                (_) async => DeviceProfile(isTv: tv),
              ),
            ],
            child: MaterialApp(
              builder: (_, child) => M3ToastOverlay(child: child!),
              home: Scaffold(
                body: Align(
                  alignment: Alignment.bottomCenter,
                  child: ValueListenableBuilder<double>(
                    valueListenable: position,
                    builder: (_, value, child) => Transform.translate(
                      offset: Offset(0, -value),
                      child: child!,
                    ),
                    child: M3ToastBottomClearance(
                      positionChanges: position,
                      child: const SizedBox(
                        key: dock,
                        width: double.infinity,
                        height: 64,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(position.listeners, 2);
        final pill = find.byType(M3FeedbackPill);
        expect(pill, findsNothing);
        final beginningTop = tester.getRect(find.byKey(dock)).top;

        Future<void> move(double value) async {
          position.value = value;
          // First frame lays out the translation and publishes clearance;
          // the second applies the reservation to any visible stack.
          await tester.pump(const Duration(milliseconds: 16));
          await tester.pump();
          expect(
            tester.getRect(find.byKey(dock)).top,
            closeTo(beginningTop - value, .01),
          );
          expect(position.listeners, 2);
        }

        void expectFirstFrameReservation() {
          final bottom = size.height - tester.getRect(find.byKey(dock)).top;
          final expected = EdgeInsets.only(
            left: gap,
            right: gap,
            bottom: bottom + gap,
          );
          expect(
            find.ancestor(
              of: pill,
              matching: find.byWidgetPredicate(
                (widget) => widget is Padding && widget.padding == expected,
              ),
            ),
            findsOneWidget,
            reason: 'The first toast frame must already use the latest dock.',
          );
        }

        void expectPillClear() => expect(
          tester.getRect(pill).bottom,
          closeTo(tester.getRect(find.byKey(dock)).top - gap, 1),
        );

        // No toast exists. Geometry owners must still stay attached and
        // publish every position, but the empty overlay has no reason to
        // rebuild or create a new empty list for every notification.
        final beforeIdle = service.listReads;
        for (var i = 1; i <= 30; i++) {
          await move(i.toDouble());
        }
        final idleReads = service.listReads - beforeIdle;
        expect(idleReads, _visibleOnly ? 0 : 30);
        expect(pill, findsNothing);

        final progress = service.showProgress('Checking');
        await tester.pump();
        expectFirstFrameReservation();
        await tester.pump(const Duration(milliseconds: 450));
        expectPillClear();
        final original = tester.element(pill);
        final beforeActive = service.listReads;
        for (var i = 31; i <= 40; i++) {
          await move(i.toDouble());
          expectPillClear();
          expect(tester.element(pill), same(original));
        }
        final activeReads = service.listReads - beforeActive;
        expect(activeReads, _visibleOnly ? 0 : 10);

        // Service changes still update the real notification in place.
        final beforeUpdate = service.listReads;
        service.updateProgress(progress, message: 'Checking 1/2');
        await tester.pump();
        expect(service.listReads, greaterThan(beforeUpdate));
        expect(find.text('Checking 1/2'), findsOneWidget);
        expect(tester.element(pill), same(original));
        expectPillClear();

        service.dismissToast(progress);
        await tester.pump();
        expect(pill, findsNothing);
        final beforeDismissed = service.listReads;
        for (var i = 41; i <= 55; i++) {
          await move(i.toDouble());
        }
        final dismissedReads = service.listReads - beforeDismissed;
        expect(dismissedReads, _visibleOnly ? 0 : 15);

        // Reattach on the next notification, with the newly measured
        // position, correct hit testing and the ordinary dismiss animation.
        var retries = 0;
        service.showToast(
          message: 'Try again',
          type: ToastType.error,
          actionLabel: 'Retry',
          onAction: () => retries++,
          duration: const Duration(seconds: 8),
        );
        await tester.pump();
        expectFirstFrameReservation();
        await tester.pump(const Duration(milliseconds: 450));
        expectPillClear();
        final retry = find.widgetWithText(TextButton, 'Retry');
        expect(retry.hitTestable(), findsOneWidget);
        await tester.tap(retry);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump();
        expect(retries, 1);
        expect(pill, findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(position.listeners, 0);
        expect(tester.takeException(), isNull);
        debugPrintSynchronously(
          'TOAST_CLEARANCE_READS tv=$tv idle30=$idleReads '
          'active10=$activeReads dismissed15=$dismissedReads',
        );
      },
      timeout: const Timeout(Duration(seconds: 30)),
    );
  }
}
