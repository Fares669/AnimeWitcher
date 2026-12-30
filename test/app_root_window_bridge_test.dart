// The app still uses the supported legacy bridge for its title bar and tray.
// ignore_for_file: deprecated_member_use
import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/providers/update_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_transport_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/main.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:window_manager/legacy.dart';
import 'package:window_manager/window_manager.dart'
    show
        ListenerId,
        OffsetToNative,
        SizeToNative,
        Window,
        WindowEvent,
        WindowEnteredFullScreenEvent,
        WindowExitedFullScreenEvent,
        WindowFocusedEvent,
        WindowMaximizedEvent,
        WindowMovedEvent,
        WindowResizedEvent,
        WindowRestoredEvent;

import 'core/services/download_v2/download_v2_test_support.dart';
import 'support/memory_storage_service.dart';

const _retired = bool.fromEnvironment(
  'AW_ROOT_WINDOW_LISTENER_RETIRED',
  defaultValue: true,
);

class _Storage extends MemoryStorageService {
  @override
  String getLanguage() => 'ar';
}

class _Account extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

class _Gateway extends Fake implements BackgroundDownloaderGateway {
  @override
  Future<void> initialize() async {}

  @override
  Future<List<DownloadTransportHandle>> rehydrate() async => [];
}

// Substitute only the native window boundary. The real pinned 0.7.2
// window_manager legacy bridge performs registration, reads its native
// state and dispatches every event to its actual registered consumers.
class _NativeWindow extends Window {
  _NativeWindow() : super.borrowed(0);

  final callbacks = <ListenerId, FutureOr<void> Function(WindowEvent)>{};
  int registrations = 0;
  int removals = 0;
  int deliveries = 0;
  int stateReads = 0;
  bool maximized = false;
  bool minimized = false;
  bool fullscreen = false;

  @override
  int get id => 42;

  @override
  bool get isMaximized {
    stateReads++;
    return maximized;
  }

  @override
  bool get isMinimized {
    stateReads++;
    return minimized;
  }

  @override
  bool get isFullScreen {
    stateReads++;
    return fullscreen;
  }

  @override
  ListenerId addListener(FutureOr<void> Function(WindowEvent) callback) {
    final id = ++registrations;
    callbacks[id] = callback;
    return id;
  }

  @override
  bool removeListener(ListenerId listenerId) {
    if (callbacks.remove(listenerId) == null) return false;
    removals++;
    return true;
  }

  Future<void> emit(WindowEvent event) async {
    for (final callback in callbacks.values.toList(growable: false)) {
      deliveries++;
      await callback(event);
    }
  }
}

class _RealConsumer with WindowListener {
  final names = <String>[];
  final actions = <String>[];

  @override
  void onWindowEvent(String eventName) => names.add(eventName);
  @override
  void onWindowUnmaximize() => actions.add(kWindowEventUnmaximize);
  @override
  void onWindowLeaveFullScreen() => actions.add(kWindowEventLeaveFullScreen);
  @override
  void onWindowResize() => actions.add(kWindowEventResize);
  @override
  void onWindowResized() => actions.add(kWindowEventResized);
  @override
  void onWindowMove() => actions.add(kWindowEventMove);
  @override
  void onWindowMoved() => actions.add(kWindowEventMoved);
  @override
  void onWindowFocus() => actions.add(kWindowEventFocus);
}

