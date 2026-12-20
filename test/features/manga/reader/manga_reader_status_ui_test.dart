import 'dart:async';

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

class _Source extends Fake implements AnimeWitcherProvider {
  _Source(this.read, {this.id = 'fixture.reader.status'});
  final String id;
  final Future<List<MangaPage>> Function() read;
  @override
  Set<ProviderType> get supportedTypes => {ProviderType.manga};
  int requests = 0;
  @override
  String get packageName => id;
  @override
  String get name => id;
  @override
  Future<List<MangaPage>> getMangaChapterPages(
    String url,
    MangaChapter chapter,
  ) {
    requests++;
    return read();
  }
}

class _Catalogue extends ExtensionManager {
  _Catalogue(this.sources);
  final List<AnimeWitcherProvider> sources;
  @override
  List<AnimeWitcherProvider> build() => sources;
  void publish(List<AnimeWitcherProvider> values) => state = values;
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
  _Settings(this.auto);
  final bool auto;
  @override
  MangaReaderSettings build() => MangaReaderSettings(
    showReadingMode: false,
    fullScreen: false,
    keepScreenOn: false,
    defaultMode: MangaReaderMode.webtoon,
    autoScrollEnabled: auto,
  );
}

Future<void> _open(
  WidgetTester t,
  _Source source, {
  bool auto = false,
  _Catalogue? catalogue,
  Size viewport = const Size(390, 720),
  double textScale = 1,
  ValueNotifier<Locale>? locale,
  String? englishTitle,
}) async {
  t.view.physicalSize = viewport;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final language = locale ?? ValueNotifier(const Locale('ar'));
  if (locale == null) addTearDown(language.dispose);
  const c = MangaChapter(
    id: 'status-1',
    name: 'الفصل الأول',
    mangaId: 'status-manga',
    url: 'fixture:chapter',
  );
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        extensionManagerProvider.overrideWith(
          () => catalogue ?? _Catalogue([source]),
        ),
        downloadsProvider.overrideWith(_Downloads.new),
        mangaReadingRepositoryProvider.overrideWithValue(
          MangaReadingRepository(_Storage()),
        ),
        mangaReaderSettingsProvider.overrideWith(() => _Settings(auto)),
      ],
      child: ValueListenableBuilder<Locale>(
        valueListenable: language,
        builder: (_, current, _) => MaterialApp(
          locale: current,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: MangaReaderScreen(
            manga: MultimediaItem(
              title: 'كتاب الاختبار',
              url: 'fixture:book',
              posterUrl: '',
              provider: source.packageName,
              contentType: MultimediaContentType.manga,
              syncData: englishTitle == null
                  ? null
                  : {'awEnglishTitle': englishTitle},
            ),
            chapter: c,
            chapters: const [c],
          ),
        ),
      ),
    ),
  );
  if (catalogue == null) await _until(t, () => source.requests > 0);
}

Future<void> _until(WidgetTester t, bool Function() ready) async {
  for (var i = 0; i < 80 && !ready(); i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
    await t.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue);
}

Future<void> _hideChrome(WidgetTester t) async {
  await t.tapAt(const Offset(195, 295));
  await t.pump(const Duration(milliseconds: 350));
  await t.pump(const Duration(milliseconds: 350));
  final refresh = find.byTooltip('تحديث الصفحات').hitTestable();
  expect(refresh, findsNothing);
}

class _Clock {
  int starts = 0;
  int ticks = 0;
  Future<void> observe(Future<void> Function() body) => runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      createPeriodicTimer: (self, parent, zone, period, callback) {
        if (period != const Duration(milliseconds: 50) ||
            !StackTrace.current.toString().contains(
              '_MangaReaderScreenState._syncAutoScroll',
            )) {
          return parent.createPeriodicTimer(zone, period, callback);
        }
        starts++;
        return parent.createPeriodicTimer(zone, period, (timer) {
          ticks++;
          callback(timer);
        });
      },
    ),
  );
}

