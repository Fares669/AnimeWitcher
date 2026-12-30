import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/services/download_v2/manga_chapter_manifest_v2.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_screen.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings_provider.dart';
import 'package:animewitcher/features/manga/reader/subsampling/src/subsampling_image_painter.dart';
import 'package:animewitcher/features/manga/reader/subsampling/ffi_image_decoder.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_continuous_zoom_surface.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_page_image.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_paged_reader.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings_screen.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_image_actions_sheet.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_settings_panel.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_navigation_overlay.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:crypto/crypto.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_continuous_reader.dart';
import '../../../support/player_ui_fonts.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

final class _NoOtherDownloadedChapters extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const [];
}

final class _Provider extends AnimeWitcherProvider {
  _Provider({this.id = 'test.reader.gestures', this.onRequest});
  final String id;
  final VoidCallback? onRequest;

  @override
  String get packageName => id;

  @override
  Future<List<MangaPage>> getMangaChapterPages(
    String url,
    MangaChapter chapter,
  ) async {
    onRequest?.call();
    return const [];
  }

  @override
  String get name => 'Gesture reader';
  @override
  String get mainUrl => 'https://example.test';
  @override
  String get version => '1';
  @override
  List<String> get languages => const <String>['en'];
  @override
  Set<ProviderType> get supportedTypes => const <ProviderType>{
    ProviderType.manga,
  };
  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async => const [];
  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => const {};
  @override
  Future<MultimediaItem> getDetails(String url) => throw UnimplementedError();
  @override
  Future<List<StreamResult>> loadStreams(String url) =>
      throw UnimplementedError();
}

final class _Manager extends ExtensionManager {
  _Manager(this.sources);
  final List<AnimeWitcherProvider>? sources;

  @override
  List<AnimeWitcherProvider> build() =>
      sources ?? <AnimeWitcherProvider>[_Provider()];
}

final class _Storage extends StorageService {
  @override
  String? getString(String key) => null;
  @override
  Future<void> setString(String key, String? value) async {}
}

final class _MemoryProgress extends StorageService {
  final values = <String, String>{};
  int writes = 0;
  @override
  String? getString(String key) => values[key];
  @override
  Future<void> setString(String key, String? value) async {
    writes++;
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

final class _Settings extends MangaReaderSettingsNotifier {
  _Settings(this.initial);
  final MangaReaderSettings initial;
  @override
  MangaReaderSettings build() => initial;
  @override
  Future<void> setSettings(MangaReaderSettings value) async => state = value;
}

final _fixtureDirectories = <Directory>[];

const _topBar = ValueKey<String>('manga-reader-top-bar');
const _bottomBar = ValueKey<String>('manga-reader-page-bar');

Future<ProviderContainer> _pumpReader(
  WidgetTester tester,
  MangaReaderMode mode, {
  bool usePageTapZones = true,
  int navigationLayout = 0,
  bool? doublePage,
  bool splitWide = false,
  bool wideFirst = false,
  bool readWithVolumeKeys = false,
  bool readWithVolumeKeysInverted = false,
  bool showPageNumber = true,
  bool customBrightness = false,
  int brightness = 0,
  bool colorFilter = false,
  int colorFilterValue = 0x40FF9800,
  List<AnimeWitcherProvider>? providers,
  bool doublePageAuto = false,
  bool navigateToPan = true,
  bool showActionsOnLongTap = true,
  bool webtoonDoubleTapZoomEnabled = true,
  bool verticalBar = false,
  bool withPreviousRoute = false,
  bool showNavigationOverlayOnStart = false,
  bool reduceMotion = false,
  bool flashOnPageChange = false,
  int pageCount = 4,
  double textScale = 1,
  StorageService? progressStorage,
  MangaReaderMode? personalMode,
  ThemeData? theme,
  Key? captureKey,
  bool distinctFixtureArt = false,
}) async {
  // Real local static pages exercise the nested image, zoom, and scroll
  // recognizers. An empty-page screen would miss their gesture competition.
  final directory = Directory.systemTemp.createTempSync('aw_reader_gestures_');
  _fixtureDirectories.add(directory);
  await tester.runAsync(() async {
    // BMP is supported by the native decoder on every test platform.
    for (var i = 0; i < pageCount; i++) {
      final width = i == 0 && wideFirst ? 100 : 40;
      const height = 40;
      final data = Uint8List(54 + width * height * 4);
      final header = ByteData.sublistView(data)
        ..setUint8(0, 0x42)
        ..setUint8(1, 0x4d)
        ..setUint32(2, data.length, Endian.little)
        ..setUint32(10, 54, Endian.little)
        ..setUint32(14, 40, Endian.little)
        ..setInt32(18, width, Endian.little)
        ..setInt32(22, height, Endian.little)
        ..setUint16(26, 1, Endian.little)
        ..setUint16(28, 32, Endian.little)
        ..setUint32(34, width * height * 4, Endian.little);
      for (var offset = 54; offset < data.length; offset += 4) {
        final pixel = (offset - 54) ~/ 4;
        header.setUint32(
          offset,
          distinctFixtureArt
              ? ((pixel % width < width ~/ 2 ? 0xff326496 : 0xff9a4542) ^ (i << 8))
              : 0xff326496,
          Endian.little,
        );
      }
      File('${directory.path}/${(i + 1).toString().padLeft(4, '0')}.bmp')
          .writeAsBytesSync(data);
    }
    await MangaChapterManifestV2(
      version: MangaChapterManifestV2.currentVersion,
      mangaId: 'gesture-manga',
      chapterId: 'gesture-chapter',
      pageCount: pageCount,
      completedIndexes: {for (var i = 0; i < pageCount; i++) i},
      isComplete: true,
    ).writeTo(directory);
  });
  final settings = MangaReaderSettings(
    defaultMode: mode,
    personalReaderModes: {
      if (personalMode != null) 'gesture-manga': personalMode,
    },
    doublePageAuto: doublePageAuto,
    splitWidePages: splitWide,
    readWithVolumeKeys: readWithVolumeKeys,
    readWithVolumeKeysInverted: readWithVolumeKeysInverted,
    showPageNumber: showPageNumber,
    customBrightness: customBrightness,
    brightness: brightness,
    colorFilter: colorFilter,
    colorFilterValue: colorFilterValue,
    showReadingMode: false,
    keepScreenOn: false,
    fullScreen: false,
    usePageTapZones: usePageTapZones,
    showNavigationOverlayOnStart: showNavigationOverlayOnStart,
    flashOnPageChange: flashOnPageChange,
    flashInterval: 1,
    flashDurationMs: 500,

    navigationLayout: navigationLayout,
    navigateToPan: navigateToPan,
    personalDoublePage: <String, bool>{
      if (doublePage != null) 'gesture-manga': doublePage,
    },
    showActionsOnLongTap: showActionsOnLongTap,
    webtoonDoubleTapZoomEnabled: webtoonDoubleTapZoomEnabled,
    verticalBarModes: verticalBar ? <MangaReaderMode>{mode} : const {},
  );
  const chapter = MangaChapter(
    id: 'gesture-chapter',
    mangaId: 'gesture-manga',
    url: 'https://example.test/chapter/1',
    name: 'Chapter 1',
  );
  final reader = MangaReaderScreen(
    manga: MultimediaItem(
      title: 'Gesture manga',
      url: 'https://example.test/manga',
      posterUrl: '',
      provider: 'test.reader.gestures',
      contentType: MultimediaContentType.manga,
    ),
    chapter: chapter,
    chapters: const [chapter],
    localChapterDirectory: directory.path,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        downloadsProvider.overrideWith(_NoOtherDownloadedChapters.new),
        extensionManagerProvider.overrideWith(() => _Manager(providers)),
        mangaReadingRepositoryProvider.overrideWithValue(
          MangaReadingRepository(progressStorage ?? _Storage()),
        ),
        mangaReaderSettingsProvider.overrideWith(() => _Settings(settings)),
      ],
      child: MaterialApp(
        theme:
            theme ??
            (textScale == 1
                ? null
                : ThemeData(fontFamily: 'ReaderFixtureFont')),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: reduceMotion,
          ),
          child: child!,
        ),
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        initialRoute: withPreviousRoute ? '/reader' : null,
        home: withPreviousRoute
            ? const Scaffold(body: Text('Book details'))
            : captureKey == null ? reader : RepaintBoundary(key: captureKey, child: reader),
        routes: {if (withPreviousRoute) '/reader': (_) => reader},
      ),
    ),
  );
  for (var i = 0; i < 100; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (find.byType(SubsamplingImageRenderWidget).evaluate().isNotEmpty) break;
  }
  expect(find.byType(SubsamplingImageRenderWidget), findsWidgets);
  expect(find.text('إعادة المحاولة'), findsNothing);
  return ProviderScope.containerOf(
    tester.element(find.byType(MangaReaderScreen)),
  );
}

void _expectBars(
  WidgetTester tester, {
  required bool visible,
  bool vertical = false,
}) {
  final top = find.byKey(_topBar);
  final opacity = tester.widget<AnimatedOpacity>(
    find.ancestor(of: top, matching: find.byType(AnimatedOpacity)).first,
  );
  expect(opacity.opacity, visible ? 1 : 0);
  final bar = find.byKey(
    vertical
        ? const ValueKey<String>('manga-reader-page-bar-vertical')
        : _bottomBar,
  );
  final rect = tester.getRect(bar);
  final viewport = tester.view.physicalSize / tester.view.devicePixelRatio;
  expect(rect.overlaps(Offset.zero & viewport), visible);
}

Future<void> _settleTap(WidgetTester tester) async {
  // A single tap waits out the reader's double-tap zoom recognizer.
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(milliseconds: 1000));
}

Future<void> _openQuickSettings(WidgetTester tester) async {
  final trigger = find.byKey(const ValueKey('manga-reader-settings-button'));
  if (trigger.hitTestable().evaluate().isEmpty) {
    await tester.tapAt(tester.getCenter(find.byType(MangaReaderScreen)));
    await _settleTap(tester);
  }
  expect(trigger.hitTestable(), findsOneWidget);
  await tester.tap(trigger);
  await _settleTap(tester);
  expect(find.byType(MangaReaderSettingsPanel), findsOneWidget);
}

Future<void> _activatePanelControl(WidgetTester tester, String key) async {
  final target = find.byKey(ValueKey('manga-reader-$key'));
  expect(target, findsOneWidget);
  await Scrollable.ensureVisible(tester.element(target), alignment: .5);
  await _settleTap(tester);
  expect(target.hitTestable(), findsOneWidget);
  await tester.tap(target);
  await _settleTap(tester);
}

Finder get _slider =>
    find.descendant(of: find.byKey(_bottomBar), matching: find.byType(Slider));

double _contrast(Color a, Color b) {
  final x = a.computeLuminance();
  final y = b.computeLuminance();
  return x > y ? (x + .05) / (y + .05) : (y + .05) / (x + .05);
}

