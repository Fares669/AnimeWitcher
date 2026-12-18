part of 'next_episode_overlay_focus_test.dart';

// Route through real Up Next, player controls and local source chooser. The
// source is synthetic; no provider lookup or actual media playback is needed.
class _NextJourney extends _Playback {
  late Episode target = episode;

  final dismissed = <String>[];
  final selected = <String>[];

  @override
  Episode get nextEpisode => target;

  PlayerState get current => state;

  void present({
    int number = 2,
    int season = 1,
    String? name,
    String? heading,
    bool finalEpisode = false,
    String? description,
    int? seconds,
    double? score,
    String? poster,
    String? from,
  }) {
    target = Episode(
      url: 'local:story:$season:$number',
      name: name ?? 'Story chapter $number',
      episode: number,
      season: season,
    );
    state = state.copyWith(
      activeEpisodeUrl: from,
      showNextEpisodeOverlay: true,
      nextEpisodeTitle: target.name,
      nextEpisodeNumber: number,
      nextEpisodeSeason: season,
      nextEpisodeIsFinal: finalEpisode,
      nextEpisodePosterUrl: poster,
      nextEpisodeRating: score,
      nextEpisodeRuntime: seconds,
      nextEpisodeServerName: heading,
      nextEpisodeDescription: description,
    );
  }

  void updateDescription(String description) {
    state = state.copyWith(nextEpisodeDescription: description);
  }

  @override
  void dismissNextEpisodeOverlay() {
    dismissed.add(target.url);
    super.dismissNextEpisodeOverlay();
  }

  @override
  Future<void> playNextEpisode({StreamResult? selectedSource}) async {
    selected.add(target.url);
    await super.playNextEpisode(selectedSource: selectedSource);
  }
}

const _fakeSourcePicker = 'Fixture source picker';

// Real modal focus/return with a synthetic source list: no service or audio.
class _CancelSourceLauncher extends PlaybackLauncher {
  _CancelSourceLauncher(super.ref);

  int openings = 0;

  @override
  Future<StreamResult?> chooseSourceForItem(
    BuildContext context,
    MultimediaItem item,
    String episodeDataUrl, {
    Episode? episode,
  }) {
    openings++;
    return showModalBottomSheet<StreamResult>(
      context: context,
      builder: (context) => CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.pop(context),
        },
        child: TextButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context),
          child: const Text(_fakeSourcePicker),
        ),
      ),
    );
  }
}

class _Candidate {
  _Candidate(this.t);
  final WidgetTester t;
  final controller = _NextJourney();
  final dl = _LocalDownload(File('/synthetic/offline-episode.mp4'));
  final overlay = find.byType(NextEpisodeOverlay);
  final controls = find.byType(AnimeWitcherPlayerControls);
  late mk.Player player;
  late _PausedMediaKit source;

  NextEpisodeOverlay get card => t.widget<NextEpisodeOverlay>(overlay);
  Finder get close => find.descendant(
    of: overlay,
    matching: find.text(
      MaterialLocalizations.of(t.element(overlay)).closeButtonTooltip
          .toUpperCase(),
    ),
  );
  Finder get play => find.descendant(
    of: overlay,
    matching: find.text(
      AppLocalizations.of(t.element(overlay))!.playNow.toUpperCase(),
    ),
  );

