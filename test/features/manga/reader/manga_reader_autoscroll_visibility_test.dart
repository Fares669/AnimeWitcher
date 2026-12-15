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
import 'package:animewitcher/features/manga/reader/widgets/manga_reader_image_actions_sheet.dart';
import 'package:animewitcher/features/manga/reader/widgets/manga_webtoon_reader.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  int created = 0;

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
        created++;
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
  Future<List<MangaPage>> Function()? onAdjacent;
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
    if (chapter.id == _second.id) return onAdjacent?.call() ?? adjacent;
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
  _Settings({this.global, this.personal});
  final ({bool enabled, double speed})? global;
  final ({bool enabled, double speed})? personal;

  @override
  MangaReaderSettings build() {
    const settings = MangaReaderSettings(
      defaultMode: MangaReaderMode.webtoon,
      fullScreen: false,
      showReadingMode: false,
      keepScreenOn: false,
      splitWidePages: false,
      pagePreloadAmount: 2,
      readerHideThreshold: 3,
    );
    final inherited = global;
    final override = personal;
    if (inherited == null) {
      return settings.withMangaAutoScroll(_mangaId, enabled: true, speed: 20);
    }
    final defaults = settings.copyWith(
      autoScrollEnabled: inherited.enabled,
      autoScrollSpeed: inherited.speed,
    );
    return override == null
        ? defaults
        : defaults.withMangaAutoScroll(
            _mangaId,
            enabled: override.enabled,
            speed: override.speed,
          );
  }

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

  Future<void> pump(
    WidgetTester tester, {
    ({bool enabled, double speed})? global,
    ({bool enabled, double speed})? personal,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          extensionManagerProvider.overrideWith(() => _Manager(source)),
          mangaReadingRepositoryProvider.overrideWithValue(progress),
          mangaReaderSettingsProvider.overrideWith(
            () => _Settings(global: global, personal: personal),
          ),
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
  void handset(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  testWidgets(
    'mode C755: active auto-scroll suspends in paged mode and resumes on return',
    (tester) async {
      handset(tester);
      final ticks = _Ticks();
      await ticks.watch(() async {
        _lifecycle(tester, [AppLifecycleState.resumed]);
        final fixture = await _Fixture.create(tester);
        await fixture.pump(tester);
        await _interval(
          tester,
          ticks,
          fixture.controller(tester).position,
          moving: true,
        );

        Future<void> mode(String name) async {
          final picker = find.byKey(const ValueKey('manga-reader-bar-mode'));
          expect(picker.hitTestable(), findsOneWidget);
          await tester.tap(picker);
          await _Fixture.finishRoute(tester);
          final item = find.byKey(ValueKey('manga-reader-bar-mode-$name'));
          await tester.ensureVisible(item);
          await tester.pump();
          await tester.tap(item.hitTestable());
          await _Fixture.finishRoute(tester);
        }

        await mode('pagedRtl');
        expect(_Fixture.webtoon(), findsNothing);
        expect(find.byType(PageView), findsOneWidget);
        final pagedTicks = ticks.fired;
        await tester.pump(const Duration(milliseconds: 600));
        expect(
          ticks.fired,
          pagedTicks,
          reason: 'single-page reading must stay still',
        );

        await mode('webtoon');
        expect(_Fixture.webtoon(), findsOneWidget);
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        await _interval(
          tester,
          ticks,
          fixture.controller(tester).position,
          moving: true,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      });
    },
  );

  testWidgets(
    'pref guard: untouched shipped defaults produce no auto-scroll work',
    (tester) async {
      handset(tester);
      final ticks = _Ticks();
      await ticks.watch(() async {
        _lifecycle(tester, [AppLifecycleState.resumed]);
        final defaultValue = const MangaReaderSettings().autoScrollForManga(
          _mangaId,
        );
        expect(defaultValue, (enabled: false, speed: 10.0));
        final fixture = await _Fixture.create(tester);
        await fixture.pump(tester, global: defaultValue);
        await _interval(
          tester,
          ticks,
          fixture.controller(tester).position,
          moving: false,
        );
        expect(ticks.created, 0);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    },
  );
  testWidgets(
    'pref guard: an explicitly disabled book ignores a global enable',
    (tester) async {
      handset(tester);
      final ticks = _Ticks();
      await ticks.watch(() async {
        _lifecycle(tester, [AppLifecycleState.resumed]);
        final fixture = await _Fixture.create(tester);
        await fixture.pump(
          tester,
          global: (enabled: false, speed: 20),
          personal: (enabled: false, speed: 7),
        );
        await fixture
            .settings(tester)
            .update(
              (old) =>
                  old.copyWith(autoScrollEnabled: true, autoScrollSpeed: 26),
            );
        await tester.pump();
        await _interval(
          tester,
          ticks,
          fixture.controller(tester).position,
          moving: false,
        );
        expect(ticks.created, 0);
        final settings = ProviderScope.containerOf(
          tester.element(_Fixture.reader()),
        ).read(mangaReaderSettingsProvider);
        expect(settings.autoScrollForManga(_mangaId), (
          enabled: false,
          speed: 7.0,
        ));
        await tester.pumpWidget(const SizedBox.shrink());
      });
    },
  );
  testWidgets(
    'pref guard: an unrelated setting neither restarts the running timer nor rewrites progress',
    (tester) async {
      handset(tester);
      final ticks = _Ticks();
      await ticks.watch(() async {
        _lifecycle(tester, [AppLifecycleState.resumed]);
        final fixture = await _Fixture.create(tester);
        await fixture.pump(tester);
        final position = fixture.controller(tester).position;
        await _interval(tester, ticks, position, moving: true);
        final created = ticks.created;
        final saves = fixture.progress.saves.length;
        await fixture
            .settings(tester)
            .update((old) => old.copyWith(showPageNumber: !old.showPageNumber));
        await tester.pump();
        expect(ticks.created, created);
        expect(fixture.controller(tester).position, same(position));
        expect(fixture.progress.saves.length, saves);
        await _interval(tester, ticks, position, moving: true);
        expect(ticks.created, created);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    },
  );

  testWidgets(
    'refine C733: return one book to global auto-scroll without disturbing another',
    (t) async {
      handset(t);
      final ticks = _Ticks();
      await ticks.watch(() async {
        _lifecycle(t, [AppLifecycleState.resumed]);
        final fixture = await _Fixture.create(t);
        await fixture.pump(
          t,
          global: (enabled: true, speed: 20),
          personal: (enabled: false, speed: 7),
        );
        await fixture
            .settings(t)
            .update(
              (old) => old.withMangaAutoScroll(
                'other-book',
                enabled: false,
                speed: 3,
              ),
            );
        final scroll = fixture.controller(t).position;
        await _interval(t, ticks, scroll, moving: false);
        await t.tap(find.byKey(const ValueKey('manga-reader-settings-button')));
        await t.pump();
        final useGlobal = find.byKey(
          const ValueKey('manga-reader-auto-scroll-global'),
        );
        expect(useGlobal, findsOneWidget);
        await Scrollable.ensureVisible(t.element(useGlobal), alignment: .5);
        // The real reader can keep loading visible tiles behind this sheet.
        // Settle only this scroll frame, not unrelated artwork animations.
        await t.pump();
        await t.pump(const Duration(milliseconds: 220));
        expect(useGlobal.hitTestable(), findsOneWidget);
        await t.tap(useGlobal);
        await t.pump();
        final settings = ProviderScope.containerOf(t.element(_Fixture.reader()))
            .read(mangaReaderSettingsProvider);
        expect(settings.autoScrollForManga(_mangaId), (
          enabled: true,
          speed: 20.0,
        ));
        expect(
          settings.personalAutoScrollEnabled.containsKey(_mangaId),
          isFalse,
        );
        expect(settings.personalAutoScrollSpeed.containsKey(_mangaId), isFalse);
        expect(settings.autoScrollForManga('other-book'), (
          enabled: false,
          speed: 3.0,
        ));
        expect(useGlobal, findsNothing);
        await _interval(t, ticks, scroll, moving: false);
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pump();
        expect(fixture.controller(t).position, same(scroll));
        await _interval(t, ticks, scroll, moving: true);
        await t.pumpWidget(const SizedBox.shrink());
      });
    },
  );
  testWidgets(
    'pref C727: an untouched book reads at its selected global speed',
    (tester) async {
      tester.view.physicalSize = const Size(390, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final ticks = _Ticks();
      await ticks.watch(() async {
        _lifecycle(tester, [AppLifecycleState.resumed]);
        final fixture = await _Fixture.create(tester);
        await fixture.pump(tester, global: (enabled: true, speed: 20));
        await _interval(
          tester,
          ticks,
          fixture.controller(tester).position,
          moving: true,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      });
    },
  );
  testWidgets(
    'pref C728: changing default in actual settings works when returning to the book',
    (tester) async {
      tester.view.physicalSize = const Size(390, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final ticks = _Ticks();
      await ticks.watch(() async {
        _lifecycle(tester, [AppLifecycleState.resumed]);
        final fixture = await _Fixture.create(tester);
        await fixture.pump(tester, global: (enabled: false, speed: 20));
        final scroll = fixture.controller(tester).position;
        await _interval(tester, ticks, scroll, moving: false);
        await fixture.openActualSettings(tester);
        final setting = find.byWidgetPredicate(
          (w) =>
              w is SwitchListTile &&
              w.title is Text &&
              [
                'تمرير تلقائي',
                'التمرير التلقائي افتراضيًا',
              ].contains((w.title as Text).data),
        );
        await tester.ensureVisible(setting);
        await tester.pumpAndSettle();
        await tester.tap(setting);
        await tester.pumpAndSettle();
        final settings = ProviderScope.containerOf(tester.element(setting))
            .read(mangaReaderSettingsProvider);
        expect(settings.autoScrollEnabled, isTrue);
        await tester.binding.handlePopRoute();
        await _Fixture.finishRoute(tester);
        await _interval(tester, ticks, scroll, moving: true);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    },
  );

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
    'auto-scroll can pause and resume without changing its saved setting',
    (tester) async {
      tester.view.physicalSize = const Size(390, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final ticks = _Ticks();
      await ticks.watch(() async {
        _lifecycle(tester, [AppLifecycleState.resumed]);
        final fixture = await _Fixture.create(tester);
        await fixture.pump(tester);
        final position = fixture.controller(tester).position;
        final pause = find.byTooltip('إيقاف التمرير التلقائي مؤقتًا');
        final play = find.byTooltip('تشغيل التمرير التلقائي');
        // Opening the reader starts with its tools visible; tap the menu
        // zone once to reveal the float control without navigating a page.
        await tester.tapAt(const Offset(195, 360));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();
        expect(pause, findsOneWidget);
        await tester.tap(pause);
        await tester.pump();
        expect(play, findsOneWidget);
        expect(
          ProviderScope.containerOf(tester.element(_Fixture.reader()))
              .read(mangaReaderSettingsProvider)
              .autoScrollForManga(_mangaId)
              .enabled,
          isTrue,
        );
        await _interval(tester, ticks, position, moving: false);
        await tester.tap(play);
        await tester.pump();
        expect(pause, findsOneWidget);
        await _interval(tester, ticks, position, moving: true);
        expect(fixture.source.calls, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    },
  );

  testWidgets(
    'settings panel exposes continuous auto-scroll speed and pauses behind it',
    (tester) async {
      tester.view.physicalSize = const Size(390, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final ticks = _Ticks();
      await ticks.watch(() async {
        _lifecycle(tester, [AppLifecycleState.resumed]);
        final fixture = await _Fixture.create(tester);
        await fixture.pump(tester);
        final position = fixture.controller(tester).position;
        await tester.tap(
          find.byKey(const ValueKey('manga-reader-settings-button')),
        );
        await tester.pump();
        final toggle = find.byKey(
          const ValueKey('manga-reader-switch-auto-scroll'),
        );
        final speed = find.byKey(
          const ValueKey('manga-reader-slider-auto-scroll-speed'),
        );
        expect(toggle, findsOneWidget);
        expect(speed, findsOneWidget);
        await _interval(tester, ticks, position, moving: false);
        await tester.ensureVisible(speed);
        await tester.pump();
        await tester.tapAt(tester.getCenter(speed));
        await tester.pump();
        final revised = ProviderScope.containerOf(
          tester.element(_Fixture.reader()),
        ).read(mangaReaderSettingsProvider).autoScrollForManga(_mangaId);
        expect(revised.enabled, isTrue);
        expect(revised.speed, isNot(20));
        final offset = position.pixels;
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        for (var i = 0; i < 10; i++) {
          await tester.pump(_period);
        }
        expect(
          position.pixels - offset,
          closeTo(revised.speed * 0.15 * 10, .01),
        );
        await tester.pumpWidget(const SizedBox.shrink());
      });
    },
  );

  testWidgets(
    'next C725: the actual chapter picker parks the auto-scroll clock',
    (tester) async {
      tester.view.physicalSize = const Size(390, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final ticks = _Ticks();
      await ticks.watch(() async {
        _lifecycle(tester, [AppLifecycleState.resumed]);
        final fixture = await _Fixture.create(tester);
        await fixture.pump(tester);
        final scroll = fixture.controller(tester).position;
        await _interval(tester, ticks, scroll, moving: true);
        await tester.tap(find.byTooltip('الفصول'));
        await _Fixture.finishRoute(tester);
        expect(find.byType(BottomSheet), findsOneWidget);
        await _interval(tester, ticks, scroll, moving: false);
        expect(fixture.source.calls, isEmpty);
        await tester.binding.handlePopRoute();
        await _Fixture.finishRoute(tester);
        expect(find.byType(BottomSheet), findsNothing);
        await _interval(tester, ticks, scroll, moving: true);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    },
  );
  testWidgets(
    'next C726: the real image actions keep its page still while open',
    (tester) async {
      tester.view.physicalSize = const Size(390, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final ticks = _Ticks();
      await ticks.watch(() async {
        _lifecycle(tester, [AppLifecycleState.resumed]);
        final fixture = await _Fixture.create(tester);
        await fixture.pump(tester);
        final scroll = fixture.controller(tester).position;
        await _interval(tester, ticks, scroll, moving: true);
        await tester.tapAt(
          const Offset(195, 360),
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryButton,
        );
        await _Fixture.finishRoute(tester);
        expect(find.byType(MangaReaderImageActionsSheet), findsOneWidget);
        await _interval(tester, ticks, scroll, moving: false);
        await tester.binding.handlePopRoute();
        await _Fixture.finishRoute(tester);
        expect(find.byType(MangaReaderImageActionsSheet), findsNothing);
        await _interval(tester, ticks, scroll, moving: true);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    },
  );
  testWidgets(
    'companion C712: the inline sheet parks the live auto-scroll clock',
    (t) async {
      t.view.physicalSize = const Size(390, 720);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final ticks = _Ticks();
      await ticks.watch(() async {
        _lifecycle(t, [AppLifecycleState.resumed]);
        final fixture = await _Fixture.create(t);
        await fixture.pump(t);
        final scroll = fixture.controller(t).position;
        await _interval(t, ticks, scroll, moving: true);
        await t.tap(find.byKey(const ValueKey('manga-reader-settings-button')));
        await t.pump();
        expect(
          find.byKey(const ValueKey('manga-reader-settings-panel')),
          findsOneWidget,
        );
        await _interval(t, ticks, scroll, moving: false);
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.pump();
        await _interval(t, ticks, scroll, moving: true);
        await t.pumpWidget(const SizedBox.shrink());
      });
    },
  );
  testWidgets(
    'companion C713: an active reader advances at the revised speed',
    (t) async {
      t.view.physicalSize = const Size(390, 720);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final ticks = _Ticks();
      await ticks.watch(() async {
        _lifecycle(t, [AppLifecycleState.resumed]);
        final fixture = await _Fixture.create(t);
        await fixture.pump(t);
        final scroll = fixture.controller(t).position;
        await _interval(t, ticks, scroll, moving: true);
        await fixture
            .settings(t)
            .update(
              (old) =>
                  old.withMangaAutoScroll(_mangaId, enabled: true, speed: 10),
            );
        await t.pump();
        final offset = scroll.pixels;
        final frames = ticks.fired;
        for (var i = 0; i < 10; i++) {
          await t.pump(_period);
        }
        expect(ticks.fired - frames, 10);
        expect(scroll.pixels - offset, closeTo(15, .001));
        await t.pumpWidget(const SizedBox.shrink());
      });
    },
  );
  testWidgets('companion C722: Webtoon refresh uses a changed local manifest', (
    t,
  ) async {
    t.view.physicalSize = const Size(390, 720);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final fixture = await _Fixture.create(t);
    await fixture.pump(t);
    int pages() =>
        t.widget<MangaWebtoonReader>(_Fixture.webtoon()).pages.length;
    expect(pages(), 8);
    await t.runAsync(() async {
      await const MangaChapterManifestV2(
        version: MangaChapterManifestV2.currentVersion,
        mangaId: _mangaId,
        chapterId: 'auto-first',
        pageCount: 5,
        completedIndexes: {0, 1, 2, 3, 4},
        isComplete: true,
      ).writeTo(fixture.directory);
    });
    final refresh = find.byTooltip('تحديث الصفحات');
    await t.tap(refresh);
    await t.pump();
    for (var i = 0; i < 70; i++) {
      if (_Fixture.webtoon().evaluate().isNotEmpty && pages() == 5) break;
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 8)),
      );
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(_Fixture.webtoon(), findsOneWidget);
    expect(pages(), 5);
    // The selected chapter stays local. The existing speculative
    // adjacent-chapter preload is independent and may run once.
    expect(fixture.source.calls, isNot(contains(_first.id)));
    expect(fixture.source.calls.length, lessThanOrEqualTo(1));
    await t.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'reader C798: an unavailable continuation stops automatic source and timer retries at the Webtoon boundary',
    (t) async {
      handset(t);
      final ticks = _Ticks();
      await ticks.watch(() async {
        _lifecycle(t, [AppLifecycleState.resumed]);
        final fixture = await _Fixture.create(t);
        fixture.source.onAdjacent = () async =>
            throw StateError('synthetic unavailable continuation');
        await fixture.pump(t);
        final scroll = fixture.controller(t);
        scroll.jumpTo(scroll.position.maxScrollExtent);
        for (var i = 0; i < 25; i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 6)),
          );
          await t.pump(_period);
        }
        final counts = (fixture.source.calls.length, ticks.fired);
        for (var i = 0; i < 15; i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 6)),
          );
          await t.pump(_period);
        }
        expect(counts.$1, greaterThan(0));
        print(
          'READER_BOUNDARY activity=$counts -> ${(fixture.source.calls.length, ticks.fired)}',
        );
        expect(
          (fixture.source.calls.length, ticks.fired),
          counts,
          reason: 'failed boundary is quiescent',
        );
        await t.pumpWidget(const SizedBox.shrink());
      });
    },
  );

  testWidgets(
    'reader C799: explicit boundary Retry appends restored art without replacing the open stream',
    (t) async {
      handset(t);
      _lifecycle(t, [AppLifecycleState.resumed]);
      final fixture = await _Fixture.create(t);
      fixture.source.onAdjacent = () async => const <MangaPage>[];
      await fixture.pump(t, global: (enabled: false, speed: 20));
      final scroll = fixture.controller(t);
      final pageCount = t
          .widget<MangaWebtoonReader>(_Fixture.webtoon())
          .pages
          .length;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      for (var i = 0; i < 30; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 6)),
        );
        await t.pump(_period);
      }
      final retry = find.bySemanticsLabel(
        RegExp('إعادة محاولة تحميل الفصل التالي'),
      );
      expect(retry.hitTestable(), findsOneWidget);
      fixture.source.onAdjacent = () async => fixture.source.adjacent;
      await t.tap(retry);
      for (var i = 0; i < 30; i++) {
        if (t.widget<MangaWebtoonReader>(_Fixture.webtoon()).pages.length >
            pageCount)
          break;
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 6)),
        );
        await t.pump(_period);
      }
      expect(
        t.widget<MangaWebtoonReader>(_Fixture.webtoon()).pages.length,
        pageCount + fixture.source.adjacent.length,
      );
      expect(fixture.controller(t), same(scroll));
      expect(retry, findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader C800: the actual reader boundary describes its pending chapter and hides the repeat action',
    (t) async {
      handset(t);
      _lifecycle(t, [AppLifecycleState.resumed]);
      final fixture = await _Fixture.create(t);
      final gate = Completer<List<MangaPage>>();
      fixture.source.onAdjacent = () => gate.future;
      await fixture.pump(t, global: (enabled: false, speed: 20));
      final scroll = fixture.controller(t);
      scroll.jumpTo(scroll.position.maxScrollExtent);
      for (var i = 0; i < 10; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 6)),
        );
        await t.pump(_period);
      }
      expect(fixture.source.calls, [_second.id]);
      expect(
        find.bySemanticsLabel(RegExp('جارٍ تحميل الفصل التالي')),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(RegExp('متابعة إلى الفصل التالي')),
        findsNothing,
      );
      gate.complete(fixture.source.adjacent);
      for (var i = 0; i < 30; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 6)),
        );
        await t.pump(_period);
        if (t.widget<MangaWebtoonReader>(_Fixture.webtoon()).pages.length > 8)
          break;
      }
      expect(
        find.bySemanticsLabel(RegExp('جارٍ تحميل الفصل التالي')),
        findsNothing,
      );
      expect(fixture.source.calls, [_second.id]);
      await t.pumpWidget(const SizedBox.shrink());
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
