import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:background_downloader/background_downloader.dart';
// Match the application's Material compatibility import.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';

const _id = 'fixture-queue-title';
const _entry = 'فتح التنزيلات';
const _series =
    'رحلة إلى مدينة الجبال والأنهار في الليالي الطويلة الجزء الثامن';
const _unit = 'الحلقة الخاصة في الليلة الطويلة قبل الوداع (1080p)';
const _rowKey = ValueKey<String>(_id);
const _activeListKey = PageStorageKey<String>('downloads-active-scroll');

class _MemoryQueue extends DownloadsNotifier {
  final pauses = <String>[];

  @override
  Future<List<DownloadItem>> build() async => [
    DownloadItem(
      task: DownloadTask(
        taskId: _id,
        url: 'https://downloads.invalid/fixture',
        filename: '$_unit.mp4',
      ),
      item: MultimediaItem(
        title: _series,
        url: 'fixture:series',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
      ),
      episode: Episode(
        name: _unit,
        serverName: _unit,
        url: 'fixture:episode',
        episode: 8,
      ),
      status: TaskStatus.running,
      progress: .4,
      totalBytes: 987670000,
      timestamp: 1,
      activeConnections: 2,
    ),
  ];

  @override
  Future<void> pauseDownload(String taskId) async => pauses.add(taskId);

  @override
  Future<void> removeDownload(DownloadItem item) =>
      throw StateError('The fixture never removes a download.');
}

Future<_MemoryQueue> _open(WidgetTester t, {required double scale}) async {
  final queue = _MemoryQueue();
  t.view.physicalSize = const Size(320, 680);
  t.view.devicePixelRatio = 1;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        downloadsProvider.overrideWith(() => queue),
        downloadProgressProvider.overrideWith((_) => const {}),
        downloadManagerV2Provider.overrideWith(
          (_) => throw StateError('There is no transfer in this fixture.'),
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
  expect(find.byKey(_rowKey), findsOneWidget);
  return queue;
}

Finder _action(String tooltip) =>
    find.descendant(of: find.byKey(_rowKey), matching: find.byTooltip(tooltip));

void _expectDistinctTargets(WidgetTester t, Finder pause, Finder delete) {
  final viewport = t.getRect(find.byKey(_activeListKey));
  final pauseRect = t.getRect(pause);
  final deleteRect = t.getRect(delete);
  for (final (button, rect) in [(pause, pauseRect), (delete, deleteRect)]) {
    expect(button.hitTestable(), findsOneWidget);
    expect(rect.width, greaterThanOrEqualTo(48));
    expect(rect.height, greaterThanOrEqualTo(48));
    expect(viewport.contains(rect.topLeft), isTrue);
    expect(viewport.contains(rect.bottomRight - const Offset(1, 1)), isTrue);
  }
  expect(pauseRect.overlaps(deleteRect), isFalse);
  expect(pauseRect.top, greaterThan(t.getBottomLeft(find.text(_unit)).dy));
}

void main() {
  setUpAll(loadArabicSurfaceFonts);
  testWidgets(
    'Queue row at enlarged text paints both long Arabic names and retains independent targets',
    (t) async {
      final queue = await _open(t, scale: 2.2);
      final title = t.renderObject<RenderParagraph>(find.text(_series));
      final chapter = t.renderObject<RenderParagraph>(find.text(_unit));
      debugPrint(
        'DOWNLOAD_QUEUE_NAMES titleClipped=${title.didExceedMaxLines} '
        'unitClipped=${chapter.didExceedMaxLines}',
      );
      expect(title.didExceedMaxLines, isFalse);
      expect(chapter.didExceedMaxLines, isFalse);
      for (final (label, paragraph, suffix) in [
        (_series, title, 'الثامن'),
        (_unit, chapter, '(1080p)'),
      ]) {
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(
            baseOffset: label.lastIndexOf(suffix),
            extentOffset: label.length,
          ),
        );
        expect(boxes, isNotEmpty);
        for (final box in boxes) {
          expect(box.left, greaterThanOrEqualTo(-1));
          expect(box.right, lessThanOrEqualTo(paragraph.size.width + 1));
        }
      }

      final l10n = AppLocalizations.of(
        t.element(find.byType(DownloadsScreen)),
      )!;
      final pause = _action(l10n.pause);
      final delete = _action(l10n.deleteDownload);
      await t.ensureVisible(pause);
      await t.pumpAndSettle();
      _expectDistinctTargets(t, pause, delete);
      await t.tap(pause);
      await t.pumpAndSettle();
      expect(queue.pauses, [_id]);
      expect(find.byType(AlertDialog), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS}),
  );

  testWidgets(
    'Queue row keeps one-line names and distinct normal-size actions',
    (t) async {
      final queue = await _open(t, scale: 1);
      expect(t.widget<Text>(find.text(_series)).maxLines, 1);
      expect(t.widget<Text>(find.text(_unit)).maxLines, 1);
      final l10n = AppLocalizations.of(
        t.element(find.byType(DownloadsScreen)),
      )!;
      _expectDistinctTargets(
        t,
        _action(l10n.pause),
        _action(l10n.deleteDownload),
      );
      expect(queue.pauses, isEmpty);
      expect(t.takeException(), isNull);
    },
  );
}