void main() {
  testWidgets('open reader updates chrome and errors when set to English', (
    t,
  ) async {
    final locale = ValueNotifier(const Locale('ar'));
    addTearDown(locale.dispose);
    final source = _Source(() async => throw StateError('reader fixture'));
    await _open(
      t,
      source,
      locale: locale,
      textScale: 2,
      englishTitle: 'Fixture Book',
    );
    await _until(
      t,
      () => find.text('تعذر تحميل صفحات الفصل').evaluate().isNotEmpty,
    );
    expect(find.byTooltip('الفصول'), findsOneWidget);
    expect(find.text('كتاب الاختبار'), findsOneWidget);
    expect(find.text('Fixture Book'), findsNothing);
    expect(find.byTooltip('إعدادات القارئ'), findsOneWidget);

    locale.value = const Locale('en');
    await t.pumpAndSettle();
    expect(find.text('Could not load chapter pages'), findsOneWidget);
    expect(find.byTooltip('Chapters'), findsOneWidget);
    expect(find.text('Fixture Book'), findsOneWidget);
    expect(find.text('كتاب الاختبار'), findsNothing);
    expect(find.byTooltip('Reader settings'), findsOneWidget);
    expect(find.text('الفصل الأول'), findsOneWidget);
    expect(find.textContaining('reader fixture'), findsNothing);

    await t.tap(find.byTooltip('Reader settings'));
    await t.pumpAndSettle();
    expect(find.text('Reading mode'), findsWidgets);
    expect(find.text('Continuous vertical'), findsOneWidget);
    locale.value = const Locale('ar');
    await t.pumpAndSettle();
    expect(find.text('عمودي مستمر'), findsOneWidget);
    expect(find.text('Continuous vertical'), findsNothing);
    expect(
      source.requests,
      1,
      reason: 'translating the live chrome is not a chapter reload',
    );
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'status C771: failed chapter Retry remains actionable in short landscape at large type',
    (t) async {
      final source = _Source(() async => throw StateError('short layout'));
      await _open(t, source, viewport: const Size(500, 220), textScale: 2);
      final retry = find.widgetWithText(FilledButton, 'إعادة المحاولة');
      await _until(t, () => retry.evaluate().isNotEmpty);
      expect(find.text('تعذر تحميل صفحات الفصل'), findsOneWidget);
      final dock = find.byKey(const ValueKey('manga-reader-page-bar'));
      debugPrint(
        'READER_RETRY_AREA retry=${t.getRect(retry)} dock=${t.getRect(dock)}',
      );
      expect(retry.hitTestable(), findsOneWidget);
      await t.tap(retry);
      await _until(t, () => source.requests == 2);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'status C750: a disabled named source never falls through to another catalogue',
    (t) async {
      final actualSource = _Source(() async => []);
      final unrelatedSource = _Source(() async => [], id: 'fixture.unrelated');
      final catalogue = _Catalogue([unrelatedSource]);
      await _open(t, actualSource, catalogue: catalogue);
      final missing = find.text('مصدر المانجا غير متاح');
      await _until(
        t,
        () => missing.evaluate().isNotEmpty || unrelatedSource.requests > 0,
      );
      expect(
        unrelatedSource.requests,
        0,
        reason: 'the chapter belongs to a different source',
      );
      expect(missing, findsOneWidget);

      catalogue.publish([actualSource, unrelatedSource]);
      final retry = find.widgetWithText(FilledButton, 'إعادة المحاولة');
      expect(retry.hitTestable(), findsOneWidget);
      await t.tap(retry);
      await _until(t, () => actualSource.requests == 1);
      await t.pump();
      expect(missing, findsNothing);
      expect(unrelatedSource.requests, 0);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'status C736: empty chapter has an immediate retry even in immersive reading',
    (t) async {
      final source = _Source(() async => []);
      await _open(t, source);
      await t.pump();
      expect(find.text('لا توجد صفحات'), findsOneWidget);
      await _hideChrome(t);
      final retry = find.widgetWithText(FilledButton, 'إعادة المحاولة');
      expect(retry.hitTestable(), findsOneWidget);
      await t.tap(retry);
      await _until(t, () => source.requests == 2);
      await t.pump();
      expect(find.text('لا توجد صفحات'), findsOneWidget);
    },
  );

  testWidgets(
    'status C737: failed load exposes a clear heading and never backend details',
    (t) async {
      final source = _Source(
        () async => throw StateError('internal fixture token abc123'),
      );
      await _open(t, source);
      final retry = find.widgetWithText(FilledButton, 'إعادة المحاولة');
      await _until(t, () => retry.evaluate().isNotEmpty);
      final title = find.text('تعذر تحميل صفحات الفصل');
      expect(title, findsOneWidget);
      expect(
        t.getSemantics(title).getSemanticsData().flagsCollection.isHeader,
        isTrue,
      );
      expect(find.textContaining('abc123'), findsNothing);
      expect(retry.hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'status C740: immersive chapter loading has a single named live status',
    (t) async {
      final pending = Completer<List<MangaPage>>();
      await _open(t, _Source(() => pending.future));
      await _hideChrome(t);
      final label = find.bySemanticsLabel('جارٍ تحميل صفحات الفصل');
      expect(label, findsOne);
      expect(
        t.getSemantics(label).getSemanticsData().flagsCollection.isLiveRegion,
        isTrue,
      );
      pending.complete([]);
      await _until(t, () => find.text('لا توجد صفحات').evaluate().isNotEmpty);
      expect(label, findsNothing);
    },
  );

  testWidgets(
    'status C738: no auto-scroll timer is created before pages exist',
    (t) async {
      final pending = Completer<List<MangaPage>>();
      final source = _Source(() => pending.future);
      final clock = _Clock();
      await clock.observe(() async {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _open(t, source, auto: true);
        for (var i = 0; i < 10; i++) {
          await t.pump(const Duration(milliseconds: 50));
        }
        final duringLoad = (clock.starts, clock.ticks);
        pending.complete([]);
        await _until(t, () => find.text('لا توجد صفحات').evaluate().isNotEmpty);
        for (var i = 0; i < 10; i++) {
          await t.pump(const Duration(milliseconds: 50));
        }
        expect(duringLoad, (
          0,
          0,
        ), reason: 'load is still waiting for its page list');
        expect(
          (clock.starts, clock.ticks),
          (0, 0),
          reason: 'empty page list has no scroll surface',
        );
        await t.pumpWidget(const SizedBox.shrink());
      });
    },
  );
}
