import 'dart:convert';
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
import 'package:animewitcher/features/details/presentation/widgets/download_progress_dialog.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_action_chip.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_list.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_chapter_row.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, debugPrint;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('MANGA_CHIP_HOVER_STOCK');
const _probe = bool.fromEnvironment('MANGA_CHIP_HOVER_PROBE');
const _frame = ValueKey('chapter-hover-frame');
const _virtual = ValueKey('chapter-hover-virtual');
const _disabled = ValueKey('chapter-hover-disabled');
const _parent = ValueKey('chapter-hover-disabled-parent');
const _outside = Offset(28, 28);
const _mangaId = 'fixture-chapter-action';
const _edge = 'C59_CHAPTER_CHIP_HOVER_EDGE';
const _build = 'C59_CHAPTER_CHIP_BUILD';

Finder _row(int number) =>
    find.byKey(ValueKey('manga-chapter-row-c$number'));
Finder _chip(int number) =>
    find.descendant(of: _row(number), matching: find.byType(EpisodeActionChip));
Finder _inside(Finder parent, Type type) =>
    find.descendant(of: parent, matching: find.byType(type));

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

  void publish(Map<String, DownloadProgressData> value) => state = value;
}

final _progress = NotifierProvider<_Progress, Map<String, DownloadProgressData>>(
  _Progress.new,
);

// A subtype may have a virtual getter. Its ordinary hover rebuild still
// samples a changed value even without a parent configuration replacement.
class _VirtualChip extends EpisodeActionChip {
  _VirtualChip({
    required super.key,
    required super.color,
    required super.onPressed,
    required this.readTooltip,
  }) : super(tooltip: 'Virtual first', icon: Icons.delete_outline_rounded);

  final String Function() readTooltip;

  @override
  String get tooltip => readTooltip();
}

class _Fixture {
  _Fixture(this.arabic) {
    chapters = List<MangaChapter>.unmodifiable([
      for (var i = 1; i <= 6; i++)
        MangaChapter(
          id: 'c$i',
          mangaId: _mangaId,
          url: 'https://fixture.invalid/chapter/$i',
          name: arabic ? 'الفصل $i' : 'Chapter $i',
          number: i.toDouble(),
        ),
    ]);
    final manga = MultimediaItem(
      title: arabic ? 'رحلة الاختبار' : 'Fixture manga',
      url: 'https://fixture.invalid/manga',
      posterUrl: '',
      contentType: MultimediaContentType.manga,
    );
    downloads = List<DownloadItem>.unmodifiable([
      for (final chapter in chapters.take(2))
        DownloadItem(
          task: DownloadTaskPresentation(
            taskId: 'saved-${chapter.id}',
            url: chapter.url,
            filename: 'saved-${chapter.id}',
          ),
          item: manga,
          chapter: chapter,
          status: TaskStatus.complete,
          mediaKind: DownloadMediaKind.mangaChapter,
          timestamp: 1,
          progress: 1,
          trackingUrl: chapter.url,
        ),
    ]);
  }

  final bool arabic;
  late final List<MangaChapter> chapters;
  late final List<DownloadItem> downloads;
  late final ProviderContainer container;
  final scroll = ScrollController();
  final opened = <MangaChapter>[];
  final started = <MangaChapter>[];
  final deleted = <DownloadItem>[];
  final controls = <String>[];
  final hashes = <String>[];
  final geometry = <String>[];
  String virtualTooltip = 'Virtual first';

  Map<String, DownloadProgressData> _active({bool running = true}) => {
    if (running)
      chapters[2].url: DownloadProgressData(
        taskId: 'progress-c3',
        progress: .38,
        status: TaskStatus.running,
      ),
    chapters[3].url: DownloadProgressData(
      taskId: 'paused-c4',
      progress: .45,
      status: TaskStatus.paused,
    ),
  };