double _page(WidgetTester tester) => tester.widget<Slider>(_slider).value;

double _zoom(WidgetTester tester, MangaReaderMode mode) {
  if (!mode.isContinuous) {
    return tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer).first)
        .transformationController!
        .value
        .getMaxScaleOnAxis();
  }
  final transform = find
      .descendant(
        of: find.byType(MangaContinuousZoomSurface),
        matching: find.byType(Transform),
      )
      .first;
  return tester.widget<Transform>(transform).transform.getMaxScaleOnAxis();
}

void main() {
  setUpAll(() async {
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
    final font = FontLoader('ReaderFixtureFont')
      ..addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-Regular.ttf'),
      );
    await font.load();
  });
  tearDownAll(() async {
    await ffiImageDecoder.stop();
    for (final directory in _fixtureDirectories) {
      directory.deleteSync(recursive: true);
    }
  });

  testWidgets('next C723: catching a moving strip at an edge does not jump', (
    tester,
  ) async {
    await _pumpReader(tester, MangaReaderMode.horizontalContinuous);
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    final canvas = tester.getRect(find.byType(MangaReaderScreen));
    expect(position.maxScrollExtent, greaterThan(800));
    unawaited(
      position.animateTo(
        position.maxScrollExtent / 2,
        duration: const Duration(milliseconds: 900),
        curve: Curves.linear,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    expect(position.isScrollingNotifier.value, isTrue);
    final atCatch = position.pixels;
    final edge = Offset(canvas.right - 20, canvas.center.dy);
    await tester.tapAt(edge);
    await _settleTap(tester);
    expect(position.pixels, closeTo(atCatch, .5));
    // At rest the very same edge still advances, not disabled wholesale.
    await tester.tapAt(edge);
    await _settleTap(tester);
    expect(position.pixels, greaterThan(atCatch + 30));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'next C724: the refresh tool communicates and blocks an in-flight load',
    (tester) async {
      await _pumpReader(tester, MangaReaderMode.pagedLtr);
      final refresh = find.byTooltip('تحديث الصفحات');
      await tester.tap(refresh);
      await tester.pump();
      final pending = find.byTooltip('جارٍ تحميل الصفحات');
      expect(pending, findsOneWidget);
      IconButton buttonFor(Finder tooltip) => tester.widget<IconButton>(
        find.ancestor(of: tooltip, matching: find.byType(IconButton)).first,
      );
      expect(buttonFor(pending).onPressed, isNull);
      for (
        var i = 0;
        i < 80 && find.byType(SubsamplingImageRenderWidget).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 8)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(pending, findsNothing);
      expect(buttonFor(refresh).onPressed, isNotNull);
      expect(find.byType(SubsamplingImageRenderWidget), findsWidgets);
    },
  );
  group('reader route interaction witnesses', () {
    testWidgets('the side-touch guide draws the true central menu zone', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _pumpReader(
        tester,
        MangaReaderMode.pagedLtr,
        navigationLayout: 4,
        showNavigationOverlayOnStart: true,
      );
      final guide = find.byType(MangaReaderNavigationOverlay);
      final menu = find.descendant(of: guide, matching: find.text('القائمة'));
      final middle = tester.getCenter(guide);
      expect(menu, findsOneWidget);
      expect(tester.getCenter(menu).dx, closeTo(middle.dx, 1));
      await tester.tapAt(middle);
      await _settleTap(tester);
      await tester.tapAt(Offset(middle.dx * 0.8, middle.dy));
      await _settleTap(tester);
      expect(_page(tester), 0);
      _expectBars(tester, visible: false);
    });

    testWidgets('disabled touch zones do not display a page-turn guide', (
      tester,
    ) async {
      await _pumpReader(
        tester,
        MangaReaderMode.pagedRtl,
        navigationLayout: 3,
        usePageTapZones: false,
        showNavigationOverlayOnStart: true,
      );
      final guide = find.byType(MangaReaderNavigationOverlay);
      expect(
        find.descendant(of: guide, matching: find.text('التالي')),
        findsNothing,
      );
      expect(
        find.descendant(of: guide, matching: find.text('القائمة')),
        findsOneWidget,
      );
      final middle = tester.getCenter(guide);
      await tester.tapAt(middle);
      await _settleTap(tester);
      await tester.tapAt(Offset(20, middle.dy));
      await _settleTap(tester);
      expect(_page(tester), 0);
      _expectBars(tester, visible: false);
    });

    testWidgets(
      'the guide offers one dismiss action and hides covered book controls',
      (tester) async {
        await _pumpReader(
          tester,
          MangaReaderMode.pagedRtl,
          showNavigationOverlayOnStart: true,
          withPreviousRoute: true,
        );
        final close = find.bySemanticsLabel('إغلاق دليل مناطق اللمس');
        expect(close, findsOneWidget);
        expect(find.bySemanticsLabel(RegExp('Gesture manga')), findsNothing);
        expect(find.bySemanticsLabel(RegExp('تحديث الصفحات')), findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _settleTap(tester);
        expect(close, findsNothing);
        expect(find.bySemanticsLabel(RegExp('Gesture manga')), findsWidgets);
        expect(find.byType(MangaReaderScreen), findsOneWidget);
      },
    );

    testWidgets('hidden controls are removed from the accessibility tree', (
      tester,
    ) async {
      await _pumpReader(tester, MangaReaderMode.pagedLtr);
      final refresh = find.bySemanticsLabel(RegExp('Gesture manga'));
      expect(refresh, findsWidgets);
      await tester.tapAt(tester.getCenter(find.byType(MangaReaderScreen)));
      // At the start of the exit animation the bar is still on-screen.
      await tester.pump(const Duration(milliseconds: 310));
      await tester.pump();
      expect(refresh, findsNothing);
      await _settleTap(tester);
      await tester.tapAt(tester.getCenter(find.byType(MangaReaderScreen)));
      await _settleTap(tester);
      expect(refresh, findsWidgets);
    });

    testWidgets('reduced motion suppresses the optional full-screen flash', (
      tester,
    ) async {
      await _pumpReader(
        tester,
        MangaReaderMode.pagedLtr,
        flashOnPageChange: true,
        reduceMotion: true,
      );
      final flash = find.byWidgetPredicate(
        (w) =>
            w is AnimatedOpacity &&
            w.child is ColoredBox &&
            (w.child as ColoredBox).color == Colors.black,
      );
      expect(flash, findsOneWidget);
      await tester.drag(find.byType(PageView), const Offset(-650, 0));
      await tester.pump(const Duration(milliseconds: 240));
      expect(_page(tester), greaterThan(0));
      expect(tester.widget<AnimatedOpacity>(flash).opacity, 0);
    });

    testWidgets('refresh retains a page scrubbed less than a second ago', (
      tester,
    ) async {
      await _pumpReader(tester, MangaReaderMode.pagedLtr);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(_page(tester), 1);
      await tester.tap(find.byTooltip('تحديث الصفحات'));
      await tester.pump();
      for (
        var i = 0;
        i < 80 && find.byType(SubsamplingImageRenderWidget).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 8)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(_page(tester), 1);
      expect(find.byType(SubsamplingImageRenderWidget), findsWidgets);
    });

    testWidgets('backward at the first page preserves a zoomed image', (
      tester,
    ) async {
      await _pumpReader(tester, MangaReaderMode.pagedLtr, navigateToPan: false);
      final center = tester.getCenter(find.byType(MangaReaderScreen));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(center);
      await _settleTap(tester);
      final zoom = _zoom(tester, MangaReaderMode.pagedLtr);
      expect(zoom, greaterThan(1));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _settleTap(tester);
      expect(_page(tester), 0);
      expect(_zoom(tester, MangaReaderMode.pagedLtr), closeTo(zoom, .001));
    });
  });

  group('instant offline page turns', () {
    Finder image(int index) => find.byWidgetPredicate(
      (w) => w is MangaPageImage && w.page.index == index,
      skipOffstage: false,
    );

    Object? baseTile(WidgetTester tester, int index) {
      final view = find.descendant(
        of: image(index),
        matching: find.byType(
          SubsamplingImageRenderWidget,
          skipOffstage: false,
        ),
        skipOffstage: false,
      );
      if (view.evaluate().isEmpty) return null;
      final engine = tester
          .widget<SubsamplingImageRenderWidget>(view)
          .tilingEngine;
      return engine.isBaseLayerReady() ? engine.baseTiles.first.image : null;
    }

    Future<Object> waitForPage(WidgetTester tester, int index) async {
      for (var i = 0; i < 100; i++) {
        final tile = baseTile(tester, index);
        if (tile != null) return tile;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 8)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      throw TestFailure('Page $index did not finish decoding');
    }

    testWidgets(
      'an edge tap and reverse key display the actual warm tiles immediately',
      (tester) async {
        await _pumpReader(
          tester,
          MangaReaderMode.pagedRtl,
          flashOnPageChange: true,
        );
        final first = await waitForPage(tester, 0);
        final second = await waitForPage(tester, 1);
        final viewport = tester.state(find.byType(PageView));
        final canvas = tester.getRect(find.byType(MangaReaderScreen));
        final flash = find.byWidgetPredicate(
          (w) =>
              w is AnimatedOpacity &&
              w.child is ColoredBox &&
              (w.child as ColoredBox).color == Colors.black,
        );
        await tester.tapAt(Offset(canvas.left + 24, canvas.center.dy));
        await tester.pump(const Duration(milliseconds: 350));
        expect(_page(tester), 1);
        expect(tester.state(find.byType(PageView)), same(viewport));
        expect(tester.getRect(image(1)), canvas);
        expect(baseTile(tester, 1), same(second));
        expect(tester.widget<AnimatedOpacity>(flash).opacity, 0);
        _expectBars(tester, visible: true);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(_page(tester), 0);
        expect(tester.getRect(image(0)), canvas);
        expect(baseTile(tester, 0), same(first));
        expect(tester.widget<AnimatedOpacity>(flash).opacity, 0);
        _expectBars(tester, visible: true);
        await _settleTap(tester);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'a key turn cannot leave two held pointers zooming a hidden page',
      (tester) async {
        await _pumpReader(
          tester,
          MangaReaderMode.pagedLtr,
          navigateToPan: false,
        );
        await waitForPage(tester, 1);
        final center = tester.getCenter(find.byType(MangaReaderScreen));
        const gap = Offset(60, 0);
        final a = await tester.startGesture(center - gap, pointer: 1);
        final b = await tester.startGesture(center + gap, pointer: 2);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(_page(tester), 1);
        for (var i = 0; i < 6; i++) {
          await a.moveBy(const Offset(-10, 0));
          await b.moveBy(const Offset(10, 0));
          await tester.pump(const Duration(milliseconds: 15));
        }
        await a.up();
        await b.up();
        await _settleTap(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await _settleTap(tester);
        expect(_page(tester), 0);
        expect(_zoom(tester, MangaReaderMode.pagedLtr), 1);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'disabling landscape zoom clears a previously enlarged neighbor on entry',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final container = await _pumpReader(
          tester,
          MangaReaderMode.pagedLtr,
          wideFirst: true,
        );
        await waitForPage(tester, 0);
        await waitForPage(tester, 1);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        final notifier = container.read(mangaReaderSettingsProvider.notifier);
        final settings = container.read(mangaReaderSettingsProvider);
        await notifier.setSettings(settings.copyWith(landscapeZoom: true));
        await tester.pump();
        await tester.pump();
        await _settleTap(tester);
        final viewer = find.ancestor(
          of: image(0),
          matching: find.byType(InteractiveViewer, skipOffstage: false),
        );
        double scale() => tester
            .widget<InteractiveViewer>(viewer)
            .transformationController!
            .value
            .getMaxScaleOnAxis();
        expect(scale(), greaterThan(1));
        await notifier.setSettings(settings);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await _settleTap(tester);
        expect(_page(tester), 0);
        expect(scale(), 1);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('an accepted key and a pending edge tap each turn once', (
      tester,
    ) async {
      await _pumpReader(tester, MangaReaderMode.pagedLtr);
      await waitForPage(tester, 0);
      await waitForPage(tester, 1);
      final canvas = tester.getRect(find.byType(MangaReaderScreen));
      await tester.tapAt(Offset(canvas.right - 24, canvas.center.dy));
      await tester.pump(const Duration(milliseconds: 48));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(_page(tester), 1);
      await _settleTap(tester);
      expect(_page(tester), 2);
      expect(tester.getRect(image(2)), canvas);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'a repaired neighbor is retried on entry, not stuck on its old error',
      (tester) async {
        await _pumpReader(tester, MangaReaderMode.pagedLtr);
        await waitForPage(tester, 1);
        final third = File('${_fixtureDirectories.last.path}/0003.bmp');
        final bytes = third.readAsBytesSync();
        third.deleteSync();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        final error = find.byIcon(
          Icons.broken_image_outlined,
          skipOffstage: false,
        );
        expect(error, findsOneWidget);
        third.writeAsBytesSync(bytes);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(_page(tester), 2);
        await waitForPage(tester, 2);
        expect(error, findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  group('reader scrubber presentation', () {
    testWidgets(
      'scrubbing previews positions but remounts artwork only on release',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await _pumpReader(tester, MangaReaderMode.pagedLtr, pageCount: 20);
        final original = tester.state(find.byType(PageView));
        final bounds = tester.getRect(_slider);
        final drag = await tester.startGesture(
          Offset(bounds.left + 18, bounds.center.dy),
        );
        for (var i = 0; i < 6; i++) {
          await drag.moveBy(const Offset(20, 0));
          await tester.pump(const Duration(milliseconds: 25));
          expect(tester.state(find.byType(PageView)), same(original));
        }
        final preview = _page(tester);
        expect(preview, greaterThan(0));
        await drag.up();
        await _settleTap(tester);
        expect(_page(tester), preview);
        expect(tester.state(find.byType(PageView)), isNot(same(original)));
      },
    );

    testWidgets('an accessible adjustment commits one reader page', (
      tester,
    ) async {
      await _pumpReader(tester, MangaReaderMode.pagedLtr);
      final original = tester.state(find.byType(PageView));
      tester.semantics.increase(find.semantics.byValue('الصفحة 1 من 4'));
      await _settleTap(tester);
      expect(_page(tester), 1);
      expect(tester.state(find.byType(PageView)), isNot(same(original)));
    });

    testWidgets('long two-page ranges stay on one line at 200 percent', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _pumpReader(
        tester,
        MangaReaderMode.pagedLtr,
        doublePage: true,
        pageCount: 30,
        textScale: 2,
      );
      await tester.tapAt(tester.getCenter(_slider));
      await _settleTap(tester);
      final text = tester.widget<Slider>(_slider).label!;
      expect(text.contains('-'), isTrue);
      final paragraph = tester.renderObject<RenderParagraph>(
        find
            .descendant(
              of: find.byKey(const ValueKey('manga-reader-page-pill')),
              matching: find.text(text),
            )
            .first,
      );
      expect(paragraph.didExceedMaxLines, isFalse);
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: text.length),
      );
      expect(boxes.map((box) => box.top).toSet(), hasLength(1));
      expect(tester.getSize(_slider).width, greaterThanOrEqualTo(64));
      expect(tester.takeException(), isNull);
    });

    testWidgets('immersive page badge still shows both pages of a spread', (
      tester,
    ) async {
      await _pumpReader(tester, MangaReaderMode.pagedRtl, doublePage: true);
      expect(tester.widget<Slider>(_slider).label, '1-2');
      await tester.tapAt(tester.getCenter(find.byType(MangaReaderScreen)));
      await _settleTap(tester);
      final label = find.text('1-2/4');
      expect(label, findsOneWidget);
      expect(find.bySemanticsLabel('الصفحتان 1 إلى 2 من 4'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('horizontal chapter arrows point to reading order in RTL', (
      tester,
    ) async {
      await _pumpReader(tester, MangaReaderMode.pagedRtl);
      final prev = find.byKey(const ValueKey('manga-reader-previous-chapter'));
      final next = find.byKey(const ValueKey('manga-reader-next-chapter'));
      expect(tester.getCenter(next).dx, lessThan(tester.getCenter(prev).dx));
      expect(
        (tester.widget<IconButton>(next).icon as Icon).icon,
        Icons.skip_previous_rounded,
      );
      expect(
        (tester.widget<IconButton>(prev).icon as Icon).icon,
        Icons.skip_next_rounded,
      );
    });
  });

  testWidgets(
    'next C739: automatic spreads keep the actual page through a rotation',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      await _pumpReader(
        tester,
        MangaReaderMode.pagedRtl,
        doublePageAuto: true,
        pageCount: 9,
      );
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await _settleTap(tester);
      }
      double? projection() =>
          tester.widget<PageView>(find.byType(PageView)).controller!.page;
      expect(_page(tester), 3);
      expect(projection(), 3);

      tester.view.physicalSize = const Size(844, 390);
      await _settleTap(tester);
      expect(tester.widget<Slider>(_slider).label, '3-4');
      expect(
        projection(),
        1,
        reason: 'spread containing the actual fourth page',
      );
      expect(_page(tester), 3, reason: 'rotation must not write new progress');

      tester.view.physicalSize = const Size(390, 844);
      await _settleTap(tester);
      expect(projection(), 3);
      expect(tester.widget<Slider>(_slider).label, '4');
      expect(_page(tester), 3);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'next C743: one reading shortcut advances one full spread and returns',
    (tester) async {
      final container = await _pumpReader(
        tester,
        MangaReaderMode.pagedRtl,
        doublePage: true,
        progressStorage: _MemoryProgress(),
      );
      expect(tester.widget<Slider>(_slider).label, '1-2');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _settleTap(tester);
      expect(tester.widget<Slider>(_slider).label, '3-4');
      expect(
        tester.widget<PageView>(find.byType(PageView)).controller!.page,
        1,
      );
      expect(
        container
            .read(mangaReadingRepositoryProvider)
            .get('gesture-manga', 'gesture-chapter')
            ?.isRead,
        isTrue,
        reason: 'turning to the terminal spread still completes the chapter',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await _settleTap(tester);
      expect(tester.widget<Slider>(_slider).label, '1-2');
      expect(
        tester.widget<PageView>(find.byType(PageView)).controller!.page,
        0,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'next C744: rotated Webtoon keeps the already-scrolled artwork in view',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      await _pumpReader(
        tester,
        MangaReaderMode.webtoon,
        doublePageAuto: true,
        pageCount: 15,
      );
      for (var i = 0; i < 4; i++) {
        await tester.timedDragFrom(
          const Offset(195, 660),
          const Offset(0, -410),
          const Duration(milliseconds: 600),
        );
        await _settleTap(tester);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 70)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      final reading = _page(tester).toInt();
      expect(
        reading,
        greaterThan(1),
        reason: 'we actually scrolled from chapter start',
      );
      expect(
        reading,
        lessThan(11),
        reason: 'test a mid-chapter row, not the boundary',
      );
      bool pageVisible(int page) {
        final art = find.byWidgetPredicate(
          (widget) => widget is MangaPageImage && widget.page.index == page,
        );
        for (final element in art.evaluate()) {
          final bounds = tester.getRect(
            find.byElementPredicate((e) => identical(e, element)),
          );
          final visiblePart = bounds.intersect(
            Offset.zero & tester.view.physicalSize,
          );
          if (visiblePart.width > 40 && visiblePart.height > 100) return true;
        }
        return false;
      }

      expect(pageVisible(reading), isTrue);
      tester.view.physicalSize = const Size(844, 390);
      await _settleTap(tester);
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 12)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(
        pageVisible(reading),
        isTrue,
        reason:
            'rotation hid page ${reading + 1}; dock is now at ${_page(tester) + 1}',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'next C746: keyboard and edge touch visit both halves of a wide page',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _pumpReader(
        tester,
        MangaReaderMode.pagedRtl,
        wideFirst: true,
        splitWide: true,
      );
      for (var i = 0; i < 50; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 4)),
        );
        await tester.pump(const Duration(milliseconds: 25));
        final view = tester.widget<PageView>(find.byType(PageView));
        if (view.childrenDelegate.estimatedChildCount == 6) break;
      }
      PageView view() => tester.widget<PageView>(find.byType(PageView));
      expect(view().childrenDelegate.estimatedChildCount, 6);
      expect(view().controller!.page, 0);
      expect(_page(tester), 0);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _settleTap(tester);
      expect(
        _page(tester),
        0,
        reason: 'we are on the second half of the same original',
      );
      expect(view().controller!.page, 1);

      await tester.tapAt(const Offset(20, 420));
      await _settleTap(tester);
      expect(_page(tester), 1);
      expect(view().controller!.page, 2);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await _settleTap(tester);
      expect(_page(tester), 0);
      expect(
        view().controller!.page,
        1,
        reason: 'backward enters the near half first',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'next C747: disabling landscape automatic pairs for this book survives resize',
    (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final settings = await _pumpReader(
        tester,
        MangaReaderMode.pagedRtl,
        doublePageAuto: true,
      );
      expect(tester.widget<Slider>(_slider).label, '1-2');
      await tester.tap(
        find.byKey(const ValueKey('manga-reader-settings-button')),
      );
      await _settleTap(tester);
      final control = find.byKey(
        const ValueKey('manga-reader-switch-double-page'),
      );
      await Scrollable.ensureVisible(tester.element(control), alignment: .5);
      await _settleTap(tester);
      expect(control.hitTestable(), findsOneWidget);
      await tester.tap(control);
      await _settleTap(tester);
      expect(
        settings
            .read(mangaReaderSettingsProvider)
            .personalDoublePage['gesture-manga'],
        isFalse,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settleTap(tester);
      expect(tester.widget<Slider>(_slider).label, '1');
      tester.view.physicalSize = const Size(390, 844);
      await _settleTap(tester);
      tester.view.physicalSize = const Size(844, 390);
      await _settleTap(tester);
      expect(tester.widget<Slider>(_slider).label, '1');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'next C748: a downloaded book opens when its only source has been disabled',
    (tester) async {
      await _pumpReader(tester, MangaReaderMode.pagedRtl, providers: const []);
      expect(find.byType(SubsamplingImageRenderWidget), findsWidgets);
      expect(_page(tester), 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _settleTap(tester);
      expect(_page(tester), 1);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'next C749: changing split preference keeps the current artwork anchored',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _pumpReader(
        tester,
        MangaReaderMode.pagedRtl,
        wideFirst: true,
        splitWide: true,
      );
      for (var i = 0; i < 50; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 4)),
        );
        await tester.pump(const Duration(milliseconds: 25));
        final view = tester.widget<PageView>(find.byType(PageView));
        if (view.childrenDelegate.estimatedChildCount == 6) break;
      }
      await tester.dragFrom(const Offset(35, 400), const Offset(310, 0));
      await _settleTap(tester);
      await tester.dragFrom(const Offset(35, 400), const Offset(310, 0));
      await _settleTap(tester);
      PageView view() => tester.widget<PageView>(find.byType(PageView));
      expect(_page(tester), 1);
      expect(view().controller!.page, 2);
      final settings = find.byKey(
        const ValueKey('manga-reader-settings-button'),
      );
      if (settings.hitTestable().evaluate().isEmpty) {
        await tester.tapAt(const Offset(195, 400));
        await _settleTap(tester);
      }
      await tester.tap(settings.hitTestable());
      await _settleTap(tester);
      final split = find.byKey(
        const ValueKey('manga-reader-switch-split-wide'),
      );
      await Scrollable.ensureVisible(tester.element(split), alignment: .5);
      await _settleTap(tester);
      expect(split.hitTestable(), findsOneWidget);
      await tester.tap(split);
      await _settleTap(tester);
      expect(tester.widget<CheckboxListTile>(split).value, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settleTap(tester);
      expect(_page(tester), 1);
      expect(
        view().controller!.page,
        1,
        reason: 'after removing the extra split half, page 2 has index 1',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'next C751: an explicit page pairing override can return to the shared default',
    (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final settings = await _pumpReader(
        tester,
        MangaReaderMode.pagedRtl,
        doublePage: false,
        doublePageAuto: true,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _settleTap(tester);
      expect(_page(tester), 1);
      expect(tester.widget<Slider>(_slider).label, '2');
      await settings
          .read(mangaReaderSettingsProvider.notifier)
          .update((value) => value.withMangaDoublePage('another-book', false));
      await _openQuickSettings(tester);
      await _activatePanelControl(tester, 'double-page-global');
      final overrides = settings
          .read(mangaReaderSettingsProvider)
          .personalDoublePage;
      expect(overrides, {'another-book': false});
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settleTap(tester);
      expect(_page(tester), 1);
      expect(tester.widget<Slider>(_slider).label, '1-2');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'next C752: changing reading direction retains focused navigation and saved progress on reopen',
    (tester) async {
      final storage = _MemoryProgress();
      await _pumpReader(
        tester,
        MangaReaderMode.pagedRtl,
        progressStorage: storage,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _settleTap(tester);
      expect(_page(tester), 1);
      await _openQuickSettings(tester);
      await _activatePanelControl(tester, 'choice-mode-pagedLtr');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settleTap(tester);
      expect(find.byType(MangaReaderSettingsPanel), findsNothing);
      expect(_page(tester), 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await _settleTap(tester);
      expect(_page(tester), 2);
      await tester.pumpWidget(const SizedBox.shrink());

      await _pumpReader(
        tester,
        MangaReaderMode.pagedLtr,
        progressStorage: storage,
      );
      expect(_page(tester), 2);
      expect(
        tester.widget<PageView>(find.byType(PageView)).controller!.page,
        2,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'next C753: full settings changes the effective default without losing the open page',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = await _pumpReader(tester, MangaReaderMode.pagedRtl);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _settleTap(tester);
      expect(_page(tester), 1);
      await _openQuickSettings(tester);
      await _activatePanelControl(tester, 'panel-tab-general');
      await _activatePanelControl(tester, 'all-settings');
      expect(find.byType(MangaReaderSettingsScreen), findsOneWidget);
      final choice = find.widgetWithText(ListTile, 'وضع القراءة');
      expect(choice.hitTestable(), findsOneWidget);
      await tester.tap(choice);
      await _settleTap(tester);
      await tester.tap(find.text('من اليسار لليمين').hitTestable());
      await _settleTap(tester);
      expect(
        container.read(mangaReaderSettingsProvider).defaultMode,
        MangaReaderMode.pagedLtr,
      );
      await tester.binding.handlePopRoute();
      await _settleTap(tester);

      expect(_page(tester), 1);
      expect(
        tester.widget<MangaPagedReader>(find.byType(MangaPagedReader)).rtl,
        isFalse,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await _settleTap(tester);
      expect(_page(tester), 2);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'next C754: choosing the same mode as the global default keeps a zoomed page mounted',
    (tester) async {
      await _pumpReader(
        tester,
        MangaReaderMode.pagedRtl,
        personalMode: MangaReaderMode.pagedRtl,
      );
      final center = tester.getCenter(find.byType(MangaReaderScreen));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(center);
      await _settleTap(tester);
      final before = _zoom(tester, MangaReaderMode.pagedRtl);
      expect(before, greaterThan(1.5));
      final tree = tester.state(find.byType(PageView));
      await _openQuickSettings(tester);
      await _activatePanelControl(tester, 'choice-mode-default');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settleTap(tester);
      expect(tester.state(find.byType(PageView)), same(tree));
      expect(_zoom(tester, MangaReaderMode.pagedRtl), closeTo(before, .001));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'next C756: a global reading mode change must not replace an explicit book mode',
    (tester) async {
      final container = await _pumpReader(
        tester,
        MangaReaderMode.pagedRtl,
        personalMode: MangaReaderMode.pagedRtl,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _settleTap(tester);
      final tree = tester.state(find.byType(PageView));
      expect(_page(tester), 1);
      await container
          .read(mangaReaderSettingsProvider.notifier)
          .update(
            (value) => value.copyWith(defaultMode: MangaReaderMode.vertical),
          );
      await _settleTap(tester);
      expect(tester.state(find.byType(PageView)), same(tree));
      expect(_page(tester), 1);
      expect(
        tester.widget<MangaPagedReader>(find.byType(MangaPagedReader)).rtl,
        isTrue,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _settleTap(tester);
      expect(_page(tester), 2);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'next C757: backgrounding flushes the current downloaded page before the debounce',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final storage = _MemoryProgress();
      final container = await _pumpReader(
        tester,
        MangaReaderMode.pagedRtl,
        progressStorage: storage,
      );
      final repo = container.read(mangaReadingRepositoryProvider);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump(const Duration(milliseconds: 45));
      expect(_page(tester), 1);
      expect(repo.get('gesture-manga', 'gesture-chapter'), isNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(repo.get('gesture-manga', 'gesture-chapter')?.pageIndex, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'next C758: resizing without changing grouping does not rebuild or unzoom the picture',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _pumpReader(tester, MangaReaderMode.pagedRtl, doublePageAuto: true);
      final center = tester.getCenter(find.byType(MangaReaderScreen));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(center);
      await _settleTap(tester);
      final zoom = _zoom(tester, MangaReaderMode.pagedRtl);
      expect(zoom, greaterThan(1.5));
      final tree = tester.state(find.byType(PageView));
      tester.view.physicalSize = const Size(420, 876);
      await _settleTap(tester);
      expect(tester.state(find.byType(PageView)), same(tree));
      expect(_zoom(tester, MangaReaderMode.pagedRtl), closeTo(zoom, .001));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'a11y C769: inactive reader slider rail stays distinguishable on artwork',
    (tester) async {
      for (final (name, theme) in [
        ('light', AppTheme.createLightTheme(null)),
        ('dark', AppTheme.createDarkTheme(null)),
      ]) {
        await _pumpReader(tester, MangaReaderMode.pagedRtl, theme: theme);
        final track = SliderTheme.of(tester.element(_slider))
            .inactiveTrackColor!;
        final bar = tester.widget<Material>(find.byKey(_bottomBar)).color!;
        for (final art in [Colors.black, Colors.white]) {
          final dock = Color.alphaBlend(bar, art);
          final paint = Color.alphaBlend(track, dock);
          final ratio = _contrast(dock, paint);
          debugPrint('READER_RAIL ${name} art=${art.toARGB32()} ratio=$ratio');
          expect(
            ratio,
            greaterThanOrEqualTo(3),
            reason: 'unenhanced rail should remain discernible in $name',
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );

  testWidgets(
    'a11y C770: the startup touch guide accepts keyboard activation and keeps reader focus',
    (tester) async {
      await _pumpReader(
        tester,
        MangaReaderMode.pagedRtl,
        showNavigationOverlayOnStart: true,
      );
      final overlay = find.byType(MangaReaderNavigationOverlay);
      expect(overlay, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _settleTap(tester);
      expect(_page(tester), 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settleTap(tester);
      expect(overlay, findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _settleTap(tester);
      expect(_page(tester), 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'a11y C773: reader slider indicator text contrasts with its accent surface',
    (tester) async {
      for (final theme in [
        AppTheme.createLightTheme(null),
        AppTheme.createDarkTheme(null),
      ]) {
        await _pumpReader(tester, MangaReaderMode.pagedRtl, theme: theme);
        final style = SliderTheme.of(tester.element(_slider));
        final ratio = _contrast(
          style.valueIndicatorColor!,
          style.valueIndicatorTextStyle!.color!,
        );
        expect(ratio, greaterThanOrEqualTo(4.5));
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );

  testWidgets(
    'reader C783: desktop Hidden alone persists the exact reading position',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      final storage = _MemoryProgress();
      final container = await _pumpReader(
        tester,
        MangaReaderMode.pagedRtl,
        progressStorage: storage,
      );
      final repo = container.read(mangaReadingRepositoryProvider);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump(const Duration(milliseconds: 45));
      expect(repo.get('gesture-manga', 'gesture-chapter'), isNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(repo.get('gesture-manga', 'gesture-chapter')?.pageIndex, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C784: repeated app lifecycle stages do not replay the same progress write',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      final storage = _MemoryProgress();
      await _pumpReader(
        tester,
        MangaReaderMode.pagedRtl,
        progressStorage: storage,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump(const Duration(milliseconds: 45));
      expect(storage.writes, 0);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 1100));
      expect(
        storage.writes,
        1,
        reason: 'immediate persisted snapshot should cancel the pending copy',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C786: use Tab inside the settings panel and Escape returns to the same artwork',
    (tester) async {
      await _pumpReader(tester, MangaReaderMode.pagedRtl);
      final panel = find.byType(MangaReaderSettingsPanel);
      await tester.tap(
        find.byKey(const ValueKey('manga-reader-settings-button')),
      );
      await _settleTap(tester);
      final panelElement = tester.element(panel);
      final focus = FocusManager.instance.primaryFocus!.context!;
      final activeWithinPanel =
          focus == panelElement ||
          focus.findAncestorWidgetOfExactType<MangaReaderSettingsPanel>() !=
              null ||
          focus.findAncestorWidgetOfExactType<MangaReaderScreen>() != null &&
              focus.widget.key ==
                  const ValueKey<String>('manga-reader-settings-focus');
      expect(activeWithinPanel, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
        FocusManager.instance.primaryFocus!.context!
            .findAncestorWidgetOfExactType<MangaReaderSettingsPanel>(),
        isNotNull,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settleTap(tester);
      expect(panel, findsNothing);
      expect(_page(tester), 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _settleTap(tester);
      expect(_page(tester), 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C787: desktop application modifiers never turn the underlying RTL page',
    (tester) async {
      await _pumpReader(tester, MangaReaderMode.pagedRtl);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await _settleTap(tester);
      expect(_page(tester), 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _settleTap(tester);
      expect(_page(tester), 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C788: closing the startup touch guide with a tap never turns the page underneath',
    (tester) async {
      await _pumpReader(
        tester,
        MangaReaderMode.pagedRtl,
        navigationLayout: 3,
        showNavigationOverlayOnStart: true,
      );
      final overlay = find.byType(MangaReaderNavigationOverlay);
      final area = tester.getRect(overlay);
      final physicalLeft = Offset(area.left + 18, area.center.dy);
      await tester.tapAt(physicalLeft);
      await _settleTap(tester);
      expect(overlay, findsNothing);
      expect(_page(tester), 0);
      await tester.tapAt(physicalLeft);
      await _settleTap(tester);
      expect(_page(tester), 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C811: disabled Android volume-turn remains unhandled by the real reader',
    (t) async {
      await _pumpReader(t, MangaReaderMode.pagedRtl);
      final handled = await t.sendKeyEvent(LogicalKeyboardKey.audioVolumeDown);
      await _settleTap(t);
      expect(handled, isFalse);
      expect(_page(t), 0);
      await t.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'reader C803: an Android volume preference does not repurpose keys on the real iOS reader',
    (t) async {
      await _pumpReader(t, MangaReaderMode.pagedRtl, readWithVolumeKeys: true);
      await t.sendKeyEvent(LogicalKeyboardKey.audioVolumeDown);
      await _settleTap(t);
      expect(_page(t), 0);
      expect(
        find.byKey(const ValueKey('manga-reader-settings-button')),
        findsOneWidget,
      );
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _settleTap(t);
      expect(_page(t), 1);
      await t.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'reader C804: inherited volume inversion reaches the real Android reader while keeping ordinary arrow order',
    (t) async {
      await _pumpReader(
        t,
        MangaReaderMode.pagedRtl,
        readWithVolumeKeys: true,
        readWithVolumeKeysInverted: true,
      );
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _settleTap(t);
      expect(_page(t), 1);
      await t.sendKeyEvent(LogicalKeyboardKey.audioVolumeDown);
      await _settleTap(t);
      expect(_page(t), 0);
      await t.sendKeyEvent(LogicalKeyboardKey.audioVolumeUp);
      await _settleTap(t);
      expect(_page(t), 1);
      await t.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'reader C805: leaving a portrait-locked reader releases system orientation but reentry reapplies the saved lock',
    (t) async {
      final requests = <List<Object?>>[];
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          requests.add(List<Object?>.of(call.arguments as List));
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final container = await _pumpReader(
        t,
        MangaReaderMode.pagedRtl,
        withPreviousRoute: true,
      );
      await _settleTap(t);
      await t.tap(find.byKey(const ValueKey('manga-reader-bar-rotate')));
      await _settleTap(t);
      expect(requests.last, contains('DeviceOrientation.portraitUp'));
      expect(requests.last, isNot(contains('DeviceOrientation.landscapeLeft')));
      await t.binding.handlePopRoute();
      await _settleTap(t);
      expect(find.text('Book details'), findsOneWidget);
      expect(requests.last, isEmpty);
      expect(
        container
            .read(mangaReaderSettingsProvider)
            .orientationForManga('gesture-manga'),
        MangaReaderOrientation.portrait,
      );
      unawaited(
        Navigator.of(t.element(find.text('Book details')))
            .pushNamed<void>('/reader'),
      );
      await _settleTap(t);
      expect(requests.last, contains('DeviceOrientation.portraitUp'));
      expect(requests.last, isNot(contains('DeviceOrientation.landscapeLeft')));
      await t.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  final settingsButton = find.byKey(
    const ValueKey('manga-reader-settings-button'),
  );
  final panel = find.byType(MangaReaderSettingsPanel);
  final dim = find.byKey(const ValueKey('manga-reader-dim'));
  final hidePanel = find.byKey(const ValueKey('manga-reader-settings-scrim'));
  Future<void> openFilter(WidgetTester t) async {
    await t.tap(settingsButton);
    await _settleTap(t);
    await t.tap(find.byKey(const ValueKey('manga-reader-panel-tab-filter')));
    await _settleTap(t);
  }

  testWidgets(
    'reader C844: a real darkening layer lets the physical forward tap reach the page',
    (t) async {
      await _pumpReader(
        t,
        MangaReaderMode.pagedRtl,
        navigationLayout: 3,
        customBrightness: true,
        brightness: -55,
      );
      expect(dim, findsOneWidget);
      final rect = t.getRect(find.byType(MangaReaderScreen));
      await t.tapAt(Offset(rect.left + 20, rect.center.dy));
      await _settleTap(t);
      expect(_page(t), 1);
      expect(dim, findsOneWidget);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C845: adding a grayscale preview preserves the current zoomed PageView and position',
    (t) async {
      final scope = await _pumpReader(t, MangaReaderMode.pagedRtl);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _settleTap(t);
      final middle = t.getCenter(find.byType(MangaReaderScreen));
      await t.tapAt(middle);
      await t.pump(const Duration(milliseconds: 60));
      await t.tapAt(middle);
      await _settleTap(t);
      final before = _zoom(t, MangaReaderMode.pagedRtl);
      expect(before, greaterThan(1.5));
      final pager = find.byType(PageView);
      final mounted = t.state(pager);
      await scope
          .read(mangaReaderSettingsProvider.notifier)
          .update((s) => s.copyWith(grayscale: true));
      await _settleTap(t);
      expect(
        find.ancestor(of: pager, matching: find.byType(ColorFiltered)),
        findsOneWidget,
      );
      expect(t.state(pager), same(mounted));
      expect(_page(t), 1);
      expect(_zoom(t, MangaReaderMode.pagedRtl), closeTo(before, .001));
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C847: toggling custom brightness off and back on preserves the last actual dim level',
    (t) async {
      final scope = await _pumpReader(
        t,
        MangaReaderMode.pagedRtl,
        customBrightness: true,
        brightness: -42,
      );
      await openFilter(t);
      final toggle = find.byKey(
        const ValueKey('manga-reader-switch-custom-brightness'),
      );
      await t.ensureVisible(toggle);
      await _settleTap(t);
      final before = t.widget<ColoredBox>(dim).color;
      await t.tap(toggle);
      await _settleTap(t);
      expect(dim, findsNothing);
      expect(scope.read(mangaReaderSettingsProvider).brightness, -42);
      await t.tap(toggle);
      await _settleTap(t);
      expect(t.widget<ColoredBox>(dim).color, before);
      expect(scope.read(mangaReaderSettingsProvider).brightness, -42);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C848: disabled page-number preference suppresses the immersive spoken badge without blocking reading',
    (t) async {
      await _pumpReader(t, MangaReaderMode.pagedRtl, showPageNumber: false);
      final rect = t.getRect(find.byType(MangaReaderScreen));
      await t.tapAt(rect.center);
      await _settleTap(t);
      expect(find.bySemanticsLabel(RegExp(r'^الصفحة \d من 4$')), findsNothing);
      expect(find.byKey(_bottomBar).hitTestable(), findsNothing);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await _settleTap(t);
      expect(_page(t), 1);
      expect(find.bySemanticsLabel('الصفحة 2 من 4'), findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C849: reopening the dismissed settings panel starts at its opening section, not stale scroll focus',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 590);
      addTearDown(t.view.reset);
      await _pumpReader(t, MangaReaderMode.pagedRtl);
      await t.tap(settingsButton);
      await _settleTap(t);
      Finder verticalPane() => find.descendant(
        of: panel,
        matching: find.byWidgetPredicate(
          (w) =>
              w is SingleChildScrollView && w.scrollDirection == Axis.vertical,
        ),
      );
      double offset() => t
          .state<ScrollableState>(
            find.descendant(
              of: verticalPane(),
              matching: find.byType(Scrollable),
            ),
          )
          .position
          .pixels;
      await t.drag(verticalPane(), const Offset(0, -420));
      await _settleTap(t);
      expect(offset(), greaterThan(120));
      expect(hidePanel, findsOneWidget);
      await t.tapAt(const Offset(14, 14));
      await _settleTap(t);
      expect(panel, findsNothing);
      await t.tap(settingsButton);
      await _settleTap(t);
      expect(offset(), 0);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C850: choosing a tint blend in the actual panel preserves all four saved color components',
    (t) async {
      const original = 0x5c123456;
      final scope = await _pumpReader(
        t,
        MangaReaderMode.pagedRtl,
        colorFilter: true,
        colorFilterValue: original,
      );
      await openFilter(t);
      final screen = find.byKey(const ValueKey('manga-reader-blend-screen'));
      await t.ensureVisible(screen);
      await _settleTap(t);
      await t.tap(screen);
      await _settleTap(t);
      final selected = scope.read(mangaReaderSettingsProvider);
      expect(selected.colorFilterMode, MangaReaderColorBlend.screen);
      expect(selected.colorFilterValue, original);
      expect(selected.colorFilter, isTrue);
      expect(t.widget<FilterChip>(screen).selected, isTrue);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  group('reader adaptive controls', () {
    Future<void> openPanel(WidgetTester tester) async {
      await tester.tap(
        find.byKey(const ValueKey('manga-reader-settings-button')),
      );
      await _settleTap(tester);
      expect(find.byType(MangaReaderSettingsPanel), findsOneWidget);
    }

    testWidgets(
      'short landscape uses the reachable bottom navigator, then restores the side preference',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(720, 320);
        addTearDown(tester.view.reset);
        final container = await _pumpReader(
          tester,
          MangaReaderMode.pagedRtl,
          verticalBar: true,
        );
        expect(tester.takeException(), isNull);
        expect(find.byKey(_bottomBar), findsOneWidget);
        await openPanel(tester);
        await tester.tapAt(const Offset(10, 10));
        await _settleTap(tester);
        tester.view.physicalSize = const Size(390, 844);
        await _settleTap(tester);
        expect(
          container
              .read(mangaReaderSettingsProvider)
              .usesVerticalBar(MangaReaderMode.pagedRtl),
          isTrue,
        );
        expect(
          find.byKey(const ValueKey('manga-reader-page-bar-vertical')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('floating navigator stays out of the side cutout', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 650);
      tester.view.padding = const FakeViewPadding(right: 50);
      addTearDown(tester.view.reset);
      await _pumpReader(tester, MangaReaderMode.pagedLtr, verticalBar: true);
      final bar = tester.getRect(
        find.byKey(const ValueKey('manga-reader-page-bar-vertical')),
      );
      expect(bar.right, lessThanOrEqualTo(750));
      expect(tester.getRect(find.byKey(_topBar)).right, lessThanOrEqualTo(750));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('scrubber reports page numbers rather than percentages', (
      tester,
    ) async {
      await _pumpReader(tester, MangaReaderMode.pagedLtr);
      final data = tester.semantics
          .simulatedAccessibilityTraversal()
          .map((node) => node.getSemanticsData())
          .singleWhere((item) => item.flagsCollection.isSlider);
      expect(data.value, 'الصفحة 1 من 4');
      expect(data.increasedValue, 'الصفحة 2 من 4');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'Arabic reader toolbar names the chapter list and reload actions',
      (tester) async {
        await _pumpReader(tester, MangaReaderMode.pagedLtr);
        expect(find.byTooltip('تحديث الصفحات'), findsOneWidget);
        await tester.tap(find.byTooltip('الفصول'));
        await _settleTap(tester);
        expect(find.widgetWithText(ListTile, 'Chapter 1'), findsOneWidget);
        await tester.tap(find.widgetWithText(ListTile, 'Chapter 1'));
        await _settleTap(tester);
        expect(_page(tester), 0);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    for (final chapter in [true, false]) {
      testWidgets(
        'the ${chapter ? "chapter" : "mode"} menu splash leaves neighboring controls still',
        (tester) async {
          await _pumpReader(
            tester,
            MangaReaderMode.pagedRtl,
            theme: AppTheme.createDarkTheme(null),
          );
          await tester.pumpAndSettle();
          final control = chapter
              ? find.byTooltip('الفصول')
              : find.byKey(const ValueKey('manga-reader-bar-mode'));
          final neighbor = chapter
              ? find.byKey(const ValueKey('manga-reader-top-chrome'))
              : _slider;
          final button = tester.renderObject(control);
          final still = tester.renderObject(neighbor);
          Set<RenderObject> boundaries() {
            final result = <RenderObject>{};
            for (RenderObject? o = button; o != null; o = o.parent) {
              if (o.isRepaintBoundary) result.add(o);
            }
            return result;
          }

          final idle = boundaries();
          await tester.tap(control);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 28));
          final painted = <RenderObject>[];
          final previous = debugOnProfilePaint;
          try {
            debugOnProfilePaint = painted.add;
            await tester.pump(const Duration(milliseconds: 53));
          } finally {
            debugOnProfilePaint = previous;
          }
          expect(painted, contains(button));
          expect(painted, isNot(contains(still)));
          final splash = boundaries().difference(idle).single;
          final layer = splash.debugLayer!;
          expect(layer.attached, isTrue);

          // The sheet may stay up for minutes; the layer must not.
          await tester.pumpAndSettle();
          expect(control.hitTestable(), findsNothing);
          expect(boundaries(), idle);
          expect(layer.attached, isFalse);
          expect(splash.debugLayer, isNull);
          await tester.tapAt(const Offset(5, 5));
          await tester.pumpAndSettle();
          expect(control.hitTestable(), findsOneWidget);
          expect(tester.renderObject(control), same(button));
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    testWidgets('choosing the open chapter keeps the reader zoom', (
      tester,
    ) async {
      await _pumpReader(tester, MangaReaderMode.pagedLtr);
      await tester.tapAt(const Offset(400, 300));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(const Offset(400, 300));
      await _settleTap(tester);
      final before = _zoom(tester, MangaReaderMode.pagedLtr);
      expect(before, greaterThan(1));
      await tester.tap(find.byTooltip('الفصول'));
      await _settleTap(tester);
      await tester.tap(find.widgetWithText(ListTile, 'Chapter 1'));
      await _settleTap(tester);
      final after = _zoom(tester, MangaReaderMode.pagedLtr);
      debugPrint('chapter reselect zoom: $before -> $after');
      expect(after, closeTo(before, 0.001));
      await tester.pumpWidget(const SizedBox.shrink());
    });
    testWidgets('desktop modifier shortcuts do not silently turn a page', (
      tester,
    ) async {
      await _pumpReader(tester, MangaReaderMode.pagedLtr);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await _settleTap(tester);
      expect(_page(tester), 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await _settleTap(tester);
      expect(_page(tester), 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });
    testWidgets(
      'system Back and Escape close the open panel before leaving reading',
      (tester) async {
        await _pumpReader(
          tester,
          MangaReaderMode.pagedLtr,
          withPreviousRoute: true,
        );
        await openPanel(tester);
        await tester.binding.handlePopRoute();
        await _settleTap(tester);
        expect(find.byType(MangaReaderSettingsPanel), findsNothing);
        expect(find.byType(MangaReaderScreen), findsOneWidget);
        await openPanel(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _settleTap(tester);
        expect(find.byType(MangaReaderSettingsPanel), findsNothing);
        expect(find.byType(MangaReaderScreen), findsOneWidget);
        await tester.binding.handlePopRoute();
        await _settleTap(tester);
        expect(find.text('Book details'), findsOneWidget);
        expect(find.byType(MangaReaderScreen), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'reading shortcuts do not move the page behind the settings panel',
      (tester) async {
        await _pumpReader(tester, MangaReaderMode.pagedLtr);
        await openPanel(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await _settleTap(tester);
        expect(_page(tester), 0);
        await tester.tapAt(const Offset(10, 10));
        await _settleTap(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await _settleTap(tester);
        expect(_page(tester), 1);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'reader settings scrim offers a named dismiss action and hides covered controls from semantics',
      (tester) async {
        await _pumpReader(tester, MangaReaderMode.pagedLtr);
        final backgroundTitle = find.bySemanticsLabel(RegExp('Gesture manga'));
        expect(backgroundTitle, findsWidgets);
        await openPanel(tester);
        final close = find.bySemanticsLabel('إغلاق إعدادات القارئ');
        expect(close, findsOneWidget);
        expect(backgroundTitle, findsNothing);
        await tester.tapAt(const Offset(10, 10));
        await _settleTap(tester);
        expect(find.byType(MangaReaderSettingsPanel), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  for (final mode in <MangaReaderMode>[
    MangaReaderMode.pagedRtl,
    MangaReaderMode.pagedLtr,
    MangaReaderMode.horizontalContinuousRtl,
    MangaReaderMode.horizontalContinuous,
  ]) {
    testWidgets(
      '${mode.name}: swipe in selected direction advances in Arabic',
      (tester) async {
        await _pumpReader(tester, mode);
        final screen = find.byType(MangaReaderScreen);
        expect(Directionality.of(tester.element(screen)), TextDirection.rtl);
        final center = tester.getCenter(screen);
        final width = tester.getSize(screen).width;
        expect(_page(tester), 0);
        // Specify the real gesture instead of deriving it from the scrollable:
        // in RTL the next page is to the left, exposed by dragging right.
        await tester.dragFrom(
          center,
          Offset(width * (mode.isRtl ? .75 : -.75), 0),
        );
        // Decoding an exposed page may still animate its loading indicator.
        // Wait for the navigation value, not for every animation to stop.
        for (var frame = 0; frame < 60 && _page(tester) == 0; frame++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 2)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(_page(tester), greaterThan(0));
        // A successful page turn also created double-tap gesture timers.
        // Let those finish even if navigation completed on the very first drag.
        await _settleTap(tester);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final mode in MangaReaderMode.values) {
    testWidgets(
      '${mode.name}: one tap hides both bars and one tap shows them',
      (tester) async {
        await _pumpReader(tester, mode);
        _expectBars(tester, visible: true);
        final center = tester.getCenter(find.byType(MangaReaderScreen));
        await tester.tapAt(center);
        await _settleTap(tester);
        _expectBars(tester, visible: false);
        expect(_page(tester), 0);
        await tester.tapAt(center);
        await _settleTap(tester);
        _expectBars(tester, visible: true);
        expect(_page(tester), 0);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '${mode.name}: tap while the page is moving does not show the bars',
      (tester) async {
        await _pumpReader(tester, mode);
        final center = tester.getCenter(find.byType(MangaReaderScreen));
        await tester.tapAt(center);
        await _settleTap(tester);
        _expectBars(tester, visible: false);
        // Start the page moving, then tap to catch it mid-motion: that tap
        // must not bring the bars back.
        final direction = tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position
            .axisDirection;
        final delta = switch (direction) {
          AxisDirection.down => const Offset(0, -500),
          AxisDirection.up => const Offset(0, 500),
          AxisDirection.right => const Offset(-650, 0),
          AxisDirection.left => const Offset(650, 0),
        };
        await tester.flingFrom(center, delta, 1000);
        await tester.tapAt(center);
        await _settleTap(tester);
        _expectBars(tester, visible: false);
        // Once the page has settled, a tap shows the bars again.
        await tester.tapAt(center);
        await _settleTap(tester);
        _expectBars(tester, visible: true);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '${mode.name}: long press cannot open image actions with saved preference enabled',
      (tester) async {
        await _pumpReader(tester, mode);
        await tester.longPressAt(
          tester.getCenter(find.byType(MangaReaderScreen)),
        );
        await _settleTap(tester);
        expect(find.byType(MangaReaderImageActionsSheet), findsNothing);
        _expectBars(tester, visible: true);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('${mode.name}: double tap zooms without toggling bars', (
      tester,
    ) async {
      await _pumpReader(tester, mode);
      final center = tester.getCenter(find.byType(MangaReaderScreen));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      _expectBars(tester, visible: true);
      await tester.tapAt(center);
      await _settleTap(tester);
      expect(_zoom(tester, mode), greaterThan(1));
      _expectBars(tester, visible: true);
      expect(_page(tester), 0);
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      _expectBars(tester, visible: true);
      await tester.tapAt(center);
      await _settleTap(tester);
      expect(_zoom(tester, mode), closeTo(1, 0.001));
      _expectBars(tester, visible: true);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('${mode.name}: pinch zoom keeps the bars unchanged', (
      tester,
    ) async {
      await _pumpReader(tester, mode);
      final center = tester.getCenter(find.byType(MangaReaderScreen));
      final separation = mode.isVertical
          ? const Offset(50, 0)
          : const Offset(0, 50);
      final movement = mode.isVertical
          ? const Offset(30, 0)
          : const Offset(0, 30);
      final first = await tester.startGesture(center - separation, pointer: 1);
      final second = await tester.startGesture(center + separation, pointer: 2);
      await tester.pump(const Duration(milliseconds: 20));
      for (var i = 0; i < 3; i++) {
        await first.moveBy(-movement);
        await second.moveBy(movement);
        await tester.pump(const Duration(milliseconds: 20));
      }
      await first.up();
      await second.up();
      await _settleTap(tester);
      expect(_zoom(tester, mode), greaterThan(1));
      _expectBars(tester, visible: true);
      expect(_page(tester), 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('${mode.name}: swiping still navigates pages', (tester) async {
      await _pumpReader(tester, mode);
      final center = tester.getCenter(find.byType(MangaReaderScreen));
      // Follow the rendered scroll direction, including the app's RTL locale.
      final direction = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position
          .axisDirection;
      final delta = switch (direction) {
        AxisDirection.down => const Offset(0, -500),
        AxisDirection.up => const Offset(0, 500),
        AxisDirection.right => const Offset(-650, 0),
        AxisDirection.left => const Offset(650, 0),
      };
      await tester.timedDragFrom(
        center,
        delta,
        const Duration(milliseconds: 600),
      );
      await _settleTap(tester);
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(_page(tester), greaterThan(0));
      expect(find.byType(MangaReaderImageActionsSheet), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final side in [false, true]) {
    testWidgets(
      'reader dock slides without repainting a still slider: side=$side',
      (tester) async {
        tester.view.physicalSize = const Size(430, 932);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        var lookups = 0;
        await _pumpReader(
          tester,
          MangaReaderMode.webtoon,
          verticalBar: side,
          providers: [
            _Provider(id: 'test.reader.gestures', onRequest: () => lookups++),
          ],
        );
        final image = find.byType(SubsamplingImageRenderWidget).first;
        final page = tester.renderObject(image);
        final dock = find.byKey(
          side
              ? const ValueKey<String>('manga-reader-page-bar-vertical')
              : _bottomBar,
        );
        final slider = tester.renderObject(
          find.descendant(of: dock, matching: find.byType(Slider)),
        );
        final surface = tester.renderObject(
          find.byKey(const ValueKey('manga-reader-image-actions-gesture')),
        );
        Set<RenderObject> paintBoundaries() {
          final result = <RenderObject>{};
          for (RenderObject? node = slider; node != null; node = node.parent) {
            if (node.isRepaintBoundary) result.add(node);
          }
          return result;
        }

        final idle = paintBoundaries();
        await tester.tapAt(tester.getCenter(find.byType(MangaReaderScreen)));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(const Duration(milliseconds: 30));
        final start = tester.getCenter(dock);

        final barAncestors = <Element>{};
        for (final bar in [dock, find.byKey(_topBar)]) {
          tester.element(bar).visitAncestorElements((element) {
            barAncestors.add(element);
            return element.widget is! Stack;
          });
        }
        final rebuilt = <Widget>[];
        final painted = <RenderObject>[];
        final previousBuild = debugOnRebuildDirtyWidget;
        final previousPaint = debugOnProfilePaint;
        try {
          debugOnRebuildDirtyWidget = (element, _) {
            if (barAncestors.contains(element)) rebuilt.add(element.widget);
          };
          debugOnProfilePaint = painted.add;
          await tester.pump(const Duration(milliseconds: 50));
        } finally {
          debugOnRebuildDirtyWidget = previousBuild;
          debugOnProfilePaint = previousPaint;
        }
        expect(tester.getCenter(dock), isNot(start));
        expect(rebuilt, isEmpty);
        expect(painted, isNotEmpty);
        expect(painted, isNot(contains(slider)));
        expect(painted, isNot(contains(surface)));
        final temporary = paintBoundaries().difference(idle).single;
        final layer = temporary.debugLayer!;
        expect(layer.attached, isTrue);
        await tester.pump(const Duration(milliseconds: 300));
        _expectBars(tester, visible: false, vertical: side);
        expect(temporary.isRepaintBoundary, isFalse);
        expect(temporary.debugLayer, isNull);
        expect(layer.attached, isFalse);
        expect(tester.renderObject(image), same(page));
        expect(lookups, 0);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final edge in [0, 1]) {
    testWidgets('wide page fills the reader from edge $edge', (tester) async {
      const viewport = Size(428, 926);
      tester.view.physicalSize = viewport;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = await _pumpReader(
        tester,
        MangaReaderMode.pagedRtl,
        wideFirst: true,
      );
      final surface = find.byType(SubsamplingImageRenderWidget).first;
      final page = tester.renderObject<RenderSubsamplingImage>(surface);
      await container
          .read(mangaReaderSettingsProvider.notifier)
          .update(
            (settings) =>
                settings.copyWith(landscapeZoom: true, zoomStartPosition: edge),
          );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 810));

      // Test the decoded art, not the much larger transformed page box.
      expect(tester.renderObject(surface), same(page));
      final start = page.localToGlobal(page.vTranslate);
      final end = page.localToGlobal(
        page.vTranslate +
            Offset(page.sWidth * page.scale, page.sHeight * page.scale),
      );
      expect(start.dy, closeTo(0, .01));
      expect(end.dy, closeTo(viewport.height, .01));
      expect(
        edge == 0 ? start.dx : end.dx,
        closeTo(edge == 0 ? 0 : viewport.width, .01),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('portrait phone toggles both floating bars with one tap', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _pumpReader(tester, MangaReaderMode.webtoon);
    final center = tester.getCenter(find.byType(MangaReaderScreen));
    _expectBars(tester, visible: true);
    await tester.tapAt(center);
    await _settleTap(tester);
    _expectBars(tester, visible: false);
    await tester.tapAt(center);
    await _settleTap(tester);
    _expectBars(tester, visible: true);
    await tester.longPressAt(center);
    await _settleTap(tester);
    expect(find.byType(MangaReaderImageActionsSheet), findsNothing);
    _expectBars(tester, visible: true);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('legacy false preference also absorbs long holds', (
    tester,
  ) async {
    await _pumpReader(
      tester,
      MangaReaderMode.webtoon,
      showActionsOnLongTap: false,
    );
    await tester.longPressAt(const Offset(400, 300));
    await _settleTap(tester);
    expect(find.byType(MangaReaderImageActionsSheet), findsNothing);
    _expectBars(tester, visible: true);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'disabled continuous double-tap zoom does not toggle chrome twice',
    (tester) async {
      await _pumpReader(
        tester,
        MangaReaderMode.webtoon,
        webtoonDoubleTapZoomEnabled: false,
      );
      await tester.tapAt(const Offset(400, 300));
      await tester.pump(const Duration(milliseconds: 60));
      _expectBars(tester, visible: true);
      await tester.tapAt(const Offset(400, 300));
      await _settleTap(tester);
      _expectBars(tester, visible: true);
      expect(_zoom(tester, MangaReaderMode.webtoon), 1);
      await tester.tapAt(const Offset(400, 300));
      await _settleTap(tester);
      _expectBars(tester, visible: false);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final layout in <int>[1, 2, 3]) {
    testWidgets(
      'layout $layout preserves navigation and toggles in its menu zone',
      (tester) async {
        await _pumpReader(
          tester,
          MangaReaderMode.pagedLtr,
          navigationLayout: layout,
        );
        final menu = layout == 2
            ? const Offset(400, 100)
            : const Offset(400, 300);
        await tester.tapAt(menu);
        await _settleTap(tester);
        _expectBars(tester, visible: false);
        await tester.tapAt(menu);
        await _settleTap(tester);
        _expectBars(tester, visible: true);
        final next = layout == 1
            ? const Offset(760, 470)
            : const Offset(760, 300);
        await tester.tapAt(next);
        await _settleTap(tester);
        expect(_page(tester), 1);
        _expectBars(tester, visible: true);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('layout 4 keeps its center menu reachable and edge navigation', (
    tester,
  ) async {
    await _pumpReader(tester, MangaReaderMode.pagedLtr, navigationLayout: 4);
    await tester.tapAt(const Offset(420, 300));
    await _settleTap(tester);
    _expectBars(tester, visible: false);
    expect(_page(tester), 0);
    await tester.tapAt(const Offset(380, 300));
    await _settleTap(tester);
    _expectBars(tester, visible: true);
    expect(_page(tester), 0);
    await tester.tapAt(const Offset(760, 300));
    await _settleTap(tester);
    expect(_page(tester), 1);
    _expectBars(tester, visible: true);
    await tester.tapAt(const Offset(40, 300));
    await _settleTap(tester);
    expect(_page(tester), 0);
    _expectBars(tester, visible: true);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final disabled in <bool>[false, true]) {
    testWidgets(
      'tap zones ${disabled ? 'disabled' : 'layout none'}: one tap toggles anywhere',
      (tester) async {
        await _pumpReader(
          tester,
          MangaReaderMode.pagedLtr,
          usePageTapZones: !disabled,
          navigationLayout: disabled ? 0 : 5,
        );
        await tester.tapAt(const Offset(40, 300));
        await _settleTap(tester);
        _expectBars(tester, visible: false);
        expect(_page(tester), 0);
        await tester.tapAt(const Offset(760, 300));
        await _settleTap(tester);
        _expectBars(tester, visible: true);
        expect(_page(tester), 0);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('configured edge tap turns a page without hiding the bars', (
    tester,
  ) async {
    await _pumpReader(tester, MangaReaderMode.pagedLtr);
    await tester.tapAt(const Offset(760, 300));
    await _settleTap(tester);
    expect(_page(tester), 1);
    _expectBars(tester, visible: true);
    await tester.tapAt(const Offset(40, 300));
    await _settleTap(tester);
    expect(_page(tester), 0);
    _expectBars(tester, visible: true);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'reader controls keep their own taps and right-click still opens actions',
    (tester) async {
      final container = await _pumpReader(tester, MangaReaderMode.pagedLtr);
      await tester.tap(
        find.byKey(const ValueKey<String>('manga-reader-bar-crop')),
      );
      await _settleTap(tester);
      expect(container.read(mangaReaderSettingsProvider).cropBorders, isTrue);
      _expectBars(tester, visible: true);
      await tester.tap(_slider);
      await _settleTap(tester);
      expect(_page(tester), greaterThan(0));
      _expectBars(tester, visible: true);
      await tester.tap(
        find.byKey(const ValueKey<String>('manga-reader-settings-button')),
      );
      await _settleTap(tester);
      expect(find.byType(MangaReaderSettingsPanel), findsOneWidget);
      _expectBars(tester, visible: true);
      await tester.tap(
        find.byKey(const ValueKey<String>('manga-reader-panel-tab-general')),
      );
      await _settleTap(tester);
      expect(
        find.byKey(
          const ValueKey<String>('manga-reader-switch-long-tap-actions'),
        ),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('manga-reader-switch-keep-on')),
        findsOneWidget,
      );
      await tester.tapAt(const Offset(400, 100));
      await _settleTap(tester);
      expect(find.byType(MangaReaderSettingsPanel), findsNothing);
      _expectBars(tester, visible: true);
      final click = await tester.startGesture(
        const Offset(400, 250),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await click.up();
      await _settleTap(tester);
      expect(find.byType(MangaReaderImageActionsSheet), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('two-page spread and vertical page bar toggle with one tap', (
    tester,
  ) async {
    await _pumpReader(
      tester,
      MangaReaderMode.pagedLtr,
      doublePage: true,
      verticalBar: true,
    );
    _expectBars(tester, visible: true, vertical: true);
    await tester.tapAt(const Offset(400, 300));
    await _settleTap(tester);
    _expectBars(tester, visible: false, vertical: true);
    await tester.tapAt(const Offset(400, 300));
    await _settleTap(tester);
    _expectBars(tester, visible: true, vertical: true);
    await tester.tapAt(const Offset(400, 300));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(const Offset(400, 300));
    await _settleTap(tester);
    expect(_zoom(tester, MangaReaderMode.pagedLtr), greaterThan(1));
    _expectBars(tester, visible: true, vertical: true);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('vertical continuous native artwork does not rebuild on repeated reader chrome toggles', (tester) async {
    await loadPlayerUiFonts(tester);
    const stock=bool.fromEnvironment('STOCK_VERTICAL_READER_ART_MEMO');
    const capture=ValueKey('vertical-reader-art-frame');
    tester.view.physicalSize=const Size(430,932);
    tester.view.devicePixelRatio=1;
    addTearDown(tester.view.reset);
    final bodies=find.byType(MangaContinuousReader);
    final rows=find.byType(MangaPageImage,skipOffstage:false);
    Finder row(int index)=>find.byWidgetPredicate((w)=>w is MangaPageImage&&w.page.index==index,skipOffstage:false);
    Finder surface(int index)=>find.descendant(of:row(index),matching:find.byType(SubsamplingImageRenderWidget,skipOffstage:false),skipOffstage:false);
    RenderSubsamplingImage renderer(int index)=>tester.renderObject<RenderSubsamplingImage>(surface(index));
    List<int> mounted()=>rows.evaluate().map((e)=>(e.widget as MangaPageImage).page.index).toList()..sort();
    bool ready(int index)=>row(index).evaluate().length==1&&surface(index).evaluate().length==1&&renderer(index).tilingEngine.baseTiles.length==1&&renderer(index).tilingEngine.baseTiles.single.image!=null;
    ui.Image tile(int index)=>renderer(index).tilingEngine.baseTiles.single.image!;
    Future<String> digest(ui.Image image) async=>(await tester.runAsync(() async=>sha256.convert(Uint8List.sublistView((await image.toByteData(format:ui.ImageByteFormat.rawRgba))!)).toString()))!;
    Future<String> paint() async {
      final boundary=tester.renderObject<RenderRepaintBoundary>(find.byKey(capture));
      return (await tester.runAsync(() async {final shot=await boundary.toImage(pixelRatio:1);try{return sha256.convert(Uint8List.sublistView((await shot.toByteData(format:ui.ImageByteFormat.rawRgba))!)).toString();}finally{shot.dispose();}}))!;
    }
    Future<void> settleArtwork(String phase) async {
      var stable=0; List<int> prior=const [];
      for(var frame=0;frame<200&&stable<4;frame++){
        await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:10)));
        await tester.pump(const Duration(milliseconds:16));
        final actual=mounted();
        final all=actual.isNotEmpty&&actual.every(ready);
        stable=all&&actual.join(',')==prior.join(',')?stable+1:0;
        prior=actual;
      }
      expect(stable,4,reason:'$phase native tiles settle');
      await tester.pumpAndSettle();
      expect(mounted(),isNotEmpty);
      expect(mounted().every(ready),isTrue,reason:phase);
    }
    try {
      final container=await _pumpReader(tester,MangaReaderMode.verticalContinuous,
        pageCount:4,captureKey:capture,distinctFixtureArt:true,
        usePageTapZones:false,doublePage:false,theme:AppTheme.createPaletteTheme(AppTheme.oceanPalette));
      await settleArtwork('initial');
      _expectBars(tester,visible:true);
      expect(bodies,findsOneWidget);
      final before=tester.widget<MangaContinuousReader>(bodies);
      final bodyElement=tester.element(bodies),bodyState=tester.state(bodies);
      final focus=FocusManager.instance.primaryFocus;
      expect(focus,isNotNull);
      final scroll=before.controller!,scrollPosition=scroll.position.pixels;
      final ids=mounted();expect(ids.length,greaterThanOrEqualTo(2));expect(ids,contains(0));
      final rowElements=<int,Element>{for(final id in ids)id:tester.element(row(id))};
      final nativeViews=<int,RenderSubsamplingImage>{for(final id in ids)id:renderer(id)};
      final rawImages=<int,ui.Image>{for(final id in ids)id:tile(id)};
      final rects=<int,Rect>{for(final id in ids)id:tester.getRect(surface(id))};
      final rawHashes=<int,String>{};
      for(final id in ids){final page=tester.widget<MangaPageImage>(row(id));expect(page.page.imageUrl.startsWith('file:'),isTrue);expect(page.page.imageUrl.endsWith('.bmp'),isTrue);expect(page.retainDecodedTiles,isTrue);expect((rawImages[id]!.width,rawImages[id]!.height),(40,40));rawHashes[id]=await digest(rawImages[id]!);}
      expect(rawHashes.values.toSet(),hasLength(ids.length));
      final initial=await paint();
      var bodyBuilds=0,pageBuilds=0;
      final retained=rowElements.values.toSet();
      final previous=debugOnRebuildDirtyWidget;
      final hidden=<String>[],shown=<String>[];
      try {
        debugOnRebuildDirtyWidget=(element,builtOnce){previous?.call(element,builtOnce);if(identical(element,bodyElement))bodyBuilds++;if(retained.contains(element))pageBuilds++;};
        for(var step=0;step<8;step++) {
          final bodyBefore=bodyBuilds,pagesBefore=pageBuilds;
          await tester.tapAt(tester.getCenter(find.byType(MangaReaderScreen)));
          await _settleTap(tester);await tester.pumpAndSettle();
          final visible=step.isOdd;_expectBars(tester,visible:visible);
          expect(tester.element(bodies),same(bodyElement));expect(tester.state(bodies),same(bodyState));
          expect(identical(tester.widget<MangaContinuousReader>(bodies),before),!stock);
          expect(FocusManager.instance.primaryFocus,same(focus));
          expect(scroll.position.pixels,scrollPosition);expect(mounted(),ids);
          expect(bodyBuilds-bodyBefore,stock?greaterThanOrEqualTo(1):0);
          expect(pageBuilds-pagesBefore,stock?greaterThanOrEqualTo(1):0);
          for(final id in ids){expect(tester.element(row(id)),same(rowElements[id]));expect(renderer(id),same(nativeViews[id]));expect(tile(id),same(rawImages[id]));expect(tester.getRect(surface(id)),rects[id]);expect(await digest(tile(id)),rawHashes[id]);}
          final shot=await paint();(visible?shown:hidden).add(shot);
        }
      }finally{debugOnRebuildDirtyWidget=previous;}
      expect(hidden.toSet(),hasLength(1));expect(shown.toSet(),hasLength(1));expect(shown.first,isNot(hidden.first));
      debugPrint('VERT_READER_ART_WORK rows=${ids.length} body_builds=$bodyBuilds page_builds=$pageBuilds local_checks_from_builds=$pageBuilds');
      debugPrint('VERT_READER_ART_HASH raw=${rawHashes.entries.map((e)=>"${e.key}:${e.value}").join(",")} initial=$initial hidden=${hidden.first} shown=${shown.first}');
      final notifier=container.read(mangaReaderSettingsProvider.notifier);
      final settings=container.read(mangaReaderSettingsProvider);
      final originalWidth=tester.getSize(surface(0)).width;
      await notifier.setSettings(settings.copyWith(webtoonSidePadding:8));
      await tester.pump();await settleArtwork('real side padding update');
      final inset=tester.widget<MangaContinuousReader>(bodies);
      expect(inset,isNot(same(before)));expect(tester.state(bodies),same(bodyState));expect(inset.pages,same(before.pages));expect(inset.settings.webtoonSidePadding,8);
      expect(tester.getSize(surface(0)).width,lessThan(originalWidth));expect(tile(0),same(rawImages[0]));expect(await digest(tile(0)),rawHashes[0]);
      debugPrint('VERT_READER_ART_HASH side-padding=${await paint()}');
      final oldWidth=tester.getSize(surface(0)).width;
      tester.view.physicalSize=const Size(500,900);
      await tester.pump();await settleArtwork('real viewport resize');
      expect(tester.getSize(surface(0)).width,greaterThan(oldWidth));expect(tile(0),same(rawImages[0]));expect(await digest(tile(0)),rawHashes[0]);
      debugPrint('VERT_READER_ART_HASH viewport=${await paint()}');
      await notifier.setSettings(inset.settings.copyWith(defaultMode:MangaReaderMode.horizontalContinuous));
      await tester.pump();await settleArtwork('leave vertical stream');
      final horizontal=tester.widget<MangaContinuousReader>(bodies);expect(horizontal.scrollDirection,Axis.horizontal);expect(tester.state(bodies),isNot(same(bodyState))); final horizontalId=horizontal.initialPage; expect(ready(horizontalId),isTrue); expect(rawHashes,contains(horizontalId)); expect(await digest(tile(horizontalId)),rawHashes[horizontalId]);
      debugPrint('VERT_READER_ART_HASH horizontal=${await paint()}');
      await notifier.setSettings(inset.settings);
      await tester.pump();await settleArtwork('return to vertical stream');
      final fresh=tester.widget<MangaContinuousReader>(bodies);expect(fresh.scrollDirection,Axis.vertical);expect(fresh,isNot(same(inset)));expect(tester.state(bodies),isNot(same(bodyState)));final freshId=fresh.initialPage;expect(ready(freshId),isTrue);expect(rawHashes,contains(freshId));expect(await digest(tile(freshId)),rawHashes[freshId]);
      debugPrint('VERT_READER_ART_HASH returned=${await paint()}');
      expect(tester.takeException(),isNull);
    }finally{await tester.pumpWidget(const SizedBox.shrink());await tester.pumpAndSettle();}
  });

}
