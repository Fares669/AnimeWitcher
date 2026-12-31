import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/download_launcher.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_card.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/history_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/semantics.dart' show SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('EPISODE_CARD_FOCUS_BASELINE');
const _surface = ValueKey('episode-focus-work-surface');

class _Storage extends MemoryStorageService {
  List<Map<String, dynamic>> rows = const [];
  final progress = <String, (int, int)>{};

  @override
  List<Map<String, dynamic>> getWatchHistory() => rows;

  @override
  int getEpisodePosition(String url, {String? mainUrl, int? season, int? episode}) =>
      progress[url]?.$1 ?? 0;

  @override
  int getEpisodeDuration(String url, {String? mainUrl, int? season, int? episode}) =>
      progress[url]?.$2 ?? 0;
}

class _History extends WatchHistory {
  @override
  List<HistoryItem> build() => const [];
}

class _Files extends DownloadedFiles {
  int checks = 0;

  @override
  Map<String, File?> build() => {};

  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {
    checks++;
  }

  void publish(String key, File? file) => state = {...state, key: file};
}

class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const [];
}

class _Details extends DetailsController {
  final plays = <(MultimediaItem, Episode?, String?)>[];

  @override
  DetailsState build(String itemUrl) => const DetailsState();

  @override
  Future<void> handlePlayPress(BuildContext context, MultimediaItem details, {
    Episode? specificEpisode,
    String? overrideUrl,
  }) async {
    plays.add((details, specificEpisode, overrideUrl));
  }
}

class _Launcher extends DownloadLauncher {
  _Launcher(super.ref);
  final launches = <(MultimediaItem, String?, Episode?)>[];

  @override
  Future<void> launch(BuildContext context, MultimediaItem item, {
    String? episodeUrl, Episode? episode,
  }) async {
    launches.add((item, episodeUrl, episode));
  }
}

class _VirtualEpisode extends Episode {
  _VirtualEpisode() : super(name: 'Live episode', url: 'episode://live', episode: 1);
  String summary = 'Before focus';
  @override
  String get description => summary;
}

class _Fixture {
  _Fixture(this.language, this.episodes);
  final String language;
  final List<Episode> episodes;
  final storage = _Storage();
  final files = _Files();
  final details = _Details();
  final scroll = ScrollController();
  final frames = <String>[];
  final geometry = <String>[];
  final focusEdges = <String>[];
  late final ProviderContainer container;
  late final _Launcher launcher;
  late final item = MultimediaItem(
    title: 'TV episode catalogue',
    url: 'show://focus-catalogue',
    posterUrl: '',
    contentType: MultimediaContentType.anime,
    provider: 'fixture.extension',
    episodes: episodes,
  );

  Finder row(int index) => find.byKey(ValueKey(episodes[index].url));
  Finder inRow(int index, Finder matching) => find.descendant(of: row(index), matching: matching);
  Finder title(int index) => inRow(index, find.text(episodes[index].name));
  Finder chrome(int index) => inRow(index, find.byWidgetPredicate((w) => w is AnimatedContainer && w.clipBehavior == Clip.antiAlias));
  FocusNode body(WidgetTester t, int index) => t.widget<Focus>(inRow(index, find.byWidgetPredicate((w) => w is Focus && w.focusNode?.debugLabel == 'ep_body'))).focusNode!;

  BoxDecoration decoration(WidgetTester t, int index) => t.widget<AnimatedContainer>(chrome(index)).decoration! as BoxDecoration;

