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
  _Source(this.read);
  final Future<List<MangaPage>> Function() read;
  int requests = 0;
  @override
  String get packageName => 'fixture.reader.status';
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
  _Catalogue(this.source);
  final _Source source;
  @override
  List<AnimeWitcherProvider> build() => [source];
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

Future<void> _open(WidgetTester t, _Source source, {bool auto = false}) async {
  t.view.physicalSize = const Size(390, 720);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  const c = MangaChapter(
    id: 'status-1',
    name: 'الفصل الأول',
    mangaId: 'status-manga',
    url: 'fixture:chapter',
  );
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        extensionManagerProvider.overrideWith(() => _Catalogue(source)),
        downloadsProvider.overrideWith(_Downloads.new),
        mangaReadingRepositoryProvider.overrideWithValue(
          MangaReadingRepository(_Storage()),
        ),
        mangaReaderSettingsProvider.overrideWith(() => _Settings(auto)),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MangaReaderScreen(
          manga: MultimediaItem(
            title: 'كتاب الاختبار',
            url: 'fixture:book',
            posterUrl: '',
            provider: source.packageName,
            contentType: MultimediaContentType.manga,
          ),
          chapter: c,
          chapters: const [c],
        ),
      ),
    ),
  );
  await _until(t, () => source.requests > 0);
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
