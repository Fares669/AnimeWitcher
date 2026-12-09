import 'dart:collection';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/player_gesture_handler.dart';
import 'package:animewitcher/features/player/presentation/player_platform_service.dart';
import 'package:animewitcher/features/player/presentation/widgets/animewitcher_player_controls.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_osd_overlay.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as mk;

class _LocalMediaKit extends mk.PlatformPlayer {
  _LocalMediaKit() : super(configuration: const mk.PlayerConfiguration()) {
    state = state.copyWith(
      playing: true,
      position: const Duration(minutes: 3),
      duration: const Duration(minutes: 24),
    );
  }
}

class _Settings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();
}

class _CountingEpisodes extends ListBase<Episode> {
  _CountingEpisodes(this.source);
  final List<Episode> source;
  int reads = 0;

  @override
  int get length => source.length;

  @override
  set length(int value) =>
      throw UnsupportedError('Episode snapshot is read only');

  @override
  Episode operator [](int index) {
    reads++;
    return source[index];
  }

  @override
  void operator []=(int index, Episode value) =>
      throw UnsupportedError('Episode snapshot is read only');
}

class _Show extends MultimediaItem {
  _Show(this.episodes)
    : super(
        title: 'Offline navigation fixture',
        url: 'https://player.test/show',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
      );

  @override
  final List<Episode> episodes;
}

class _CountedHeading extends Episode {
  _CountedHeading(int number, this.rawName)
    : super(
        name: rawName,
        url: 'https://player.test/episode/$number',
        episode: number,
      );

  final String rawName;
  int reads = 0;

  @override
  String get name {
    reads++;
    return rawName;
  }
}

class _Controller extends PlayerController {
  _Controller(this.item, this.episode);

  MultimediaItem item;
  Episode episode;

  @override
  PlayerState build() => PlayerState(
    activeEpisodeUrl: episode.url,
    episodes: item.episodes!,
    isSeekable: true,
    uiPhase: const PlaybackUiPhase(kind: PlaybackUiPhaseKind.idle),
  );

  @override
  bool get isSeries => true;

  @override
  MultimediaItem get multimediaItem => item;

  @override
  Episode get currentEpisode => episode;

  @override
  String get currentEpisodeUrl => episode.url;

  @override
  Future<double> getVolumeLevel() async => 0.25;

  void reportTitle(String title) => state = state.copyWith(playerTitle: title);

  void changeEpisode(Episode next) {
    episode = next;
    state = state.copyWith(activeEpisodeUrl: next.url);
  }

  void replaceCatalog(List<Episode> next) {
    item = _Show(next);
    state = state.copyWith(episodes: next);
  }
}

void main() {
  testWidgets('chrome refreshes reuse an unchanged episode navigation lookup', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger = tester.binding.defaultBinaryMessenger;
    for (final channel in const [
      MethodChannel('com.yosemiteyss.flutter_volume_controller/method'),
      MethodChannel('com.yosemiteyss.flutter_volume_controller/event'),
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    final heading = _CountedHeading(998, 'A story begins');
    final rows = [
      for (var i = 1; i <= 1200; i++)
        if (i == heading.episode)
          heading
        else
          Episode(
            name: 'Episode $i',
            url: 'https://player.test/episode/$i',
            episode: i,
          ),
    ];
    final episodes = _CountingEpisodes(rows);
    final controller = _Controller(_Show(episodes), heading);
    var headingReads = -1;
    var osdReplacements = 0;
    final player = mk.Player(platformPlayer: _LocalMediaKit());
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            deviceProfileProvider.overrideWithValue(
              const AsyncData(DeviceProfile(isTv: false)),
            ),
            playerControllerProvider.overrideWith(() => controller),
            playerSettingsProvider.overrideWith(_Settings.new),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: PlayerLtr(
                child: AnimeWitcherPlayerControls(
                  player: player,
                  platformService: PlayerPlatformService(nativePip: false),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final controls = find.byType(AnimeWitcherPlayerControls);
      tester.state<AnimeWitcherPlayerControlsState>(controls).showControls();
      await tester.pumpAndSettle();
      expect(episodes.reads, greaterThan(900));
      expect(find.textContaining('A story begins'), findsOneWidget);
      final overlay = find.byType(PlayerOSDVolumeOverlay);
      var previousOSD = tester.widget<PlayerOSDVolumeOverlay>(overlay);
      final previousHeadingReads = heading.reads;
      var previous = episodes.reads;
      for (var index = 0; index < 20; index++) {
        controller.reportTitle('Synthetic title $index');
        await tester.pump();
        final currentOSD = tester.widget<PlayerOSDVolumeOverlay>(overlay);
        if (!identical(currentOSD, previousOSD)) osdReplacements++;
        previousOSD = currentOSD;
      }
      headingReads = heading.reads - previousHeadingReads;
      debugPrint('PLAYBACK0908_OSD_REPLACEMENTS $osdReplacements');
      debugPrint('PLAYBACK0909_HEADING_READS $headingReads');
      expect(find.text('Synthetic title 19'), findsOneWidget);
      expect(find.textContaining('A story begins'), findsOneWidget);
      final gesture = ProviderScope.containerOf(tester.element(controls))
          .read(playerGestureHandlerProvider.notifier);
      gesture.showToast('Real overlay update', Icons.settings);
      await tester.pump();
      expect(find.text('Real overlay update'), findsOneWidget);
      gesture.dismissOSD();
      await tester.pump();
      expect(find.text('Real overlay update'), findsNothing);

      final revised = _CountedHeading(998, 'A revised story');
      controller.changeEpisode(revised);
      controller.reportTitle('Retaining the same url');
      await tester.pump();
      expect(find.textContaining('A story begins'), findsNothing);
      expect(find.textContaining('A revised story'), findsOneWidget);
      expect(revised.reads, greaterThan(0));
      final total = episodes.reads - previous;
      debugPrint('METRIC playback_chrome_episode_reads=$total');
      expect(total, 0);

      previous = episodes.reads;
      controller.changeEpisode(rows[599]);
      await tester.pump();
      expect(episodes.reads - previous, greaterThan(500));

      final replacement = _CountingEpisodes([...rows]);
      controller.replaceCatalog(replacement);
      await tester.pump();
      expect(replacement.reads, greaterThan(500));
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    }
    expect(tester.takeException(), isNull);
    expect((osdReplacements, headingReads), (0, 0));
  });
}
