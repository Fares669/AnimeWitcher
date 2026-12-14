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

class _TimingFrameData implements ui.FrameData {
  const _TimingFrameData(this.frameNumber);

  @override
  final int frameNumber;
}

class _TimingDispatcher extends TestPlatformDispatcher {
  _TimingDispatcher()
    : super(platformDispatcher: ui.PlatformDispatcher.instance);

  int currentFrame = -1;
  int _lastAssigned = 0;

  // Sparse IDs are intentional: missed IDs aren't reported Flutter renders.
  int reserveFrame() => _lastAssigned += 5;

  @override
  ui.FrameData get frameData => _TimingFrameData(currentFrame);
}

class _TimingBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  late final _TimingDispatcher platformDispatcher = _TimingDispatcher();

  final timingCallbacks = <ui.TimingsCallback>[];

  @override
  void handleDrawFrame() {
    // The engine updates FrameData after onBeginFrame, before onDrawFrame.
    platformDispatcher.currentFrame = platformDispatcher.reserveFrame();
    super.handleDrawFrame();
  }

  @override
  void addTimingsCallback(ui.TimingsCallback callback) {
    super.addTimingsCallback(callback);
    timingCallbacks.add(callback);
  }

  @override
  void removeTimingsCallback(ui.TimingsCallback callback) {
    super.removeTimingsCallback(callback);
    timingCallbacks.remove(callback);
  }
}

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

ui.FrameTiming _timing(int start, int end, int number, {bool uiBuilt = true}) =>
    ui.FrameTiming(
      vsyncStart: start - 100,
      buildStart: start,
      buildFinish: uiBuilt ? start + 1400 : start,
      rasterStart: start + 1600,
      rasterFinish: end,
      rasterFinishWallTime: end,
      frameNumber: number,
    );

int _rawNow(WidgetTester t) =>
    t.binding.currentSystemFrameTimeStamp.inMicroseconds;

_TimingDispatcher _dispatcher(WidgetTester t) =>
    t.platformDispatcher as _TimingDispatcher;

List<int> _report(
  WidgetTester t,
  List<int> starts, {
  List<int>? ends,
  List<int>? frameNumbers,
  bool uiBuilt = true,
}) {
  final dispatcher = _dispatcher(t);
  final numbers =
      frameNumbers ??
      List.generate(starts.length, (_) => dispatcher.reserveFrame());
  if (uiBuilt) {
    for (final number in numbers) {
      if (number > dispatcher.currentFrame) dispatcher.currentFrame = number;
    }
  }
  dispatcher.onReportTimings!([
    for (var i = 0; i < starts.length; ++i)
      _timing(
        starts[i],
        ends?[i] ?? starts[i] + 3100,
        numbers[i],
        uiBuilt: uiBuilt,
      ),
  ]);
  return numbers;
}