  Future<void> mount(WidgetTester t) async {
    final platform = debugDefaultTargetPlatformOverride;
    final highlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1280, 720);
    container = ProviderContainer(overrides: [
      storageServiceProvider.overrideWithValue(storage),
      downloadedFilesProvider.overrideWith(() => files),
      downloadsProvider.overrideWith(_Downloads.new),
      watchHistoryProvider.overrideWith(_History.new),
      detailsControllerProvider.overrideWith2((_) => details),
      logicalDownloadStoreV2Provider.overrideWithValue(InMemoryLogicalDownloadStoreV2()),
      downloadLauncherProvider.overrideWith((ref) => launcher = _Launcher(ref)),
    ]);
    addTearDown(() {
      scroll.dispose();
      container.dispose();
      t.view.reset();
      debugDefaultTargetPlatformOverride = platform;
      FocusManager.instance.highlightStrategy = highlight;
    });
    await t.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: Locale(language),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.android),
        builder: (context, child) => RepaintBoundary(
          key: _surface,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(navigationMode: NavigationMode.directional),
            child: child!,
          ),
        ),
        home: Scaffold(body: SingleChildScrollView(
          controller: scroll,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 80),
            child: Column(children: [
              const SizedBox(height: 130),
              for (final episode in episodes) Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: EpisodeCard(
                  key: ValueKey(episode.url),
                  episode: episode,
                  parentItem: item,
                ),
              ),
              const SizedBox(height: 130),
            ]),
          ),
        )),
      ),
    ));
    await t.pumpAndSettle();
    expect(find.byType(EpisodeCard), findsNWidgets(episodes.length));
    expect(find.byType(CardFlightSource), findsNWidgets(episodes.length));
    expect(Directionality.of(t.element(row(0))), language == 'ar' ? TextDirection.rtl : TextDirection.ltr);
  }

  Future<void> capture(WidgetTester t, int index) async {
    final rect = t.getRect(row(index));
    final titleRect = t.getRect(title(index));
    geometry.add('${scroll.offset.toStringAsFixed(4)}:$rect:$titleRect');
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_surface));
    frames.add((await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return sha256.convert(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes)).toString();
      } finally {
        image.dispose();
      }
    }))!);
  }

  void verifyFocus(WidgetTester t, int index, List<FocusNode> nodes) {
    final primary = Theme.of(t.element(row(index))).colorScheme.primary;
    for (var i = 0; i < episodes.length; i++) {
      expect(body(t, i), same(nodes[i]));
      expect(nodes[i].hasFocus, i == index, reason: 'focus row $i -> $index');
      final border = decoration(t, i).border! as Border;
      expect(border.top.width, i == index ? 2 : 1);
      if (i == index) {
        expect(border.top.color, primary);
        expect(decoration(t, i).color, primary.withValues(alpha: .18));
      }
    }
  }

  Future<void> settle(WidgetTester t) async {
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 16));
    await t.pumpAndSettle();
  }

  void history(int index) {
    final episode = episodes[index];
    storage.progress[episode.url] = (50, 100);
    storage.rows = [{
      'url': item.url,
      'title': item.title,
      'posterUrl': '',
      'provider': item.provider,
      'contentType': 'anime',
      'season': episode.season,
      'episode': episode.episode,
      'timestamp': 1,
    }];
    container.read(watchHistoryProvider.notifier).refresh();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final loader = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await loader.load();
    await (FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  for (final language in ['ar', 'en']) {
    testWidgets('Episode card TV focus work ($language)', (t) async {
      final semantics = t.ensureSemantics();
      try {
        final f = _Fixture(language, [
          for (var i = 0; i < 9; i++) Episode(
            name: '${language == 'ar' ? 'رحلة النجوم' : 'Journey of the stars'} $i',
            description: language == 'ar' ? 'فصل جديد من الرحلة الطويلة.' : 'A new chapter in the long journey.',
            url: 'episode://catalogue/$i', season: 1, episode: i + 1,
          ),
        ]);
        await f.mount(t);
        final nodes = [for (var i = 0; i < f.episodes.length; i++) f.body(t, i)];
        final elements = [for (var i = 0; i < f.episodes.length; i++) t.element(f.row(i))];
        final origins = [for (var i = 0; i < f.episodes.length; i++) t.renderObject(f.inRow(i, find.byType(CardFlightSource)))];
        final checks = f.files.checks;
        expect(checks, f.episodes.length);
        var index = 3;
        nodes[index].requestFocus();
        await t.pump();
        await f.settle(t);
        f.verifyFocus(t, index, nodes);
        expect(f.scroll.offset, greaterThan(0));
        await f.capture(t, index);
        final initialOffset = f.scroll.offset;
        final builds = <String>[];
        final oldHook = debugOnRebuildDirtyWidget;
        try {
          debugOnRebuildDirtyWidget = (element, once) {
            oldHook?.call(element, once);
            if (element.widget case EpisodeCard card) builds.add(card.episode.url);
          };
          // Real directional events in a column of nine mounted cards.
          // Alternate within the viewport, so no row retirement can be
          // mistaken for an avoided rebuild. Observe the actual focus edges.
          for (final delta in [1, 1, -1, -1, 1, 1, -1, -1]) {
            final previous = index;
            final beforeTitles = [for (var i = 0; i < f.episodes.length; i++) t.widget<Text>(f.title(i))];
            final before = builds.length;
            index += delta;
            await t.sendKeyEvent(delta > 0 ? LogicalKeyboardKey.arrowDown : LogicalKeyboardKey.arrowUp);
            await t.pump();
            f.verifyFocus(t, index, nodes);
            await f.capture(t, index);
            await t.pump(const Duration(milliseconds: 75));
            await f.capture(t, index);
            await f.settle(t);
            f.verifyFocus(t, index, nodes);
            await f.capture(t, index);
            final actual = builds.skip(before).toList();
            expect(actual, unorderedEquals(_stock ? [f.episodes[previous].url, f.episodes[index].url] : const <String>[]));
            f.focusEdges.add('$previous->$index');
            for (var i = 0; i < f.episodes.length; i++) {
              expect(t.element(f.row(i)), same(elements[i]));
              expect(t.renderObject(f.inRow(i, find.byType(CardFlightSource))), same(origins[i]));
              if (!_stock || (i != previous && i != index)) expect(t.widget<Text>(f.title(i)), same(beforeTitles[i]));
            }
            // Both stock and candidate center the reached body; the last row
            // can clamp but these middle rows have content above and below.
            expect(t.getRect(f.row(index)).center.dy, closeTo(360, 4));
          }
        } finally {
          debugOnRebuildDirtyWidget = oldHook;
        }
        expect(builds.length, _stock ? 16 : 0);
        expect(f.files.checks, checks);
        expect(f.scroll.offset, closeTo(initialOffset, 4));
        expect(f.details.plays, isEmpty);
        expect(f.frames.toSet().length, greaterThan(5));

        // Menu, history and download authority still update in the focused
        // row. They are not part of the focus-only work measurement.
        await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
        await f.settle(t);
        expect(f.launcher.launches.single.$1, same(f.item));
        expect(f.launcher.launches.single.$2, f.episodes[index].url);
        expect(f.launcher.launches.single.$3, same(f.episodes[index]));
        expect(nodes[index].hasFocus, isTrue);
        f.history(index);
        await f.settle(t);
        final meter = f.inRow(index, find.byType(LinearProgressIndicator));
        expect(t.widget<LinearProgressIndicator>(meter).value, .5);
        final l10n = AppLocalizations.of(t.element(f.row(index)))!;
        expect(f.inRow(index, find.text(l10n.watching.toUpperCase())), findsOneWidget);
        expect(nodes[index].hasFocus, isTrue);
        await f.capture(t, index);
        final fileKey = downloadedFileKey(f.item, episode: f.episodes[index]);
        f.files.publish(fileKey, File('/fixture/episode.mp4'));
        await f.settle(t);
        expect(f.inRow(index, find.byIcon(Icons.delete_outline_rounded)), findsOneWidget);
        expect(f.inRow(index, find.byIcon(Icons.save_alt_rounded)), findsNothing);
        await f.capture(t, index);
        f.files.publish(fileKey, null);
        await f.settle(t);
        expect(f.inRow(index, find.byIcon(Icons.save_alt_rounded)), findsOneWidget);
        await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
        await f.settle(t);
        expect(f.launcher.launches, hasLength(2));
        expect(f.launcher.launches.last.$3, same(f.episodes[index]));

        // Actual remote hold selects once (a repeated key must not replay or
        // toggle twice). A short activation in selection mode deselects;
        // the next one invokes the original show's playback action.
        nodes[index].requestFocus();
        await f.settle(t);
        await t.sendKeyDownEvent(LogicalKeyboardKey.select, platform: 'android');
        await t.sendKeyRepeatEvent(LogicalKeyboardKey.select, platform: 'android');
        await t.sendKeyRepeatEvent(LogicalKeyboardKey.select, platform: 'android');
        await t.sendKeyUpEvent(LogicalKeyboardKey.select, platform: 'android');
        await f.settle(t);
        final provider = detailsControllerProvider(f.item.url);
        expect(f.container.read(provider).selectedEpisodeKeys, {episodeSelectionKey(f.episodes[index])});
        expect(f.inRow(index, find.byIcon(Icons.check_circle_rounded)), findsOneWidget);
        // The card's outer Semantics owns selection. The nested Focus/ink
        // has its own label node; asking that Text node for selected would
        // incorrectly require an additional flag on the caption itself.
        final selectedSurface = find.ancestor(
          of: f.title(index),
          matching: find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.selected == true,
          ),
        );
        expect(selectedSurface, findsOneWidget);
        final selectedNode = t.getSemantics(selectedSurface);
        expect(selectedNode.flagsCollection.isSelected, ui.Tristate.isTrue);
        final semanticsNodes = <SemanticsNode>[];
        void collect(SemanticsNode node) {
          semanticsNodes.add(node);
          node.visitChildren((child) {
            collect(child);
            return true;
          });
        }
        collect(selectedNode);
        final titleNodes = semanticsNodes.where(
          (node) => node.getSemanticsData().label.contains(f.episodes[index].name),
        );
        expect(titleNodes, hasLength(1));
        // Bind the action to the title's semantic path, not to another
        // command that might also be exposed somewhere in the row.
        var titleActivates = false;
        for (SemanticsNode? node = titleNodes.single; node != null;) {
          if (node.getSemanticsData().hasAction(ui.SemanticsAction.tap)) {
            titleActivates = true;
            break;
          }
          if (identical(node, selectedNode)) break;
          node = node.parent;
        }
        expect(titleActivates, isTrue);
        expect(f.details.plays, isEmpty);
        await f.capture(t, index);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await f.settle(t);
        expect(f.container.read(provider).selectedEpisodeKeys, isEmpty);
        expect(f.inRow(index, find.byIcon(Icons.check_circle_rounded)), findsNothing);
        expect(selectedSurface, findsNothing);
        final downloadLabel = language == 'ar' ? 'تنزيل الحلقة' : 'Download episode';
        final downloadSemantics = f.inRow(index, find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == downloadLabel && w.properties.button == true,
        ));
        expect(downloadSemantics, findsOneWidget);
        expect(t.getSemantics(downloadSemantics).flagsCollection.isButton, isTrue);
        expect(f.details.plays, isEmpty);
        await f.capture(t, index);
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await f.settle(t);
        expect(f.details.plays, hasLength(1));
        expect(f.details.plays.single.$1, same(f.item));
        expect(f.details.plays.single.$2, same(f.episodes[index]));
        expect(f.details.plays.single.$3, isNull);
        expect(nodes[index].hasFocus, isTrue);
        expect(t.takeException(), isNull);
        await f.capture(t, index);
        // Account revision still retires the old watch state even with no
        // newly published history list, preserving the existing authority.
        f.storage.progress.clear();
        f.storage.rows = const [];
        f.container.read(accountDataRevisionProvider.notifier).bump();
        await f.settle(t);
        expect(meter, findsNothing);
        expect(f.inRow(index, find.text(l10n.watching.toUpperCase())), findsNothing);
        await f.capture(t, index);
        print('EPISODE_CARD_FOCUS_WORK language=$language edges=${f.focusEdges.join(',')} row_builds=${builds.length} file_checks=$checks frames=${f.frames.join(',')} geometry=${f.geometry.join(';')}');
        await t.pumpWidget(const SizedBox.shrink());
      } finally {
        semantics.dispose();
      }
    });
  }

  testWidgets('Virtual episode getters retain their focus refresh', (t) async {
    final virtual = _VirtualEpisode();
    final f = _Fixture('en', [virtual]);
    await f.mount(t);
    expect(find.text('Before focus'), findsOneWidget);
    virtual.summary = 'After focus';
    f.body(t, 0).requestFocus();
    await t.pumpAndSettle();
    expect(find.text('After focus'), findsOneWidget);
    expect(find.text('Before focus'), findsNothing);
    virtual.summary = 'After unfocus';
    f.body(t, 0).unfocus();
    await t.pumpAndSettle();
    expect(find.text('After unfocus'), findsOneWidget);
    expect(find.text('After focus'), findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });
}
