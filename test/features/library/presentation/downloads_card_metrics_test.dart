import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_session_summary_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/download_progress_data.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_screen.dart';
import 'package:animewitcher/features/library/presentation/widgets/downloads_tab.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';

const _parkMetrics = bool.fromEnvironment(
  'AW_DOWNLOAD_METRICS_PARK',
  defaultValue: true,
);

final class _MetricsWakeups {
  int fired = 0;

  Future<void> watch(Future<void> Function() action) => runZoned(
    action,
    zoneSpecification: ZoneSpecification(
      createPeriodicTimer: (self, parent, zone, period, callback) {
        final stack = StackTrace.current.toString();
        final cardTimer =
            stack.contains('_DownloadItemTileState._syncMetricsTimer') ||
            stack.contains('_DownloadItemTileState._syncMetricsThrottle');
        if (!cardTimer || period != const Duration(seconds: 1)) {
          return parent.createPeriodicTimer(zone, period, callback);
        }
        return parent.createPeriodicTimer(zone, period, (timer) {
          fired++;
          callback(timer);
        });
      },
    ),
  );
}

const _captureKey = ValueKey<String>('downloads-metrics-capture');
const _runningId = 'preview-running';
const _runningLogical = 'preview-running-logical';
const _pausedId = 'preview-paused';
const _pausedLogical = 'preview-paused-logical';
const _queuedId = 'preview-queued';
const _queuedLogical = 'preview-queued-logical';

final class _FixtureQueue extends DownloadsNotifier {
  _FixtureQueue(this._rows);
  final List<DownloadItem> _rows;

  @override
  Future<List<DownloadItem>> build() async => _rows;
}

DownloadItem _videoItem({
  required String taskId,
  required String logicalId,
  required String title,
  required int episodeNumber,
  bool isFinal = false,
  required TaskStatus status,
  required double progress,
  required int totalBytes,
  required int activeConnections,
  required int timestamp,
}) {
  return DownloadItem(
    task: DownloadTaskPresentation(
      taskId: taskId,
      url: 'https://downloads.invalid/$taskId.mp4',
      filename: '$taskId.mp4',
      metaData: logicalId,
    ),
    item: MultimediaItem(
      title: title,
      url: 'fixture:$taskId',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
    ),
    episode: Episode(
      name: '',
      url: 'fixture:$taskId/ep-$episodeNumber',
      episode: episodeNumber,
      isFinal: isFinal,
    ),
    logicalId: logicalId,
    status: status,
    progress: progress,
    totalBytes: totalBytes,
    activeConnections: activeConnections,
    timestamp: timestamp,
  );
}