void main() {
  final binding = _TimingBinding();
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
    'counts engine frames, caps updates, excludes its own redraw and rests idle',
    (t) async {
      final prefs = _prefs(_Storage());
      addTearDown(prefs.dispose);
      final baseline = binding.timingCallbacks.length;
      await t.pumpWidget(_shell(prefs));
      await t.pumpAndSettle();
      expect(binding.timingCallbacks.length, baseline);
      expect(find.byKey(_badge), findsNothing);
      final setting = prefs.read(displayFpsProvider.notifier);
      await setting.setEnabled(true);
      await t.pumpAndSettle();
      expect(binding.timingCallbacks.length, baseline + 1);
      expect(find.text('– FPS'), findsOneWidget);
      expect(binding.hasScheduledFrame, isFalse);

      final begin = _rawNow(t) + 20000;
      // UI submissions are 15 ms apart but the raster thread completes
      // frames every 20 ms. Count completions and ignore a duplicate report.
      final submitted = List.generate(4, (_) => _dispatcher(t).reserveFrame());
      _report(
        t,
        [begin, begin + 15000, begin + 15000, begin + 30000, begin + 45000],
        frameNumbers: [
          submitted[0],
          submitted[1],
          submitted[1],
          submitted[2],
          submitted[3],
        ],
        ends: [
          begin + 3100,
          begin + 23100,
          begin + 23100,
          begin + 43100,
          begin + 63100,
        ],
      );
      await t.pump(const Duration(milliseconds: 700));
      expect(find.text('50 FPS'), findsOneWidget);
      final badgeOnly = _rawNow(t);
      final badgeNumber = _dispatcher(t).currentFrame;
      expect(binding.transientCallbackCount, 0);
      await t.pump(const Duration(milliseconds: 301));

      // The raw begin-frame value is the engine's target timestamp, not its
      // separately measured buildStart. Associate the badge frame by ID.
      // With only two real UI frames there cannot be a new 30 FPS reading.
      _report(
        t,
        [badgeOnly - 2400, badgeOnly + 30933, badgeOnly + 64266],
        frameNumbers: [
          badgeNumber,
          _dispatcher(t).reserveFrame(),
          _dispatcher(t).reserveFrame(),
        ],
      );
      expect(binding.hasScheduledFrame, isFalse);
      expect(find.text('50 FPS'), findsOneWidget);
      _report(t, [badgeOnly + 97599]);
      await t.pump();
      expect(find.text('30 FPS'), findsOneWidget);

      // Different real timings in the same display interval do not repaint.
      _report(t, [
        badgeOnly + 700000,
        badgeOnly + 720000,
        badgeOnly + 740000,
        badgeOnly + 760000,
      ]);
      expect(binding.hasScheduledFrame, isFalse);
      expect(find.text('30 FPS'), findsOneWidget);
      await t.pump(const Duration(seconds: 2));
      expect(find.text('– FPS'), findsOneWidget);
      final idleFrame = _rawNow(t);
      _report(
        t,
        [idleFrame - 2400],
        frameNumbers: [_dispatcher(t).currentFrame],
      );
      // Reusing the last layer tree to update an external texture alone
      // does not measure new Flutter UI frames.
      _report(t, [
        idleFrame + 20000,
        idleFrame + 40000,
        idleFrame + 60000,
        idleFrame + 80000,
      ], uiBuilt: false);
      await t.pump(const Duration(seconds: 4));
      expect(find.text('– FPS'), findsOneWidget);
      expect(binding.hasScheduledFrame, isFalse);
      expect(binding.transientCallbackCount, 0);
      await t.pumpWidget(const SizedBox.shrink());
      expect(binding.timingCallbacks.length, baseline);
    },
  );

  testWidgets(
    'pause, disable and re-enable cancel pending work and discard old frames',
    (t) async {
      final prefs = _prefs(_Storage()..settings[DisplayFps.storageKey] = 'on');
      addTearDown(prefs.dispose);
      final baseline = binding.timingCallbacks.length;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpWidget(_shell(prefs));
      await t.pumpAndSettle();
      var start = _rawNow(t) + 10000;
      final old = [start, start + 20000, start + 40000, start + 60000];
      final oldIds = _report(t, old);
      expect(binding.hasScheduledFrame, isTrue);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(binding.timingCallbacks.length, baseline);
      expect(binding.transientCallbackCount, 0);
      await t.pump(const Duration(seconds: 3));
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(binding.timingCallbacks.length, baseline + 1);
      _report(t, old, frameNumbers: oldIds);
      await t.pump();
      expect(find.text('– FPS'), findsOneWidget);
      expect(binding.hasScheduledFrame, isFalse);

      start = _rawNow(t) + 10000;
      _report(t, [start, start + 25000, start + 50000, start + 75000]);
      await t.pump(const Duration(milliseconds: 100));
      expect(find.text('40 FPS'), findsOneWidget);
      final setting = prefs.read(displayFpsProvider.notifier);
      await setting.setEnabled(false);
      await t.pumpAndSettle();
      expect(find.byKey(_badge), findsNothing);
      expect(binding.timingCallbacks.length, baseline);
      await t.pump(const Duration(seconds: 3));
      expect(binding.hasScheduledFrame, isFalse);
      await setting.setEnabled(true);
      await t.pumpAndSettle();
      expect(find.text('– FPS'), findsOneWidget);
      expect(binding.timingCallbacks.length, baseline + 1);
      await t.pumpWidget(const SizedBox.shrink());
      expect(binding.timingCallbacks.length, baseline);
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
      final baseline = binding.timingCallbacks.length;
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
      expect(binding.timingCallbacks.length, baseline);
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
      expect(binding.timingCallbacks.length, baseline + 1);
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
      final start = _rawNow(t) + 20000;
      _report(t, [start, start + 16667, start + 33334, start + 50001]);
      await t.pump(const Duration(milliseconds: 100));
      expect(find.text('60 FPS'), findsOneWidget);
      await captureArabicSurface(t, _capture, 'fullscreen-fps-ar');

      router.pop();
      await t.pumpAndSettle();
      expect(find.text('Fixture Home'), findsOneWidget);
      expect(t.element(badge), same(identity));
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(seconds: 5));
      expect(binding.timingCallbacks.length, baseline);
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
    expect(t.getSemantics(find.byKey(_badge)).label, 'App rendering rate');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });
}
