import 'dart:async';

import '../../../support/arabic_surface_capture.dart';
import '../../../support/widget_completion.dart';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/episode_sort_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/download_progress_data.dart';
import 'package:animewitcher/features/details/presentation/widgets/download_progress_dialog.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_list.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final class _MemoryStorage extends StorageService {
  final Map<String, String> values = <String, String>{};
  final Map<String, Object?> playerSettings = <String, Object?>{};

  @override
  String? getString(String key) => values[key];

  @override
  Future<void> setString(String key, String? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) =>
      (playerSettings[key] ?? defaultValue) as T?;

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    playerSettings[key] = value;
  }
}

final class _SwipeSettings extends MangaReaderSettingsNotifier {
  _SwipeSettings(this.settings);

  final MangaReaderSettings settings;

  @override
  MangaReaderSettings build() => settings;

  @override
  Future<void> setSettings(MangaReaderSettings value) async {
    state = value;
  }
}

final _chapterDownloadProgress =
    NotifierProvider<
      _ChapterDownloadProgress,
      Map<String, DownloadProgressData>
    >(_ChapterDownloadProgress.new);

final class _ChapterDownloadProgress
    extends Notifier<Map<String, DownloadProgressData>> {
  @override
  Map<String, DownloadProgressData> build() => const {};

  void publish(Map<String, DownloadProgressData> progress) => state = progress;
}

final class _DownloadCommands extends DownloadsNotifier {
  final List<String> calls = [];

  @override
  Future<List<DownloadItem>> build() async => const [];

  @override
  Future<void> pauseDownload(String taskId) async {
    calls.add('pause:$taskId');
  }

  @override
  Future<void> resumeDownload(String taskId) async {
    calls.add('resume:$taskId');
  }
}

final class _BranchReadRecorder extends MangaReadingRepository {
  _BranchReadRecorder(super.storage);
  final batches = <(String, List<String>, bool)>[];

  @override
  Future<void> setReadStates(
    String mangaId,
    Iterable<String> chapterIds, {
    required bool read,
  }) async {
    batches.add((mangaId, chapterIds.toList(), read));
  }
}

