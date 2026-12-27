import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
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
const _capture = ValueKey<String>('downloads-name-capture');

class _MemoryQueue extends DownloadsNotifier {
  _MemoryQueue([this.rows]);

  final List<DownloadItem>? rows;
  final pauses = <String>[];
  final retries = <String>[];

  @override
  Future<List<DownloadItem>> build() async =>
      rows ??
      [
        DownloadItem(
          task: DownloadTaskPresentation(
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
  Future<void> retryDownload(String taskId) async => retries.add(taskId);

  @override
  Future<void> removeDownload(DownloadItem item) =>
      throw StateError('The fixture never removes a download.');
}

Future<_MemoryQueue> _open(
  WidgetTester t, {
  required double scale,
  List<DownloadItem>? rows,
  Size size = const Size(320, 680),
  Locale locale = const Locale('ar'),
}) async {
  final queue = _MemoryQueue(rows);
  t.view.physicalSize = size;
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
        debugShowCheckedModeBanner: false,
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null),
        builder: (_, child) => RepaintBoundary(key: _capture, child: child),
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
  expect(find.byKey(ValueKey(rows?.first.id ?? _id)), findsOneWidget);
  return queue;
}

Finder _inQueueRow(String id, Finder label) =>
    find.descendant(of: find.byKey(ValueKey(id)), matching: label);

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
  for (final locale in [const Locale('ar'), const Locale('en')]) {
    testWidgets(
      'parsed Witanime queue captions display once at normal size ($locale)',
      (t) async {
        const subtitle = 'ليلة طويلة عند جسر المدينة (1080p)';
        const movieTitle = 'رحلة إلى أطلس الجبال';
        const specialTitle = 'الحلقة الخاصة';
        const creativeTitle = 'الحلقة الخاصة عند النهر';
        final catalogueReads = <String>[];
        final source = WitanimeProvider((uri, {cancelToken}) async {
          catalogueReads.add(uri.path);
          return switch (uri.path) {
            '/anime/queue-night-train' =>
              '''
              <main><h1>قطار المساء</h1><div data-episode-list>
                <a href="/watch/queue-night-train/8">$subtitle</a>
                <a href="/watch/queue-night-train/special">$specialTitle</a>
                <a href="/watch/queue-night-train/9">الحلقة 9</a>
              </div></main>
            ''',
            '/movie/queue-mountain-trip' => '<main><h1>$movieTitle</h1></main>',
            _ => throw StateError('Unexpected catalogue request: $uri'),
          };
        });
        final work = await source.getDetails('/anime/queue-night-train');
        final film = await source.getDetails('/movie/queue-mountain-trip');
        Episode episodeAt(String unit) => work.episodes!.singleWhere(
          (episode) =>
              Uri.parse(episode.url).path == '/watch/queue-night-train/$unit',
        );
        final episode8 = episodeAt('8');
        final special = episodeAt('special');
        final episode9 = episodeAt('9');
        final movie = film.episodes!.single;
        expect((episode8.name, episode8.serverName), (subtitle, subtitle));
        expect(
          (special.name, special.serverName),
          (specialTitle, specialTitle),
        );
        expect((movie.name, movie.serverName), (movieTitle, movieTitle));
        expect(film.contentType, MultimediaContentType.movie);

        DownloadItem row(
          String id,
          MultimediaItem item,
          Episode episode,
          TaskStatus status,
          int timestamp,
        ) => DownloadItem(
          task: DownloadTaskPresentation(
            taskId: id,
            url: 'https://downloads.invalid/$id',
            filename: '$id.mp4',
          ),
          item: item,
          episode: episode,
          trackingUrl: episode.url,
          logicalId: 'queue-$id',
          status: status,
          progress: .4,
          totalBytes: 123000000,
          timestamp: timestamp,
        );

        final rows = [
          row('night-train-8', work, episode8, TaskStatus.running, 4),
          row('mountain-trip', film, movie, TaskStatus.failed, 3),
          row('night-train-special', work, special, TaskStatus.paused, 2),
          // A separately authored creative label can start with the source
          // label without being redundant. Keep both meanings.
          row(
            'night-train-distinct',
            work,
            episode9.copyWith(name: creativeTitle, serverName: specialTitle),
            TaskStatus.paused,
            1,
          ),
        ];
        final queue = await _open(
          t,
          rows: rows,
          size: const Size(390, 844),
          scale: 1,
          locale: locale,
        );
        final english = locale.languageCode == 'en';
        final specialLabel = english ? 'Special episode' : specialTitle;
        final painted = _inQueueRow(
          rows.first.id,
          find.byWidgetPredicate(
            (w) => w is Text && (w.data?.startsWith(subtitle) ?? false),
          ),
        );
        final paragraph = t.renderObject<RenderParagraph>(painted);
        final value = paragraph.text.toPlainText();
        debugPrint(
          'QUEUE_WITANIME_CAPTION lang=$locale title="$value" '
          'ellipsized=${paragraph.didExceedMaxLines}',
        );
        await captureArabicSurface(
          t,
          _capture,
          'queue-witanime-caption-$locale',
        );
        expect(value, subtitle);
        expect(paragraph.didExceedMaxLines, isFalse);
        expect(t.widget<Text>(painted).maxLines, 1);
        expect(
          _inQueueRow(rows.first.id, find.text(work.title)),
          findsOneWidget,
        );

        final l10n = AppLocalizations.of(
          t.element(find.byType(DownloadsScreen)),
        )!;
        final pause = _inQueueRow(rows.first.id, find.byTooltip(l10n.pause));
        final retry = _inQueueRow(
          rows[1].id,
          find.widgetWithIcon(IconButton, Icons.refresh_rounded),
        );
        final delete = _inQueueRow(
          rows.first.id,
          find.byTooltip(l10n.deleteDownload),
        );
        for (final button in [pause, retry, delete]) {
          expect(button.hitTestable(), findsOneWidget);
          expect(t.getSize(button).shortestSide, greaterThanOrEqualTo(48));
        }
        expect(t.getRect(pause).overlaps(t.getRect(delete)), isFalse);
        await t.tap(pause);
        await t.pumpAndSettle();
        await t.tap(retry);
        await t.pumpAndSettle();
        expect(queue.pauses, [rows.first.id]);
        expect(queue.retries, [rows[1].id]);

        // The film's work name and its separate queue subtitle each remain
        // one label. Do not compare or erase text across these two roles.
        expect(
          _inQueueRow(rows[1].id, find.text(movieTitle)),
          findsNWidgets(2),
        );
        final specialCaption = _inQueueRow(rows[2].id, find.text(specialLabel));
        final distinctCaption = _inQueueRow(
          rows.last.id,
          find.text('$specialLabel: $creativeTitle'),
        );
        final scroll = find.descendant(
          of: find.byKey(_activeListKey),
          matching: find.byType(Scrollable),
        );
        await t.scrollUntilVisible(specialCaption, 160, scrollable: scroll);
        expect(specialCaption.hitTestable(), findsOneWidget);
        await t.scrollUntilVisible(distinctCaption, 160, scrollable: scroll);
        expect(distinctCaption.hitTestable(), findsOneWidget);
        expect(rows.first.trackingUrl, episode8.url);
        expect(rows[1].trackingUrl, movie.url);
        expect(episode8.name, episode8.serverName);
        expect(catalogueReads, [
          '/anime/queue-night-train',
          '/movie/queue-mountain-trip',
        ]);
        expect(t.takeException(), isNull);
      },
      variant: const TargetPlatformVariant(<TargetPlatform>{
        TargetPlatform.iOS,
      }),
    );
  }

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
