import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/widgets/completed_download_chapter_card.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

final class _MemoryStorage extends MemoryStorageService {
  @override
  String? getString(String key) => settings[key] as String?;

  @override
  Future<void> setString(String key, String? value) async {
    if (value == null) {
      settings.remove(key);
    } else {
      settings[key] = value;
    }
  }

  @override
  Future<void> remove(String key) async {
    settings.remove(key);
  }
}

void main() {
  testWidgets(
    'UI145 saved chapter delete has a touch target independent of opening the chapter',
    (tester) async {
      final repo = MangaReadingRepository(_MemoryStorage());
      final item = DownloadItem(
        task: DownloadTaskPresentation(taskId: 'c', url: 'https://example.test/5'),
        status: TaskStatus.complete,
        progress: 1,
        timestamp: 1,
        item: MultimediaItem(
          title: 'كتاب الظلال',
          url: 'local:book',
          posterUrl: '',
          contentType: MultimediaContentType.manga,
        ),
        mediaKind: DownloadMediaKind.mangaChapter,
        chapter: const MangaChapter(
          id: '5',
          mangaId: 'book',
          url: 'local:book/5',
          name: 'الفصل 5',
          number: 5,
        ),
      );
      var deletes = 0, opens = 0;
      CardFlight? tappedRow;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [mangaReadingRepositoryProvider.overrideWithValue(repo)],
          child: MaterialApp(
            home: Scaffold(
              body: CompletedDownloadChapterCard(
                item: item,
                onOpen: () {
                  opens++;
                  tappedRow = CardFlight.take();
                },
                onDelete: () {
                  deletes++;
                  expect(CardFlight.take(), isNull);
                },
              ),
            ),
          ),
        ),
      );
      final btn = find.byTooltip('حذف الفصل');
      expect(tester.getSize(btn).width, greaterThanOrEqualTo(48));
      expect(tester.getSize(btn).height, greaterThanOrEqualTo(48));
      await tester.tapAt(tester.getCenter(btn) + const Offset(20, 0));
      await tester.pumpAndSettle();
      expect(deletes, 1);
      expect(opens, 0);
      await tester.tap(find.byType(CompletedDownloadChapterCard));
      expect(opens, 1);
      expect(tappedRow?.identity, (item.chapter!.mangaId, item.chapter!.id));
    },
  );
  testWidgets('completed manga chapter mirrors chapter read progress row', (
    tester,
  ) async {
    final repository = MangaReadingRepository(_MemoryStorage());
    await repository.save(
      const MangaReadingProgress(
        mangaId: 'm1',
        chapterId: 'c5',
        pageIndex: 4,
        pageCount: 10,
        updatedAt: 100,
      ),
    );
    final item = DownloadItem(
      task: DownloadTaskPresentation(
        taskId: 'manga-c5',
        url: 'https://example.test/c5',
        filename: 'c5',
      ),
      status: TaskStatus.complete,
      progress: 1,
      item: MultimediaItem(
        title: 'Manga',
        url: 'https://animewitcher.com/manga/m1',
        posterUrl: 'https://example.test/poster.jpg',
        contentType: MultimediaContentType.manga,
      ),
      chapter: const MangaChapter(
        id: 'c5',
        mangaId: 'm1',
        url: 'https://example.test/c5',
        name: 'Chapter 5',
        number: 5,
      ),
      mediaKind: DownloadMediaKind.mangaChapter,
      timestamp: 1,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mangaReadingRepositoryProvider.overrideWithValue(repository),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: CompletedDownloadChapterCard(
              item: item,
              onOpen: () {},
              onDelete: () {},
            ),
          ),
        ),
      ),
    );

    // The rich text's spoken progress label differs from its painted fraction.
    // find.text includes the span's semantics labels by default.
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is RichText &&
            widget.text.toPlainText(includeSemanticsLabels: false) ==
                'Chapter 5 • 5/10',
        description: 'the painted chapter title and 5/10 progress fraction',
      ),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel(RegExp('الصفحة 5 من 10')), findsWidgets);
    final progressBar = find.byKey(
      const ValueKey<String>('manga-chapter-current-progress'),
    );
    expect(tester.widget<LinearProgressIndicator>(progressBar).value, 0.5);
    expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });
}