  Future<void> mount(WidgetTester t) async {
    final oldPlatform = debugDefaultTargetPlatformOverride;
    final oldHighlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    t.view.physicalSize = const Size(1280, 900);
    t.view.devicePixelRatio = 1;
    final storage = _Memory();
    container = ProviderContainer(overrides: [
      storageServiceProvider.overrideWithValue(storage),
      mangaReadingRepositoryProvider.overrideWith((ref) =>
          MangaReadingRepository(storage, onChanged: () =>
              ref.read(mangaReadingRevisionProvider.notifier).bump())),
      episodeSortAscendingProvider.overrideWith(_Sort.new),
      downloadProgressProvider.overrideWith((ref) => ref.watch(_progress)),
    ]);
    container.read(_progress.notifier).publish(_active());
    addTearDown(() {
      container.dispose();
      scroll.dispose();
      t.view.reset();
      debugDefaultTargetPlatformOverride = oldPlatform;
      FocusManager.instance.highlightStrategy = oldHighlight;
    });
    await t.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: Locale(arabic ? 'ar' : 'en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null).copyWith(
          platform: TargetPlatform.linux,
          tooltipTheme: const TooltipThemeData(
            waitDuration: Duration(milliseconds: 180),
            showDuration: Duration(seconds: 1),
          ),
        ),
        builder: (_, child) => RepaintBoundary(key: _frame, child: child!),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: 760,
              child: CustomScrollView(
                controller: scroll,
                slivers: [
                  MangaChapterList(
                    chapters: chapters,
                    embedded: true,
                    downloads: downloads,
                    onOpen: opened.add,
                    onDownload: started.add,
                    onDeleteDownload: deleted.add,
                  ),
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        children: [
                          Material(
                            child: InkWell(
                              key: _parent,
                              onTap: () => controls.add('parent'),
                              child: Row(
                                children: [
                                  const Text('Parent fixture'),
                                  EpisodeActionChip(
                                    key: _disabled,
                                    tooltip: 'Disabled fixture',
                                    icon: Icons.delete_outline_rounded,
                                    enabled: false,
                                    onPressed: () => controls.add('disabled'),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 40),
                          _VirtualChip(
                            key: _virtual,
                            color: Colors.red,
                            onPressed: () => controls.add('virtual'),
                            readTooltip: () => virtualTooltip,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ));
    await t.pumpAndSettle();
    expect(find.byType(MangaChapterRow), findsNWidgets(6));
    for (var i = 1; i <= 6; i++) {
      expect(_chip(i).hitTestable(), findsOneWidget);
      expect(t.getSize(_chip(i)), const Size.square(EpisodeActionChip.defaultSize));
      expect(Directionality.of(t.element(_chip(i))), TextDirection.rtl);
    }
    final colors = Theme.of(t.element(_chip(1))).colorScheme;
    for (final i in [1, 2]) {
      expect(config(t, i).color, colors.error);
      expect(config(t, i).icon, Icons.delete_outline_rounded);
      expect(config(t, i).child, isNull);
    }
    expect(config(t, 3).child, isNotNull);
    expect(config(t, 4).child, isNotNull);
    expect(t.widget<CircularProgressIndicator>(
      _inside(_chip(3), CircularProgressIndicator),
    ).value, .38);
    expect(find.descendant(of: _chip(4), matching: find.byIcon(Icons.pause_rounded)), findsOneWidget);
    expect(config(t, 5).icon, Icons.save_alt_rounded);
    expect(config(t, 6).icon, Icons.save_alt_rounded);
    expect(config(t, 5).color, isNull);
    expect(_inside(find.byKey(_disabled), Semantics).evaluate().any((e) {
      final properties = (e.widget as Semantics).properties;
      return properties.button == true && properties.enabled == false &&
          properties.label == 'Disabled fixture';
    }), isTrue);
    expect(scroll.offset, 0);
  }

  EpisodeActionChip config(WidgetTester t, int i) =>
      t.widget<EpisodeActionChip>(_chip(i));

  Tooltip tooltip(WidgetTester t, Finder chip) =>
      t.widget<Tooltip>(_inside(chip, Tooltip));

  Color glyph(WidgetTester t, int number) {
    final icon = config(t, number).icon!;
    return t.widget<Icon>(
      find.descendant(of: _chip(number), matching: find.byIcon(icon)),
    ).color!;
  }

  bool _insideNode(FocusNode node, Element widget) {
    var found = false;
    node.context?.visitAncestorElements((element) {
      found |= identical(element, widget);
      return !found;
    });
    return found;
  }

  FocusNode focusTarget(WidgetTester t, Finder chip) {
    final target = t.element(chip);
    return FocusScope.of(target).descendants.singleWhere(
      (node) => !node.skipTraversal && node.canRequestFocus && _insideNode(node, target),
    );
  }

  Future<void> focus(WidgetTester t, Finder chip) async {
    final node = focusTarget(t, chip);
    node.requestFocus();
    FocusManager.instance.applyFocusChangesIfNeeded();
    await t.pumpAndSettle();
    expect(node.hasPrimaryFocus, isTrue);
  }

  Future<void> capture(WidgetTester t, String phase) async {
    geometry.add('$phase:${scroll.offset.toStringAsFixed(6)}:'
        '${[for (var i = 1; i <= 6; i++) (
          i, t.getRect(_row(i)), t.getRect(_chip(i)),
          config(t, i).tooltip, config(t, i).enabled,
          _chip(i).hitTestable().evaluate().isNotEmpty,
        )]}');
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
    hashes.add((await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return sha256.convert(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes)).toString();
      } finally { image.dispose(); }
    }))!);
  }

