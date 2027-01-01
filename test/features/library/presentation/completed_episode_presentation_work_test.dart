import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_action_chip.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/features/library/presentation/widgets/completed_download_episode_card.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../support/memory_storage_service.dart';
import '../../../support/widget_completion.dart';

const _stock = bool.fromEnvironment('COMPLETED_EPISODE_PRESENTATION_BASELINE');
const _frame = ValueKey('completed-episode-presentation-frame');
const _count = 6;
final _series = MultimediaItem(
  title: 'مسلسل محفوظ',
  url: 'https://example.test/series',
  posterUrl: '',
  provider: 'Extension A',
  contentType: MultimediaContentType.anime,
);

Episode _episode(int i) => Episode(
  name: 'رحلة الغيوم $i',
  url: '${_series.url}/$i',
  season: 1,
  episode: i,
);

DownloadItem _saved(int i) => DownloadItem(
  task: DownloadTaskPresentation(
    taskId: 'saved-episode-$i',
    url: 'https://example.test/video/$i.mp4',
    filename: '$i.mp4',
  ),
  item: _series,
  episode: _episode(i),
  status: TaskStatus.complete,
  progress: 1,
  timestamp: i,
);

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getTemporaryPath() async => root;
}

class _Storage extends MemoryStorageService {
  List<Map<String, dynamic>> snapshot = const [];
  final progress = <String, (int, int)>{};
  final positionReads = <String, int>{};
  final durationReads = <String, int>{};
  int historyReads = 0;

  @override
  Future<void> remove(String key) async {
    settings.remove(key);
  }

  @override
  List<Map<String, dynamic>> getWatchHistory() {
    historyReads++;
    return snapshot;
  }

  @override
  int getEpisodePosition(
    String url, {String? mainUrl, int? season, int? episode}
  ) {
    positionReads.update(url, (v) => v + 1, ifAbsent: () => 1);
    return progress[url]?.$1 ?? 0;
  }

  @override
  int getEpisodeDuration(
    String url, {String? mainUrl, int? season, int? episode}
  ) {
    durationReads.update(url, (v) => v + 1, ifAbsent: () => 1);
    return progress[url]?.$2 ?? 0;
  }

  void clearReads() {
    historyReads = 0;
    positionReads.clear();
    durationReads.clear();
  }
}

class _Account extends AnimeWitcherAccountService {
  _Account(StorageService storage)
      : super(storage: storage, secureStorage: SecureTokenStorage(storage));

  String owner = 'first';
  final writes = <(String, String, bool)>[];
  final cloud = <String, Set<String>>{
    'first': {'${_series.url}/5'},
    'second': {'${_series.url}/6'},
  };

  @override
  bool get isSignedIn => true;
  @override
  String get accountUid => owner;
  @override
  bool isEpisodeWatchedCached(String mainUrl, String episodeUrl) =>
      mainUrl == _series.url && cloud[owner]!.contains(episodeUrl);
  @override
  Future<void> setEpisodeWatched({
    required String mainUrl,
    required String episodeUrl,
    required bool watched,
    String animeType = 'anime',
  }) async {
    writes.add((owner, episodeUrl, watched));
  }
}

Finder _row(int i) => find.byKey(ValueKey('saved-episode-$i'));
Finder _inside(int i, Finder matching) =>
    find.descendant(of: _row(i), matching: matching);

class _Fixture {
  _Fixture({this.marksMissing = false});
  final bool marksMissing;
  final storage = _Storage();
  late final account = _Account(storage);
  final rows = [for (var i = 1; i <= _count; i++) _saved(i)];
  final focuses = [for (var i = 1; i <= _count; i++) FocusNode(debugLabel: 'saved $i')];
  final mode = ValueNotifier((selecting: false, version: 0));
  final pendingDelete = ValueNotifier(false);
  final locale = ValueNotifier(const Locale('ar'));
  final navigator = GlobalKey<NavigatorState>();
  late final ProviderContainer container;
  final plays = <(int, int, Object?)>[];
  final deletes = <(int, int)>[];
  final frames = <String>[];

  EpisodeWatchRepository get repository => container.read(episodeWatchRepositoryProvider);

  void history(int latest, int tick) {
    Map<String, dynamic> record(String url, String provider, int episode, int date) => {
      'url': url,
      'provider': provider,
      'title': 'حفظ المشاهدة',
      'posterUrl': '',
      'contentType': 'anime',
      'season': 1,
      'episode': episode,
      'timestamp': date,
    };
    // A different provider with the same URL must not steal last-watched.
    storage.snapshot = [
      record(_series.url, 'Extension B', 6, 100),
      record(_series.url, 'Extension A', latest, 90),
      record('https://example.test/unrelated', 'Extension A', tick, tick),
    ];
  }

