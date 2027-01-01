import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_action_chip.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/widgets/completed_download_chapter_card.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_row.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('COMPLETED_CHAPTER_PROJECTION_BASELINE');
const _frame = ValueKey('completed-chapter-projection-work-frame');
const _book = 'saved-book-fixture';
const _count = 12;
const _brokenKey = ValueKey('saved-broken-chapter');
final _manga = MultimediaItem(
  title: 'كتاب محفوظ للقراءة',
  url: 'https://example.test/manga/$_book',
  posterUrl: '',
  contentType: MultimediaContentType.manga,
);

class _Account extends AnimeWitcherAccountService {
  _Account(StorageService storage)
    : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  String owner = 'first';
  final cloud = <String, Set<(String, String)>>{
    'first': {(_book, 'c1')},
    'second': {(_book, 'c2')},
  };
  final writes = <(String, String, List<String>, bool, bool)>[];

  @override
  bool get isSignedIn => true;

  @override
  bool isMangaChapterWatchedCached(String mangaId, String chapterId) =>
      cloud[owner]!.contains((mangaId, chapterId));

  @override
  Future<void> setMangaChaptersWatched({
    required String mangaId,
    required Iterable<String> chapterIds,
    required bool watched,
    bool waitForRemoteAck = true,
  }) async {
    final ids = chapterIds.toList();
    writes.add((owner, mangaId, ids, watched, waitForRemoteAck));
    for (final id in ids) {
      if (watched) {
        cloud[owner]!.add((mangaId, id));
      } else {
        cloud[owner]!.remove((mangaId, id));
      }
    }
  }
}

DownloadItem _saved(int i) => DownloadItem(
  task: DownloadTaskPresentation(
    taskId: 'saved-c$i',
    url: 'https://example.test/manga/$_book/c$i',
    filename: 'c$i',
  ),
  item: _manga,
  chapter: MangaChapter(
    id: 'c$i',
    mangaId: _book,
    url: 'https://example.test/manga/$_book/c$i',
    name: 'الفصل ${i + 1}',
    number: (i + 1).toDouble(),
  ),
  status: TaskStatus.complete,
  progress: 1,
  timestamp: i,
  mediaKind: DownloadMediaKind.mangaChapter,
);

final _broken = DownloadItem(
  task: const DownloadTaskPresentation(taskId: 'saved-broken', url: 'local:broken'),
  item: _manga,
  status: TaskStatus.complete,
  progress: 1,
  timestamp: 0,
  mediaKind: DownloadMediaKind.mangaChapter,
);

Finder _card(int i) => find.byKey(ValueKey('saved-c$i'));
Finder _row(int i) => find.descendant(of: _card(i), matching: find.byType(MangaChapterRow));
Finder _meter(int i) => find.descendant(
  of: _row(i), matching: find.byKey(const ValueKey('manga-chapter-current-progress')),
);
Finder _delete(int i) => find.descendant(of: _card(i), matching: find.byTooltip('حذف الفصل'));

MangaReadingProgress _progress(
  String manga,
  String chapter,
  int page, {
  required int updated,
  bool read = false,
  bool bookmarked = false,
}) => MangaReadingProgress(
  mangaId: manga,
  chapterId: chapter,
  pageIndex: page,
  pageCount: 10,
  updatedAt: updated,
  isRead: read,
  isBookmarked: bookmarked,
);

class _Mount {
  final storage = MemoryStorageService();
  late final account = _Account(storage);
  late final ProviderContainer container;
  final items = [for (var i = 0; i < _count; i++) _saved(i)];
  final focuses = [for (var i = 0; i < _count; i++) FocusNode()];
  final deleting = ValueNotifier(false);
  final selecting = ValueNotifier(false);
  final opens = <(String, Object?)>[];
  final deletes = <String>[];

  MangaReadingRepository get repository => container.read(mangaReadingRepositoryProvider);

  MangaChapterRow row(WidgetTester t, int i) => t.widget<MangaChapterRow>(_row(i));

  Future<void> mount(WidgetTester t) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    final previousHighlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    t.view.physicalSize = const Size(900, 1200);
    t.view.devicePixelRatio = 1;
    container = ProviderContainer(overrides: [
      storageServiceProvider.overrideWithValue(storage),
      animeWitcherAccountServiceProvider.overrideWithValue(account),
    ]);
    addTearDown(() {
      container.dispose();
      deleting.dispose();
      selecting.dispose();
      for (final focus in focuses) {
        focus.dispose();
      }
      t.view.reset();
      debugDefaultTargetPlatformOverride = previousPlatform;
      FocusManager.instance.highlightStrategy = previousHighlight;
    });

