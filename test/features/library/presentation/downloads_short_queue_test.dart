import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_session_summary_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
// Match the application's Material compatibility import.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';

const _fixtureId = 'layout-fixture';
const _entry = 'فتح التنزيلات';
const _series = 'حكاية الجبال';
const _summary = 'يتم تنزيل 4860 من 4860';
const _speed = '128.4MB/s';
const _size = Size(568, 260);
const _ios = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS});
final _queue = find.byKey(
  const PageStorageKey<String>('downloads-active-scroll'),
);
final _queueCard = find.byKey(const ValueKey<String>(_fixtureId));
final _pauseAll = find.byKey(const ValueKey('downloads-pause-resume-all'));
final _deleteAll = find.byKey(const ValueKey('downloads-delete-all'));

final class _MemoryQueue extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => [
    DownloadItem(
      task: DownloadTaskPresentation(
        taskId: _fixtureId,
        url: 'https://downloads.invalid/layout-fixture',
        filename: 'layout-fixture.mp4',
      ),
      item: MultimediaItem(
        title: _series,
        url: 'fixture:layout',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
      ),
      episode: Episode(
        name: 'الحلقة الأخيرة',
        url: 'fixture:episode',
        episode: 3,
      ),
      status: TaskStatus.running,
      progress: .4,
      totalBytes: 123000000,
      timestamp: 1,
      activeConnections: 2,
    ),
  ];

  @override
  Future<void> pauseDownload(String taskId) =>
      throw StateError('The fixture never pauses a transfer.');

  @override
  Future<void> removeDownload(DownloadItem item) =>
      throw StateError('The fixture never removes a row.');

  @override
  Future<bool> removeDownloads(List<DownloadItem> items) =>
      throw StateError('The fixture never removes any rows.');
}

Future<void> _open(WidgetTester t, {required double scale}) async {
  final previousSummary = downloadSessionSummaryNotifier.value;
  addTearDown(() => downloadSessionSummaryNotifier.value = previousSummary);
  // Only update the strip's presentation state. No download manager is
  // created and no command, file, screenshot or external media is opened.
  downloadSessionSummaryNotifier.value = const DownloadSessionSummaryV2(
    currentIndex: 4860,
    batchTotal: 4860,
    totalSpeedBytesPerSecond: 128400000,
  );
  t.view.physicalSize = _size;
  t.view.devicePixelRatio = 1;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        downloadsProvider.overrideWith(_MemoryQueue.new),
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
  expect(_queue, findsOneWidget);
}

Finder _pauseAction(WidgetTester t) {
  final l10n = AppLocalizations.of(t.element(find.byType(DownloadsScreen)))!;
  return find.descendant(of: _queueCard, matching: find.byTooltip(l10n.pause));
}

bool _fits(WidgetTester t, Finder target) {
  if (target.hitTestable().evaluate().length != 1) return false;
  final viewport = t.getRect(_queue);
  final targetRect = t.getRect(target);
  return targetRect.top >= viewport.top && targetRect.bottom <= viewport.bottom;
}

Future<void> _scrollToPause(WidgetTester t) async {
  final pause = _pauseAction(t);
  for (var i = 0; i < 8 && !_fits(t, pause); i++) {
    await t.drag(_queue, const Offset(0, -100));
    await t.pumpAndSettle();
  }
  expect(_fits(t, pause), isTrue);
  expect(t.getSize(pause).height, greaterThanOrEqualTo(48));
  expect(t.getSize(pause).width, greaterThanOrEqualTo(48));
}

void main() {
  setUpAll(loadArabicSurfaceFonts);

  testWidgets(
    'A moving inset retains the queue until its large-text header moves',
    (t) async {
      await _open(t, scale: 2.2);
      t.view.physicalSize = const Size(672, 430);
      await t.pumpAndSettle();

      Future<ListView> step(double bottom, {required bool pinned}) async {
        t.view.viewInsets = FakeViewPadding(bottom: bottom);
        await t.pump(const Duration(milliseconds: 16));
        expect(t.getBottomRight(_queue).dy, closeTo(430 - bottom, .01));
        expect(_pauseAll.hitTestable(), findsOneWidget);
        expect(
          find.descendant(of: _queue, matching: _pauseAll),
          pinned ? findsNothing : findsOneWidget,
        );
        return t.widget<ListView>(_queue);
      }

      final fixed = await step(0, pinned: true);
      expect(await step(48, pinned: true), same(fixed));
      final scrolling = await step(120, pinned: false);
      expect(await step(148, pinned: false), same(scrolling));
      await step(0, pinned: true);
      await _scrollToPause(t);
      expect(t.takeException(), isNull);
    },
    variant: _ios,
  );

  testWidgets(
    'Short landscape queue leaves room to reach a full action with large Arabic text',
    (t) async {
      await _open(t, scale: 3.2);
      final viewport = t.getSize(_queue).height;
      final layoutError = t.takeException();
      debugPrint(
        'DOWNLOAD_QUEUE_SHORT viewport=$viewport layoutError=$layoutError',
      );
      expect(layoutError, isNull);
      expect(viewport, greaterThanOrEqualTo(48));
      expect(find.text(_summary), findsNothing);
      expect(find.text(_speed), findsNothing);
      await _scrollToPause(t);
      expect(t.takeException(), isNull);
    },
    variant: _ios,
  );

  testWidgets(
    'Short landscape queue omits removed session strip and keeps both bulk buttons at normal text',
    (t) async {
      await _open(t, scale: 1);
      expect(find.text(_summary), findsNothing);
      expect(find.text(_speed), findsNothing);
      expect(_pauseAll.hitTestable(), findsOneWidget);
      expect(_deleteAll.hitTestable(), findsOneWidget);
      expect(t.getRect(_pauseAll).overlaps(t.getRect(_deleteAll)), isFalse);
      await _scrollToPause(t);
      expect(t.takeException(), isNull);
    },
    variant: _ios,
  );
}