  Future<void> open({
    bool tv = false,
    bool autoplay = true,
    PlaybackLauncher Function(Ref)? chooseSource,
  }) async {
    _wide(t);
    _mockVolume(t);
    source = _PausedMediaKit(playing: autoplay);
    player = mk.Player(platformPlayer: source);
    addTearDown(player.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          deviceProfileProvider.overrideWithValue(
            AsyncData(DeviceProfile(isTv: tv)),
          ),
          playerControllerProvider.overrideWith(() => controller),
          playerSettingsProvider.overrideWith(_Settings.new),
          downloadedFilesProvider.overrideWith(() => dl),
          if (chooseSource != null)
            playbackLauncherProvider.overrideWith(chooseSource),
        ],
        child: _app(
          PlayerLtr(
            child: AnimeWitcherPlayerControls(
              player: player,
              platformService: PlayerPlatformService(nativePip: false),
              onBackPointer: () {},
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> start({bool tv = false}) async {
    await open(tv: tv);
    controller.present();
    await t.pump();
    await wait(500);
    expect(overlay, findsOneWidget);
  }

  Future<void> wait(int ms) async {
    await t.pump(Duration(milliseconds: ms));
    await t.pump();
    await t.pump();
  }

  Future<void> expectTransition(int ms) async {
    await wait(ms - 1);
    expect(dl.lookups, isEmpty);
    await wait(1);
    await t.pumpAndSettle();
    expect(dl.lookups, [controller.target.url]);
    expect(controller.selected, [controller.target.url]);
    expect(controller.played.single?.url, dl.file.uri.toString());
  }

  Future<void> finish() async {
    await t.pumpWidget(const SizedBox.shrink());
    expect(t.takeException(), isNull);
  }
}

void _registerNextContinuity() {
  testWidgets('keyboard Play Now focus returns after a canceled source sheet', (
    t,
  ) async {
    final x = _Candidate(t);
    late _CancelSourceLauncher launcher;
    await x.open(
      autoplay: false,
      chooseSource: (ref) => launcher = _CancelSourceLauncher(ref),
    );
    x.controller.present();
    await t.pumpAndSettle();
    final origin = Focus.of(t.element(x.play));
    origin.requestFocus();
    await t.pump();
    expect(origin.hasPrimaryFocus, isTrue);

    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(find.text(_fakeSourcePicker), findsOneWidget);
    expect(launcher.openings, 1);
    expect(origin.hasPrimaryFocus, isFalse);

    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.text(_fakeSourcePicker), findsNothing);
    expect(x.play.hitTestable(), findsOneWidget);
    expect(origin.hasPrimaryFocus, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(launcher.openings, 2);
    expect(x.controller.played, isEmpty);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    await x.finish();
  });

  testWidgets(
    'P301 replacement with no description never shows the old episode synopsis',
    (t) async {
      final x = _Candidate(t);
      await x.open();
      x.controller.present(description: 'Previous spoiler');
      await t.pump();
      expect(find.text('Previous spoiler'), findsOneWidget);
      x.controller.present(number: 3);
      await t.pump();
      expect(find.text('Previous spoiler'), findsNothing);
      expect(x.card.nextEpisodeNumber, 3);
      await x.finish();
    },
  );
  testWidgets(
    'P302 missing episode runtime does not inherit an hour-long special duration',
    (t) async {
      final x = _Candidate(t);
      await x.open();
      x.controller.present(seconds: 4800);
      await t.pump();
      expect(x.card.nextEpisodeRuntime, 4800);
      x.controller.dismissNextEpisodeOverlay();
      await t.pump();
      x.controller.present(number: 3);
      await t.pump();
      expect(x.card.nextEpisodeRuntime, isNull);
      expect(find.textContaining('1h 20m'), findsNothing);
      await x.finish();
    },
  );
  testWidgets(
    'P303 new unrated season does not advertise a rating from the previous season',
    (t) async {
      final x = _Candidate(t);
      await x.open();
      x.controller.present(score: 9.6);
      await t.pump();
      expect(x.card.nextEpisodeRating, 9.6);
      x.controller.present(season: 2);
      await t.pump();
      expect(x.card.nextEpisodeRating, isNull);
      expect(find.textContaining('9.6'), findsNothing);
      await x.finish();
    },
  );
  testWidgets(
    'P304 missing special label cannot inherit a prior final episode name',
    (t) async {
      final x = _Candidate(t);
      await x.open();
      x.controller.present(
        heading: 'حلقة 12 والأخيرة',
        number: 12,
        finalEpisode: true,
      );
      await t.pump();
      x.controller.present(name: 'الحلقة الخاصة', number: 0);
      await t.pump();
      expect(x.card.nextEpisodeServerName, isNull);
      expect(find.textContaining('والأخيرة'), findsNothing);
      expect(x.card.nextEpisodeIsFinal, isFalse);
      await x.finish();
    },
  );
  testWidgets(
    'P305 dismissed prompt drops its image reference before another frame can decode it',
    (t) async {
      final x = _Candidate(t);
      await x.open();
      // Never pump with a URL: the synthetic sentinel should disappear first.
      x.controller.present(poster: 'local:not-an-image');
      x.controller.dismissNextEpisodeOverlay();
      expect(x.controller.current.nextEpisodePosterUrl, isNull);
      await t.pump();
      expect(x.overlay, findsNothing);
      await x.finish();
    },
  );
  testWidgets(
    'P306 editing one field within a prompt retains the rest of its metadata',
    (t) async {
      final x = _Candidate(t);
      await x.open();
      x.controller.present(score: 8.7, seconds: 1420, description: 'Before');
      await t.pump();
      x.controller.updateDescription('After');
      await t.pump();
      expect(x.card.nextEpisodeDescription, 'After');
      expect(x.card.nextEpisodeRating, 8.7);
      expect(x.card.nextEpisodeRuntime, 1420);
      await x.finish();
    },
  );
  testWidgets(
    'P307 replacement at fourteen seconds does not inherit an imminent autoplay',
    (t) async {
      final x = _Candidate(t);
      await x.start();
      await x.wait(13500);
      x.controller.present(number: 3);
      await t.pump();
      expect(x.card.nextEpisodeNumber, 3);
      await x.expectTransition(15000);
      await x.finish();
    },
  );
  testWidgets('P308 same display number in another season is a new choice', (
    t,
  ) async {
    final x = _Candidate(t);
    await x.start();
    await x.wait(6800);
    x.controller.present(season: 2);
    await t.pump();
    expect(x.card.nextEpisodeSeason, 2);
    await x.expectTransition(15000);
    await x.finish();
  });
  testWidgets('P309 retitling a numbered episode is not a new countdown', (
    t,
  ) async {
    final x = _Candidate(t);
    await x.start();
    await x.wait(9500);
    x.controller.present(name: 'A corrected label', score: 6.4);
    await t.pump();
    expect(x.card.nextEpisodeTitle, 'A corrected label');
    await x.expectTransition(5000);
    await x.finish();
  });
  testWidgets(
    'P310 alternate numberless specials do not share the previous countdown',
    (t) async {
      final x = _Candidate(t);
      await x.open();
      x.controller.present(number: 0, name: 'الفيلم الأول');
      await t.pump();
      await x.wait(10100);
      x.controller.present(number: 0, name: 'الفيلم الثاني');
      await t.pump();
      await x.expectTransition(15000);
      await x.finish();
    },
  );
  testWidgets('P311 close animation cannot dismiss a replacement episode', (
    t,
  ) async {
    final x = _Candidate(t);
    await x.start();
    await t.tap(x.close);
    await x.wait(120);
    x.controller.present(number: 4);
    await t.pump();
    await x.wait(650);
    expect(x.controller.dismissed, isEmpty);
    expect(x.card.nextEpisodeNumber, 4);
    await t.tap(x.play);
    await t.pumpAndSettle();
    expect(x.controller.selected, ['local:story:1:4']);
    await x.finish();
  });
  testWidgets(
    'P312 an underlying episode change gets a fresh decision window',
    (t) async {
      final x = _Candidate(t);
      await x.open();
      x.controller.present(from: 'local:source:A');
      await t.pump();
      await x.wait(12000);
      x.controller.present(from: 'local:source:B');
      await t.pump();
      await x.expectTransition(15000);
      await x.finish();
    },
  );
  testWidgets(
    'P313 new episode while the settings panel is open cannot spend the old budget',
    (t) async {
      final x = _Candidate(t);
      await x.start();
      await x.wait(9600);
      final chrome = t.state<AnimeWitcherPlayerControlsState>(x.controls);
      chrome.toggleSettingsPanel();
      await t.pump();
      x.controller.present(number: 3);
      await t.pump();
      await x.wait(18200);
      expect(x.dl.lookups, isEmpty);
      expect(chrome.closeSettingsPanel(), isTrue);
      await t.pump();
      await x.expectTransition(15000);
      await x.finish();
    },
  );
  testWidgets(
    'P314 obscuring the player with a route preserves the remaining decision time',
    (t) async {
      final x = _Candidate(t);
      await x.start();
      await x.wait(6000);
      final route = Navigator.of(t.element(x.controls));
      final failure = showDialog<void>(
        context: t.element(x.controls),
        builder: (_) => const AlertDialog(title: Text('Offline test')),
      );
      await t.pump();
      await x.wait(19200);
      expect(x.dl.lookups, isEmpty);
      route.pop();
      await t.pump();
      await x.wait(600);
      await failure;
      await x.expectTransition(7900);
      await x.finish();
    },
  );
  testWidgets(
    'P315 app inactivity suspends pending autoplay without a bonus restart',
    (t) async {
      final x = _Candidate(t);
      await x.start();
      await x.wait(7100);
      addTearDown(
        () =>
            t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
      );
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await x.wait(16000);
      expect(x.dl.lookups, isEmpty);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await x.expectTransition(7400);
      await x.finish();
    },
  );
  testWidgets(
    'P316 pressing Close at the deadline takes precedence over autoplay',
    (t) async {
      final x = _Candidate(t);
      await x.start();
      await x.wait(14300);
      final touch = await t.startGesture(t.getCenter(x.close));
      await x.wait(400);
      await touch.up();
      await t.pumpAndSettle();
      expect(x.dl.lookups, isEmpty);
      expect(x.controller.dismissed, ['local:story:1:2']);
      await x.finish();
    },
  );
  testWidgets('P317 a canceled pointer returns only the remaining time', (
    t,
  ) async {
    final x = _Candidate(t);
    await x.start();
    await x.wait(6500);
    final touch = await t.startGesture(t.getCenter(x.play));
    await x.wait(16000);
    await touch.cancel();
    await t.pump();
    expect(x.dl.lookups, isEmpty);
    await x.expectTransition(8000);
    await x.finish();
  });
  testWidgets(
    'P318 holding remote focus on Cancel must never open media underneath it',
    (t) async {
      final x = _Candidate(t);
      await x.start(tv: true);
      final cancel = _focus('next_ep_cancel', of: x.overlay);
      cancel.requestFocus();
      await t.pumpAndSettle();
      expect(cancel.hasPrimaryFocus, isTrue);
      await x.wait(18000);
      expect(x.dl.lookups, isEmpty);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(x.overlay, findsNothing);
      await x.finish();
    },
  );
  testWidgets(
    'P319 the play gesture still targets a single local episode at timeout',
    (t) async {
      final x = _Candidate(t);
      await x.start();
      await x.wait(14300);
      final touch = await t.startGesture(t.getCenter(x.play));
      await x.wait(350);
      final premature = x.dl.lookups.length;
      await touch.up();
      await t.pumpAndSettle();
      expect(premature, 0);
      expect(x.dl.lookups, ['local:story:1:2']);
      expect(x.controller.played, hasLength(1));
      await x.finish();
    },
  );
  testWidgets(
    'P320 a source chooser covered by inactive state cannot restart early on app resume',
    (t) async {
      final x = _Candidate(t);
      await x.start();
      await x.wait(12800);
      final chrome = t.state<AnimeWitcherPlayerControlsState>(x.controls);
      chrome.toggleSettingsPanel();
      await t.pump();
      addTearDown(
        () =>
            t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
      );
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await x.wait(10000);
      expect(chrome.closeSettingsPanel(), isTrue);
      await t.pump();
      await x.wait(4600);
      expect(x.dl.lookups, isEmpty);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await x.expectTransition(1700);
      await x.finish();
    },
  );
}
