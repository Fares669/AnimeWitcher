import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/episode_sort_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/download_progress_data.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_action_chip.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_list.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_loading_row.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_row.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/list_row_reveal.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _frame = ValueKey('c53-manga-reveal-frame');
const _dock = ValueKey('c53-manga-selection-dock');
const _start = Offset(0, -0.045);
const _size = 400;
const _mangaId = 'fixture-manga';
final _rows = find.byType(MangaChapterRow);
final _loading = find.byType(MangaChapterLoadingRow);
final _search = find.byKey(const ValueKey<String>('manga-chapter-search'));
final _field = find.byKey(const ValueKey<String>('manga-chapter-go-to'));
final _sort = find.byKey(const ValueKey<String>('manga-chapter-sort-toggle'));

Finder _row(int number) => find.byKey(ValueKey('manga-chapter-row-c$number'));
Finder _filter(String name) => find.byKey(ValueKey('manga-chapter-filter-$name'));
Finder _reveal(Finder child) =>
    find.ancestor(of: child, matching: find.byType(ListRowReveal));
Finder _action(int number) =>
    find.descendant(of: _row(number), matching: find.byType(EpisodeActionChip));
Finder _label(int number, String title) => find.descendant(
  of: _row(number),
  matching: find.byWidgetPredicate(
    (widget) => widget is Text &&
        (widget.data ??
            widget.textSpan?.toPlainText(includeSemanticsLabels: false)) ==
            title,
  ),
);
Finder _richTitle(int number) => find.descendant(
  of: _row(number),
  matching: find.byWidgetPredicate(
    (widget) => widget is Text && widget.textSpan != null,
  ),
);
Finder _selectedSemantics(int number) => find.descendant(
  of: _row(number),
  matching: find.byWidgetPredicate(
    (widget) => widget is Semantics && widget.properties.selected != null,
  ),
);

MangaChapter _chapter(int number) => MangaChapter(
  id: 'c$number',
  mangaId: _mangaId,
  url: 'https://fixture.invalid/chapter/$number',
  name: 'الفصل $number',
  number: number.toDouble(),
  publishedAt: DateTime.utc(2026, 3, (number % 25) + 1),
);

class _Memory extends MemoryStorageService {
  @override
  Future<void> remove(String key) async {
    settings.remove(key);
  }
}

class _Sort extends EpisodeSortAscendingNotifier {
  @override
  bool build() => true;

  @override
  void setAscending(bool value) => state = value;
}

class _Progress extends Notifier<Map<String, DownloadProgressData>> {
  @override
  Map<String, DownloadProgressData> build() => const {};

  void publish(Map<String, DownloadProgressData> next) => state = next;
}

final _progress = NotifierProvider<_Progress, Map<String, DownloadProgressData>>(
  _Progress.new,
);

class _Motion extends AnimationController {
  _Motion(TickerProvider owner)
    : super(vsync: owner, duration: const Duration(milliseconds: 240));

  int adds = 0;
  int removes = 0;
  final _listeners = <VoidCallback>[];
  int get live => _listeners.length;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    adds++;
    _listeners.add(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (_listeners.remove(listener)) removes++;
  }
}

// A parent that changes its explicit sample without delivering a tick.
// The original per-row config replacement resamples the translation anyway.
class _Sample extends Animation<double> with AnimationWithParentMixin<double> {
  _Sample(this.parent);

  @override
  final Animation<double> parent;
  double? explicit;

  @override
  double get value => explicit ?? parent.value;
}

typedef _Spec = ({
  Animation<double>? animation,
  List<MangaChapter> chapters,
  bool loading,
  int revision,
});

List<double> _rect(Rect rect) => [rect.left, rect.top, rect.width, rect.height];