  Future<void> mount(WidgetTester t, {required bool reduced}) async {
    final platform = debugDefaultTargetPlatformOverride;
    final highlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    t.view.physicalSize = const Size(900, 1100);
    t.view.devicePixelRatio = 1;
    container = ProviderContainer(overrides: [
      storageServiceProvider.overrideWithValue(storage),
      animeWitcherAccountServiceProvider.overrideWithValue(account),
      if (marksMissing)
        episodeWatchRepositoryProvider.overrideWith((_) => throw StateError('optional marks unavailable')),
    ]);
    addTearDown(() {
      container.dispose();
      mode.dispose();
      locale.dispose();
      pendingDelete.dispose();
      for (final focus in focuses) {
        focus.dispose();
      }
      t.view.reset();
      debugDefaultTargetPlatformOverride = platform;
      FocusManager.instance.highlightStrategy = highlight;
    });
    for (var i = 1; i <= _count; i++) {
      storage.progress[rows[i - 1].episode!.url] = (
        switch (i) {1 => 95, 2 => 40, 4 => 96, _ => 0},
        100,
      );
    }
    history(3, 1);
    if (!marksMissing) {
      // Real repository persistence of an owner-bound explicit false.
      await repository.setWatched(_series.url, rows.first.episode!, false);
    }
    await t.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: ValueListenableBuilder<Locale>(
        valueListenable: locale,
        builder: (_, language, _) => MaterialApp(
          navigatorKey: navigator,
          debugShowCheckedModeBanner: false,
          locale: language,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.android),
          builder: (context, child) => RepaintBoundary(
            key: _frame,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations: reduced,
                navigationMode: NavigationMode.traditional,
              ),
              child: child!,
            ),
          ),
          home: Scaffold(body: Builder(
            builder: (context) {
              // The real retained Downloads branch also observes TickerMode.
              // Recreate actual parent row configurations on route return.
              TickerMode.valuesOf(context);
              return ValueListenableBuilder(
                valueListenable: mode,
                builder: (_, value, _) => SingleChildScrollView(child: Column(
                  children: [
                    for (var i = 1; i <= _count; i++)
                      CompletedDownloadEpisodeCard(
                        key: ValueKey('saved-episode-$i'),
                        item: rows[i - 1],
                        focusNode: focuses[i - 1],
                        selecting: value.selecting,
                        selected: value.selecting && i == 2,
                        deletePending: pendingDelete,
                        onPlay: () => plays.add((i, value.version, CardFlight.take()?.identity)),
                        onDelete: () => deletes.add((i, value.version)),
                      ),
                  ],
                )),
              );
            },
          )),
        ),
      ),
    ));
    final futures = [
      for (var i = 1; i <= _count; i++)
        t.widget<FutureBuilder<File?>>(_inside(i, find.byType(FutureBuilder<File?>))).future!,
    ];
    for (final future in futures) {
      // Blank artwork still takes the real owned-file lookup. Wait for its
      // actual result so an unrelated asynchronous paint cannot enter a trace.
      expect(await pumpUntilFuture(t, future, 'saved artwork lookup'), isNull);
    }
    await t.pumpAndSettle();
    expect(find.byType(CompletedDownloadEpisodeCard), findsNWidgets(_count));
    for (var i = 1; i <= _count; i++) {
      expect(_row(i).hitTestable(), findsOneWidget);
      expect(_inside(i, find.text(rows[i - 1].episode!.name)), findsOneWidget);
    }
  }

  Future<void> publish(WidgetTester t, int latest, int tick) async {
    history(latest, tick);
    container.read(watchHistoryProvider.notifier).refresh();
    await t.pumpAndSettle();
  }

  void verify(WidgetTester t, int i, double? progress, String? badge) {
    final meter = _inside(i, find.byType(LinearProgressIndicator));
    if (progress == null) {
      expect(meter, findsNothing, reason: 'saved row $i has no meter');
    } else {
      expect(t.widget<LinearProgressIndicator>(meter).value, closeTo(progress, .00001));
    }
    final strings = AppLocalizations.of(t.element(_row(i)))!;
    for (final label in [strings.watched, strings.watching, strings.lastWatched]) {
      expect(_inside(i, find.text(label.toUpperCase())),
        badge == label ? findsOneWidget : findsNothing,
        reason: 'saved row $i badge $label');
    }
  }

  AppLocalizations strings(WidgetTester t) => AppLocalizations.of(t.element(_row(1)))!;

  Future<void> capture(WidgetTester t) async {
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
    frames.add((await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return sha256.convert(bytes.buffer.asUint8List(
          bytes.offsetInBytes, bytes.lengthInBytes,
        )).toString();
      } finally {
        image.dispose();
      }
    }))!);
  }
}

