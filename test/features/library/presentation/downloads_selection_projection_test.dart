import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/loading_indicator.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
// Match the application's Material compatibility import.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/haptic_probe.dart';

const _entry = 'فتح التنزيلات';
const _firstMeasuredTailIndex = 120;
const _rowCount = 400;
const _ios = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS});
final _dock = find.byKey(const ValueKey<String>('downloads-selection-bar'));
final _clear = find.byKey(const ValueKey<String>('downloads-clear-selection'));
final _bulk = find.byKey(const ValueKey<String>('downloads-pause-resume-all'));

String _id(int index) => 'fixture-queue-$index';
Finder _row(int index) => find.byKey(ValueKey<String>(_id(index)));

final class _StatusProbe {
  int tailReads = 0;
}

final class _CountedRow extends DownloadItem {
  _CountedRow(this.index, this.probe, TaskStatus status)
    : super(
        task: DownloadTaskPresentation(
          taskId: _id(index),
          url: 'https://downloads.invalid/${_id(index)}',
          filename: 'fixture.mp4',
        ),
        item: MultimediaItem(
          title: 'العنوان $index',
          url: 'fixture:${_id(index)}',
          posterUrl: '',
          contentType: MultimediaContentType.anime,
        ),
        status: status,
        logicalId: _id(index),
        progress: .4,
        totalBytes: 123000000,
        timestamp: index,
      );

  final int index;
  final _StatusProbe probe;

  @override
  TaskStatus get status {
    if (index >= _firstMeasuredTailIndex) probe.tailReads++;
    return super.status;
  }
}

final class _MemoryQueue extends DownloadsNotifier {
  _MemoryQueue(this.rows);

  final List<DownloadItem> rows;

  @override
  Future<List<DownloadItem>> build() async => rows;

  void replace(List<DownloadItem> fresh) => state = AsyncData(fresh);

  void showLoading() => state = const AsyncLoading();

  @override
  Future<void> pauseDownload(String taskId) =>
      throw StateError('The fixture never pauses a transfer.');

  @override
  Future<void> removeDownload(DownloadItem item) =>
      throw StateError('The fixture never removes a row.');

  @override
  Future<bool> removeDownloads(List<DownloadItem> items) =>
      throw StateError('The fixture never removes rows.');
}

List<DownloadItem> _rows(_StatusProbe probe, int count, TaskStatus status) =>
    List<DownloadItem>.unmodifiable([
      for (var index = 0; index < count; index++)
        _CountedRow(index, probe, status),
    ]);

Future<_MemoryQueue> _open(WidgetTester t, List<DownloadItem> rows) async {
  final queue = _MemoryQueue(rows);
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        downloadsProvider.overrideWith(() => queue),
        downloadProgressProvider.overrideWith((_) => const {}),
        downloadManagerV2Provider.overrideWith(
          (_) => throw StateError('There is no transfer in the fixture.'),
        ),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => const DownloadsScreen(),
                  ),
                ),
                child: const Text(_entry),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text(_entry));
  await t.pumpAndSettle();
  expect(find.byType(DownloadsScreen), findsOneWidget);
  expect(_row(0).hitTestable(), findsOneWidget);
  return queue;
}

void main() {
  setUpAll(loadArabicSurfaceFonts);

  testWidgets(
    'Queue projection does not scan unmounted rows when selecting and clearing a visible row',
    (t) async {
      final probe = _StatusProbe();
      await _open(t, _rows(probe, _rowCount, TaskStatus.running));
      expect(_row(_firstMeasuredTailIndex), findsNothing);
      expect(_row(_rowCount - 1), findsNothing);
      probe.tailReads = 0;

      final haptics = recordHapticVibrations();
      await t.longPress(find.text('العنوان 0').hitTestable());
      await t.pumpAndSettle();
      expect(find.text('1 محدد').hitTestable(), findsOneWidget);
      expect(haptics, [mediumLongPressImpact]);
      expect(_clear.hitTestable(), findsOneWidget);
      final entering = probe.tailReads;
      probe.tailReads = 0;

      await t.tap(_clear);
      await t.pumpAndSettle();
      final clearing = probe.tailReads;
      debugPrint(
        'DOWNLOAD_QUEUE_PROJECTION tailSelect=$entering tailClear=$clearing',
      );
      expect(_dock, findsNothing);
      expect(_row(0).hitTestable(), findsOneWidget);
      expect(_row(_firstMeasuredTailIndex), findsNothing);
      expect(_row(_rowCount - 1), findsNothing);
      expect((entering, clearing), (0, 0));
      expect(t.takeException(), isNull);
    },
    variant: _ios,
  );

  testWidgets(
    'Queue projection updates matching IDs and still honors loading and empty snapshots',
    (t) async {
      final probe = _StatusProbe();
      final queue = await _open(t, _rows(probe, 2, TaskStatus.running));
      Finder bulkText(String label) =>
          find.descendant(of: _bulk, matching: find.text(label)).hitTestable();

      expect(bulkText('إيقاف الكل'), findsOneWidget);
      queue.replace(_rows(probe, 2, TaskStatus.paused));
      await t.pumpAndSettle();
      expect(bulkText('إكمال الكل'), findsOneWidget);
      expect(bulkText('إيقاف الكل'), findsNothing);
      expect(_row(0).hitTestable(), findsOneWidget);
      expect(_row(1).hitTestable(), findsOneWidget);
      expect(_dock, findsNothing);

      queue.showLoading();
      await t.pump();
      expect(find.byType(AppLoadingIndicator), findsOneWidget);
      expect(_bulk, findsNothing);
      expect(_row(0), findsNothing);
      queue.replace(const []);
      await t.pumpAndSettle();
      final l10n = AppLocalizations.of(
        t.element(find.byType(DownloadsScreen)),
      )!;
      expect(find.text(l10n.noDownloadsYet).hitTestable(), findsOneWidget);
      expect(_bulk, findsNothing);
      expect(_row(0), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: _ios,
  );
}