Future<String> _pixels(WidgetTester t) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  return (await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1).timeout(
      const Duration(seconds: 5),
    );
    try {
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return sha256.convert(bytes.buffer.asUint8List(
        bytes.offsetInBytes, bytes.lengthInBytes,
      )).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

// The paired CI probe records actual Tween.animate calls in the shared
// production reveal utility; no test-built projection counts as work.
void _phase(String name) {
  debugPrintSynchronously('C53_MANGA_REVEAL_PHASE $name');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await font.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  testWidgets('real embedded manga chapter list shares only its current ready reveal motion', (t) async {
    final oldPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    t.view.physicalSize = const Size(480, 960);
    t.view.devicePixelRatio = 1;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = oldPlatform;
      t.view.reset();
    });
    final chapters = List<MangaChapter>.unmodifiable([
      for (var number = 1; number <= _size; number++) _chapter(number),
    ]);
    final manga = MultimediaItem(
      title: 'رحلة الاختبار',
      url: 'https://fixture.invalid/manga',
      posterUrl: '',
      contentType: MultimediaContentType.manga,
    );
    final saved = DownloadItem(
      task: DownloadTaskPresentation(
        taskId: 'saved-c3',
        url: chapters[2].url,
        filename: 'saved-c3',
      ),
      item: manga,
      chapter: chapters[2],
      status: TaskStatus.complete,
      mediaKind: DownloadMediaKind.mangaChapter,
      timestamp: 1,
      progress: 1,
      trackingUrl: chapters[2].url,
    );
    final downloads = <DownloadItem>[saved];
    final storage = _Memory();
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        mangaReadingRepositoryProvider.overrideWith((ref) =>
          MangaReadingRepository(storage, onChanged: () =>
            ref.read(mangaReadingRevisionProvider.notifier).bump(),
          ),
        ),
        episodeSortAscendingProvider.overrideWith(_Sort.new),
        downloadProgressProvider.overrideWith((ref) => ref.watch(_progress)),
      ],
    );
    addTearDown(container.dispose);
    final repository = container.read(mangaReadingRepositoryProvider);
    final a = _Motion(t)..value = .25;
    final b = _Motion(t)..value = .65;
    final sample = _Sample(a);
    final scroll = ScrollController();
    final dock = ValueNotifier<Widget?>(null);
    final spec = ValueNotifier<_Spec>((
      animation: sample,
      chapters: const [],
      loading: false,
      revision: 0,
    ));
    addTearDown(() {
      spec.dispose();
      dock.dispose();
      scroll.dispose();
      a.dispose();
      b.dispose();
    });
    final opened = <MangaChapter>[];
    final started = <MangaChapter>[];
    final deleted = <DownloadItem>[];
    final trace = <Map<String, Object?>>[];
    final seen = <String>{};

    await t.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.android),
        builder: (_, child) => RepaintBoundary(key: _frame, child: child!),
        home: Scaffold(
          bottomNavigationBar: ValueListenableBuilder<Widget?>(
            valueListenable: dock,
            builder: (_, bar, _) => bar == null
                ? const SizedBox.shrink()
                : KeyedSubtree(key: _dock, child: bar),
          ),
          body: ValueListenableBuilder<_Spec>(
            valueListenable: spec,
            builder: (_, current, _) => CustomScrollView(
              controller: scroll,
              slivers: [
                MangaChapterList(
                  chapters: current.chapters,
                  loading: current.loading,
                  embedded: true,
                  transition: current.animation,
                  downloads: downloads,
                  onOpen: opened.add,
                  onDownload: started.add,
                  onDeleteDownload: deleted.add,
                  onSelectionBarChanged: (bar) => dock.value = bar,
                ),
              ],
            ),
          ),
        ),
      ),
    ));

    Future<void> frames([int count = 3]) async {
      for (var i = 0; i < count; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      expect(t.takeException(), isNull);
    }

    Future<void> configure(
      Animation<double>? animation,
      List<MangaChapter> next, {
      bool loading = false,
    }) async {
      spec.value = (
        animation: animation,
        chapters: next,
        loading: loading,
        revision: spec.value.revision + 1,
      );
      await frames();
    }

    List<int> visible() => t.widgetList<MangaChapterRow>(_rows.hitTestable())
        .map((row) => row.chapter.number!.toInt()).toList(growable: false);

    void rememberMounted() => seen.addAll(t.widgetList<MangaChapterRow>(_rows)
        .map((row) => row.chapter.id));

    Future<void> capture(String phase) async {
      final animation = spec.value.animation;
      final geometry = <Object>[];
      for (final id in visible()) {
        final row = t.widget<MangaChapterRow>(_row(id));
        final bounds = t.getRect(_row(id));
        final title = t.widget<Text>(_richTitle(id)).textSpan!;
        final selectedSemantics = _selectedSemantics(id);
        if (row.selecting || row.selected) {
          expect(selectedSemantics, findsOneWidget);
          expect(
            t.widget<Semantics>(selectedSemantics).properties.selected,
            row.selected,
          );
        } else {
          expect(selectedSemantics, findsNothing);
        }
        final reveal = _reveal(_row(id));
        Offset? offset;
        if (animation == null) {
          expect(reveal, findsNothing);
        } else {
          final motion = t.widget<ListRowReveal>(reveal);
          expect((motion.child as FadeTransition).opacity, same(animation));
          offset = t.renderObject<RenderListRowSlide>(reveal).translation;
          expect(offset, Tween<Offset>(begin: _start, end: Offset.zero)
              .evaluate(animation));
        }
        geometry.add([
          id, ..._rect(bounds), offset?.dx, offset?.dy,
          row.progressLabel, row.progress?.isRead,
          row.selected, row.selecting,
          title.toPlainText(includeSemanticsLabels: false),
          title.toPlainText(),
        ]);
      }
      final loadingRects = [
        for (var i = 0; i < _loading.evaluate().length; i++)
          _rect(t.getRect(_loading.at(i))),
      ];
      final editor = _field.evaluate().isEmpty ? null : t.widget<TextField>(_field);
      trace.add({
        'phase': phase,
        'value': animation?.value,
        'rows': geometry,
        'loading': loadingRects,
        'pixels': scroll.position.pixels,
        'max': scroll.position.maxScrollExtent,
        'listeners': [a.live, b.live],
        'dock': dock.value != null,
        'editor': editor == null ? null : [
          editor.controller!.text,
          editor.focusNode!.hasPrimaryFocus,
          editor.controller!.selection.baseOffset,
          editor.controller!.selection.extentOffset,
        ],
        'opened': [for (final row in opened) row.id],
        'started': [for (final row in started) row.id],
        'deleted': [for (final item in deleted) item.id],
        'frame': await _pixels(t),
      });
    }

    await frames();
    expect(_rows, findsNothing);
    expect(find.text('لا توجد فصول'), findsOneWidget);
    await capture('empty-source');
    _phase('empty-source');
    await configure(sample, const [], loading: true);
    expect(_rows, findsNothing);
    expect(_loading, findsNWidgets(8));
    expect(find.byType(ListRowReveal), findsNWidgets(8));
    for (final projection in t.widgetList<ListRowReveal>(find.byType(ListRowReveal))) {
      expect((projection.child as FadeTransition).opacity, same(sample));
    }
    await capture('loading');
    _phase('loading');

    await configure(sample, chapters);
    expect(_loading, findsNothing);
    expect(_label(1, 'الفصل 1').hitTestable(), findsOneWidget);
    rememberMounted();
    await capture('quarter');
    _phase('ready-first');

    unawaited(a.forward());
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    expect(a.value, inExclusiveRange(.25, 1));
    await capture('forward');
    final beforeReverse = a.value;
    unawaited(a.reverse());
    await t.pump();
    await t.pump(const Duration(milliseconds: 30));
    expect(a.value, lessThan(beforeReverse));
    expect(a.value, greaterThan(0));
    await capture('reverse');
    unawaited(a.forward());
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(a.value, 1);
    await capture('complete');

    for (var i = 0; i < 180; i++) {
      final position = scroll.position;
      final next = math.min(
        position.pixels + position.viewportDimension * .55,
        position.maxScrollExtent,
      );
      if (next <= position.pixels) break;
      position.jumpTo(next);
      await frames(2);
      rememberMounted();
    }
    expect(seen.length, greaterThanOrEqualTo(350));
    expect(_row(_size).hitTestable(), findsOneWidget);
    await capture('tail');
    _phase('scroll');
    scroll.jumpTo(0);
    await frames();
    expect(_row(1).hitTestable(), findsOneWidget);
    await capture('return');

    final id = visible().first;
    final slide = t.renderObject<RenderListRowSlide>(_reveal(_row(id)));
    final previousOffset = slide.translation;
    final oldAdds = a.adds;
    final oldRemoves = a.removes;
    sample.explicit = .37;
    await configure(sample, chapters);
    expect(t.renderObject<RenderListRowSlide>(_reveal(_row(id))), same(slide));
    expect(slide.translation, isNot(previousOffset));
    await capture('silent-resample');
    debugPrintSynchronously('C53_MANGA_REVEAL_RESAMPLE ${a.adds - oldAdds} ${a.removes - oldRemoves}');
    sample.explicit = null;
    a.value = .9;
    await frames();
    a.value = 1;
    await frames();
    _phase('same-owner');

    // Actual native search field and filter/sort controls rebuild the lazy
    // catalogue, not a directly invoked itemBuilder.
    await t.tap(_search.hitTestable());
    await frames();
    expect(_field.hitTestable(), findsOneWidget);
    await t.enterText(_field, '37');
    await frames();
    expect(t.widget<TextField>(_field).focusNode!.hasPrimaryFocus, isTrue);
    expect(t.widget<TextField>(_field).controller!.text, '37');
    expect(_label(37, 'الفصل 37').hitTestable(), findsOneWidget);
    expect(_row(1), findsNothing);
    await capture('query');
    await t.enterText(_field, '9999');
    await frames();
    expect(_rows, findsNothing);
    expect(find.byKey(const ValueKey('manga-chapter-filter-empty')), findsOneWidget);
    await capture('empty-query');
    _phase('empty-query');
    await t.enterText(_field, '');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await frames();
    expect(_field, findsNothing);
    expect(_row(1).hitTestable(), findsOneWidget);
    await capture('search-restored');
    _phase('search-restored');

    await t.tap(_sort.hitTestable());
    await frames();
    expect(_label(_size, 'الفصل $_size').hitTestable(), findsOneWidget);
    await capture('descending');
    await t.tap(_sort.hitTestable());
    await frames();
    expect(_row(1).hitTestable(), findsOneWidget);
    await capture('ascending');

    await repository.save(MangaReadingProgress(
      mangaId: _mangaId, chapterId: 'c2',
      pageIndex: 3, pageCount: 20, updatedAt: 1700000000,
    ));
    await frames();
    expect(_label(2, 'الفصل 2 • 4/20').hitTestable(), findsOneWidget);
    expect(t.widget<Text>(_richTitle(2)).textSpan!.toPlainText(),
        'الفصل 2، الصفحة 4 من 20');
    final meter = find.descendant(of: _row(2), matching: find.byKey(
      const ValueKey('manga-chapter-current-progress'),
    ));
    expect(t.widget<LinearProgressIndicator>(meter).value, .2);
    await capture('reading-progress');
    await t.tap(_filter('unread').hitTestable());
    await frames();
    expect(t.widget<ChoiceChip>(_filter('unread')).selected, isTrue);
    expect(_row(2).hitTestable(), findsOneWidget);

    // The nested actual chapter download action is independent of row open.
    expect(t.widget<EpisodeActionChip>(_action(1)).enabled, isTrue);
    await t.tap(_action(1).hitTestable());
    await frames();
    expect(started, [chapters.first]);
    expect(opened, isEmpty);

    // Select two actual rows, then mark them read from the real embedded dock.
    await t.longPress(_label(1, 'الفصل 1').hitTestable());
    await frames();
    expect(find.byKey(_dock), findsOneWidget);
    expect(find.descendant(
      of: find.byKey(_dock),
      matching: find.text('تم تحديد 1'),
    ).hitTestable(), findsOneWidget);
    expect(t.widget<MangaChapterRow>(_row(1)).selected, isTrue);
    await t.tap(_label(2, 'الفصل 2 • 4/20').hitTestable());
    await frames();
    expect(t.widget<MangaChapterRow>(_row(2)).selected, isTrue);
    expect(find.descendant(of: find.byKey(_dock), matching: find.text('تم تحديد 2')), findsOneWidget);
    await capture('selected');
    final markLabel = find.descendant(
      of: find.byKey(_dock),
      matching: find.text('تمت قراءته'),
    );
    expect(markLabel.hitTestable(), findsOneWidget);
    final markRead = find.ancestor(
      of: markLabel,
      matching: find.byWidgetPredicate((widget) => widget is FilledButton),
    );
    expect(markRead.hitTestable(), findsOneWidget);
    expect(t.widget<FilledButton>(markRead).onPressed, isNotNull);
    await t.tap(markRead);
    await frames();
    expect(dock.value, isNull);
    expect(repository.isChapterRead(_mangaId, 'c1'), isTrue);
    expect(repository.isChapterRead(_mangaId, 'c2'), isTrue);
    expect(_row(1), findsNothing);
    expect(_row(2), findsNothing);
    await capture('unread-after-mark');

    await t.tap(_filter('downloaded').hitTestable());
    await frames();
    expect(_label(3, 'الفصل 3').hitTestable(), findsOneWidget);
    expect(_rows, findsOneWidget);
    expect(t.widget<EpisodeActionChip>(_action(3)).icon, Icons.delete_outline_rounded);
    await t.tap(_action(3).hitTestable());
    await frames();
    expect(deleted, [saved]);
    expect(opened, isEmpty);
    container.read(_progress.notifier).publish({
      chapters[3].url: DownloadProgressData(
        taskId: 'progress-c4', progress: 1, status: TaskStatus.complete,
      ),
    });
    await frames();
    expect(_rows, findsNWidgets(2));
    expect(_label(4, 'الفصل 4').hitTestable(), findsOneWidget);
    await capture('download-membership');
    await t.tap(_filter('all').hitTestable());
    await frames();
    expect(t.widget<ChoiceChip>(_filter('all')).selected, isTrue);
    expect(t.widget<MangaChapterRow>(_row(1)).progress?.isRead, isTrue);
    await capture('all-restored');
    _phase('stable-browse');

    // Preserve exact transition replacement, real transformed hit, null
    // and reattachment (the one retained projection belongs only to its
    // ready animation; every row still owns its render listeners).
    await configure(b, chapters);
    expect(a.live, 0);
    await capture('replacement');
    b.value = .85;
    await frames();
    await capture('replacement-progress');
    await t.tap(_label(1, 'الفصل 1').hitTestable());
    await frames();
    await t.pump(const Duration(milliseconds: 400));
    expect(opened, [chapters.first]);
    await capture('hit');
    _phase('replacement');
    await configure(null, chapters);
    expect(find.byType(ListRowReveal), findsNothing);
    expect(a.live, 0);
    expect(b.live, 0);
    await capture('null-animation');
    _phase('null-animation');
    await configure(b, chapters);
    expect(b.live, greaterThan(0));
    await capture('reattached');
    _phase('reattached');
    await configure(b, const []);
    expect(_rows, findsNothing);
    expect(a.live, 0);
    expect(b.live, 0);
    await capture('retired-empty');
    _phase('retired-empty');
    await configure(b, chapters);
    expect(_row(1).hitTestable(), findsOneWidget);
    await capture('repopulated');
    _phase('repopulated');
    await t.pumpWidget(const SizedBox.shrink());
    await frames();
    expect(a.live, 0);
    expect(b.live, 0);
    expect(a.adds, a.removes);
    expect(b.adds, b.removes);
    debugPrintSynchronously('C53_MANGA_REVEAL_LISTENERS ${a.adds} ${a.removes} ${b.adds} ${b.removes}');
    debugPrintSynchronously('C53_MANGA_REVEAL_TRACE ${jsonEncode(trace)}');
    _phase('disposed');
  });
}