class _Trace {
  _Trace(WidgetTester t, this.f)
      : cards = [for (var i = 1; i <= _count; i++) t.element(_row(i))],
        titles = [for (var i = 1; i <= _count; i++)
          t.element(_inside(i, find.text(f.rows[i - 1].episode!.name)))],
        art = [for (var i = 1; i <= _count; i++)
          t.element(_inside(i, find.byType(FutureBuilder<File?>)))],
        actions = [for (var i = 1; i <= _count; i++)
          t.element(_inside(i, find.byType(EpisodeActionChip)))],
        geometry = [for (var i = 1; i <= _count; i++) t.getRect(_row(i))];

  final _Fixture f;
  final List<Element> cards;
  final List<Element> titles;
  final List<Element> art;
  final List<Element> actions;
  final List<Rect> geometry;
  final samples = <(int, int, int, int, int)>[];

  Future<void> step(
    WidgetTester t, {
    required int latest,
    required int tick,
    Set<int> changed = const {},
  }) async {
    final counts = <Element, int>{};
    final tracked = {...cards, ...titles, ...art, ...actions};
    final history = f.storage;
    history.clearReads();
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      if (tracked.contains(element)) {
        counts.update(element, (v) => v + 1, ifAbsent: () => 1);
      }
    };
    try {
      await f.publish(t, latest, tick);
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    int total(List<Element> elements) => elements.fold(0, (sum, e) => sum + (counts[e] ?? 0));
    samples.add((total(cards), total(titles), total(art), total(actions), history.historyReads));
    // Authority is deliberately not optimized away. One raw history
    // publication + one latest-entry read and the original meter reads
    // per saved episode, in both versions.
    expect(history.historyReads, _count + 1);
    for (var i = 1; i <= _count; i++) {
      final url = f.rows[i - 1].episode!.url;
      final reads = i == 1 || i == 5 ? 1 : 2; // explicit false / cached cloud.
      expect(history.positionReads[url], reads);
      expect(history.durationReads[url], reads);
      expect(counts[cards[i - 1]], 1);
      final descendants = _stock || changed.contains(i) ? 1 : 0;
      for (final elements in [titles, art, actions]) {
        expect(counts[elements[i - 1]] ?? 0, descendants, reason: 'saved row $i');
      }
      expect(t.element(_row(i)), same(cards[i - 1]));
      expect(t.element(_inside(i, find.text(f.rows[i - 1].episode!.name))), same(titles[i - 1]));
      expect(t.element(_inside(i, find.byType(FutureBuilder<File?>))), same(art[i - 1]));
      expect(t.element(_inside(i, find.byType(EpisodeActionChip))), same(actions[i - 1]));
      expect(t.getRect(_row(i)), geometry[i - 1]);
    }
    expect(f.focuses[3].hasPrimaryFocus, isTrue);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory artworkRoot;
  final originalPaths = PathProviderPlatform.instance;
  setUpAll(() async {
    artworkRoot = await Directory.systemTemp.createTemp('saved-episode-presentation-');
    PathProviderPlatform.instance = _Paths(artworkRoot.path);
    final fonts = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      fonts.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await fonts.load();
    await (FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  tearDownAll(() async {
    PathProviderPlatform.instance = originalPaths;
    await artworkRoot.delete(recursive: true);
  });

  for (final reduced in [false, true]) {
    testWidgets('saved anime rows retain only unchanged visual configurations (reduced=$reduced)', (t) async {
      final f = _Fixture();
      await f.mount(t, reduced: reduced);
      final ar = f.strings(t);
      f.verify(t, 1, .95, ar.watching); // explicit false overrides >90%.
      f.verify(t, 2, .40, ar.watching);
      f.verify(t, 3, null, ar.lastWatched);
      f.verify(t, 4, 1, ar.watched); // inferred from progress.
      f.verify(t, 5, 1, ar.watched); // cached cloud mark.
      f.verify(t, 6, null, null); // foreign-provider last watch is ignored.
      f.focuses[3].requestFocus();
      await t.pumpAndSettle();
      expect(f.focuses[3].hasPrimaryFocus, isTrue);
      final trace = _Trace(t, f);
      await f.capture(t);
      final unchanged = f.frames.single;
      for (var i = 1; i <= 16; i++) {
        await trace.step(t, latest: 3, tick: 100 + i);
      }
      await f.capture(t);
      expect(f.frames.last, unchanged);
      f.storage.progress[f.rows[1].episode!.url] = (75, 100);
      await trace.step(t, latest: 3, tick: 200, changed: {2});
      f.verify(t, 2, .75, ar.watching);
      await f.capture(t);
      await trace.step(t, latest: 6, tick: 201, changed: {3, 6});
      f.verify(t, 3, null, null);
      f.verify(t, 6, null, ar.lastWatched);
      await f.capture(t);
      final unchangedWork = trace.samples.take(16).toList();
      debugPrint('COMPLETED_EPISODE_PRESENTATION_WORK reduced=$reduced stock=$_stock '
          'unchanged(root,title,art,action,history)=${unchangedWork.first} x16 '
          'targeted=${trace.samples.skip(16).toList()}');

      // Same rendered card, changed real cached owner/explicit authority.
      f.account.owner = 'second';
      f.container.read(accountDataRevisionProvider.notifier).bump();
      await t.pumpAndSettle();
      f.verify(t, 1, 1, ar.watched);
      f.verify(t, 5, null, null);
      f.verify(t, 6, 1, ar.watched);
      await f.capture(t);
      await f.repository.setWatched(_series.url, f.rows[3].episode!, false);
      await t.pumpAndSettle();
      f.verify(t, 4, .96, ar.watching);
      await f.capture(t);
      expect(f.account.writes, [
        ('first', f.rows.first.episode!.url, false),
        ('second', f.rows[3].episode!.url, false),
      ]);

      // Progress written locally by playback can precede history publication.
      // An old-path parent/route rebuild must still read the latest value.
      final heldHistory = f.container.read(watchHistoryProvider);
      unawaited(f.navigator.currentState!.push<void>(PageRouteBuilder<void>(
        opaque: true,
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => const ColoredBox(color: Colors.black),
      )));
      await t.pumpAndSettle();
      expect(_row(2), findsNothing);
      f.storage.progress[f.rows[1].episode!.url] = (82, 100);
      f.navigator.currentState!.pop();
      await t.pumpAndSettle();
      expect(f.container.read(watchHistoryProvider), same(heldHistory));
      f.verify(t, 2, .82, ar.watching);
      await f.capture(t);
      f.mode.value = (selecting: true, version: 1);
      await t.pumpAndSettle();
      expect(t.widget<CompletedDownloadEpisodeCard>(_row(2)).selected, isTrue);
      expect(_inside(2, find.byType(EpisodeActionChip)), findsNothing);
      await t.tap(_row(2));
      await t.pumpAndSettle();
      expect(f.plays, [(2, 1, null)]);
      await f.capture(t);
      f.mode.value = (selecting: false, version: 2);
      await t.pumpAndSettle();
      f.pendingDelete.value = true;
      await t.pumpAndSettle();
      expect(t.widget<EpisodeActionChip>(_inside(2, find.byType(EpisodeActionChip))).enabled, isFalse);
      f.pendingDelete.value = false;
      await t.pumpAndSettle();
      await t.tap(_inside(2, find.byType(EpisodeActionChip)));
      await t.pumpAndSettle();
      expect(f.deletes, [(2, 2)]);
      await t.tap(_inside(2, find.text(f.rows[1].episode!.name)));
      await t.pumpAndSettle();
      expect(f.plays, [(2, 1, null), (2, 2, f.rows[1].id)]);

      // An inherited change invalidates retained configurations even without
      // a new watch-history publication. Actual localized labels still fit.
      f.locale.value = const Locale('en');
      await t.pumpAndSettle();
      final en = f.strings(t);
      f.verify(t, 2, .82, en.watching);
      expect(_inside(2, find.text(ar.watching.toUpperCase())), findsNothing);
      await f.capture(t);
      f.locale.value = const Locale('ar');
      await t.pumpAndSettle();
      f.verify(t, 2, .82, f.strings(t).watching);
      await f.capture(t);
      expect(t.takeException(), isNull);
      debugPrint('COMPLETED_EPISODE_PRESENTATION_FRAMES reduced=$reduced hashes=${f.frames.join(",")}');
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
    });
  }

  testWidgets('saved episode fallback stays authoritative without optional marks repository', (t) async {
    final f = _Fixture(marksMissing: true);
    await f.mount(t, reduced: true);
    f.verify(t, 1, 1, f.strings(t).watched);
    f.verify(t, 3, null, f.strings(t).lastWatched);
    f.verify(t, 5, null, null);
    await f.publish(t, 3, 999);
    f.verify(t, 1, 1, f.strings(t).watched);
    f.storage.progress[f.rows.first.episode!.url] = (45, 100);
    f.mode.value = (selecting: false, version: 1);
    await t.pumpAndSettle();
    f.verify(t, 1, .45, f.strings(t).watching);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump();
  });
}
