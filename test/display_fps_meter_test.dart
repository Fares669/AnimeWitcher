import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/providers/display_fps_provider.dart';
import 'package:animewitcher/core/providers/update_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:animewitcher/core/utils/window_controls_inset.dart';
import 'package:animewitcher/features/player/presentation/widgets/episode_watch_page.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/main.dart';
import 'package:animewitcher/shared/widgets/app_fps_meter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'core/services/download_v2/download_v2_test_support.dart';
import 'support/arabic_surface_capture.dart';
import 'support/memory_storage_service.dart';

const _badge = ValueKey('app-fps-badge');
const _row = ValueKey('settings-display-fps');
const _capture = ValueKey('display-fps-fixture');
const _player = ValueKey('routed-player-surface');

class _Storage extends MemoryStorageService {
  var fail = false;

  @override
  Future<void> setString(String key, String? value) async {
    if (fail && key == DisplayFps.storageKey) throw StateError('disk');
    await super.setString(key, value);
  }

  @override
  String getLanguage() => 'ar';
}

class _Session extends AnimeWitcherAccountController {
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

ProviderContainer _prefs(StorageService storage) => ProviderContainer(
  overrides: [storageServiceProvider.overrideWithValue(storage)],
);

Widget _shell(ProviderContainer prefs, {Locale locale = const Locale('en')}) =>
    UncontrolledProviderScope(
      container: prefs,
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createLightTheme(null),
        builder: (_, child) => AppFpsLayer(child: child!),
        home: const Scaffold(body: SizedBox.expand()),
      ),
    );