    // Seed through the real production repository. The fixture substitutes
    // only local bytes and the account service's cached cloud membership.
    await repository.save(_progress(_book, 'c0', 1, updated: 1));
    await repository.save(_progress(_book, 'c3', 0, updated: 1));
    await t.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.android),
        home: RepaintBoundary(
          key: _frame,
          child: Scaffold(body: ValueListenableBuilder<bool>(
            valueListenable: selecting,
            builder: (_, selection, __) => ListView(
              padding: const EdgeInsets.all(12),
              children: [
                for (var i = 0; i < items.length; i++)
                  CompletedDownloadChapterCard(
                    key: ValueKey('saved-c$i'),
                    item: items[i],
                    focusNode: focuses[i],
                    selected: selection && i == 4,
                    selecting: selection,
                    deletePending: i == 0 ? deleting : null,
                    onOpen: () => opens.add((items[i].id, CardFlight.take()?.identity)),
                    onDelete: () => deletes.add(items[i].id),
                  ),
                CompletedDownloadChapterCard(
                  key: _brokenKey,
                  item: _broken,
                  selecting: selection,
                  onOpen: () => opens.add((_broken.id, CardFlight.take()?.identity)),
                  onDelete: () => deletes.add(_broken.id),
                ),
              ],
            ),
          )),
        ),
      ),
    ));
    await t.pumpAndSettle();
    expect(find.byType(CompletedDownloadChapterCard), findsNWidgets(_count + 1));
    expect(find.byType(MangaChapterRow), findsNWidgets(_count));
    expect(Directionality.of(t.element(_row(0))), TextDirection.rtl);
    expect(find.descendant(of: find.byKey(_brokenKey), matching: find.byType(MangaChapterRow)), findsNothing);
    expect(find.text('بيانات الفصل غير متوفرة'), findsOneWidget);
    expect(row(t, 0).progressLabel, '2/10');
    expect(row(t, 1).progress?.isRead, isTrue);
    expect(row(t, 2).progress, isNull);
    expect(row(t, 3).progressLabel, '1/10');
    expect(row(t, 3).progress?.isBookmarked, isFalse);
    expect(account.writes, isEmpty);
  }
}

