import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:animewitcher/core/domain/entity/manga.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/services/download_v2/manga_chapter_manifest_v2.dart';
import 'package:animewitcher/core/storage/manga_reading_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_screen.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings_provider.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_settings_screen.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_webtoon_reader.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

const _parked = bool.fromEnvironment(
  'AW_READER_AUTOSCROLL_PARKED',
  defaultValue: true,
);
const _period = Duration(milliseconds: 50);
const _window = Duration(milliseconds: 500);
const _mangaId = 'autoscroll-fixture';
const _first = MangaChapter(
  id: 'auto-first',
  mangaId: _mangaId,
  url: 'https://fixture.invalid/c1',
  name: 'الفصل الأول',
  number: 1,
);
const _second = MangaChapter(
  id: 'auto-second',
  mangaId: _mangaId,
  url: 'https://fixture.invalid/c2',
  name: 'الفصل الثاني',
  number: 2,
);

final class _Ticks {
  int fired = 0;

  Future<void> watch(Future<void> Function() action) => runZoned(
    action,
    zoneSpecification: ZoneSpecification(
      createPeriodicTimer: (self, parent, zone, interval, callback) {
        if (interval != _period ||
            !StackTrace.current.toString().contains(
              '_MangaReaderScreenState._syncAutoScroll',
            )) {
          return parent.createPeriodicTimer(zone, interval, callback);
        }
        return parent.createPeriodicTimer(zone, interval, (timer) {
          fired++;
          callback(timer);
        });
      },
    ),
  );
}

final class _Storage extends StorageService {
  final values = <String, String>{};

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
}

final class _Progress extends MangaReadingRepository {
  _Progress() : super(_Storage());
  final saves = <MangaReadingProgress>[];

  @override
  Future<void> save(MangaReadingProgress progress) async {
    saves.add(progress);
    await super.save(progress);
  }
}

final class _Source extends AnimeWitcherProvider {
  _Source(this.adjacent);
  final List<MangaPage> adjacent;
  final calls = <String>[];

  @override
  String get packageName => 'fixture.reader.autoscroll';
  @override
  String get name => 'Reader autoplay fixture';
  @override
  String get mainUrl => 'https://fixture.invalid';
  @override
  String get version => '1';
  @override
  List<String> get languages => const ['ar'];
  @override
  Set<ProviderType> get supportedTypes => const {ProviderType.manga};

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async => const [];
  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => const {};
  @override
  Future<MultimediaItem> getDetails(String url) =>
      throw UnsupportedError('Offline fixture');
  @override
  Future<List<StreamResult>> loadStreams(String url) =>
      throw UnsupportedError('Offline fixture');

  @override
  Future<List<MangaPage>> getMangaChapterPages(
    String mangaUrl,
    MangaChapter chapter,
  ) async {
    calls.add(chapter.id);
    if (chapter.id == _second.id) return adjacent;
    throw StateError('Initial pages must come from the offline chapter folder');
  }
}

final class _Manager extends ExtensionManager {
  _Manager(this.source);
  final _Source source;
  @override
  List<AnimeWitcherProvider> build() => [source];
}

final class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const [];
}

final class _Settings extends MangaReaderSettingsNotifier {
  @override
  MangaReaderSettings build() => const MangaReaderSettings(
    defaultMode: MangaReaderMode.webtoon,
    fullScreen: false,
    showReadingMode: false,
    keepScreenOn: false,
    splitWidePages: false,
    pagePreloadAmount: 2,
    readerHideThreshold: 3,
  ).withMangaAutoScroll(_mangaId, enabled: true, speed: 20);

  @override
  Future<void> setSettings(MangaReaderSettings value) async => state = value;
}

Uint8List _bmp(int bgra) {
  const width = 32;
  const height = 72;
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
    header.setUint32(offset, bgra, Endian.little);
  }
  return data;
}

final class _Fixture {
  _Fixture(this.directory, this.source, this.progress);
  final Directory directory;
  final _Source source;
  final _Progress progress;
  final navigator = GlobalKey<NavigatorState>();

  static Future<_Fixture> create(WidgetTester tester) async {
    final fixture = (await tester.runAsync(() async {
      const pages = 8;
      final root = await Directory.systemTemp.createTemp(
        'aw-reader-autoscroll-',
      );
      final firstPage = _bmp(0xff326496);
      final secondPage = _bmp(0xff8a4c65);
      for (var i = 0; i < pages; i++) {
        final page = (i + 1).toString().padLeft(4, '0');
        await File('${root.path}/$page.bmp').writeAsBytes(firstPage);
      }
      await MangaChapterManifestV2(
        version: MangaChapterManifestV2.currentVersion,
        mangaId: _mangaId,
        chapterId: _first.id,
        pageCount: pages,
        completedIndexes: {for (var index = 0; index < pages; index++) index},
        isComplete: true,
      ).writeTo(root);
      final second = await Directory('${root.path}/adjacent').create();
      final adjacent = <MangaPage>[
        for (var i = 0; i < 3; i++)
          MangaPage(
            index: i,
            imageUrl: (await File(
              '${second.path}/$i.bmp',
            ).writeAsBytes(secondPage)).uri.toString(),
          ),
      ];
      return _Fixture(root, _Source(adjacent), _Progress());
    }))!;
    addTearDown(() => fixture.directory.delete(recursive: true));
    return fixture;
  }