Future<void> _uiFrames(WidgetTester t, int count, int gapUs) async {
  for (var i = 0; i < count; ++i) {
    // The test simulates application-driven frames. The enabled FPS meter
    // must not request the next one itself.
    t.binding.scheduleFrame();
    await t.pump(Duration(microseconds: gapUs));
    expect(t.binding.hasScheduledFrame, isFalse);
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadArabicSurfaceFonts);

  test(
    'display setting defaults off and survives closing and reopening Hive',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'display-fps-test-',
      );
      Hive.init(directory.path);
      try {
        Future<bool> readOrSave([bool? save]) async {
          final box = await Hive.openBox<dynamic>('display_fps_test');
          final prefs = _prefs(StorageService()..debugBindSettingsBox(box));
          try {
            if (save != null) {
              await prefs.read(displayFpsProvider.notifier).setEnabled(save);
            }
            final bool enabled = prefs.read(displayFpsProvider);
            return enabled;
          } finally {
            prefs.dispose();
            await box.close();
          }
        }

        expect(await readOrSave(), isFalse);
        expect(await readOrSave(true), isTrue);
        expect(await readOrSave(), isTrue);
        expect(await readOrSave(false), isFalse);
        expect(await readOrSave(), isFalse);
      } finally {
        await Hive.close();
        await directory.delete(recursive: true);
      }
    },
  );

  testWidgets(
    'reports live UI cadence in the same frame and clears once at idle',
    (t) async {
      final prefs = _prefs(_Storage());
      addTearDown(prefs.dispose);
      await t.pumpWidget(_shell(prefs));
      await t.pumpAndSettle();
      expect(find.byKey(_badge), findsNothing);
      expect(binding.transientCallbackCount, 0);
      final setting = prefs.read(displayFpsProvider.notifier);
      await setting.setEnabled(true);
      await t.pumpAndSettle();
      expect(find.text('– FPS'), findsOneWidget);
      expect(binding.hasScheduledFrame, isFalse);
      expect(binding.transientCallbackCount, 1);

      await _uiFrames(t, 3, 16667);
      expect(find.text('60 FPS'), findsOneWidget);
      await _uiFrames(t, 1, 33333);
      expect(find.text('60 FPS'), findsNothing);
      await _uiFrames(t, 5, 33333);
      expect(find.text('30 FPS'), findsOneWidget);
      await _uiFrames(t, 1, 16667);
      expect(find.text('33 FPS'), findsOneWidget);
      await _uiFrames(t, 5, 16667);
      expect(find.text('60 FPS'), findsOneWidget);

      // Texture-only or compositor timing reports do not supply UI ticks.
      var oldTimingObserverCalls = 0;
      void otherObserver(List<ui.FrameTiming> _) => ++oldTimingObserverCalls;
      binding.addTimingsCallback(otherObserver);
      t.platformDispatcher.onReportTimings!([
        ui.FrameTiming(
          vsyncStart: 0,
          buildStart: 1,
          buildFinish: 1,
          rasterStart: 2,
          rasterFinish: 3,
          rasterFinishWallTime: 3,
          frameNumber: 9999,
        ),
      ]);
      binding.removeTimingsCallback(otherObserver);
      expect(oldTimingObserverCalls, 1);
      expect(find.text('60 FPS'), findsOneWidget);
      expect(binding.hasScheduledFrame, isFalse);

      // A late first application frame does not turn a previous burst's idle
      // gap into a fake 30 FPS reading. One frame isn't a new sample yet.
      await _uiFrames(t, 1, 270000);
      expect(find.text('– FPS'), findsOneWidget);
      await _uiFrames(t, 2, 16667);
      expect(find.text('60 FPS'), findsOneWidget);

      await t.pump(const Duration(milliseconds: 349));
      expect(find.text('60 FPS'), findsOneWidget);
      expect(binding.hasScheduledFrame, isFalse);
      await t.pump(const Duration(milliseconds: 1));
      expect(find.text('– FPS'), findsOneWidget);
      expect(binding.hasScheduledFrame, isFalse);
      // Check immediately so a later gap could not conceal a self-count
      // by resetting the sample window.
      await _uiFrames(t, 2, 16667);
      expect(find.text('– FPS'), findsOneWidget);
      await _uiFrames(t, 1, 16667);
      expect(find.text('60 FPS'), findsOneWidget);
      await _uiFrames(t, 6, 8333);
      expect(find.text('120 FPS'), findsOneWidget);
      await t.pump(const Duration(seconds: 4));
      expect(find.text('– FPS'), findsOneWidget);
      expect(binding.hasScheduledFrame, isFalse);
      await t.pump(const Duration(seconds: 4));
      expect(binding.hasScheduledFrame, isFalse);

      await t.pumpWidget(const SizedBox.shrink());
      expect(binding.transientCallbackCount, 0);
    },
  );

  testWidgets(
    'pause, disable and re-enable cancel pending work and discard old frames',
    (t) async {
      final prefs = _prefs(_Storage()..settings[DisplayFps.storageKey] = 'on');
      addTearDown(prefs.dispose);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpWidget(_shell(prefs));
      await t.pumpAndSettle();
      await _uiFrames(t, 3, 25000);
      expect(find.text('40 FPS'), findsOneWidget);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(binding.transientCallbackCount, 0);
      await t.pump(const Duration(seconds: 3));
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(binding.transientCallbackCount, 1);
      expect(find.text('– FPS'), findsOneWidget);
      await _uiFrames(t, 3, 25000);
      expect(find.text('40 FPS'), findsOneWidget);

      final setting = prefs.read(displayFpsProvider.notifier);
      await setting.setEnabled(false);
      await t.pumpAndSettle();
      expect(find.byKey(_badge), findsNothing);
      expect(binding.transientCallbackCount, 0);
      await t.pump(const Duration(seconds: 3));
      expect(binding.hasScheduledFrame, isFalse);
      await setting.setEnabled(true);
      await t.pumpAndSettle();
      expect(find.text('– FPS'), findsOneWidget);
      expect(binding.transientCallbackCount, 1);
      await t.pumpWidget(const SizedBox.shrink());
      expect(binding.transientCallbackCount, 0);
    },
  );

  testWidgets(
    'Settings writes and errors, fullscreen and Back keep one non-blocking meter',
    (t) async {
      const size = Size(430, 932);
      const insets = FakeViewPadding(top: 47, right: 12, bottom: 34);
      t.view
        ..devicePixelRatio = 1
        ..physicalSize = size
        ..viewPadding = insets
        ..padding = insets;
      addTearDown(t.view.reset);
      final storage = _Storage()
        ..settings[AppThemeStyleNotifier.storageKey] = 'ocean';
      final expanded = ValueNotifier(false);
      addTearDown(expanded.dispose);
      final manager = DownloadManagerV2(
        store: InMemoryLogicalDownloadStoreV2(),
        gateway: _Gateway(),
        sourceResolver: StaticSourceResolverV2(),
      );
      addTearDown(manager.dispose);
      var taps = 0;
      var drags = 0;
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const Scaffold(body: Text('Fixture Home')),
          ),
          GoRoute(
            path: '/settings',
            builder: (_, _) => Consumer(
              builder: (context, ref, _) => Scaffold(
                body: SafeArea(
                  child: ListView(
                    children: [
                      SettingsScreen.buildSection(
                        context,
                        ref,
                        SettingsSection.general,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          GoRoute(
            path: '/watch',
            builder: (_, _) => ValueListenableBuilder<bool>(
              valueListenable: expanded,
              builder: (_, full, _) => EpisodeWatchPage(
                item: MultimediaItem(
                  title: 'ما وراء الأفق',
                  url: 'fixture',
                  posterUrl: '',
                ),
                episodes: const [],
                current: null,
                expanded: full,
                player: GestureDetector(
                  key: _player,
                  behavior: HitTestBehavior.opaque,
                  onTap: () => taps++,
                  onHorizontalDragEnd: (_) => drags++,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Image.asset(
                        'assets/images/anime4k_sample.jpg',
                        fit: BoxFit.cover,
                      ),
                      Positioned(
                        bottom: 12,
                        right: 12,
                        child: IconButton.filledTonal(
                          key: const ValueKey('fixture-fullscreen'),
                          icon: Icon(
                            full ? Icons.fullscreen_exit : Icons.fullscreen,
                          ),
                          onPressed: () => expanded.value = !full,
                        ),
                      ),
                    ],
                  ),
                ),
                onPlay: (_) {},
              ),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            appRouterProvider.overrideWith((_) => router),
            animeWitcherAccountControllerProvider.overrideWith(_Session.new),
            downloadManagerV2Provider.overrideWithValue(manager),
            updateControllerProvider.overrideWithBuild(
              (_, _) => UpdateInitial(),
            ),
            deviceProfileProvider.overrideWith(
              (_) async => const DeviceProfile(),
            ),
            activeProviderProvider.overrideWithValue(null),
            extensionManagerProvider.overrideWithBuild((_, _) => []),
          ],
          child: const RepaintBoundary(key: _capture, child: MyApp()),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byKey(_badge), findsNothing);
      final shell = t.widget<MaterialApp>(find.byType(MaterialApp));
      unawaited(router.push<void>('/settings'));
      await t.pumpAndSettle();
      final row = find.byKey(_row);
      final flip = find.descendant(of: row, matching: find.byType(Switch));
      await t.ensureVisible(row);
      await t.pumpAndSettle();
      expect(t.widget<Switch>(flip).value, isFalse);
      expect(t.getSemantics(flip).label, contains('عداد الإطارات'));

      storage.fail = true;
      await t.tap(flip);
      await t.pumpAndSettle();
      expect(find.text('تعذّر الحفظ. حاول مرة أخرى.'), findsOneWidget);
      expect(find.byKey(_badge), findsNothing);
      expect(binding.transientCallbackCount, 0);
      storage.fail = false;
      await t.tap(flip);
      await t.pumpAndSettle();
      expect(storage.getString(DisplayFps.storageKey), 'on');
      expect(t.widget<MaterialApp>(find.byType(MaterialApp)), same(shell));
      final badge = find.byKey(_badge);
      final identity = t.element(badge);
      final chip = t.getRect(badge);
      expect(chip.top, 53);
      expect(chip.right, size.width - 20);
      expect(binding.transientCallbackCount, 1);
      await captureArabicSurface(t, _capture, 'settings-fps-ar');

      router.pop();
      await t.pumpAndSettle();
      unawaited(router.push<void>('/watch'));
      await t.pumpAndSettle();
      expect(t.element(badge), same(identity));
      await t.tap(find.byKey(const ValueKey('fixture-fullscreen')));
      await t.pumpAndSettle();
      expect(t.getRect(find.byKey(_player)), Offset.zero & size);
      expect(find.byKey(_badge), findsOneWidget);
      expect(t.element(badge), same(identity));
      expect(t.getRect(badge).topRight, chip.topRight);
      await t.tapAt(chip.center);
      await t.dragFrom(chip.center, const Offset(-110, 0));
      await t.pump();
      expect((taps, drags), (1, 1));

      const landscape = Size(932, 430);
      const cutout = FakeViewPadding(left: 44, right: 44, bottom: 20);
      t.view
        ..physicalSize = landscape
        ..viewPadding = cutout
        ..padding = cutout;
      await t.pumpAndSettle();
      expect(t.getRect(badge).topRight, const Offset(880, 6));
      await _uiFrames(t, 7, 16667);
      expect(find.text('60 FPS'), findsOneWidget);
      await captureArabicSurface(t, _capture, 'fullscreen-fps-ar');

      router.pop();
      await t.pumpAndSettle();
      expect(find.text('Fixture Home'), findsOneWidget);
      expect(t.element(badge), same(identity));
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(seconds: 5));
      expect(binding.transientCallbackCount, 0);
    },
  );

  testWidgets('LTR large text leaves room for desktop caption controls', (
    t,
  ) async {
    debugWindowControlsInsetOverride = 128;
    addTearDown(() => debugWindowControlsInsetOverride = null);
    t.view
      ..physicalSize = const Size(900, 600)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final prefs = _prefs(_Storage()..settings[DisplayFps.storageKey] = 'on');
    addTearDown(prefs.dispose);
    await t.pumpWidget(_shell(prefs));
    await t.pumpAndSettle();
    final rect = t.getRect(find.byKey(_badge));
    expect(rect.top, 62);
    expect(rect.right, 892);
    expect(t.getSemantics(find.byKey(_badge)).label, 'Flutter UI frame rate');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });
}
