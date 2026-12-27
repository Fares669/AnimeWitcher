import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/providers/episode_sort_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_screen.dart';
import 'package:animewitcher/features/library/presentation/widgets/completed_download_chapter_card.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
// Match the application's Material compatibility import.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
// Intercept the artwork path before any cache or real file lookup.
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../support/arabic_surface_capture.dart';

const _entry = 'فتح التنزيلات';
const _archiveCountCapture = ValueKey<String>('archive-count-capture');
const _alpha = 'أطلس الجبال';
const _beta = 'حكاية البحر';
const _alphaKey = 'mountains';
const _betaKey = 'sea';
const _useIos = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS});
final _selectionBar = find.byKey(const ValueKey('downloads-selection-bar'));

final class _NoArtworkPaths extends PathProviderPlatform {
  @override
  Future<String?> getApplicationSupportPath() async => null;
}

final class _ReadingFixture implements MangaReadingRepository {
  @override
  MangaReadingProgress? get(String mangaId, String chapterId) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('The fixture never records reading progress.');
}

final class _SortFixture extends EpisodeSortAscendingNotifier {
  @override
  bool build() => true;
}

final class _ArchiveFixture extends DownloadsNotifier {
  _ArchiveFixture(this.rows);

  final List<DownloadItem> rows;

  @override
  Future<List<DownloadItem>> build() async => rows;

  void replace(List<DownloadItem> rows) => state = AsyncData(rows);

  @override
  Future<void> removeDownload(DownloadItem item) =>
      throw StateError('The fixture never removes a local download.');

  @override
  Future<bool> removeDownloads(List<DownloadItem> rows) =>
      throw StateError('The fixture never removes a local group.');
}

List<DownloadItem> _series(
  String title,
  String key,
  int count, {
  bool manga = true,
}) => [
  for (var n = 1; n <= count; n++)
    DownloadItem(
      task: DownloadTaskPresentation(
        taskId: '$key-$n',
        url: 'https://downloads.invalid/$key/$n',
        filename: 'fixture-$n',
      ),
      item: MultimediaItem(
        title: title,
        url: 'fixture:$key',
        posterUrl: '',
        contentType: manga
            ? MultimediaContentType.manga
            : MultimediaContentType.anime,
      ),
      chapter: manga
          ? MangaChapter(
              id: '$key-$n',
              mangaId: key,
              url: 'fixture:$key/$n',
              name: 'الفصل $n',
              number: n.toDouble(),
            )
          : null,
      episode: manga
          ? null
          : Episode(name: 'Episode $n', url: 'fixture:$key/$n', episode: n),
      mediaKind: manga
          ? DownloadMediaKind.mangaChapter
          : DownloadMediaKind.videoEpisode,
      logicalId: 'fixture-$key-$n',
      status: TaskStatus.complete,
      progress: 1,
      timestamp: n,
    ),
];

final class _ArchiveSelectionProbe {
  int hiddenIdReads = 0;
}

String _archiveProbeTitle(int n) => 'عنوان أرشيف $n';

final class _ArchiveProbeRow extends DownloadItem {
  _ArchiveProbeRow(this.index, this.probe)
    : super(
        task: DownloadTaskPresentation(
          taskId: 'fixture-tail-$index',
          url: 'https://downloads.invalid/tail/$index',
          filename: 'fixture-$index.cbz',
        ),
        item: MultimediaItem(
          title: _archiveProbeTitle(index),
          url: 'fixture:tail-series-$index',
          posterUrl: '',
          contentType: MultimediaContentType.manga,
        ),
        chapter: MangaChapter(
          id: 'fixture-tail-chapter-$index',
          mangaId: 'fixture-tail-series-$index',
          url: 'fixture:tail-chapter-$index',
          name: 'الفصل الأول',
          number: 1,
        ),
        mediaKind: DownloadMediaKind.mangaChapter,
        logicalId: 'fixture-tail-logical-$index',
        status: TaskStatus.complete,
        progress: 1,
        timestamp: index,
      );