Future<String> _pixels(WidgetTester t) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  return (await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      return sha256.convert(bytes.buffer.asUint8List(
        bytes.offsetInBytes, bytes.lengthInBytes,
      )).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

class _Trace {
  _Trace(WidgetTester t)
    : cards = [for (var i = 0; i < _count; i++) t.element(_card(i))],
      rows = [for (var i = 0; i < _count; i++) t.element(_row(i))],
      malformed = t.element(find.byKey(_brokenKey));

  final List<Element> cards;
  final List<Element> rows;
  final Element malformed;
  final samples = <(List<int>, List<int>)>[];

  Future<void> measure(
    WidgetTester t, {
    required Set<int> changed,
    required int passes,
    required Future<void> Function() action,
  }) async {
    final cardBuilds = List<int>.filled(_count, 0);
    final rowBuilds = List<int>.filled(_count, 0);
    var malformedBuilds = 0;
    final old = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      old?.call(element, builtOnce);
      final cardIndex = cards.indexOf(element);
      final rowIndex = rows.indexOf(element);
      if (cardIndex >= 0) cardBuilds[cardIndex]++;
      if (rowIndex >= 0) rowBuilds[rowIndex]++;
      if (identical(malformed, element)) malformedBuilds++;
    };
    try {
      await action();
    } finally {
      debugOnRebuildDirtyWidget = old;
    }
    samples.add((cardBuilds, rowBuilds));
    expect(cardBuilds, [for (var i = 0; i < _count; i++) _stock || changed.contains(i) ? passes : 0]);
    expect(rowBuilds, cardBuilds);
    expect(malformedBuilds, 0);
    expect(find.byType(CompletedDownloadChapterCard, skipOffstage: false).evaluate(), unorderedEquals([...cards, malformed]));
    expect(find.byType(MangaChapterRow, skipOffstage: false).evaluate(), unorderedEquals(rows));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final readex = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      readex.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await readex.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  testWidgets('saved manga rows ignore unrelated reading writes but update exact progress and account scope', (t) async {
    final h = _Mount();
    await h.mount(t);
    final trace = _Trace(t);
    final focus = h.focuses[4];
    focus.requestFocus();
    await t.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, same(focus));
    final frames = <String>[await _pixels(t)];
    final beforeGeometry = [for (var i = 0; i < _count; i++) t.getRect(_card(i))];

    await trace.measure(t, changed: const {}, passes: 8, action: () async {
      for (var i = 0; i < 8; i++) {
        // A different chapter in this book, and a different book entirely,
        // advance through the same production reader-save/revision path.
        await h.repository.save(_progress(i.isEven ? _book : 'other-book', 'unmounted', i, updated: i + 1));
        await t.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus, same(focus));
        expect([for (var j = 0; j < _count; j++) t.getRect(_card(j))], beforeGeometry);
        expect(h.row(t, 1).progress?.isRead, isTrue);
        if (i % 2 == 1) frames.add(await _pixels(t));
      }
    });
    expect(frames, everyElement(frames.first));

    await trace.measure(t, changed: const {0}, passes: 1, action: () async {
      await h.repository.save(_progress(_book, 'c0', 4, updated: 2));
      await t.pumpAndSettle();
    });
    expect(h.row(t, 0).progressLabel, '5/10');
    expect(t.widget<LinearProgressIndicator>(_meter(0)).value, .5);
    expect(FocusManager.instance.primaryFocus, same(focus));
    frames.add(await _pixels(t));

    await trace.measure(t, changed: const {0}, passes: 1, action: () async {
      await h.repository.save(_progress(_book, 'c0', 9, updated: 3, read: true));
      await t.pumpAndSettle();
    });
    expect(h.row(t, 0).progress?.isRead, isTrue);
    expect(_meter(0), findsNothing);
    expect(h.account.writes, hasLength(1));
    final write = h.account.writes.single;
    expect((write.$1, write.$2, write.$4, write.$5), ('first', _book, true, false));
    expect(write.$3, ['c0']);
    expect(FocusManager.instance.primaryFocus, same(focus));
    frames.add(await _pixels(t));

    // Full-value equality must not swallow a non-rendered bookmark/timestamp.
    await trace.measure(t, changed: const {3}, passes: 1, action: () async {
      await h.repository.save(_progress(_book, 'c3', 0, updated: 4, bookmarked: true));
      await t.pumpAndSettle();
    });
    expect(h.row(t, 3).progress?.isBookmarked, isTrue);
    expect(h.row(t, 3).progress?.updatedAt, 4);
    expect(h.row(t, 3).progressLabel, '1/10');
    expect(FocusManager.instance.primaryFocus, same(focus));
    frames.add(await _pixels(t));
    expect(frames.last, frames[frames.length - 2]);

    final previousRepository = h.repository;
    await trace.measure(t, changed: const {1, 2}, passes: 1, action: () async {
      h.account.owner = 'second';
      h.container.read(accountDataRevisionProvider.notifier).bump();
      await t.pumpAndSettle();
    });
    expect(h.repository, isNot(same(previousRepository)));
    expect(h.row(t, 1).progress, isNull);
    expect(h.row(t, 2).progress?.isRead, isTrue);
    // Local progress remains authoritative even when cloud membership changes.
    expect(h.row(t, 0).progress?.isRead, isTrue);
    expect(h.row(t, 3).progress?.isBookmarked, isTrue);
    expect(FocusManager.instance.primaryFocus, same(focus));
    frames.add(await _pixels(t));

    debugPrint('COMPLETED_CHAPTER_WORK card/row=${trace.samples}');
    debugPrint('COMPLETED_CHAPTER_FRAMES ${frames.join(",")}');
    expect(frames, hasLength(9));

    // These are still the production archive action targets, not simplified
    // fixture rows. Pending deletion blocks only its own action; normal
    // play creates the chapter's CardFlight, selection never does.
    h.deleting.value = true;
    await t.pumpAndSettle();
    final chip = find.descendant(of: _card(0), matching: find.byType(EpisodeActionChip));
    expect(t.widget<EpisodeActionChip>(chip).enabled, isFalse);
    expect(t.widget<EpisodeActionChip>(find.descendant(of: _card(1), matching: find.byType(EpisodeActionChip))).enabled, isTrue);
    await t.tapAt(t.getCenter(_delete(0)));
    await t.pumpAndSettle();
    expect(h.deletes, isEmpty);
    h.deleting.value = false;
    await t.pumpAndSettle();
    await t.tap(_delete(0));
    await t.pumpAndSettle();
    expect(h.deletes, ['saved-c0']);
    expect(h.opens, isEmpty);
    await t.tapAt(t.getCenter(_row(0)));
    await t.pumpAndSettle();
    expect(h.opens, [('saved-c0', (_book, 'c0'))]);

    final malformedDelete = find.descendant(of: find.byKey(_brokenKey), matching: find.byTooltip('حذف الفصل'));
    await t.tap(malformedDelete);
    await t.pumpAndSettle();
    expect(h.deletes, ['saved-c0', 'saved-broken']);
    expect(h.opens, [('saved-c0', (_book, 'c0'))]);

    h.selecting.value = true;
    await t.pumpAndSettle();
    expect(h.row(t, 4).selected, isTrue);
    await h.repository.save(_progress('other-book', 'unmounted', 8, updated: 10));
    await t.pumpAndSettle();
    expect(h.row(t, 4).selected, isTrue);
    await t.tapAt(t.getCenter(_row(0)));
    await t.pumpAndSettle();
    expect(h.opens.last, ('saved-c0', null));
    await t.tapAt(t.getCenter(find.byKey(_brokenKey)));
    await t.pumpAndSettle();
    expect(h.opens.last, ('saved-broken', null));
    expect(t.takeException(), isNull);
  });
}
