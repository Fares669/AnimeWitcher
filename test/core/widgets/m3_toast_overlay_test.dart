import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/widgets/m3_feedback_pill.dart';
import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:animewitcher/features/comments/presentation/widgets/comment_composer_layout.dart';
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

  for (final desktopProfile in [false, true]) {
    testWidgets(
      'visible composer, keyboard and Retry all remain reachable (desktop profile: $desktopProfile)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        final notifications = NotificationService();
        addTearDown(notifications.dispose);
        var sends = 0;
        var retries = 0;
        final navigator = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              notificationServiceProvider.overrideWithValue(notifications),
              deviceProfileProvider.overrideWith(
                (_) async => DeviceProfile(isDesktopOS: desktopProfile),
              ),
            ],
            child: MaterialApp(
              navigatorKey: navigator,
              builder: (_, child) => M3ToastOverlay(child: child!),
              home: Scaffold(
                body: Column(
                  children: [
                    const Expanded(child: Center(child: Text('Replies'))),
                    Builder(
                      builder: (context) => buildCommentComposerFrame(
                        context,
                        child: buildCommentComposerEditor(
                          field: const TextField(),
                          sendTooltip: 'Send',
                          onSend: () => sends++,
                          publishing: false,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        notifications.showToast(
          message: 'Could not post this reply right now. Try again.',
          type: ToastType.error,
          actionLabel: 'Retry',
          onAction: () => retries++,
          duration: const Duration(seconds: 8),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        final send = find.byTooltip('Send');
        final retry = find.widgetWithText(TextButton, 'Retry');
        final pill = find.byType(M3FeedbackPill);
        double pillBottom() => tester.getRect(pill).bottom;
        expect(pillBottom(), lessThan(tester.getRect(send).top));
        expect(send.hitTestable(), findsOneWidget);
        expect(retry.hitTestable(), findsOneWidget);
        await tester.tap(send);
        expect(sends, 1);

        // Scaffold consumes the child's viewInsets. The root still measures
        // the pinned editor's new position even though its size is unchanged.
        tester.view.viewInsets = const FakeViewPadding(bottom: 260);
        await tester.pumpAndSettle();
        expect(pillBottom(), lessThan(tester.getRect(send).top));
        expect(send.hitTestable(), findsOneWidget);
        expect(retry.hitTestable(), findsOneWidget);
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();

        final withComposer = pillBottom();
        navigator.currentState!.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Details')),
          ),
        );
        await tester.pumpAndSettle();
        expect(send, findsNothing);
        expect(pillBottom(), greaterThan(withComposer));
        expect(retry.hitTestable(), findsOneWidget);
        await tester.tap(retry);
        await tester.pumpAndSettle();
        expect(retries, 1);
        expect(pill, findsNothing);
      },
    );
  }

  testWidgets(
    'a wide centered dock leaves the right-hand toast at the bottom',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final notifications = NotificationService();
      addTearDown(notifications.dispose);
      const dock = ValueKey('centered-dock');
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            notificationServiceProvider.overrideWithValue(notifications),
            deviceProfileProvider.overrideWith(
              (_) async => const DeviceProfile(isDesktopOS: true),
            ),
          ],
          child: MaterialApp(
            builder: (_, child) => M3ToastOverlay(child: child!),
            home: const Scaffold(
              bottomNavigationBar: Align(
                alignment: Alignment.bottomCenter,
                heightFactor: 1,
                child: M3ToastBottomClearance(
                  child: SizedBox(key: dock, width: 420, height: 64),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      notifications.showError('Could not refresh');
      await tester.pumpAndSettle();
      final pill = tester.getRect(find.byType(M3FeedbackPill));
      expect(pill.left, greaterThan(tester.getRect(find.byKey(dock)).right));
      expect(pill.bottom, closeTo(776, 1));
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

  testWidgets('copy, errors and owned server progress share the pill', (
    tester,
  ) async {
    final service = NotificationService();
    addTearDown(service.dispose);
    await _mountOverlay(tester, service);
    service.showSuccess('تم نسخ العنوان');
    service.showError('تعذّر تحميل الحلقة');
    final progress = service.showProgress('جاري فحص السيرفرات: 0/3');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));

    Finder pillFor(String text) => find.ancestor(
      of: find.text(text),
      matching: find.byType(M3FeedbackPill),
    );

    expect(
      tester.widget<M3FeedbackPill>(pillFor('تم نسخ العنوان')).type,
      ToastType.success,
    );
    expect(
      tester.getCenter(find.byIcon(Icons.check_rounded)).dx,
      greaterThan(tester.getCenter(find.text('تم نسخ العنوان')).dx),
    );
    expect(
      tester.widget<M3FeedbackPill>(pillFor('تعذّر تحميل الحلقة')).type,
      ToastType.error,
    );
    final original = tester.element(pillFor('جاري فحص السيرفرات: 0/3'));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    service.updateProgress(progress, message: 'جاري فحص السيرفرات: 2/3');
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('تم نسخ العنوان'), findsNothing);
    expect(find.text('تعذّر تحميل الحلقة'), findsOneWidget);
    expect(tester.element(pillFor('جاري فحص السيرفرات: 2/3')), same(original));
    await tester.tap(find.text('جاري فحص السيرفرات: 2/3'));
    await tester.pump(const Duration(seconds: 30));
    expect(find.text('تعذّر تحميل الحلقة'), findsNothing);
    expect(find.text('جاري فحص السيرفرات: 2/3'), findsOneWidget);

    service.dismissToast(progress);
    service.updateProgress(progress, message: 'جاري فحص السيرفرات: 3/3');
    await tester.pump();
    expect(find.byType(M3FeedbackPill), findsNothing);
  });

  testWidgets('accessible navigation keeps a readable, usable retry action', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(300, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final service = NotificationService();
    addTearDown(service.dispose);
    await _mountOverlay(tester, service, accessible: true);
    var retries = 0;
    service.showToast(
      title: 'تعذّر تحميل الحلقة',
      message: 'تعذّر جلب معلومات الحلقة. أعد المحاولة بعد التحقق من الاتصال.',
      type: ToastType.error,
      actionLabel: 'إعادة المحاولة',
      onAction: () => retries++,
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));

    final action = find.widgetWithText(TextButton, 'إعادة المحاولة');
    expect(action, findsOneWidget);
    expect(tester.getSize(action).height, greaterThanOrEqualTo(44));
    expect(tester.takeException(), isNull);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.liveRegion == true,
      ),
      findsOneWidget,
    );

    await tester.tap(action);
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(retries, 1);
    expect(find.byType(M3FeedbackPill), findsNothing);
  });

  testWidgets(
    'active progress retains its slot when other toasts fill the stack',
    (tester) async {
      final service = NotificationService();
      addTearDown(service.dispose);
      final id = service.showProgress('Checking');
      for (var i = 0; i < NotificationService.maxToasts; i++) {
        service.showSuccess('Other $i');
      }
      expect(service.toasts, hasLength(NotificationService.maxToasts));
      expect(service.toasts.first.id, id);
      service.dismissToast(id);
      expect(
        service.toasts.every((item) => item.type != ToastType.progress),
        isTrue,
      );
      service.clearToasts();
    },
  );

  testWidgets('a progress pill respects reduced motion', (tester) async {
    final service = NotificationService();
    addTearDown(service.dispose);
    await _mountOverlay(tester, service, reduceMotion: true);
    final progress = service.showProgress('Checking');
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.sync_rounded), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    service.dismissToast(progress);
    await tester.pump();
  });

  testWidgets('short viewports keep the latest large-text action reachable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(300, 225);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final service = NotificationService();
    addTearDown(service.dispose);
    await _mountOverlay(tester, service, accessible: true);
    final called = <int>[];
    for (var i = 0; i < NotificationService.maxToasts; i++) {
      service.showToast(
        title: 'تعذّر تحميل الحلقة $i',
        message:
            'تعذّر جلب معلومات الحلقة. أعد المحاولة بعد التحقق من الاتصال.',
        type: ToastType.error,
        actionLabel: 'إعادة المحاولة $i',
        onAction: () => called.add(i),
      );
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final latest = find.widgetWithText(TextButton, 'إعادة المحاولة 3');
    expect(latest.hitTestable(), findsOneWidget);
    await tester.tap(latest);
    await tester.pumpAndSettle();
    expect(called, [3]);
    service.clearToasts();
    await tester.pump();
  });
}

Future<void> _mountOverlay(
  WidgetTester tester,
  NotificationService notifications, {
  bool accessible = false,
  bool reduceMotion = false,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        notificationServiceProvider.overrideWithValue(notifications),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            accessibleNavigation: accessible,
            disableAnimations: reduceMotion,
            textScaler: accessible
                ? const TextScaler.linear(2)
                : TextScaler.noScaling,
          ),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: M3ToastOverlay(child: child!),
          ),
        ),
        home: const Scaffold(body: Text('Episodes')),
      ),
    ),
  );
  await tester.pumpAndSettle();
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