  static const firstHidden = 32;
  static const count = 320;
  final int index;
  final _ArchiveSelectionProbe probe;

  @override
  String get id {
    if (index >= firstHidden) probe.hiddenIdReads++;
    return super.id;
  }
}

Future<_ArchiveFixture> _openDownloads(
  WidgetTester t,
  List<DownloadItem> rows, {
  Locale locale = const Locale('ar'),
  Size size = const Size(390, 844),
  double scale = 1.3,
  bool captureCounts = false,
}) async {
  final previousPaths = PathProviderPlatform.instance;
  PathProviderPlatform.instance = _NoArtworkPaths();
  addTearDown(() => PathProviderPlatform.instance = previousPaths);
  t.view.physicalSize = size * 2;
  t.view.devicePixelRatio = 2;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  final archive = _ArchiveFixture(rows);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        downloadsProvider.overrideWith(() => archive),
        downloadProgressProvider.overrideWith((_) => const {}),
        downloadManagerV2Provider.overrideWith(
          (_) => throw StateError('The fixture does not start transfers.'),
        ),
        storageServiceProvider.overrideWith(
          (_) => throw StateError('The fixture does not open storage.'),
        ),
        episodeSortAscendingProvider.overrideWith(_SortFixture.new),
        mangaReadingRepositoryProvider.overrideWith((_) => _ReadingFixture()),
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      ],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null),
        builder: captureCounts
            ? (_, child) =>
                  RepaintBoundary(key: _archiveCountCapture, child: child)
            : null,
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
  return archive;
}

AppLocalizations _l10n(WidgetTester t) =>
    AppLocalizations.of(t.element(find.byType(DownloadsScreen)))!;

Future<void> _selectTab(WidgetTester t, {required bool completed}) async {
  final l10n = _l10n(t);
  final tab = find.text(
    completed ? l10n.downloadsTabCompleted : l10n.downloads,
  );
  expect(tab.hitTestable(), findsOneWidget);
  await t.tap(tab);
  await t.pumpAndSettle();
  expect(
    t.widget<TabBarView>(find.byType(TabBarView)).controller!.index,
    completed ? 1 : 0,
  );
}

Finder _chapter(String key, int number) => find.byWidgetPredicate(
  (w) => w is CompletedDownloadChapterCard && w.key == ValueKey('$key-$number'),
);

Future<void> _tapTitle(WidgetTester t, String label) async {
  final title = find.text(label).hitTestable();
  expect(title, findsOneWidget);
  await t.tap(title);
  await t.pumpAndSettle();
}

Future<void> _focusTitle(WidgetTester t, String label) async {
  // Traverse real controls and stop only on the group title's ListTile
  // InkWell, never a nested chapter or the group action button.
  final tile = find.ancestor(
    of: find.text(label),
    matching: find.byType(ListTile),
  );
  final outerInk = find.descendant(of: tile, matching: find.byType(InkWell));
  expect(tile, findsOneWidget);
  for (var i = 0; i < 12; i++) {
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus != null &&
        focus.findAncestorWidgetOfExactType<IconButton>() == null &&
        focus.findAncestorWidgetOfExactType<InkWell>() ==
            t.firstWidget<InkWell>(outerInk)) {
      return;
    }
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
  }
  fail('Keyboard traversal never reached the visible group title.');
}

bool _focusWithin(WidgetTester t, Finder target) {
  final element = t.element(target);
  final focusContext = FocusManager.instance.primaryFocus?.context;
  var contains = identical(focusContext, element);
  focusContext?.visitAncestorElements((ancestor) {
    if (identical(ancestor, element)) contains = true;
    return !contains;
  });
  return contains;
}

Future<void> _sendShiftF10(WidgetTester t) async {
  await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  try {
    await t.sendKeyEvent(LogicalKeyboardKey.f10);
  } finally {
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  }
  await t.pumpAndSettle();
}