  Future<void> outside(WidgetTester t, TestGesture mouse) async {
    await mouse.moveTo(_outside);
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
    await t.pumpAndSettle();
  }

  Future<void> tooltipWitness(WidgetTester t, TestGesture mouse, int i) async {
    final label = config(t, i).tooltip;
    final popup = find.text(label, findRichText: true);
    expect(popup, findsNothing);
    await mouse.moveTo(t.getCenter(_chip(i)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 80));
    expect(popup, findsNothing);
    await capture(t, 'tooltip-$i-wait');
    await t.pump(const Duration(milliseconds: 160));
    // A delayed frame starts the tooltip's native Flutter fade.
    await t.pump(const Duration(milliseconds: 200));
    await t.pumpAndSettle();
    expect(popup, findsOneWidget);
    await capture(t, 'tooltip-$i-shown');
    await mouse.moveTo(_outside);
    await t.pump();
    await capture(t, 'tooltip-$i-exit');
    await t.pump(const Duration(milliseconds: 350));
    await t.pumpAndSettle();
    expect(popup, findsNothing);
    await capture(t, 'tooltip-$i-hidden');
  }

  Future<void> trace(WidgetTester t, TestGesture mouse) async {
    final chips = {for (var i = 1; i <= 6; i++) t.element(_chip(i)): i};
    final rowElements = {for (var i = 1; i <= 6; i++) t.element(_row(i)): i};
    final builds = List<int>.filled(6, 0);
    final configs = List<int>.filled(6, 0);
    var markerEdges = 0, markerBuilds = 0, rowBuilds = 0;
    final priorDebug = debugOnRebuildDirtyWidget;
    final oldPrint = debugPrint;
    final colors = Theme.of(t.element(_chip(5))).colorScheme;
    try {
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        priorDebug?.call(element, builtOnce);
        final id = chips[element];
        if (id != null) builds[id - 1]++;
        if (rowElements.containsKey(element)) rowBuilds++;
      };
      debugPrint = (message, {wrapWidth}) {
        if (message == _edge) {
          markerEdges++;
        } else if (message == _build) {
          markerBuilds++;
        } else {
          oldPrint(message, wrapWidth: wrapWidth);
        }
      };
      for (var pass = 0; pass < 6; pass++) {
        for (var i = 1; i <= 6; i++) {
          final prior = tooltip(t, _chip(i));
          await mouse.moveTo(t.getCenter(_chip(i)));
          await t.pump();
          await t.pump(const Duration(milliseconds: 16));
          final entered = tooltip(t, _chip(i));
          if (!identical(prior, entered)) configs[i - 1]++;
          if (i <= 2) expect(glyph(t, i), colors.error);
          if (i >= 5) expect(glyph(t, i), colors.onSurface);
          // All paths keep the same actual hit geometry and focus subtree.
          expect(_chip(i).hitTestable(), findsOneWidget);
          expect(t.element(_chip(i)), same(chips.keys.firstWhere((e) => chips[e] == i)));
          if (pass == 0 || pass == 5) await capture(t, 'trace-$pass-$i-enter');
          await mouse.moveTo(_outside);
          await t.pump();
          await t.pump(const Duration(milliseconds: 16));
          if (!identical(entered, tooltip(t, _chip(i)))) configs[i - 1]++;
          if (i >= 5) expect(glyph(t, i), colors.onSurfaceVariant);
          await t.pumpAndSettle();
          if (pass == 0 || pass == 5) await capture(t, 'trace-$pass-$i-exit');
          expect(t.takeException(), isNull);
        }
      }
    } finally {
      debugPrint = oldPrint;
      debugOnRebuildDirtyWidget = priorDebug;
    }
    final expected = [for (var i = 1; i <= 6; i++) _stock || i >= 5 ? 12 : 0];
    expect(builds, expected);
    expect(configs, expected);
    expect(rowBuilds, 0);
    if (_probe) {
      expect(markerEdges, 72);
      expect(markerBuilds, _stock ? 72 : 24);
    }
    expect(opened, isEmpty);
    expect(started, isEmpty);
    expect(deleted, isEmpty);
    print('C59_CHAPTER_HOVER_WORK ar=$arabic builds=${builds.join(",")} '
        'configs=${configs.join(",")} rows=$rowBuilds edges=$markerEdges root=$markerBuilds');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final fonts = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      fonts.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await fonts.load();
    await (FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  for (final arabic in [false, true]) {
    testWidgets('Real manga action pointer hover keeps unchanged chip content ar=$arabic', (t) async {
      final f = _Fixture(arabic);
      await f.mount(t);
      final mouse = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
      await mouse.addPointer(location: _outside);
      var pointerAdded = true;
      addTearDown(() async {
        if (pointerAdded) await mouse.removePointer();
      });
      await t.pumpAndSettle();
      await f.capture(t, 'initial');
      // Explicit color, supplied running child, paused child, and actual
      // ordinary glyph each exercise the real delayed tooltip overlay.
      for (final i in [1, 3, 4, 5]) {
        await f.tooltipWitness(t, mouse, i);
      }
      await f.trace(t, mouse);

      // An ordinary enabled chip's supplied progress child may be replaced
      // by its normal glyph without a pointer move. The same State still
      // knows the earlier hover and paints the normal bright foreground.
      await mouse.moveTo(t.getCenter(_chip(3)));
      await t.pump();
      await t.pump(const Duration(milliseconds: 32));
      final element = t.element(_chip(3));
      final rect = t.getRect(_chip(3));
      expect(f.config(t, 3).child, isNotNull);
      await f.capture(t, 'retarget-progress');
      f.container.read(_progress.notifier).publish(f._active(running: false));
      await t.pump();
      await t.pump(const Duration(milliseconds: 32));
      expect(t.element(_chip(3)), same(element));
      expect(t.getRect(_chip(3)), rect);
      expect(f.config(t, 3).child, isNull);
      expect(f.config(t, 3).icon, Icons.save_alt_rounded);
      final colors = Theme.of(t.element(_chip(3))).colorScheme;
      expect(f.glyph(t, 3), colors.onSurface);
      await f.capture(t, 'retarget-normal-hover');
      await f.outside(t, mouse);
      expect(f.glyph(t, 3), colors.onSurfaceVariant);
      await f.capture(t, 'retarget-normal-rest');
      f.container.read(_progress.notifier).publish(f._active());
      await t.pumpAndSettle();
      expect(t.element(_chip(3)), same(element));
      expect(f.config(t, 3).child, isNotNull);

      // Actual nested mouse action, with its own Material ink while down.
      await mouse.moveTo(t.getCenter(_chip(1)));
      await t.pump();
      await mouse.down(t.getCenter(_chip(1)));
      await t.pump();
      await t.pump(const Duration(milliseconds: 40));
      await f.capture(t, 'delete-pressed');
      await mouse.up();
      await t.pump();
      await f.outside(t, mouse);
      expect(f.deleted, [f.downloads.first]);
      expect(f.opened, isEmpty);
      await f.capture(t, 'delete-released');

      // The actual normal glyph remains a keyboard action independent of
      // the enclosing row.
      await f.focus(t, _chip(5));
      await t.sendKeyEvent(LogicalKeyboardKey.enter, platform: 'linux');
      await t.pumpAndSettle();
      expect(f.started, [f.chapters[4]]);
      expect(f.opened, isEmpty);
      await f.capture(t, 'normal-keyboard');

      // The live child still opens its actual progress dialog (no manager
      // writes or transport calls) and the close action returns to the row.
      await t.tap(_chip(3));
      await t.pumpAndSettle();
      final dialog = find.byType(DownloadProgressDialog);
      expect(dialog, findsOneWidget);
      expect(t.widget<DownloadProgressDialog>(dialog).trackingUrl, f.chapters[2].url);
      final closeLabel = AppLocalizations.of(t.element(dialog))!.close;
      final close = find.descendant(of: dialog, matching: find.widgetWithText(TextButton, closeLabel));
      expect(close.hitTestable(), findsOneWidget);
      await t.tap(close);
      await t.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(_chip(3).hitTestable(), findsOneWidget);
      expect(f.opened, isEmpty);
      await f.capture(t, 'progress-return');

      // Disabled nested taps stay consumed; no parent tap gets through.
      await t.tap(find.byKey(_disabled));
      await t.pumpAndSettle();
      expect(f.controls, isEmpty);
      await t.tap(find.text('Parent fixture'));
      await t.pumpAndSettle();
      expect(f.controls, ['parent']);
      // A custom getter continues to be sampled by a hover-triggered root
      // build rather than being treated as immutable ordinary content.
      final custom = find.byKey(_virtual);
      expect(f.tooltip(t, custom).message, 'Virtual first');
      f.virtualTooltip = 'Virtual updated';
      await mouse.moveTo(t.getCenter(custom));
      await t.pump();
      await t.pump(const Duration(milliseconds: 32));
      expect(f.tooltip(t, custom).message, 'Virtual updated');
      await f.capture(t, 'virtual-hover');
      await f.outside(t, mouse);
      await f.focus(t, custom);
      await t.sendKeyEvent(LogicalKeyboardKey.enter, platform: 'linux');
      await t.pumpAndSettle();
      expect(f.controls, ['parent', 'virtual']);
      await f.capture(t, 'virtual-keyboard');

      // A click on the actual chapter title (not a nested action) opens
      // only the underlying row via its original CardFlight source.
      final title = find.descendant(
        of: _row(6),
        matching: find.byWidgetPredicate((w) => w is Text && w.textSpan != null),
      );
      expect(title.hitTestable(), findsOneWidget);
      await t.tap(title);
      await t.pumpAndSettle();
      expect(f.opened, [f.chapters[5]]);
      expect(f.started, [f.chapters[4]]);
      expect(f.deleted, [f.downloads.first]);
      expect(f.controls, ['parent', 'virtual']);
      await f.capture(t, 'parent-open');
      expect(t.takeException(), isNull);
      final wire = [
        f.hashes, f.geometry,
        f.opened.map((chapter) => chapter.id).toList(),
        f.started.map((chapter) => chapter.id).toList(),
        f.deleted.map((item) => item.id).toList(),
        f.controls,
      ];
      print('C59_CHAPTER_HOVER_WIRE ar=$arabic frames=${f.hashes.length} '
          'geometry=${f.geometry.length} ${sha256.convert(utf8.encode(jsonEncode(wire)))}');
      await mouse.removePointer();
      pointerAdded = false;
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
    });
  }
}