  static Finder reader({bool skipOffstage = true}) =>
      find.byType(MangaReaderScreen, skipOffstage: skipOffstage);
  static Finder webtoon({bool skipOffstage = true}) =>
      find.byType(MangaWebtoonReader, skipOffstage: skipOffstage);

  ScrollController controller(WidgetTester tester) => tester
      .widget<MangaWebtoonReader>(webtoon(skipOffstage: false))
      .controller!;

  bool onstage(WidgetTester tester) =>
      TickerMode.getValuesNotifier(tester.element(reader(skipOffstage: false)))
          .value
          .enabled;

  MangaReaderSettingsNotifier settings(WidgetTester tester) =>
      ProviderScope.containerOf(
        tester.element(reader(skipOffstage: false)),
        listen: false,
      ).read(mangaReaderSettingsProvider.notifier);

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          extensionManagerProvider.overrideWith(() => _Manager(source)),
          mangaReadingRepositoryProvider.overrideWithValue(progress),
          mangaReaderSettingsProvider.overrideWith(_Settings.new),
          downloadsProvider.overrideWith(_Downloads.new),
        ],
        child: MaterialApp(
          navigatorKey: navigator,
          locale: const Locale('ar', 'JO'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: MangaReaderScreen(
            manga: MultimediaItem(
              title: 'قصة التمرير',
              url: 'https://fixture.invalid/manga',
              posterUrl: '',
              provider: source.packageName,
              contentType: MultimediaContentType.manga,
            ),
            chapter: _first,
            chapters: const [_first, _second],
            localChapterDirectory: directory.path,
          ),
        ),
      ),
    );
    for (var i = 0; i < 80; i++) {
      if (webtoon().evaluate().isNotEmpty &&
          controller(tester).hasClients &&
          controller(tester).position.hasContentDimensions &&
          controller(tester).position.maxScrollExtent > 600) {
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 8)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(webtoon(), findsOneWidget);
    expect(controller(tester).position.maxScrollExtent, greaterThan(600));
    expect(source.calls, isEmpty);
  }

  Future<void> openActualSettings(WidgetTester tester) async {
    await tester.tap(
      find.byKey(const ValueKey('manga-reader-settings-button')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(
      find.byKey(const ValueKey('manga-reader-panel-tab-general')),
    );
    await tester.pump();
    final all = find.byKey(const ValueKey('manga-reader-all-settings'));
    await tester.ensureVisible(all);
    await tester.pump();
    await tester.tap(all);
    await finishRoute(tester);
    expect(find.byType(MangaReaderSettingsScreen), findsOneWidget);
    expect(reader(), findsNothing);
    expect(reader(skipOffstage: false), findsOneWidget);
    expect(onstage(tester), isFalse);
  }

  static Future<void> finishRoute(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
  }

  void popup() {
    unawaited(
      showModalBottomSheet<void>(
        context: navigator.currentContext!,
        builder: (_) => const SizedBox(
          height: 100,
          child: Center(child: Text('قائمة ظاهرة جزئياً')),
        ),
      ),
    );
  }
}

void _lifecycle(WidgetTester tester, List<AppLifecycleState> states) {
  for (final state in states) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

Future<int> _interval(
  WidgetTester tester,
  _Ticks ticks,
  ScrollPosition position, {
  required bool moving,
}) async {
  final count = ticks.fired;
  final offset = position.pixels;
  // Ten actual periodic deadlines, no pumpAndSettle while scrolling.
  for (var i = 0; i < _window.inMilliseconds ~/ _period.inMilliseconds; i++) {
    await tester.pump(_period);
  }
  final callbacks = ticks.fired - count;
  expect(callbacks, moving ? 10 : 0);
  expect(position.pixels - offset, closeTo(moving ? 30 : 0, 0.0001));
  return callbacks;
}

void main() {
  setUp(() {
    final oldInterval = VisibilityDetectorController.instance.updateInterval;
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
    addTearDown(
      () => VisibilityDetectorController.instance.updateInterval = oldInterval,
    );
  });

  testWidgets(
    'actual Reader settings and app pause suspend only hidden auto-scroll',
    (tester) async {
      tester.view.physicalSize = const Size(390, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final ticks = _Ticks();
      await ticks.watch(() async {
        _lifecycle(tester, [AppLifecycleState.resumed]);
        final fixture = await _Fixture.create(tester);
        await fixture.pump(tester);
        expect(fixture.onstage(tester), isTrue);
        expect(
          MediaQuery.disableAnimationsOf(tester.element(_Fixture.reader())),
          isTrue,
        );
        final scroll = fixture.controller(tester);
        final position = scroll.position;
        final visible = await _interval(tester, ticks, position, moving: true);

        fixture.popup();
        await _Fixture.finishRoute(tester);
        expect(find.text('قائمة ظاهرة جزئياً'), findsOneWidget);
        expect(fixture.onstage(tester), isTrue);
        _lifecycle(tester, [AppLifecycleState.inactive]);
        final nonOpaqueInactive = await _interval(
          tester,
          ticks,
          position,
          moving: true,
        );
        _lifecycle(tester, [AppLifecycleState.resumed]);
        fixture.navigator.currentState!.pop();
        await _Fixture.finishRoute(tester);

        await fixture.openActualSettings(tester);
        expect(identical(scroll.position, position), isTrue);
        final savesBehindSettings = fixture.progress.saves.length;
        final opaque = await _interval(
          tester,
          ticks,
          position,
          moving: !_parked,
        );
        if (_parked) expect(fixture.progress.saves.length, savesBehindSettings);
        expect(fixture.source.calls, isEmpty);
        fixture.navigator.currentState!.pop();
        await _Fixture.finishRoute(tester);
        expect(fixture.onstage(tester), isTrue);
        expect(identical(scroll.position, position), isTrue);
        final reveal = await _interval(tester, ticks, position, moving: true);

        _lifecycle(tester, [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ]);
        final savedAtPause = fixture.progress.saves.length;
        final paused = await _interval(
          tester,
          ticks,
          position,
          moving: !_parked,
        );
        if (_parked) expect(fixture.progress.saves.length, savedAtPause);
        _lifecycle(tester, [
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]);
        // Resuming doesn't catch up the wall time lost in background.
        final offsetAtResume = position.pixels;
        await tester.pump();
        expect(position.pixels, offsetAtResume);
        final resumed = await _interval(tester, ticks, position, moving: true);

        await fixture.openActualSettings(tester);
        await fixture
            .settings(tester)
            .update(
              (old) =>
                  old.withMangaAutoScroll(_mangaId, enabled: false, speed: 20),
            );
        await tester.pump();
        // The stock retained consumer doesn't receive a watched preference
        // change until reveal. The candidate is already parked while covered.
        final disabledCovered = await _interval(
          tester,
          ticks,
          position,
          moving: !_parked,
        );
        fixture.navigator.currentState!.pop();
        await _Fixture.finishRoute(tester);
        final disabledVisible = await _interval(
          tester,
          ticks,
          position,
          moving: false,
        );
        await fixture
            .settings(tester)
            .update(
              (old) =>
                  old.withMangaAutoScroll(_mangaId, enabled: true, speed: 20),
            );
        await tester.pump();
        final enabled = await _interval(tester, ticks, position, moving: true);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        final atRemoval = ticks.fired;
        await tester.pump(_window);
        expect(ticks.fired, atRemoval);
        expect(fixture.source.calls, isEmpty);
        expect(tester.takeException(), isNull);
        print(
          'READER_AUTOSCROLL_VISIBILITY visible=$visible nonOpaqueInactive=$nonOpaqueInactive opaque=$opaque reveal=$reveal paused=$paused resumed=$resumed coveredDisabled=$disabledCovered disabled=$disabledVisible enabled=$enabled removed=0',
        );
      });
    },
  );

  testWidgets(
    'actual Webtoon auto-scroll still appends one next chapter near the end',
    (tester) async {
      tester.view.physicalSize = const Size(390, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final ticks = _Ticks();
      await ticks.watch(() async {
        _lifecycle(tester, [AppLifecycleState.resumed]);
        final fixture = await _Fixture.create(tester);
        await fixture.pump(tester);
        final scroll = fixture.controller(tester);
        final pagesBefore = tester
            .widget<MangaWebtoonReader>(_Fixture.webtoon())
            .pages
            .length;
        final countBefore = ticks.fired;
        scroll.jumpTo(scroll.position.maxScrollExtent);
        for (var i = 0; i < 40; i++) {
          if (tester
                  .widget<MangaWebtoonReader>(_Fixture.webtoon())
                  .pages
                  .length >
              pagesBefore)
            break;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 8)),
          );
          await tester.pump(_period);
        }
        expect(ticks.fired, greaterThan(countBefore));
        final newPages = tester
            .widget<MangaWebtoonReader>(_Fixture.webtoon())
            .pages;
        expect(newPages.length, pagesBefore + fixture.source.adjacent.length);
        expect(newPages.last.imageUrl, fixture.source.adjacent.last.imageUrl);
        expect(fixture.source.calls, [_second.id]);
        expect(identical(fixture.controller(tester), scroll), isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        final atRemoval = ticks.fired;
        await tester.pump(_window);
        expect(ticks.fired, atRemoval);
        expect(tester.takeException(), isNull);
        print(
          'READER_AUTOSCROLL_EDGE appended=${newPages.length - pagesBefore} requests=${fixture.source.calls.length} sameController=1 removed=0',
        );
      });
    },
  );
}
