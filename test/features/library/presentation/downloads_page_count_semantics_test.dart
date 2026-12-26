import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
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

const _id = 'fixture-chapter-page-count';
const _entry = 'فتح التنزيلات';
const _ios = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS});

DownloadItem _chapter({
  required int completed,
  required int? total,
  String name = 'الفصل الأول',
  String? englishTitle,
}) => DownloadItem(
  task: DownloadTaskPresentation(
    taskId: _id,
    url: 'https://downloads.invalid/fixture',
    filename: 'fixture.cbz',
  ),
  item: MultimediaItem(
    title: 'قصة تجريبية',
    url: 'fixture:manga',
    posterUrl: '',
    contentType: MultimediaContentType.manga,
    syncData: englishTitle == null ? null : {'awEnglishTitle': englishTitle},
  ),
  chapter: MangaChapter(
    id: 'fixture-chapter',
    mangaId: 'fixture-manga',
    url: 'fixture:chapter',
    name: name,
    number: 12.5,
  ),
  mediaKind: DownloadMediaKind.mangaChapter,
  logicalId: _id,
  status: TaskStatus.running,
  progress: .5,
  completedPages: completed,
  totalPages: total,
  timestamp: 1,
);

final class _MemoryQueue extends DownloadsNotifier {
  _MemoryQueue(this.initial);

  final DownloadItem initial;

  @override
  Future<List<DownloadItem>> build() async => [initial];

  void replace(DownloadItem row) => state = AsyncData([row]);

  @override
  Future<void> pauseDownload(String taskId) =>
      throw StateError('The fixture never pauses a transfer.');

  @override
  Future<void> resumeDownload(String taskId) =>
      throw StateError('The fixture never resumes a transfer.');

  @override
  Future<void> removeDownload(DownloadItem item) =>
      throw StateError('The fixture never removes a row.');

  @override
  Future<bool> removeDownloads(List<DownloadItem> items) =>
      throw StateError('The fixture never removes rows.');
}

Future<_MemoryQueue> _open(
  WidgetTester t,
  DownloadItem row, {
  ValueNotifier<Locale>? locale,
}) async {
  final queue = _MemoryQueue(row);
  final language = locale ?? ValueNotifier(const Locale('ar'));
  if (locale == null) addTearDown(language.dispose);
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
      child: ValueListenableBuilder<Locale>(
        valueListenable: language,
        builder: (context, current, _) => MaterialApp(
          locale: current,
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
    ),
  );
  await t.tap(find.text(_entry));
  await t.pumpAndSettle();
  expect(find.byType(DownloadsScreen), findsOneWidget);
  expect(find.byKey(const ValueKey<String>(_id)).hitTestable(), findsOneWidget);
  return queue;
}

SemanticsFinder _spoken(String text) =>
    find.semantics.byLabel(RegExp(RegExp.escape(text)));

void main() {
  setUpAll(loadArabicSurfaceFonts);

  testWidgets(
    'Queue page counts speak an unknown manga total in Arabic after each update',
    (t) async {
      final queue = await _open(t, _chapter(completed: 13, total: null));

      void expectUnknownTotal(int completed) {
        final rawCount = '$completed/? صفحة';
        final compact = find.text(rawCount).hitTestable();
        final spoken = _spoken(
          'الصفحات المنزّلة: $completed، العدد الإجمالي غير معروف',
        );
        debugPrint(
          'DOWNLOAD_MANGA_SEMANTICS compact=${t.getRect(compact)} raw=${_spoken(rawCount).evaluate().map((n) => (n.label, n.textDirection)).toList()} '
          'spoken=${spoken.evaluate().map((n) => (n.label, n.textDirection)).toList()}',
        );
        expect(spoken, findsOne);
        expect(spoken.evaluate().single.textDirection, TextDirection.rtl);
        expect(_spoken(rawCount), findsNothing);
        expect(t.widget<Text>(compact).textDirection, TextDirection.ltr);
      }

      expectUnknownTotal(13);
      queue.replace(_chapter(completed: -7, total: 0));
      await t.pumpAndSettle();
      expectUnknownTotal(0);
      expect(_spoken('الصفحات المنزّلة: 13'), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: _ios,
  );

  testWidgets(
    'Open Downloads updates app copy and semantics on an English switch',
    (t) async {
      final language = ValueNotifier(const Locale('ar'));
      addTearDown(language.dispose);
      final queue = await _open(
        t,
        _chapter(
          completed: 1,
          total: null,
          name: '',
          englishTitle: 'Fixture Story',
        ),
        locale: language,
      );
      expect(find.text('الفصل 12.5').hitTestable(), findsOneWidget);
      expect(find.text('قصة تجريبية').hitTestable(), findsOneWidget);
      expect(find.text('Fixture Story').hitTestable(), findsNothing);
      expect(
        _spoken('الصفحات المنزّلة: 1، العدد الإجمالي غير معروف'),
        findsOne,
      );

      language.value = const Locale('en');
      await t.pumpAndSettle();
      expect(find.byType(DownloadsScreen), findsOneWidget);
      expect(find.text('Chapter 12.5').hitTestable(), findsOneWidget);
      expect(find.text('Fixture Story').hitTestable(), findsOneWidget);
      expect(find.text('قصة تجريبية').hitTestable(), findsNothing);
      expect(
        find.byKey(const ValueKey<String>(_id)).hitTestable(),
        findsOneWidget,
      );
      expect(find.text('1/? page').hitTestable(), findsOneWidget);
      final unknown = _spoken('Pages downloaded: 1. Total unknown.');
      expect(unknown, findsOne);
      expect(unknown.evaluate().single.textDirection, TextDirection.ltr);
      expect(_spoken('العدد الإجمالي غير معروف'), findsNothing);

      queue.replace(_chapter(completed: 2, total: 3));
      await t.pumpAndSettle();
      expect(find.text('الفصل الأول').hitTestable(), findsOneWidget);
      expect(find.text('قصة تجريبية').hitTestable(), findsOneWidget);
      expect(find.text('Fixture Story').hitTestable(), findsNothing);
      expect(find.text('2/3 pages').hitTestable(), findsOneWidget);
      expect(
        t
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .semanticsLabel,
        'Download progress',
      );
      language.value = const Locale('ar');
      await t.pumpAndSettle();
      expect(find.text('2/3 صفحة').hitTestable(), findsOneWidget);
      expect(
        t
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .semanticsLabel,
        'تقدم التنزيل',
      );
      expect(t.takeException(), isNull);
    },
    variant: _ios,
  );

  testWidgets(
    'Queue page counts keep the existing clamped known total and LTR ratio',
    (t) async {
      final queue = await _open(t, _chapter(completed: 27, total: 23));

      void expectKnownCount(int completed) {
        final count = '$completed/23 صفحة';
        final semantics = _spoken(count);
        expect(semantics, findsOne);
        expect(semantics.evaluate().single.textDirection, TextDirection.ltr);
        expect(find.text(count).hitTestable(), findsOneWidget);
        expect(_spoken('العدد الإجمالي غير معروف'), findsNothing);
      }

      expectKnownCount(23);
      queue.replace(_chapter(completed: 12, total: 23));
      await t.pumpAndSettle();
      expectKnownCount(12);
      expect(_spoken('23/23 صفحة'), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: _ios,
  );
}