void main() {
  setUpAll(loadArabicSurfaceFonts);

  for (final (language, size, scale, id) in [
    ('en', const Size(320, 800), 2.0, 'L514'),
    ('ar', const Size(320, 800), 2.0, 'L515'),
    ('ar', const Size(390, 844), 1.0, 'L516'),
  ]) {
    final english = language == 'en';
    final large = scale > 1;
    testWidgets(
      '$id completed archive counts preserve units and readable layout ($language/$scale)',
      (t) async {
        await _openDownloads(
          t,
          [
            ..._series('Garden', 'garden', 1, manga: false),
            ..._series('Desert', 'desert', 2, manga: false),
            ..._series('Lantern', 'lantern', 1),
            ..._series('Forest', 'forest', 2),
          ],
          locale: Locale(language),
          size: size,
          scale: scale,
          captureCounts: true,
        );
        await _selectTab(t, completed: true);
        await t.pump();
        await captureArabicSurface(t, _archiveCountCapture, 'count-$id');
        final seen = <({String text, TextDirection direction, int lines})>[];
        for (final name in ['Garden', 'Desert', 'Lantern', 'Forest']) {
          final title = find.text(name);
          await t.ensureVisible(title);
          await t.pumpAndSettle();
          final tile = find.ancestor(
            of: title,
            matching: find.byType(ExpansionTile),
          );
          final count = find.descendant(
            of: tile,
            matching: find.byWidgetPredicate(
              (w) =>
                  w is Text &&
                  w.textAlign == TextAlign.left &&
                  w.textDirection != null,
            ),
          );
          expect(count, findsOneWidget);
          await t.ensureVisible(count);
          await t.pumpAndSettle();
          expect(count.hitTestable(), findsOneWidget);
          final label = t.widget<Text>(count).data!;
          final para = t.renderObject<RenderParagraph>(count);
          final boxes = para.getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: label.length),
          );
          expect(boxes, isNotEmpty);
          expect(para.didExceedMaxLines, isFalse);
          expect(
            boxes.every(
              (box) =>
                  box.left >= -.5 &&
                  box.top >= -.5 &&
                  box.right <= para.size.width + .5 &&
                  box.bottom <= para.size.height + .5,
            ),
            isTrue,
          );
          seen.add((
            text: label,
            direction: para.textDirection,
            lines: boxes.map((b) => b.top.round()).toSet().length,
          ));
          final action = find.descendant(
            of: tile,
            matching: find.byType(IconButton),
          );
          await t.ensureVisible(action);
          await t.pumpAndSettle();
          expect(action.hitTestable(), findsOneWidget);
          expect(t.getSize(action).shortestSide, greaterThanOrEqualTo(48));
          expect(t.getRect(count).overlaps(t.getRect(action)), isFalse);
          if (!large) {
            // The ordinary title and count share the column next to the
            // delete action. The count need not be precisely centered on it.
            final actionBounds = t.getRect(action);
            final labelCenter = t.getRect(count).center;
            expect(
              labelCenter.dy,
              inInclusiveRange(actionBounds.top, actionBounds.bottom),
            );
            expect(labelCenter.dx, lessThan(actionBounds.left));
          }
        }
        debugPrint('ARCHIVE_COUNT $id $language $seen');
        expect(
          seen.map((x) => x.text),
          orderedEquals(
            english
                ? ['1 episode', '2 episodes', '1 chapter', '2 chapters']
                : ['حلقة', 'حلقتان', 'فصل', 'فصلان'],
          ),
        );
        expect(
          seen.map((x) => x.direction),
          everyElement(english ? TextDirection.ltr : TextDirection.rtl),
        );
        expect(seen.map((x) => x.lines), everyElement(1));
        // Expansion uses the inert record only; no reader or player route.
        await t.ensureVisible(find.text('Forest'));
        await t.pumpAndSettle();
        await _tapTitle(t, 'Forest');
        expect(_chapter('forest', 1), findsOneWidget);
        expect(t.takeException(), isNull);
      },
      variant: _useIos,
    );
  }

  testWidgets(
    'Completed archive retains independent expanded groups across download tabs',
    (t) async {
      await _openDownloads(t, [
        ..._series(_alpha, _alphaKey, 2),
        ..._series(_beta, _betaKey, 2),
      ]);
      await _selectTab(t, completed: true);
      expect(find.text(_alpha), findsOneWidget);
      expect(find.text(_beta), findsOneWidget);
      expect(_chapter(_alphaKey, 1), findsNothing);
      await _tapTitle(t, _alpha);
      expect(_chapter(_alphaKey, 1).hitTestable(), findsOneWidget);
      expect(_chapter(_alphaKey, 2).hitTestable(), findsOneWidget);
      expect(_chapter(_betaKey, 1), findsNothing);
      await _selectTab(t, completed: false);
      expect(find.text(_alpha), findsNothing);
      expect(find.text(_l10n(t).noDownloadsYet), findsOneWidget);
      await _selectTab(t, completed: true);
      debugPrint(
        'DOWNLOAD_ARCHIVE_TAB small '
        'restored=${_chapter(_alphaKey, 1).hitTestable().evaluate().length} '
        'other=${_chapter(_betaKey, 1).evaluate().length}',
      );
      expect(_chapter(_alphaKey, 1).hitTestable(), findsOneWidget);
      expect(_chapter(_alphaKey, 2).hitTestable(), findsOneWidget);
      expect(_chapter(_betaKey, 1), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: _useIos,
  );

  testWidgets(
    'Completed archive restores a virtualized expanded group without mounting every chapter',
    (t) async {
      await _openDownloads(t, _series(_alpha, _alphaKey, 65));
      await _selectTab(t, completed: true);
      await _tapTitle(t, _alpha);
      expect(_chapter(_alphaKey, 1).hitTestable(), findsOneWidget);
      expect(_chapter(_alphaKey, 65), findsNothing);
      await _selectTab(t, completed: false);
      await _selectTab(t, completed: true);
      debugPrint(
        'DOWNLOAD_ARCHIVE_TAB large '
        'restored=${_chapter(_alphaKey, 1).hitTestable().evaluate().length} '
        'mounted=${find.byType(CompletedDownloadChapterCard).evaluate().length}',
      );
      expect(_chapter(_alphaKey, 1).hitTestable(), findsOneWidget);
      expect(_chapter(_alphaKey, 65), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: _useIos,
  );

  testWidgets(
    'Completed archive keeps intentionally closed groups closed on tab return',
    (t) async {
      await _openDownloads(t, _series(_alpha, _alphaKey, 2));
      await _selectTab(t, completed: true);
      await _focusTitle(t, _alpha);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(_chapter(_alphaKey, 1).hitTestable(), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(_chapter(_alphaKey, 1), findsNothing);
      await _selectTab(t, completed: false);
      await _selectTab(t, completed: true);
      expect(_chapter(_alphaKey, 1), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: _useIos,
  );

  testWidgets(
    'Completed archive does not reopen a group removed while the queue was visible',
    (t) async {
      final alpha = _series(_alpha, _alphaKey, 2);
      final beta = _series(_beta, _betaKey, 1);
      final archive = await _openDownloads(t, [...alpha, ...beta]);
      await _selectTab(t, completed: true);
      await _tapTitle(t, _alpha);
      expect(_chapter(_alphaKey, 1).hitTestable(), findsOneWidget);
      await _selectTab(t, completed: false);
      archive.replace(beta);
      await t.pumpAndSettle();
      archive.replace([...alpha, ...beta]);
      await t.pumpAndSettle();
      await _selectTab(t, completed: true);
      expect(find.text(_alpha).hitTestable(), findsOneWidget);
      expect(_chapter(_alphaKey, 1), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: _useIos,
  );

  testWidgets(
    'Completed archive keyboard selection can toggle exactly the focused group',
    (t) async {
      await _openDownloads(t, [
        ..._series(_alpha, _alphaKey, 2),
        ..._series(_beta, _betaKey, 2),
      ]);
      await _selectTab(t, completed: true);
      await _focusTitle(t, _alpha);
      final focused = FocusManager.instance.primaryFocus;
      expect(_selectionBar, findsNothing);

      await _sendShiftF10(t);
      debugPrint(
        'ARCHIVE_GROUP_KEYBOARD '
        'dock=${_selectionBar.evaluate().length} '
        'selectedTwo=${find.text('2 محدد').evaluate().length}',
      );
      expect(_selectionBar, findsOneWidget);
      expect(find.text('2 محدد').hitTestable(), findsOneWidget);
      expect(find.byTooltip('إلغاء تحديد المجموعة'), findsOneWidget);
      expect(find.byTooltip('تحديد المجموعة'), findsOneWidget);
      expect(_chapter(_alphaKey, 1), findsNothing);
      expect(_chapter(_betaKey, 1), findsNothing);
      expect(FocusManager.instance.primaryFocus, same(focused));

      await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await t.pumpAndSettle();
      expect(_selectionBar, findsNothing);
      expect(FocusManager.instance.primaryFocus, same(focused));
      expect(t.takeException(), isNull);
    },
    variant: _useIos,
  );

  testWidgets(
    'Completed archive keyboard selection on a chapter still selects only one chapter',
    (t) async {
      await _openDownloads(t, _series(_alpha, _alphaKey, 2));
      await _selectTab(t, completed: true);
      await _tapTitle(t, _alpha);
      final chapter = _chapter(_alphaKey, 1);
      expect(chapter.hitTestable(), findsOneWidget);
      for (var i = 0; i < 12 && !_focusWithin(t, chapter); i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pumpAndSettle();
      }
      expect(_focusWithin(t, chapter), isTrue);
      await _sendShiftF10(t);
      expect(_selectionBar, findsOneWidget);
      expect(find.text('1 محدد').hitTestable(), findsOneWidget);
      expect(find.text('2 محدد'), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: _useIos,
  );

  testWidgets(
    'Completed archive titles show both distinguishing Arabic endings at large type',
    (t) async {
      const common = 'الرحلة إلى مدينة الجبال';
      const east = 'شرقًا';
      const west = 'غربًا';
      const easternTitle = '$common $east';
      const westernTitle = '$common $west';
      await _openDownloads(t, [
        ..._series(easternTitle, _alphaKey, 2),
        ..._series(westernTitle, _betaKey, 2),
      ]);
      t.view.physicalSize = const Size(640, 1480);
      t.platformDispatcher.textScaleFactorTestValue = 2.2;
      await t.pumpAndSettle();
      await _selectTab(t, completed: true);

      final visibleSuffixes = <bool>[];
      final clippedTitles = <bool>[];
      for (final (name, suffix) in [
        (easternTitle, east),
        (westernTitle, west),
      ]) {
        final label = find.text(name);
        await t.ensureVisible(label);
        await t.pumpAndSettle();
        final render = t.renderObject<RenderParagraph>(label);
        final boxes = render.getBoxesForSelection(
          TextSelection(
            baseOffset: name.length - suffix.length,
            extentOffset: name.length,
          ),
        );
        final visible =
            boxes.isNotEmpty &&
            boxes.every(
              (box) =>
                  box.left >= -.5 &&
                  box.top >= -.5 &&
                  box.right <= render.size.width + .5 &&
                  box.bottom <= render.size.height + .5,
            );
        visibleSuffixes.add(visible);
        clippedTitles.add(render.didExceedMaxLines);
        debugPrint(
          'DOWNLOAD_ARCHIVE_TITLE suffix=$suffix visible=$visible '
          'clipped=${render.didExceedMaxLines} size=${render.size} '
          'boxes=${boxes.length}',
        );
        expect(label.hitTestable(), findsOneWidget);
      }
      expect(visibleSuffixes, [true, true]);
      expect(clippedTitles, [false, false]);

      final easternLabel = find.text(easternTitle);
      await t.ensureVisible(easternLabel);
      await t.pumpAndSettle();
      await _tapTitle(t, easternTitle);
      expect(_chapter(_alphaKey, 1), findsOneWidget);
      expect(_chapter(_betaKey, 1), findsNothing);
      await _tapTitle(t, easternTitle);
      expect(_chapter(_alphaKey, 1), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: _useIos,
  );

  testWidgets(
    'Completed archive titles retain their compact normal line budget and expand',
    (t) async {
      await _openDownloads(t, _series(_alpha, _alphaKey, 2));
      t.view.physicalSize = const Size(640, 1480);
      t.platformDispatcher.textScaleFactorTestValue = 1;
      await t.pumpAndSettle();
      await _selectTab(t, completed: true);
      final label = find.text(_alpha).hitTestable();
      final title = t.renderObject<RenderParagraph>(label);
      final tile = find.ancestor(of: label, matching: find.byType(ListTile));
      debugPrint(
        'DOWNLOAD_ARCHIVE_TITLE_NORMAL title=${title.size} '
        'tile=${t.getSize(tile)}',
      );
      expect(t.widget<Text>(label).maxLines, 2);
      expect(title.didExceedMaxLines, isFalse);
      await _tapTitle(t, _alpha);
      expect(_chapter(_alphaKey, 1).hitTestable(), findsOneWidget);
      await _tapTitle(t, _alpha);
      expect(_chapter(_alphaKey, 1), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: _useIos,
  );

  testWidgets(
    'Completed archive selection stops reading hidden IDs once the visible group is matched',
    (t) async {
      final probe = _ArchiveSelectionProbe();
      await _openDownloads(t, [
        ..._series(_alpha, _alphaKey, 2),
        for (var n = 0; n < _ArchiveProbeRow.count; n++)
          _ArchiveProbeRow(n, probe),
      ]);
      await _selectTab(t, completed: true);
      final firstHidden = find.text(
        _archiveProbeTitle(_ArchiveProbeRow.firstHidden),
      );
      final lastHidden = find.text(
        _archiveProbeTitle(_ArchiveProbeRow.count - 1),
      );
      expect(firstHidden, findsNothing);
      expect(lastHidden, findsNothing);
      probe.hiddenIdReads = 0;

      await t.longPress(find.text(_alpha).hitTestable());
      await t.pumpAndSettle();
      expect(find.text('2 محدد').hitTestable(), findsOneWidget);
      expect(_chapter(_alphaKey, 1), findsNothing);
      expect(firstHidden, findsNothing);
      expect(lastHidden, findsNothing);
      debugPrint(
        'DOWNLOAD_ARCHIVE_SELECTION hiddenIdReads=${probe.hiddenIdReads}',
      );
      expect(probe.hiddenIdReads, 0);
      expect(t.takeException(), isNull);
    },
    variant: _useIos,
  );

  testWidgets(
    'Completed archive selection prunes a reused task ID without reselecting it',
    (t) async {
      final chosen = _series(_alpha, _alphaKey, 2);
      final other = _series(_beta, _betaKey, 2);
      final archive = await _openDownloads(t, [...chosen, ...other]);
      await _selectTab(t, completed: true);
      await t.longPress(find.text(_alpha).hitTestable());
      await t.pumpAndSettle();
      expect(find.text('2 محدد').hitTestable(), findsOneWidget);

      final old = chosen.first;
      final reused = DownloadItem(
        task: old.task,
        item: old.item,
        chapter: const MangaChapter(
          id: 'fixture-replacement-chapter',
          mangaId: _alphaKey,
          url: 'fixture:replacement-chapter',
          name: 'فصل بديل',
          number: 3,
        ),
        mediaKind: DownloadMediaKind.mangaChapter,
        logicalId: 'fixture-replacement-logical',
        status: TaskStatus.complete,
        progress: 1,
        timestamp: old.timestamp,
      );
      archive.replace([reused, chosen.last, ...other]);
      await t.pumpAndSettle();
      expect(find.text('1 محدد').hitTestable(), findsOneWidget);
      expect(find.text('2 محدد'), findsNothing);
      archive.replace([...chosen, ...other]);
      await t.pumpAndSettle();
      expect(find.text('1 محدد').hitTestable(), findsOneWidget);
      expect(find.text('2 محدد'), findsNothing);
      expect(_chapter(_alphaKey, 1), findsNothing);
      expect(t.takeException(), isNull);
    },
    variant: _useIos,
  );
}