void main() {
  testWidgets(
    'root without a window consumer does not wire the native event bridge',
    (tester) async {
      // The paired stock recipe enables only its two root-listener guards
      // under this desktop test override. All other OS rules stay intact.
      final originalPlatform = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = originalPlatform);
      final window = _NativeWindow();
      final consumer = _RealConsumer();
      final manager = DownloadManagerV2(
        store: InMemoryLogicalDownloadStoreV2(),
        gateway: _Gateway(),
        sourceResolver: StaticSourceResolverV2(),
      );
      addTearDown(manager.dispose);
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const Scaffold(body: Text('Window root')),
          ),
        ],
      );
      addTearDown(router.dispose);
      expect(windowManager.listeners, isEmpty);
      expect(await windowManager.isPreventClose(), isFalse);
      windowManager.debugBindWindow(window);

      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              storageServiceProvider.overrideWithValue(_Storage()),
              appRouterProvider.overrideWith((_) => router),
              animeWitcherAccountControllerProvider.overrideWith(_Account.new),
              deviceProfileProvider.overrideWith(
                (_) async => const DeviceProfile(isDesktopOS: true),
              ),
              downloadManagerV2Provider.overrideWithValue(manager),
              updateControllerProvider.overrideWithBuild(
                (_, _) => UpdateInitial(),
              ),
              generalSettingsProvider.overrideWithBuild(
                (_, _) => const GeneralSettings(),
              ),
            ],
            child: const MyApp(),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Window root'), findsOneWidget);
        expect(find.byType(CustomTitleBar), findsNothing);
        final root = tester.state(find.byType(MyApp));
        final rootRegistrations = window.registrations;
        final rootReads = window.stateReads;
        expect(windowManager.listeners.contains(root), !_retired);
        expect(rootRegistrations, _retired ? 0 : 1);
        expect(rootReads, _retired ? 0 : 3);

        for (var i = 0; i < 60; i++) {
          await window.emit(
            WindowResizedEvent(
              windowId: window.id,
              newSize: Size(1200 + i.toDouble(), 800).toNative(),
            ),
          );
          await window.emit(
            WindowMovedEvent(
              windowId: window.id,
              newPosition: Offset(10 + i.toDouble(), 20).toNative(),
            ),
          );
        }
        final idleDeliveries = window.deliveries;
        expect(idleDeliveries, _retired ? 0 : 120);

        // Window state may have changed in the absence of consumers. The
        // legacy bridge samples fresh maximize/minimize/fullscreen state
        // when the first real listener arrives, so restore and leave-full-
        // screen remain correctly classified.
        window.maximized = true;
        await window.emit(WindowMaximizedEvent(windowId: window.id));
        window.fullscreen = true;
        await window.emit(WindowEnteredFullScreenEvent(windowId: window.id));
        windowManager.addListener(consumer);
        expect(window.callbacks, hasLength(1));
        expect(window.registrations, 1);
        expect(window.stateReads, 3);
        expect(await windowManager.isPreventClose(), isFalse);

        final beforeLive = window.deliveries;
        window.maximized = false;
        await window.emit(WindowRestoredEvent(windowId: window.id));
        window.fullscreen = false;
        await window.emit(WindowExitedFullScreenEvent(windowId: window.id));
        await window.emit(
          WindowResizedEvent(
            windowId: window.id,
            newSize: const Size(1000, 800).toNative(),
          ),
        );
        await window.emit(
          WindowMovedEvent(
            windowId: window.id,
            newPosition: const Offset(10, 20).toNative(),
          ),
        );
        await window.emit(WindowFocusedEvent(windowId: window.id));
        expect(window.deliveries - beforeLive, 5);
        final exact = [
          kWindowEventUnmaximize,
          kWindowEventLeaveFullScreen,
          kWindowEventResize,
          kWindowEventResized,
          kWindowEventMove,
          kWindowEventMoved,
          kWindowEventFocus,
        ];
        expect(consumer.names, exact);
        expect(consumer.actions, exact);

        // Prevent-close remains an independent native event owner even
        // after the real listener leaves, just as the tray relies on it.
        await windowManager.setPreventClose(true);
        windowManager.removeListener(consumer);
        expect(await windowManager.isPreventClose(), isTrue);
        expect(window.callbacks, hasLength(1));
        final beforeProtected = window.deliveries;
        await window.emit(WindowFocusedEvent(windowId: window.id));
        expect(window.deliveries - beforeProtected, 1);
        expect(consumer.names, exact);
        await windowManager.setPreventClose(false);
        expect(await windowManager.isPreventClose(), isFalse);
        expect(window.callbacks, hasLength(_retired ? 0 : 1));
        expect(tester.state(find.byType(MyApp)), same(root));
        expect(find.text('Window root'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        // MyApp's pre-existing five-second startup update delay must finish
        // after unmount, without launching an update on a stale route.
        await tester.pump(const Duration(seconds: 5));
        expect(windowManager.listeners, isEmpty);
        expect(window.callbacks, isEmpty);
        expect(window.registrations, 1);
        expect(window.removals, 1);
        final afterDispose = window.deliveries;
        await window.emit(WindowFocusedEvent(windowId: window.id));
        expect(window.deliveries, afterDispose);
        expect(tester.takeException(), isNull);
        debugPrintSynchronously(
          'ROOT_WINDOW_BRIDGE registrations=$rootRegistrations '
          'stateReads=$rootReads idle120=$idleDeliveries '
          'consumerDeliveries=5 closeOwner=1',
        );
      } finally {
        // Don't let a failing stock/candidate assertion leave a singleton
        // listener wired to a disposed test or a real native window.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 5));
        if (windowManager.listeners.contains(consumer)) {
          windowManager.removeListener(consumer);
        }
        await windowManager.setPreventClose(false);
        windowManager.debugBindWindow(null);
        debugDefaultTargetPlatformOverride = originalPlatform;
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
}
