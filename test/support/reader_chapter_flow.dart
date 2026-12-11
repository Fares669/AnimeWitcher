import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_screen.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

// Real navigation and reader; the synthetic catalogue never opens a connection.
class _Source extends Fake implements AnimeWitcherProvider {
  @override
  String get packageName => 'fixture.reader';
  @override
  Future<List<MangaPage>> getMangaChapterPages(
    String url,
    MangaChapter chapter,
  ) async => const [];
}

class _Catalog extends ExtensionManager {
  @override
  List<AnimeWitcherProvider> build() => [_Source()];
}

class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => [];
}

class _Storage extends StorageService {
  @override
  String? getString(String key) => null;
  @override
  Future<void> setString(String key, String? value) async {}
}

class _Settings extends MangaReaderSettingsNotifier {
  @override
  MangaReaderSettings build() => const MangaReaderSettings(
    showReadingMode: false,
    keepScreenOn: false,
    fullScreen: false,
    defaultMode: MangaReaderMode.pagedRtl,
  );
}

String chapterName(int i) => 'الفصل $i';
Finder chapterTile(int i) => find.widgetWithText(ListTile, chapterName(i));
final readerTitle = find.byKey(const ValueKey('manga-reader-top-chrome'));

// Finite steps also work when a real device is still animating its page loader.
Future<void> finishReaderRoute(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
  await tester.pump();
}

Future<void> openReaderFixture(
  WidgetTester tester, {
  int count = 1000,
  int current = 741,
  bool blankName = false,
  double scale = 1,
  String Function(int index)? chapterUrl,
}) async {
  final chapters = List.generate(
    count,
    (i) => MangaChapter(
      id: 'c$i',
      mangaId: 'fixture',
      url: chapterUrl?.call(i) ?? 'fixture:$i',
      name: blankName && i == current ? '' : chapterName(i),
      number: i.toDouble() + (blankName && i == current ? 0.5 : 0),
    ),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        extensionManagerProvider.overrideWith(_Catalog.new),
        downloadsProvider.overrideWith(_Downloads.new),
        mangaReadingRepositoryProvider.overrideWithValue(
          MangaReadingRepository(_Storage()),
        ),
        mangaReaderSettingsProvider.overrideWith(_Settings.new),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => MangaReaderScreen(
                      manga: MultimediaItem(
                        title: 'كتاب الاختبار',
                        url: 'fixture:book',
                        posterUrl: '',
                        contentType: MultimediaContentType.manga,
                        provider: 'fixture.reader',
                      ),
                      chapter: chapters[current],
                      chapters: chapters,
                    ),
                  ),
                ),
                child: const Text('قراءة الكتاب'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('قراءة الكتاب'));
  await finishReaderRoute(tester);
}

Future<void> openChapterSheet(WidgetTester tester) async {
  await tester.tap(find.byTooltip('الفصول'));
  await finishReaderRoute(tester);
}

/// The selected chapter and the route underneath the sheet must actually change.
Future<void> readerChapterJourney(WidgetTester tester) async {
  await openReaderFixture(tester, count: 4, current: 1);
  await openChapterSheet(tester);
  await tester.binding.handlePopRoute();
  await finishReaderRoute(tester);
  expect(
    find.descendant(of: readerTitle, matching: find.text(chapterName(1))),
    findsOneWidget,
  );
  await openChapterSheet(tester);
  await tester.tap(chapterTile(2));
  await finishReaderRoute(tester);
  expect(
    find.descendant(of: readerTitle, matching: find.text(chapterName(2))),
    findsOneWidget,
  );
  expect(find.byType(BottomSheet), findsNothing);
  await tester.binding.handlePopRoute();
  // The outgoing route can still be mounted during its reverse transition.
  // Wait for that transition, rather than confusing presence with selection.
  await finishReaderRoute(tester);
  for (
    var i = 0;
    i < 12 && find.byType(MangaReaderScreen).evaluate().isNotEmpty;
    i++
  ) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(
    ModalRoute.of(tester.element(find.text('قراءة الكتاب')))?.isCurrent,
    isTrue,
  );
  expect(find.text('قراءة الكتاب'), findsOneWidget);
  expect(find.byType(MangaReaderScreen), findsNothing);
}
