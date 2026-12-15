import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/item_provider_resolution.dart';
import 'package:animewitcher/core/storage/episode_watch_repository.dart';
import 'package:animewitcher/core/storage/history_repository.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_side_panel.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'player_ui_fonts.dart';

class _Player extends PlayerController {
  _Player(this.active);
  final Episode active;
  final startedEpisodes = <(Episode, StreamResult?)>[];
  @override
  PlayerState build() => PlayerState(activeEpisodeUrl: active.url);
  @override
  Future<void> loadEpisode(
    Episode episode, {
    StreamResult? selectedSource,
  }) async {
    startedEpisodes.add((episode, selectedSource));
  }
}

class _Settings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();
}

class _Details extends DetailsController {
  @override
  DetailsState build(String itemUrl) => const DetailsState();
}

class _Downloads extends DownloadsNotifier {
  @override
  Future<List<DownloadItem>> build() async => const [];
}

class _History extends Fake implements HistoryRepository {
  @override
  ({int position, int duration}) getEpisodeTimeline(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => (position: episode == 1 ? 25 : 0, duration: 100);
}

class _Watched extends Fake implements EpisodeWatchRepository {
  @override
  bool isWatched(String mainUrl, Episode episode) => false;
  @override
  bool isWatchedFor(MultimediaItem item, Episode episode) => false;
}

/// Three real 4x4, 2fps YUV420 frames, generated only in the system temp
/// directory. This fixture verifies player source handoff, not hardware decode.
Future<List<File>> _twoTinyClips(WidgetTester t) async {
  final dir = await t.runAsync(
    () => Directory.systemTemp.createTemp('aw-offline-ui-'),
  );
  final directory = dir!;
  addTearDown(() => directory.delete(recursive: true));
  final clips = <File>[];
  for (var n = 2; n <= 3; n++) {
    final bytes = ascii
        .encode('YUV4MPEG2 W4 H4 F2:1 Ip A1:1 C420jpeg\n')
        .toList();
    for (var f = 0; f < 3; f++) {
      bytes.addAll(ascii.encode('FRAME\n'));
      bytes.addAll(List.filled(16, 24 * n + 16 * f));
      bytes.addAll(List.filled(8, 128));
    }
    final file = File('${directory.path}/episode-$n.y4m');
    await t.runAsync(() => file.writeAsBytes(bytes));
    clips.add(file);
  }
  return clips;
}

class _PendingFiles extends DownloadedFiles {
  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {}
  final requests = <Episode, Completer<File?>>{};
  int onlineProviderReads = 0;
  @override
  Future<File?> resolveFile(
    MultimediaItem item, {
    Episode? episode,
    String? logicalId,
  }) {
    return (requests[episode!] = Completer<File?>()).future;
  }
}

Future<(_Player, _PendingFiles, List<Episode>)> _openOfflineDrawerRoute(
  WidgetTester t, {
  Size size = const Size(760, 420),
  double scale = 1.4,
  Locale locale = const Locale('ar'),
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  const font = 'Readex Pro';
  await loadPlayerUiFonts(t);
  final eps = [
    for (var i = 1; i <= 3; i++)
      Episode(
        name: ['الرحلة الأولى', 'وصول القطار', 'الوجهة التالية'][i - 1],
        url: 'offline:$i',
        season: 1,
        episode: i,
        dubStatus: DubStatus.subbed,
        isFiller: i == 1,
      ),
  ];
  final show = MultimediaItem(
        title: 'المسلسل المحفوظ',
        url: 'local-ui200',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
        episodes: eps,
      ),
      files = _PendingFiles(),
      player = _Player(eps.first);
  final container = ProviderContainer(
    overrides: [
      playerControllerProvider.overrideWith(() => player),
      playerSettingsProvider.overrideWith(_Settings.new),
      detailsControllerProvider(detailsControllerKey(show))
          .overrideWith(_Details.new),
      downloadsProvider.overrideWith(_Downloads.new),
      itemSourceProvider(show.provider).overrideWith((_) {
        files.onlineProviderReads++;
        throw StateError(
          'A downloaded episode must not discover online sources',
        );
      }),
      downloadedFilesProvider.overrideWith(() => files),
      historyRepositoryProvider.overrideWithValue(_History()),
      episodeWatchRepositoryProvider.overrideWithValue(_Watched()),
    ],
  );
  addTearDown(container.dispose);
  const openRoute = Key('open-local-player'), listKey = Key('open-local-list');
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme: ThemeData(fontFamily: font, brightness: Brightness.dark),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: RepaintBoundary(
            key: const Key('player-route-frame'),
            child: child!,
          ),
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              key: openRoute,
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (context) {
                    var visible = true;
                    return StatefulBuilder(
                      builder: (context, set) => Scaffold(
                        body: Directionality(
                          textDirection: TextDirection.ltr,
                          child: Stack(
                            children: [
                              Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton(
                                  key: listKey,
                                  onPressed: () => set(() => visible = true),
                                  child: const Text('قائمة الحلقات'),
                                ),
                              ),
                              PlayerSidePanel(
                                isVisible: visible,
                                onDismiss: () => set(() => visible = false),
                                child: PlayerEpisodesPanel(
                                  item: show,
                                  isVisible: visible,
                                  onClose: () => set(() => visible = false),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              child: const Text('مشاهدة'),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.byKey(openRoute));
  await t.pumpAndSettle();
  return (player, files, eps);
}

Future<void> exerciseLatestOfflineEpisode(WidgetTester t) async {
  final (player, files, eps) = await _openOfflineDrawerRoute(t);
  await t.ensureVisible(find.text(eps[1].name));
  await t.pumpAndSettle();
  await t.tap(find.text(eps[1].name).hitTestable());
  await t.pumpAndSettle();
  await t.tap(find.byKey(const Key('open-local-list')));
  await t.pumpAndSettle();
  await t.ensureVisible(find.text(eps[2].name));
  await t.pumpAndSettle();
  await t.tap(find.text(eps[2].name).hitTestable());
  await t.pumpAndSettle();
  expect(files.requests.keys.toList(), [eps[1], eps[2]]);
  final clips = await _twoTinyClips(t);
  files.requests[eps[2]]!.complete(clips[1]);
  await t.pumpAndSettle();
  files.requests[eps[1]]!.complete(clips[0]);
  await t.pumpAndSettle();
  debugPrint(
    'ROUND183 playback selections=${player.startedEpisodes.map((s) => s.$1.url).join(',')}',
  );
  expect(player.startedEpisodes.map((s) => s.$1.url), [eps[2].url]);
  expect(files.onlineProviderReads, 0);
  expect(player.startedEpisodes.single.$2?.source, 'محلي');
  expect(player.startedEpisodes.single.$2?.url, endsWith('episode-3.y4m'));
}

Future<void> exerciseLeavePendingOfflineEpisode(WidgetTester t) async {
  final (player, files, eps) = await _openOfflineDrawerRoute(t);
  await t.ensureVisible(find.text(eps[1].name));
  await t.pumpAndSettle();
  await t.tap(find.text(eps[1].name).hitTestable());
  await t.pumpAndSettle();
  await t.binding.handlePopRoute();
  await t.pump(const Duration(milliseconds: 35));
  expect(
    find.byKey(const Key('open-local-list'), skipOffstage: false),
    findsOneWidget,
    reason: 'player is still mounted during its pop animation',
  );
  final clips = await _twoTinyClips(t);
  files.requests[eps[1]]!.complete(clips[0]);
  await t.pumpAndSettle();
  expect(player.startedEpisodes, isEmpty);
  expect(files.onlineProviderReads, 0);
  expect(
    find.byKey(const Key('open-local-player')).hitTestable(),
    findsOneWidget,
  );
  expect(t.takeException(), isNull);
}

void registerOfflineDrawerLayoutTests() {
  testWidgets(
    '177 narrow drawer keeps episode identity legible alongside both classification badges',
    (t) async {
      await _openOfflineDrawerRoute(t, size: const Size(320, 680), scale: 2);
      expect(t.takeException(), isNull);
      final label = find.text('حلقة 1');
      expect(label, findsOneWidget);
      final p = t.renderObject<RenderParagraph>(label);
      debugPrint(
        'ROUND177 identity width=${p.size.width} truncated=${p.didExceedMaxLines}',
      );
      expect(p.didExceedMaxLines, isFalse);
      expect(find.text('فلر'), findsOneWidget);
      expect(find.text('ترجمة'), findsWidgets);
    },
  );
  testWidgets(
    '178 playlist Close has a finger-sized target and preserves playback selection',
    (t) async {
      final (player, files, _) = await _openOfflineDrawerRoute(t);
      final panel = find.byType(PlayerEpisodesPanel);
      final tooltip = MaterialLocalizations.of(t.element(panel))
          .closeButtonTooltip;
      final close = find.byTooltip(tooltip);
      debugPrint('ROUND178 close target=${t.getSize(close)}');
      expect(t.getSize(close).shortestSide, greaterThanOrEqualTo(48));
      await t.tap(close);
      await t.pumpAndSettle();
      expect(
        find.byKey(const Key('open-local-list')).hitTestable(),
        findsOneWidget,
      );
      expect((files.requests.length, player.startedEpisodes.length), (0, 0));
    },
  );
  for (final (locale, title) in const [
    (Locale('ar'), 'الحلقات'),
    (Locale('en'), 'Episodes'),
  ]) {
    testWidgets('${locale.languageCode} 175% drawer stays legible and usable', (
      t,
    ) async {
      final (player, files, episodes) = await _openOfflineDrawerRoute(
        t,
        size: const Size(375, 620),
        scale: 1.75,
        locale: locale,
      );
      final panel = find.byType(PlayerEpisodesPanel);
      final panelBounds = t.getRect(panel);
      final heading = find.text(title).hitTestable();
      final episodeName = find.text(episodes.first.name).hitTestable();
      final close = find
          .byTooltip(
            MaterialLocalizations.of(t.element(panel)).closeButtonTooltip,
          )
          .hitTestable();

      expect(panelBounds, const Rect.fromLTRB(48, 0, 375, 620));
      expect(heading, findsOneWidget);
      expect(episodeName, findsOneWidget);
      for (final label in [heading, episodeName]) {
        expect(
          t.renderObject<RenderParagraph>(label).didExceedMaxLines,
          isFalse,
        );
        final labelBounds = t.getRect(label);
        expect(labelBounds.left, greaterThanOrEqualTo(panelBounds.left));
        expect(labelBounds.right, lessThanOrEqualTo(panelBounds.right));
      }
      expect(close, findsOneWidget);
      expect(t.getSize(close).shortestSide, greaterThanOrEqualTo(48));
      expect(
        t.getRect(close).right,
        lessThanOrEqualTo(t.getRect(heading).left),
      );
      expect(t.getRect(heading).bottom, lessThan(t.getRect(episodeName).top));

      await t.tap(close);
      await t.pumpAndSettle();
      expect(
        find.byKey(const Key('open-local-list')).hitTestable(),
        findsOneWidget,
      );
      expect(files.requests, isEmpty);
      expect(player.startedEpisodes, isEmpty);
      expect(t.takeException(), isNull);
    });
  }
  testWidgets('Arabic large-type offline episode drawer golden', (t) async {
    await _openOfflineDrawerRoute(t, size: const Size(375, 620), scale: 1.75);
    // Flutter's Linux x64 and arm64 rasterizers differ by up to 2 RGB levels
    // in the two outermost columns of the decorative right border. The rest
    // of the frame is identical. Keep a strict full-frame reference for each.
    final golden = Abi.current() == Abi.linuxX64
        ? 'goldens/offline_drawer_ar_175_linux_x64.png'
        : 'goldens/offline_drawer_ar_175.png';
    await expectLater(
      find.byKey(const Key('player-route-frame')),
      matchesGoldenFile(golden),
    );
    expect(t.takeException(), isNull);
  }, skip: !Platform.isLinux);
}