void main() {
  for (final size in [const Size(320, 568), const Size(568, 375)]) {
    testWidgets('large Arabic chapter selection actions fit in $size', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      await tester.runAsync(loadArabicSurfaceFonts);
      const shot = ValueKey('manga-chapter-dock-shot');
      final storage = _MemoryStorage();
      final repository = _BranchReadRecorder(storage);
      final notifications = NotificationService();
      addTearDown(notifications.dispose);
      const chapters = [
        MangaChapter(
          id: '1',
          mangaId: 'm1',
          url: '/chapter/1',
          name: 'الفصل الأول',
        ),
        MangaChapter(
          id: '2',
          mangaId: 'm1',
          url: '/chapter/2',
          name: 'الفصل الثاني',
        ),
      ];
      List<MangaChapter>? submitted;
      final selection = ValueNotifier<Widget?>(null);
      addTearDown(selection.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            notificationServiceProvider.overrideWithValue(notifications),
            mangaReadingRepositoryProvider.overrideWithValue(repository),
            mangaReaderSettingsProvider.overrideWith(
              () => _SwipeSettings(const MangaReaderSettings()),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.createDarkTheme(null),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(3)),
              child: RepaintBoundary(key: shot, child: child!),
            ),
            home: Scaffold(
              bottomNavigationBar: ValueListenableBuilder<Widget?>(
                valueListenable: selection,
                builder: (_, dock, _) => dock ?? const SizedBox.shrink(),
              ),
              body: CustomScrollView(
                slivers: [
                  MangaChapterList(
                    embedded: true,
                    chapters: chapters,
                    onSelectionBarChanged: (dock) => selection.value = dock,
                    onDownloadSelected: (rows) async {
                      submitted = rows;
                      return 0;
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final chapter = find.text('الفصل الأول', findRichText: true);
      await tester.ensureVisible(chapter);
      await tester.longPress(chapter);
      await tester.pumpAndSettle();
      await captureArabicSurface(
        tester,
        shot,
        'manga-chapter-dock-${size.width.round()}x${size.height.round()}',
      );
      expect(tester.takeException(), isNull);
      expect(find.text('تم تحديد 1'), findsOneWidget);
      final read = find.text('تمت قراءته');
      final unread = find.text('غير مقروء');
      final download = find.byKey(const ValueKey('batch-download-chapters'));
      final selectAll = find.byTooltip('تحديد جميع الفصول');
      for (final control in [read, unread, download, selectAll]) {
        expect(control.hitTestable(), findsOneWidget);
        final rect = tester.getRect(control);
        expect(rect.top, greaterThanOrEqualTo(0));
        expect(rect.bottom, lessThanOrEqualTo(size.height));
      }
      for (final label in [read, unread, find.text('تنزيل 1 فصل')]) {
        final paragraph = tester.renderObject<RenderParagraph>(label);
        final labelExtent = TextSelection(
          baseOffset: 0,
          extentOffset: paragraph.text.toPlainText().length,
        );
        expect(paragraph.didExceedMaxLines, isFalse);
        for (final glyphs in paragraph.getBoxesForSelection(labelExtent)) {
          expect(glyphs.bottom, lessThanOrEqualTo(paragraph.size.height + 1));
        }
      }
      await tester.tap(selectAll);
      await tester.pumpAndSettle();
      await tester.tap(download);
      await tester.pumpAndSettle();
      expect(submitted?.map((row) => row.id), ['1', '2']);
      await tester.pump(NotificationService.defaultDuration);
    });
  }

  testWidgets('Manga mark-read batches normalize contiguous ownership once', (
    tester,
  ) async {
    const count = 1600;
    final memory = _MemoryStorage();
    final repository = _BranchReadRecorder(memory);
    final chapters = [
      for (var i = 1; i <= count + 4; i++)
        MangaChapter(
          id: 'c$i',
          mangaId: switch (i) {
            1601 => 'm1',
            1602 => '  ',
            1603 => 'm2',
            _ => ' m1 ',
          },
          url: 'https://manga.test/$i',
          name: 'Chapter $i',
          number: i.toDouble(),
        ),
    ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(memory),
          mangaReadingRepositoryProvider.overrideWithValue(repository),
          mangaReaderSettingsProvider.overrideWith(
            () => _SwipeSettings(const MangaReaderSettings()),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(body: MangaChapterList(chapters: chapters)),
        ),
      ),
    );
    final top = find.text('Chapter 1604').hitTestable();
    final bottom = find.text('Chapter 1').hitTestable();
    expect(top.evaluate().length + bottom.evaluate().length, greaterThan(0));
    await tester.longPress(top.evaluate().isNotEmpty ? top : bottom);
    await tester.pump();
    await tester.tap(find.byTooltip('تحديد جميع الفصول'));
    await tester.pump();
    final print = debugPrint;
    var trims = 0;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message == 'DETAILS0219_MANGA_TRIM') trims++;
    };
    try {
      await tester.tap(find.text('تمت قراءته'));
      await tester.pumpAndSettle();
    } finally {
      debugPrint = print;
    }
    expect(repository.batches.map((e) => e.$1), ['m1', 'm2']);
    expect(repository.batches.every((row) => row.$3), isTrue);
    expect(repository.batches.first.$2, [
      for (var i = 1; i <= 1601; i++) 'c$i',
      'c1604',
    ]);
    expect(repository.batches.last.$2, ['c1603']);
    if (const bool.fromEnvironment('AW_CYCLE0219_INSTRUMENTED')) {
      const stock = bool.fromEnvironment('AW_CYCLE0219_STOCK');
      expect(trims, stock ? 1604 : 5);
      debugPrint('DETAILS0219 Manga bulk-read identity trims=$trims');
    }
    expect(find.text('تم تحديد 1604'), findsNothing);
  });

  testWidgets(
    'large Manga batch retains eligible order and exact skipped count',
    (tester) async {
      const count = 1600;
      final chapters = [
        for (var i = count; i > 0; i--)
          MangaChapter(
            id: 'c$i',
            mangaId: 'm1',
            url: 'https://example.test/c$i',
            name: 'Chapter $i',
            number: i.toDouble(),
          ),
      ];
      final manga = MultimediaItem(
        title: 'Manga',
        url: 'manga://m1',
        posterUrl: '',
        contentType: MultimediaContentType.manga,
      );
      DownloadItem saved(MangaChapter chapter, TaskStatus status) =>
          DownloadItem(
            task: DownloadTaskPresentation(
              taskId: 'fixture-${chapter.id}',
              url: chapter.url,
              filename: chapter.id,
            ),
            status: status,
            progress: .5,
            item: manga,
            chapter: chapter,
            mediaKind: DownloadMediaKind.mangaChapter,
            timestamp: 1,
            logicalId: logicalDownloadIdForMangaChapter(
              mangaId: chapter.mangaId,
              chapterId: chapter.id,
            ).value,
          );
      final notifications = NotificationService();
      addTearDown(notifications.dispose);
      final storage = _MemoryStorage();
      List<MangaChapter>? submitted;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            notificationServiceProvider.overrideWithValue(notifications),
            mangaReadingRepositoryProvider.overrideWithValue(
              MangaReadingRepository(storage),
            ),
            mangaReaderSettingsProvider.overrideWith(
              () => _SwipeSettings(const MangaReaderSettings()),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: MangaChapterList(
                chapters: chapters,
                downloads: [
                  saved(chapters.first, TaskStatus.complete),
                  saved(chapters.last, TaskStatus.paused),
                ],
                onDownloadSelected: (rows) async {
                  submitted = rows;
                  return 0;
                },
              ),
            ),
          ),
        ),
      );
      final visible = find.text('Chapter 1600').hitTestable();
      final first = find.text('Chapter 1').hitTestable();
      expect(
        visible.evaluate().length + first.evaluate().length,
        greaterThan(0),
      );
      await tester.longPress(visible.evaluate().isNotEmpty ? visible : first);
      await tester.pump();
      await tester.tap(find.byTooltip('تحديد جميع الفصول'));
      await tester.pump();
      final original = debugPrint;
      final work = <String>[];
      var comparisons = 0;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message?.startsWith('DETAILS0203_') ?? false) work.add(message!);
        if (message == 'DETAILS0235_MANGA_BATCH_COMPARE') comparisons++;
      };
      try {
        await tester.tap(find.byKey(const ValueKey('batch-download-chapters')));
        await tester.pumpAndSettle();
      } finally {
        debugPrint = original;
      }
      expect(submitted?.map((row) => row.id), [
        for (var i = 2; i < count; i++) 'c$i',
      ]);
      expect(notifications.toasts.single.message, contains('تمت إضافة 1598'));
      expect(notifications.toasts.single.message, contains('تم تجاوز 2'));
      if (const bool.fromEnvironment('AW_CYCLE0203_INSTRUMENTED')) {
        const stock = bool.fromEnvironment('AW_CYCLE0203_STOCK');
        expect(work, ['DETAILS0203_SELECTED_REFERENCES=${stock ? count : 0}']);
        debugPrint('DETAILS0203 selected intermediate references=$work');
      }
      if (const bool.fromEnvironment('AW_CYCLE0235_INSTRUMENTED')) {
        const stock = bool.fromEnvironment('AW_CYCLE0235_STOCK');
        debugPrint('DETAILS0235 Manga batch sort comparisons=$comparisons');
        expect(comparisons, stock ? greaterThanOrEqualTo(1597) : 0);
      }
      await tester.pump(const Duration(seconds: 1));
    },
  );

  const chapter = MangaChapter(
    id: 'c1',
    mangaId: 'm1',
    url: 'https://example.test/c1',
    name: 'Chapter 1',
    number: 1,
  );

  testWidgets('chapter list uses one sliver scroll tree', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_MemoryStorage()),
          mangaReadingRepositoryProvider.overrideWithValue(
            MangaReadingRepository(_MemoryStorage()),
          ),
          mangaReaderSettingsProvider.overrideWith(
            () => _SwipeSettings(const MangaReaderSettings()),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: MangaChapterList(chapters: <MangaChapter>[chapter]),
          ),
        ),
      ),
    );

    expect(find.byType(CustomScrollView), findsOneWidget);
    expect(find.byType(ListView), findsNothing);
  });

  testWidgets('chapter list shows page progress and has no swipe actions', (
    tester,
  ) async {
    final repository = MangaReadingRepository(_MemoryStorage());
    await repository.save(
      const MangaReadingProgress(
        mangaId: 'm1',
        chapterId: 'c1',
        pageIndex: 4,
        pageCount: 10,
        updatedAt: 100,
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_MemoryStorage()),
          mangaReadingRepositoryProvider.overrideWithValue(repository),
          mangaReaderSettingsProvider.overrideWith(
            () => _SwipeSettings(const MangaReaderSettings()),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: MangaChapterList(chapters: <MangaChapter>[chapter]),
          ),
        ),
      ),
    );

    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            widget.textSpan?.toPlainText(includeSemanticsLabels: false) ==
                'Chapter 1 • 5/10',
      ),
      findsOneWidget,
    );
    expect(find.byType(Dismissible), findsNothing);
  });

  testWidgets('long press selects chapters and read actions update them', (
    tester,
  ) async {
    final repository = MangaReadingRepository(_MemoryStorage());
    const chapters = <MangaChapter>[
      MangaChapter(
        id: 'c2',
        mangaId: 'm1',
        url: 'https://example.test/c2',
        name: 'Chapter 2',
        number: 2,
      ),
      chapter,
    ];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_MemoryStorage()),
          mangaReadingRepositoryProvider.overrideWithValue(repository),
          mangaReaderSettingsProvider.overrideWith(
            () => _SwipeSettings(const MangaReaderSettings()),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(body: MangaChapterList(chapters: chapters)),
        ),
      ),
    );

    await tester.longPress(find.text('Chapter 2'));
    await tester.pump();

    expect(find.text('تم تحديد 1'), findsOneWidget);
    expect(find.text('تمت قراءته'), findsOneWidget);
    expect(find.text('غير مقروء'), findsOneWidget);

    await tester.tap(find.text('Chapter 1'));
    await tester.pump();
    expect(find.text('تم تحديد 2'), findsOneWidget);

    await tester.tap(find.text('تمت قراءته'));
    await tester.pumpAndSettle();

    expect(repository.get('m1', 'c1')?.isRead, isTrue);
    expect(repository.get('m1', 'c2')?.isRead, isTrue);
    expect(find.textContaining('تم تحديد'), findsNothing);
  });

  testWidgets('batch download skips chapters already queued or completed', (
    tester,
  ) async {
    const chapters = <MangaChapter>[
      chapter,
      MangaChapter(
        id: 'c2',
        mangaId: 'm1',
        url: 'https://example.test/c2',
        name: 'Chapter 2',
        number: 2,
      ),
    ];
    final existingId = logicalDownloadIdForMangaChapter(
      mangaId: chapter.mangaId,
      chapterId: chapter.id,
    ).value;
    final existing = DownloadItem(
      task: DownloadTaskPresentation(
        taskId: 'queued-c1',
        url: chapter.url,
        filename: 'chapter-c1',
      ),
      status: TaskStatus.running,
      progress: 0.2,
      item: MultimediaItem(
        title: 'Manga',
        url: 'manga://m1',
        posterUrl: '',
        contentType: MultimediaContentType.manga,
      ),
      mediaKind: DownloadMediaKind.mangaChapter,
      logicalId: existingId,
      chapter: chapter,
      timestamp: 1,
    );
    List<MangaChapter>? submitted;
    final notifications = NotificationService();
    addTearDown(notifications.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_MemoryStorage()),
          notificationServiceProvider.overrideWithValue(notifications),
          mangaReadingRepositoryProvider.overrideWithValue(
            MangaReadingRepository(_MemoryStorage()),
          ),
          mangaReaderSettingsProvider.overrideWith(
            () => _SwipeSettings(const MangaReaderSettings()),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: MangaChapterList(
              chapters: chapters,
              downloads: <DownloadItem>[existing],
              onDownloadSelected: (selected) async {
                submitted = selected;
                return 0;
              },
            ),
          ),
        ),
      ),
    );

    await tester.longPress(find.text('Chapter 1'));
    await tester.pump();
    await tester.tap(find.text('Chapter 2'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('batch-download-chapters')));
    await tester.pumpAndSettle();

    expect(submitted?.map((chapter) => chapter.id), ['c2']);
    expect(notifications.toasts, hasLength(1));
    expect(notifications.toasts.single.message, contains('تمت إضافة 1'));
    expect(notifications.toasts.single.message, contains('تم تجاوز 1'));
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('batch download sorts decimal and special chapters ascending', (
    tester,
  ) async {
    const chapters = <MangaChapter>[
      MangaChapter(
        id: 'special',
        mangaId: 'm1',
        url: 'https://example.test/special',
        name: 'Special',
      ),
      MangaChapter(
        id: 'c25',
        mangaId: 'm1',
        url: 'https://example.test/c25',
        name: 'Chapter 2.5',
        number: 2.5,
      ),
      MangaChapter(
        id: 'c1',
        mangaId: 'm1',
        url: 'https://example.test/c1',
        name: 'Chapter 1',
        number: 1,
      ),
    ];
    List<MangaChapter>? submitted;
    final notifications = NotificationService();
    addTearDown(notifications.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_MemoryStorage()),
          notificationServiceProvider.overrideWithValue(notifications),
          mangaReadingRepositoryProvider.overrideWithValue(
            MangaReadingRepository(_MemoryStorage()),
          ),
          mangaReaderSettingsProvider.overrideWith(
            () => _SwipeSettings(const MangaReaderSettings()),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: MangaChapterList(
              chapters: chapters,
              onDownloadSelected: (selected) async {
                submitted = selected;
                return 0;
              },
            ),
          ),
        ),
      ),
    );

    await tester.longPress(find.text('Special'));
    await tester.pump();
    await tester.tap(find.text('Chapter 2.5'));
    await tester.pump();
    await tester.tap(find.text('Chapter 1'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('batch-download-chapters')));
    await tester.pumpAndSettle();

    expect(submitted?.map((chapter) => chapter.id), ['c1', 'c25', 'special']);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('batch download always places special chapters after numbered', (
    tester,
  ) async {
    const chapters = <MangaChapter>[
      MangaChapter(
        id: 'special',
        mangaId: 'm1',
        url: 'https://example.test/special',
        name: 'A Special',
      ),
      MangaChapter(
        id: 'c2',
        mangaId: 'm1',
        url: 'https://example.test/c2',
        name: 'Chapter 2',
        number: 2,
      ),
      MangaChapter(
        id: 'c1',
        mangaId: 'm1',
        url: 'https://example.test/c1',
        name: 'Chapter 1',
        number: 1,
      ),
    ];
    List<MangaChapter>? submitted;
    final notifications = NotificationService();
    addTearDown(notifications.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_MemoryStorage()),
          notificationServiceProvider.overrideWithValue(notifications),
          mangaReadingRepositoryProvider.overrideWithValue(
            MangaReadingRepository(_MemoryStorage()),
          ),
          mangaReaderSettingsProvider.overrideWith(
            () => _SwipeSettings(const MangaReaderSettings()),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: MangaChapterList(
              chapters: chapters,
              onDownloadSelected: (selected) async {
                submitted = selected;
                return 0;
              },
            ),
          ),
        ),
      ),
    );

    await tester.longPress(find.text('A Special'));
    await tester.pump();
    await tester.tap(find.text('Chapter 2'));
    await tester.pump();
    await tester.tap(find.text('Chapter 1'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('batch-download-chapters')));
    await tester.pumpAndSettle();

    expect(submitted?.map((chapter) => chapter.id), ['c1', 'c2', 'special']);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('disposing during batch download does not touch widget ref', (
    tester,
  ) async {
    final batch = Completer<int>();
    final notifications = NotificationService();
    addTearDown(notifications.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_MemoryStorage()),
          notificationServiceProvider.overrideWithValue(notifications),
          mangaReadingRepositoryProvider.overrideWithValue(
            MangaReadingRepository(_MemoryStorage()),
          ),
          mangaReaderSettingsProvider.overrideWith(
            () => _SwipeSettings(const MangaReaderSettings()),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: MangaChapterList(
              chapters: const <MangaChapter>[chapter],
              onDownloadSelected: (_) => batch.future,
            ),
          ),
        ),
      ),
    );

    await tester.longPress(find.text(chapter.displayName));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('batch-download-chapters')));
    await tester.pump();

    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    batch.complete(0);
    await tester.pump();

    expect(tester.takeException(), isNull);
  });

  testWidgets('idle chapter uses the same download icon as anime episodes', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_MemoryStorage()),
          mangaReadingRepositoryProvider.overrideWithValue(
            MangaReadingRepository(_MemoryStorage()),
          ),
          mangaReaderSettingsProvider.overrideWith(
            () => _SwipeSettings(const MangaReaderSettings()),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: MangaChapterList(
              chapters: const <MangaChapter>[chapter],
              onDownload: (_) {},
            ),
          ),
        ),
      ),
    );

    expect(find.byIcon(Icons.save_alt_rounded), findsOneWidget);
    expect(find.byIcon(Icons.download_rounded), findsNothing);
  });

  testWidgets(
    'downloading chapter replaces download button with progress ring',
    (tester) async {
      final logicalId = logicalDownloadIdForMangaChapter(
        mangaId: 'm1',
        chapterId: 'c1',
      ).value;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(_MemoryStorage()),
            mangaReadingRepositoryProvider.overrideWithValue(
              MangaReadingRepository(_MemoryStorage()),
            ),
            mangaReaderSettingsProvider.overrideWith(
              () => _SwipeSettings(const MangaReaderSettings()),
            ),
            downloadProgressProvider.overrideWithValue(
              <String, DownloadProgressData>{
                logicalId: const DownloadProgressData(
                  taskId: 'task-c1',
                  progress: 0.42,
                  status: TaskStatus.running,
                ),
              },
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: MangaChapterList(
                chapters: const <MangaChapter>[chapter],
                onDownload: (_) {},
              ),
            ),
          ),
        ),
      );

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('42%'), findsOneWidget);
      expect(find.byIcon(Icons.save_alt_rounded), findsNothing);
    },
  );

  for (final status in [
    TaskStatus.enqueued,
    TaskStatus.running,
    TaskStatus.waitingToRetry,
    TaskStatus.paused,
  ]) {
    testWidgets(
      '$status chapter progress opens the live page dialog and retains controls',
      (tester) async {
        final logicalId = logicalDownloadIdForMangaChapter(
          mangaId: 'm1',
          chapterId: 'c1',
        ).value;
        final progressKey = status == TaskStatus.waitingToRetry
            ? chapter.url
            : logicalId;
        final commands = _DownloadCommands();
        final storage = _MemoryStorage();
        DownloadProgressData progress(int completed, {TaskStatus? state}) =>
            DownloadProgressData(
              taskId: 'task-c1',
              progress: completed / 23,
              completedPages: completed,
              totalPages: 23,
              status: state ?? status,
            );
        final container = ProviderContainer(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            mangaReadingRepositoryProvider.overrideWithValue(
              MangaReadingRepository(storage),
            ),
            mangaReaderSettingsProvider.overrideWith(
              () => _SwipeSettings(const MangaReaderSettings()),
            ),
            downloadsProvider.overrideWith(() => commands),
            downloadProgressProvider.overrideWith(
              (ref) => ref.watch(_chapterDownloadProgress),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(_chapterDownloadProgress.notifier).publish({
          progressKey: progress(0),
        });
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: MangaChapterList(
                  chapters: const [chapter],
                  onDownload: (_) => fail('active chapter must not restart'),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        await tester.tap(
          find.byTooltip(
            status == TaskStatus.paused
                ? 'التنزيل متوقف مؤقتًا'
                : 'جارٍ تنزيل الفصل',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(DownloadProgressDialog), findsOneWidget);
        expect(find.text('0/23 صفحة'), findsOneWidget);
        expect(find.textContaining(' MB'), findsNothing);

        container.read(_chapterDownloadProgress.notifier).publish({
          progressKey: progress(12),
        });
        await tester.pump();
        expect(find.text('12/23 صفحة'), findsOneWidget);
        expect(
          find.descendant(of: find.byType(Dialog), matching: find.text('52%')),
          findsOneWidget,
        );
        final commandLabel = status == TaskStatus.paused
            ? 'استئناف'
            : 'إيقاف مؤقت';
        await tester.tap(find.text(commandLabel));
        await tester.pump();
        expect(commands.calls, [
          status == TaskStatus.paused ? 'resume:task-c1' : 'pause:task-c1',
        ]);

        await tester.tap(find.text('إغلاق'));
        await pumpUntil(
          tester,
          () => find.byType(DownloadProgressDialog).evaluate().isEmpty,
          'chapter progress dialog close',
        );
        expect(find.byType(DownloadProgressDialog), findsNothing);
        expect(find.byType(MangaChapterList), findsOneWidget);
        expect(
          container.read(_chapterDownloadProgress)[progressKey]?.completedPages,
          12,
        );
        expect(commands.calls, hasLength(1));

        await tester.tap(
          find.byTooltip(
            status == TaskStatus.paused
                ? 'التنزيل متوقف مؤقتًا'
                : 'جارٍ تنزيل الفصل',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        container.read(_chapterDownloadProgress.notifier).publish({
          progressKey: progress(23, state: TaskStatus.complete),
        });
        await tester.pump();
        expect(
          find.descendant(of: find.byType(Dialog), matching: find.text('100%')),
          findsOneWidget,
        );
        expect(find.text('إيقاف مؤقت'), findsNothing);
        expect(find.text('استئناف'), findsNothing);
        expect(find.text('إلغاء'), findsNothing);
        container.read(_chapterDownloadProgress.notifier).publish(const {});
        await pumpUntil(
          tester,
          () => find.byType(DownloadProgressDialog).evaluate().isEmpty,
          'removed chapter progress dialog dismissal',
        );
        expect(find.byType(DownloadProgressDialog), findsNothing);
        expect(find.byType(MangaChapterList), findsOneWidget);
      },
    );
  }

  testWidgets('completed chapter shows the completed-download delete action', (
    tester,
  ) async {
    final logicalId = logicalDownloadIdForMangaChapter(
      mangaId: 'm1',
      chapterId: 'c1',
    ).value;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_MemoryStorage()),
          mangaReadingRepositoryProvider.overrideWithValue(
            MangaReadingRepository(_MemoryStorage()),
          ),
          mangaReaderSettingsProvider.overrideWith(
            () => _SwipeSettings(const MangaReaderSettings()),
          ),
          downloadProgressProvider.overrideWithValue(
            <String, DownloadProgressData>{
              logicalId: const DownloadProgressData(
                taskId: 'task-c1',
                progress: 1,
                status: TaskStatus.complete,
              ),
            },
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: MangaChapterList(
              chapters: const <MangaChapter>[chapter],
              onDownload: (_) {},
            ),
          ),
        ),
      ),
    );

    expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);
    expect(find.byIcon(Icons.download_done_rounded), findsNothing);
    expect(find.byIcon(Icons.save_alt_rounded), findsNothing);
  });

  testWidgets('completed chapter trash targets the matched V2 download', (
    tester,
  ) async {
    final logicalId = logicalDownloadIdForMangaChapter(
      mangaId: 'm1',
      chapterId: 'c1',
    ).value;
    final completed = DownloadItem(
      task: DownloadTaskPresentation(
        taskId: 'manga-c1',
        url: chapter.url,
        filename: 'chapter-c1',
      ),
      status: TaskStatus.complete,
      progress: 1,
      item: MultimediaItem(
        title: 'Manga',
        url: 'https://animewitcher.com/manga/m1',
        posterUrl: '',
        contentType: MultimediaContentType.manga,
      ),
      chapter: chapter,
      mediaKind: DownloadMediaKind.mangaChapter,
      logicalId: logicalId,
      destinationPath: '/Downloads/manga/Manga/Chapter 1',
      timestamp: 1,
    );
    DownloadItem? deleted;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_MemoryStorage()),
          mangaReadingRepositoryProvider.overrideWithValue(
            MangaReadingRepository(_MemoryStorage()),
          ),
          mangaReaderSettingsProvider.overrideWith(
            () => _SwipeSettings(const MangaReaderSettings()),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: MangaChapterList(
              chapters: const <MangaChapter>[chapter],
              downloads: <DownloadItem>[completed],
              onDownload: (_) {},
              onDeleteDownload: (item) => deleted = item,
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byIcon(Icons.delete_outline_rounded));
    await tester.pump();

    expect(deleted, same(completed));
  });

  testWidgets('chapter list mirrors episode heading and sort toggle', (
    tester,
  ) async {
    const chapters = <MangaChapter>[
      MangaChapter(
        id: 'c2',
        mangaId: 'm1',
        url: 'https://example.test/c2',
        name: 'Chapter 2',
        number: 2,
      ),
      MangaChapter(
        id: 'c1',
        mangaId: 'm1',
        url: 'https://example.test/c1',
        name: 'Chapter 1',
        number: 1,
      ),
    ];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_MemoryStorage()),
          mangaReadingRepositoryProvider.overrideWithValue(
            MangaReadingRepository(_MemoryStorage()),
          ),
          mangaReaderSettingsProvider.overrideWith(
            () => _SwipeSettings(const MangaReaderSettings()),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(body: MangaChapterList(chapters: chapters)),
        ),
      ),
    );

    expect(find.text('الفصول'), findsOneWidget);
    final sort = find.byKey(
      const ValueKey<String>('manga-chapter-sort-toggle'),
    );
    double sortTurns() => tester
        .widget<RotationTransition>(
          find.descendant(of: sort, matching: find.byType(RotationTransition)),
        )
        .turns
        .value;
    expect(sortTurns(), 0.5);
    expect(
      tester.getTopLeft(find.text('Chapter 2')).dy,
      lessThan(tester.getTopLeft(find.text('Chapter 1')).dy),
    );

    await tester.tap(sort);
    await tester.pumpAndSettle();

    expect(sortTurns(), 0);
    expect(
      tester.getTopLeft(find.text('Chapter 1')).dy,
      lessThan(tester.getTopLeft(find.text('Chapter 2')).dy),
    );
  });

  testWidgets('manga chapter labels preserve bare server chapter numbers', (
    tester,
  ) async {
    const bareNameChapter = MangaChapter(
      id: 'c201',
      mangaId: 'm1',
      url: 'https://example.test/c201',
      name: '201',
      number: 201,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_MemoryStorage()),
          mangaReadingRepositoryProvider.overrideWithValue(
            MangaReadingRepository(_MemoryStorage()),
          ),
          mangaReaderSettingsProvider.overrideWith(
            () => _SwipeSettings(const MangaReaderSettings()),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: MangaChapterList(chapters: <MangaChapter>[bareNameChapter]),
          ),
        ),
      ),
    );

    expect(find.text('201'), findsOneWidget);
    expect(find.text('الفصل 201'), findsNothing);
  });

  testWidgets(
    'manga chapter sort follows and updates the shared anime setting',
    (tester) async {
      final storage = _MemoryStorage()
        ..playerSettings[episodeSortAscendingSettingKey] = false;
      const chapters = <MangaChapter>[
        MangaChapter(
          id: 'c2',
          mangaId: 'm1',
          url: 'https://example.test/c2',
          name: 'الفصل 2',
          number: 2,
        ),
        MangaChapter(
          id: 'c1',
          mangaId: 'm1',
          url: 'https://example.test/c1',
          name: 'الفصل 1',
          number: 1,
        ),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageServiceProvider.overrideWithValue(storage),
            mangaReadingRepositoryProvider.overrideWithValue(
              MangaReadingRepository(_MemoryStorage()),
            ),
            mangaReaderSettingsProvider.overrideWith(
              () => _SwipeSettings(const MangaReaderSettings()),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) => Column(
                  children: <Widget>[
                    Text(
                      'ascending:${ref.watch(episodeSortAscendingProvider)}',
                    ),
                    Expanded(child: MangaChapterList(chapters: chapters)),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.text('ascending:false'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('الفصل 1')).dy,
        lessThan(tester.getTopLeft(find.text('الفصل 2')).dy),
      );

      await tester.tap(find.byKey(const ValueKey('manga-chapter-sort-toggle')));
      await tester.pumpAndSettle();

      expect(find.text('ascending:true'), findsOneWidget);
      expect(storage.playerSettings[episodeSortAscendingSettingKey], isTrue);
      expect(
        tester.getTopLeft(find.text('الفصل 2')).dy,
        lessThan(tester.getTopLeft(find.text('الفصل 1')).dy),
      );
    },
  );

  testWidgets('read selection closes immediately while cloud sync is pending', (
    tester,
  ) async {
    final syncStarted = Completer<void>();
    final releaseSync = Completer<void>();
    final repository = MangaReadingRepository(
      _MemoryStorage(),
      syncReadStates: (_, __, ___) async {
        if (!syncStarted.isCompleted) syncStarted.complete();
        await releaseSync.future;
      },
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(_MemoryStorage()),
          mangaReadingRepositoryProvider.overrideWithValue(repository),
          mangaReaderSettingsProvider.overrideWith(
            () => _SwipeSettings(const MangaReaderSettings()),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: MangaChapterList(chapters: <MangaChapter>[chapter]),
          ),
        ),
      ),
    );

    await tester.longPress(find.text('Chapter 1'));
    await tester.pump();
    expect(find.text('تم تحديد 1'), findsOneWidget);

    await tester.tap(find.text('تمت قراءته'));
    await tester.pump();
    await syncStarted.future;

    expect(find.textContaining('تم تحديد'), findsNothing);
    expect(repository.get('m1', 'c1')?.isRead, isTrue);

    releaseSync.complete();
    await tester.pumpAndSettle();
  });
}