void main() {
  setUpAll(loadArabicSurfaceFonts);

  test('formats download speed and remaining time compactly', () {
    expect(formatDownloadSpeed(-1), '--');
    expect(formatDownloadSpeed(0), '0 KB/s');
    expect(formatDownloadSpeed(497000), '497 KB/s');
    expect(formatDownloadSpeed(1840000), '1.8 MB/s');

    expect(formatDownloadRemainingTime(Duration.zero, english: false), '--');
    expect(
      formatDownloadRemainingTime(const Duration(seconds: 42), english: false),
      '42 ث',
    );
    expect(
      formatDownloadRemainingTime(
        const Duration(minutes: 3, seconds: 52),
        english: false,
      ),
      '3 د 52 ث',
    );
    expect(
      formatDownloadRemainingTime(
        const Duration(hours: 1, minutes: 5),
        english: false,
      ),
      '1 س 5 د',
    );
    expect(
      formatDownloadRemainingTime(
        const Duration(minutes: 3, seconds: 52),
        english: true,
      ),
      '3m 52s',
    );
  });

  testWidgets(
    'active card aligns speed and ETA below downloaded bytes and percent, hides on paused/queued, and omits header strip',
    (t) async {
      final previousSummary = downloadSessionSummaryNotifier.value;
      addTearDown(
        () => downloadSessionSummaryNotifier.value = previousSummary,
      );
      downloadSessionSummaryNotifier.value = const DownloadSessionSummaryV2(
        currentIndex: 1,
        batchTotal: 3,
        totalSpeedBytesPerSecond: 1800000,
      );

      final rows = [
        _videoItem(
          taskId: _runningId,
          logicalId: _runningLogical,
          title: 'Toaru Anbu no Item',
          episodeNumber: 11,
          isFinal: true,
          status: TaskStatus.running,
          progress: 16.9 / 436.5,
          totalBytes: 436500000,
          activeConnections: 5,
          timestamp: 1,
        ),
        _videoItem(
          taskId: _pausedId,
          logicalId: _pausedLogical,
          title: 'Shuiro no Kamen',
          episodeNumber: 12,
          status: TaskStatus.paused,
          progress: 0.42,
          totalBytes: 237400000,
          activeConnections: 0,
          timestamp: 2,
        ),
        _videoItem(
          taskId: _queuedId,
          logicalId: _queuedLogical,
          title: 'Black Torch',
          episodeNumber: 1,
          status: TaskStatus.enqueued,
          progress: 0,
          totalBytes: 312000000,
          activeConnections: 0,
          timestamp: 3,
        ),
      ];

      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);

      await t.pumpWidget(
        ProviderScope(
          overrides: [
            downloadsProvider.overrideWith(() => _FixtureQueue(rows)),
            downloadProgressProvider.overrideWith(
              (_) => const <String, DownloadProgressData>{
                _runningLogical: DownloadProgressData(
                  taskId: _runningId,
                  progress: 16.9 / 436.5,
                  status: TaskStatus.running,
                  totalSize: 436500000,
                  networkSpeedMBps: 1.8,
                  timeRemaining: Duration(minutes: 3, seconds: 53),
                ),
                _pausedLogical: DownloadProgressData(
                  taskId: _pausedId,
                  progress: 0.42,
                  status: TaskStatus.paused,
                  totalSize: 237400000,
                  networkSpeedMBps: 5.5,
                  timeRemaining: Duration(seconds: 25),
                ),
                _queuedLogical: DownloadProgressData(
                  taskId: _queuedId,
                  progress: 0,
                  status: TaskStatus.enqueued,
                  totalSize: 312000000,
                  networkSpeedMBps: 3.1,
                  timeRemaining: Duration(minutes: 1, seconds: 40),
                ),
              },
            ),
            downloadManagerV2Provider.overrideWith(
              (_) => throw StateError('No live manager in layout fixture.'),
            ),
            deviceProfileProvider.overrideWith(
              (_) async => const DeviceProfile(),
            ),
          ],
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.createDarkTheme(null),
            home: const RepaintBoundary(
              key: _captureKey,
              child: DownloadsScreen(),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();

      // Header strip (batch position + aggregate speed) is removed.
      expect(find.textContaining('يتم تنزيل'), findsNothing);

      final runningCard = find.byKey(const ValueKey(_runningId));
      final pausedCard = find.byKey(const ValueKey(_pausedId));
      final queuedCard = find.byKey(const ValueKey(_queuedId));

      final downloadedFinder = find.descendant(
        of: runningCard,
        matching: find.text('16.9 MB / 436.5 MB'),
      );
      final percentFinder = find.descendant(
        of: runningCard,
        matching: find.text('5×  3%'),
      );
      final speedFinder = find.descendant(
        of: runningCard,
        matching: find.byKey(const ValueKey('download-card-speed')),
      );
      final etaFinder = find.descendant(
        of: runningCard,
        matching: find.byKey(const ValueKey('download-card-eta')),
      );

      expect(downloadedFinder, findsOneWidget);
      expect(percentFinder, findsOneWidget);
      expect(speedFinder, findsOneWidget);
      expect(etaFinder, findsOneWidget);
      expect(t.widget<Text>(speedFinder).data, '1.8 MB/s');
      expect(t.widget<Text>(etaFinder).data, '3 د 53 ث');

      final downloadedRect = t.getRect(downloadedFinder);
      final percentRect = t.getRect(percentFinder);
      final speedRect = t.getRect(speedFinder);
      final etaRect = t.getRect(etaFinder);

      // Speed sits directly beneath downloaded bytes (left-aligned).
      expect(speedRect.top, greaterThan(downloadedRect.bottom));
      expect((speedRect.left - downloadedRect.left).abs(), lessThan(1.0));
      // ETA sits directly beneath percentage (right-aligned).
      expect(etaRect.top, greaterThan(percentRect.bottom));
      expect((etaRect.right - percentRect.right).abs(), lessThan(1.0));

      // Pause and delete targets stay intact and >= 48x48.
      final l10n = AppLocalizations.of(t.element(find.byType(DownloadsTab)))!;
      final pauseBtn = find.descendant(
        of: runningCard,
        matching: find.byTooltip(l10n.pause),
      );
      final deleteBtn = find.descendant(
        of: runningCard,
        matching: find.byTooltip(l10n.deleteDownload),
      );
      expect(pauseBtn.hitTestable(), findsOneWidget);
      expect(deleteBtn.hitTestable(), findsOneWidget);
      expect(t.getSize(pauseBtn).width, greaterThanOrEqualTo(48));
      expect(t.getSize(pauseBtn).height, greaterThanOrEqualTo(48));
      expect(t.getSize(deleteBtn).width, greaterThanOrEqualTo(48));
      expect(t.getSize(deleteBtn).height, greaterThanOrEqualTo(48));
      expect(t.getRect(pauseBtn).overlaps(t.getRect(deleteBtn)), isFalse);

      // Paused and queued cards hide both speed and ETA.
      for (final card in [pausedCard, queuedCard]) {
        expect(
          find.descendant(
            of: card,
            matching: find.byKey(const ValueKey('download-card-speed')),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: card,
            matching: find.byKey(const ValueKey('download-card-eta')),
          ),
          findsNothing,
        );
      }

      await captureArabicSurface(t, _captureKey, 'downloads_redesign_preview');
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('running row parks hidden metric timers and refreshes on return', (
    t,
  ) async {
    final wakeups = _MetricsWakeups();
    await wakeups.watch(() async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      void lifecycle(AppLifecycleState state) =>
          t.binding.handleAppLifecycleStateChanged(state);
      lifecycle(AppLifecycleState.resumed);

      final rows = [
        _videoItem(
          taskId: _runningId,
          logicalId: _runningLogical,
          title: 'Toaru Anbu no Item',
          episodeNumber: 11,
          status: TaskStatus.running,
          progress: .1,
          totalBytes: 100000000,
          activeConnections: 4,
          timestamp: 1,
        ),
      ];
      DownloadTransportSnapshot snapshot(double progress, double speed) =>
          DownloadTransportSnapshot(
            taskId: _runningId,
            status: DownloadTransportStatus.running,
            progress: progress,
            transferredBytes: (progress * 100000000).round(),
            totalBytes: 100000000,
            networkSpeedMBps: speed,
            timeRemaining: const Duration(seconds: 32),
          );
      var liveSnapshot = snapshot(.1, 1);
      final progressNotifier = ValueNotifier(
        const DownloadProgressData(
          taskId: _runningId,
          progress: .1,
          status: TaskStatus.running,
          totalSize: 100000000,
          networkSpeedMBps: 1,
          timeRemaining: Duration(seconds: 32),
        ),
      );
      addTearDown(progressNotifier.dispose);
      var lookups = 0;
      final navigator = GlobalKey<NavigatorState>();
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            downloadsProvider.overrideWith(() => _FixtureQueue(rows)),
            downloadProgressProvider.overrideWith((ref) {
              void listener() => ref.invalidateSelf();
              progressNotifier.addListener(listener);
              ref.onDispose(() => progressNotifier.removeListener(listener));
              return {_runningLogical: progressNotifier.value};
            }),
            downloadLiveSnapshotLookupProvider.overrideWithValue(
              (logicalId, taskId) {
                expect(logicalId, _runningLogical);
                expect(taskId, _runningId);
                lookups++;
                return liveSnapshot;
              },
            ),
            deviceProfileProvider.overrideWith(
              (_) async => const DeviceProfile(),
            ),
          ],
          child: MaterialApp(
            navigatorKey: navigator,
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.createDarkTheme(null),
            home: const DownloadsScreen(),
          ),
        ),
      );
      await t.pump();
      expect(find.text('10.0 MB / 100.0 MB'), findsOneWidget);

      bool rowVisible() => TickerMode.getValuesNotifier(
        t.element(find.byKey(const ValueKey(_runningId), skipOffstage: false)),
      ).value.enabled;

      Future<void> cover({required bool opaque}) async {
        unawaited(navigator.currentState!.push<void>(
          PageRouteBuilder<void>(
            opaque: opaque,
            transitionDuration: Duration.zero,
            reverseTransitionDuration: Duration.zero,
            pageBuilder: (_, _, _) => opaque
                ? const ColoredBox(color: Colors.black)
                : const SizedBox.expand(),
          ),
        ));
        await t.pump();
      }

      Future<void> uncover() async {
        navigator.currentState!.pop();
        await t.pump();
      }

      expect(rowVisible(), isTrue);
      var before = wakeups.fired;
      await t.pump(const Duration(seconds: 3));
      final visible = wakeups.fired - before;
      expect(visible, 3);

      await cover(opaque: false);
      expect(rowVisible(), isTrue);
      lifecycle(AppLifecycleState.inactive);
      before = wakeups.fired;
      await t.pump(const Duration(seconds: 2));
      expect(wakeups.fired - before, 2, reason: 'transparent/inactive stays live');
      await uncover();
      lifecycle(AppLifecycleState.resumed);

      await cover(opaque: true);
      expect(rowVisible(), isFalse);
      before = wakeups.fired;
      final beforeOpaqueLookups = lookups;
      liveSnapshot = snapshot(.3, 3);
      await t.pump(const Duration(seconds: 10));
      final opaque = wakeups.fired - before;
      expect(opaque, _parkMetrics ? 0 : 10);
      expect(lookups, beforeOpaqueLookups);
      await uncover();
      expect(rowVisible(), isTrue);
      if (!_parkMetrics) await t.pump(const Duration(seconds: 1));
      expect(find.text('30.0 MB / 100.0 MB'), findsOneWidget);
      expect(find.text('3.0 MB/s'), findsOneWidget);

      // After revealing, sample the fresh owned metrics immediately and then
      // resume the normal one-second visible cadence, not a catch-up burst.
      before = wakeups.fired;
      await t.pump(const Duration(milliseconds: 999));
      expect(wakeups.fired, before);
      await t.pump(const Duration(milliseconds: 1));
      expect(wakeups.fired - before, 1);

      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.paused);
      before = wakeups.fired;
      final beforeHiddenLookups = lookups;
      liveSnapshot = snapshot(.5, 5);
      late final int hidden;
      try {
        await t.pump(const Duration(seconds: 10));
        hidden = wakeups.fired - before;
        expect(hidden, _parkMetrics ? 0 : 10);
        if (_parkMetrics) expect(lookups, beforeHiddenLookups);
      } finally {
        lifecycle(AppLifecycleState.hidden);
        lifecycle(AppLifecycleState.inactive);
        lifecycle(AppLifecycleState.resumed);
      }
      await t.pump();
      if (!_parkMetrics) await t.pump(const Duration(seconds: 1));
      expect(find.text('50.0 MB / 100.0 MB'), findsOneWidget);
      expect(find.text('5.0 MB/s'), findsOneWidget);

      // Status changes still override the metrics cadence.
      progressNotifier.value = const DownloadProgressData(
        taskId: _runningId,
        progress: .5,
        status: TaskStatus.paused,
        totalSize: 100000000,
      );
      await t.pump();
      expect(find.byKey(const ValueKey('download-card-speed')), findsNothing);
      before = wakeups.fired;
      await t.pump(const Duration(seconds: 3));
      expect(wakeups.fired, before);

      progressNotifier.value = const DownloadProgressData(
        taskId: _runningId,
        progress: .5,
        status: TaskStatus.running,
        totalSize: 100000000,
        networkSpeedMBps: 5,
        timeRemaining: Duration(seconds: 32),
      );
      await t.pump();
      expect(find.text('5.0 MB/s'), findsOneWidget);
      before = wakeups.fired;
      await t.pump(const Duration(seconds: 1));
      expect(wakeups.fired - before, 1);

      // Disposal unregisters lifecycle observation and the running row timer.
      await t.pumpWidget(const SizedBox.shrink());
      before = wakeups.fired;
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.hidden);
      await t.pump(const Duration(seconds: 3));
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.resumed);
      await t.pump(const Duration(seconds: 3));
      expect(wakeups.fired, before);
      expect(t.takeException(), isNull);
      print('DOWNLOAD_METRICS_WAKEUP visible=$visible opaque=$opaque hidden=$hidden');
    });
  });

  testWidgets(
    'running card throttles downloaded amount, speed, and ETA updates to once per second including live snapshots',
    (t) async {
      final rows = [
        _videoItem(
          taskId: _runningId,
          logicalId: _runningLogical,
          title: 'Toaru Anbu no Item',
          episodeNumber: 11,
          status: TaskStatus.running,
          progress: 0.1,
          totalBytes: 100000000,
          activeConnections: 4,
          timestamp: 1,
        ),
      ];
      var liveSnapshot = const DownloadTransportSnapshot(
        taskId: _runningId,
        status: DownloadTransportStatus.running,
        progress: 0.1,
        transferredBytes: 10000000,
        totalBytes: 100000000,
        networkSpeedMBps: 1.0,
        timeRemaining: Duration(seconds: 90),
      );
      final progressNotifier = ValueNotifier<DownloadProgressData>(
        const DownloadProgressData(
          taskId: _runningId,
          progress: 0.1,
          status: TaskStatus.running,
          totalSize: 100000000,
          networkSpeedMBps: 1.0,
          timeRemaining: Duration(seconds: 90),
        ),
      );
      addTearDown(progressNotifier.dispose);

      await t.pumpWidget(
        ProviderScope(
          overrides: [
            downloadsProvider.overrideWith(() => _FixtureQueue(rows)),
            downloadProgressProvider.overrideWith((ref) {
              void listener() => ref.invalidateSelf();
              progressNotifier.addListener(listener);
              ref.onDispose(() => progressNotifier.removeListener(listener));
              return {_runningLogical: progressNotifier.value};
            }),
            downloadLiveSnapshotLookupProvider.overrideWithValue(
              (logicalId, taskId) =>
                  logicalId == _runningLogical && taskId == _runningId
                  ? liveSnapshot
                  : null,
            ),
            deviceProfileProvider.overrideWith(
              (_) async => const DeviceProfile(),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.createDarkTheme(null),
            home: const DownloadsScreen(),
          ),
        ),
      );
      await t.pump();

      expect(find.text('10.0 MB / 100.0 MB'), findsOneWidget);
      expect(find.text('1.0 MB/s'), findsOneWidget);
      expect(find.text('1 د 30 ث'), findsOneWidget);

      // Update within the 1-second window: UI must hold the previous values.
      await t.pump(const Duration(milliseconds: 300));
      liveSnapshot = const DownloadTransportSnapshot(
        taskId: _runningId,
        status: DownloadTransportStatus.running,
        progress: 0.2,
        transferredBytes: 20000000,
        totalBytes: 100000000,
        networkSpeedMBps: 2.5,
        timeRemaining: Duration(seconds: 32),
      );
      progressNotifier.value = const DownloadProgressData(
        taskId: _runningId,
        progress: 0.2,
        status: TaskStatus.running,
        totalSize: 100000000,
        networkSpeedMBps: 2.5,
        timeRemaining: Duration(seconds: 32),
      );
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('10.0 MB / 100.0 MB'), findsOneWidget);
      expect(find.text('1.0 MB/s'), findsOneWidget);
      expect(find.text('1 د 30 ث'), findsOneWidget);

      // Once the 1-second tick arrives, all three update together.
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('20.0 MB / 100.0 MB'), findsOneWidget);
      expect(find.text('2.5 MB/s'), findsOneWidget);
      expect(find.text('32 ث'), findsOneWidget);

      // Speed/ETA-only live snapshot updates (no progressData notification)
      // also refresh on the next 1-second tick.
      liveSnapshot = const DownloadTransportSnapshot(
        taskId: _runningId,
        status: DownloadTransportStatus.running,
        progress: 0.25,
        transferredBytes: 25000000,
        totalBytes: 100000000,
        networkSpeedMBps: 5.0,
        timeRemaining: Duration(seconds: 15),
      );
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text('2.5 MB/s'), findsOneWidget);
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text('25.0 MB / 100.0 MB'), findsOneWidget);
      expect(find.text('5.0 MB/s'), findsOneWidget);
      expect(find.text('15 ث'), findsOneWidget);

      // Transitioning to paused immediately hides speed and ETA.
      progressNotifier.value = const DownloadProgressData(
        taskId: _runningId,
        progress: 0.25,
        status: TaskStatus.paused,
        totalSize: 100000000,
        networkSpeedMBps: 5.0,
        timeRemaining: Duration(seconds: 15),
      );
      await t.pump();
      expect(find.byKey(const ValueKey('download-card-speed')), findsNothing);
      expect(find.byKey(const ValueKey('download-card-eta')), findsNothing);
    },
  );
}
