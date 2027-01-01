part of 'player_explicit_live_buffer_watchdog_test.dart';

// The player route retains two renderers. Deliver events through each real
// subscription, not through private controller entry points. The idle decoder
// can still report close/loading/EOF values after a source change.
void _registerEventOwnership() {
  const show = Duration(milliseconds: 410);
  const hide = Duration(milliseconds: 210);
  const spinner = PlaybackUiPhaseKind.bufferingRuntime;
  const idle = PlaybackUiPhaseKind.idle;
  const firstAudio = mk.AudioTrack('1', 'First', 'ja');
  const secondAudio = mk.AudioTrack('2', 'Second', 'ar');
  late _Fixture scene;
  late _Video view;
  late _Player media;
  late _Controller driver;
  PlaybackUiPhaseKind phase() => driver.currentState.uiPhase.kind;

  Future<void> open(
    WidgetTester t, {
    bool native = false,
    bool confirmed = true,
    bool live = false,
  }) async {
    scene = _Fixture();
    addTearDown(scene.cleanup);
    media = scene.player;
    driver = scene.controller;
    driver.interceptedSaves = 0;
    view = _Video();
    await scene.setup(_primary, explicit: live, video: view);
    expect(media.opened, [_primary]);
    if (native) {
      driver.selectNative(true);
      view.reportVod(_primary);
    }
    if (confirmed) {
      if (native) {
        view.position.report(_confirmed.inMilliseconds);
      } else {
        media.advance(_confirmed);
      }
    }
    await _settle(t);
    expect(driver.hasConfirmedPlaybackFrame, confirmed);
    if (confirmed) expect(phase(), idle);
    driver.interceptedSaves = 0;
  }

  void audioTracks() {
    media.snapshot = media.snapshot.copyWith(
      tracks: const mk.Tracks(audio: [firstAudio, secondAudio]),
    );
  }

  testWidgets('P419 standby native buffering does not arm the VOD watchdog', (
    t,
  ) async {
    await open(t, confirmed: false);
    await scene.trace.own(() async {
      view.loading.report(true);
      await t.pump();
    });
    await t.pump(const Duration(seconds: 6));
    debugPrint(
      'STANDBY_WATCHDOG armed=${scene.trace.armed} ticks=${scene.trace.ticks}',
    );
    expect(scene.trace.armed, 0);
    expect(scene.trace.ticks, 0);
  });

  testWidgets(
    'P420 native close cannot flash a busy overlay over playing media',
    (t) async {
      await open(t);
      view.loading.report(true);
      await t.pump();
      await t.pump(show);
      expect(phase(), idle);
    },
  );

  testWidgets('P421 native noise must not inflate media cache settings', (
    t,
  ) async {
    await open(t);
    for (final loading in [true, false, true, false]) {
      view.loading.report(loading);
      await t.pump();
    }
    expect(driver.currentState.isAdaptiveBufferingActive, isFalse);
  });

  testWidgets(
    'P422 standby native pause does not checkpoint the current movie',
    (t) async {
      await open(t);
      view.playbackState.report(vv.VideoControllerPlaybackState.paused);
      await t.pump();
      expect(driver.interceptedSaves, 0);
    },
  );

  testWidgets('P423 native pause cannot cancel a real pending media stall', (
    t,
  ) async {
    await open(t);
    media.buffer(true);
    view.playbackState.report(vv.VideoControllerPlaybackState.paused);
    await t.pump();
    await t.pump(show);
    expect(phase(), spinner);
  });

  testWidgets('P424 late native buffer end cannot disarm another watchdog', (
    t,
  ) async {
    await open(t);
    view.loading.report(true);
    await t.pump();
    media.buffer(true);
    view.loading.report(false);
    await t.pump();
    await t.pump(const Duration(seconds: 3));
    expect(scene.trace.ticks, 1);
  });

  testWidgets('P425 native load completion cannot mask a visible media stall', (
    t,
  ) async {
    await open(t);
    view.loading.report(true);
    await t.pump();
    media.buffer(true);
    await t.pump(show);
    expect(phase(), spinner);
    view.loading.report(false);
    await t.pump();
    await t.pump(hide);
    expect(phase(), spinner);
  });

  testWidgets(
    'P426 native completion cannot restart the active media channel',
    (t) async {
      await open(t, live: true);
      view.finishedTimes.report(1);
      await _settle(t);
      expect(media.opened, [_primary]);
      expect(phase(), idle);
    },
  );

  testWidgets(
    'P427 inactive native failure cannot exhaust media sources before first frame',
    (t) async {
      await open(t, confirmed: false);
      final before = driver.currentState.sourceAttempts.single.status;
      view.error.report('old channel closed');
      await _settle(t);
      expect(driver.currentState.sourceAttempts.single.status, before);
      expect(phase(), isNot(PlaybackUiPhaseKind.error));
      media.advance(_confirmed);
      expect(phase(), idle);
    },
  );

  testWidgets(
    'P428 old native runtime error never schedules a new media open',
    (t) async {
      await open(t);
      view.error.report('replaced renderer');
      await t.pump();
      await t.pump(const Duration(seconds: 3));
      await _settle(t);
      expect(media.opened, [_primary]);
      expect(phase(), idle);
    },
  );

  testWidgets(
    'P429 inactive native position does not reveal an unready video',
    (t) async {
      await open(t, confirmed: false);
      view.position.report(15000);
      await t.pump();
      expect(driver.hasConfirmedPlaybackFrame, isFalse);
      expect(driver.interceptedSaves, 0);
    },
  );

  testWidgets('P430 media buffering cannot cover active native playback', (
    t,
  ) async {
    await open(t, native: true);
    media.buffer(true);
    await t.pump(show);
    expect(phase(), idle);
    expect(scene.trace.armed, 0);
  });

  testWidgets(
    'P431 retired decoder failure cannot force a software retry over native startup',
    (t) async {
      await open(t, native: true, confirmed: false);
      media.errors.add('hardware decoder failure');
      await _settle(t);
      expect(media.opened, [_primary]);
      expect(driver.currentState.useExoPlayer, isTrue);
    },
  );

  testWidgets(
    'P432 stale media EOF cannot reconnect an active native channel',
    (t) async {
      await open(t, native: true, live: true);
      media.completion.add(true);
      await _settle(t);
      expect(media.opened, [_primary]);
      expect(driver.currentState.useExoPlayer, isTrue);
      expect(phase(), idle);
    },
  );

  testWidgets(
    'P433 inactive media pause does not persist a native checkpoint',
    (t) async {
      await open(t, native: true);
      media.playing.add(false);
      expect(driver.interceptedSaves, 0);
    },
  );

  testWidgets(
    'P434 media clock cannot reveal a native frame before it exists',
    (t) async {
      await open(t, native: true, confirmed: false);
      media.advance(_confirmed);
      expect(driver.hasConfirmedPlaybackFrame, isFalse);
      view.position.report(1600);
      await t.pump();
      expect(driver.hasConfirmedPlaybackFrame, isTrue);
      expect(phase(), idle);
    },
  );

  testWidgets(
    'P435 media audio errors never switch tracks on a hidden renderer',
    (t) async {
      await open(t, native: true);
      audioTracks();
      media.errors.add('error decoding audio');
      expect(media.audio, isEmpty);
    },
  );

  testWidgets(
    'P436 standby track reports cannot poison active audio failover',
    (t) async {
      await open(t, native: true);
      audioTracks();
      media.trackChanges.add(media.snapshot.track.copyWith(audio: secondAudio));
      driver.selectNative(false);
      media.errors.add('error decoding audio');
      expect(media.audio, ['2']);
    },
  );

  testWidgets('P437 native buffering retains its real debounce and recovery', (
    t,
  ) async {
    await open(t, native: true);
    view.loading.report(true);
    await t.pump();
    await t.pump(const Duration(milliseconds: 399));
    expect(phase(), idle);
    await t.pump(const Duration(milliseconds: 2));
    expect(phase(), spinner);
    view.loading.report(false);
    await t.pump();
    await t.pump(const Duration(milliseconds: 199));
    expect(phase(), spinner);
    await t.pump(const Duration(milliseconds: 2));
    expect(phase(), idle);
  });

  for (final native in [false, true]) {
    final backend = native ? 'video_view' : 'MediaKit';

    void report(bool buffering, {bool echo = false}) {
      if (!native) {
        media.buffer(buffering);
        return;
      }
      // video_view suppresses equal assignments, but a pair of changes in
      // one microtask can still notify listeners with an unchanged value.
      if (echo) view.loading.report(!buffering);
      view.loading.report(buffering);
    }

    testWidgets('$backend buffering echoes preserve debounce and cache depth', (
      t,
    ) async {
      await open(t, native: native);
      await scene.trace.own(() async {
        final watchdogs = scene.trace.armed;
        report(true);
        await t.pump();
        expect(scene.trace.armed, watchdogs + 1);
        await t.pump(const Duration(milliseconds: 200));
        report(true, echo: true);
        await t.pump();
        expect(driver.currentState.isAdaptiveBufferingActive, isFalse);

        await t.pump(const Duration(milliseconds: 199));
        expect(phase(), idle);
        await t.pump(const Duration(milliseconds: 2));
        expect(phase(), spinner);

        // Independent lifecycle resets still re-arm recovery on the same
        // continuous buffering signal, without a new overlay timer/stall.
        driver.setAppBackgrounded(true);
        driver.setAppBackgrounded(false);
        report(true, echo: true);
        await t.pump();
        expect(scene.trace.armed, watchdogs + 2);
        expect(driver.currentState.isAdaptiveBufferingActive, isFalse);

        report(false);
        await t.pump();
        await t.pump(const Duration(milliseconds: 100));
        report(false, echo: true);
        await t.pump();
        await t.pump(const Duration(milliseconds: 99));
        expect(phase(), spinner);
        await t.pump(const Duration(milliseconds: 2));
        expect(phase(), idle);

        // A genuine second depletion still activates adaptive buffering.
        report(true);
        await t.pump();
        expect(driver.currentState.isAdaptiveBufferingActive, isTrue);
        report(false);
        await t.pump();
      });
    });

    testWidgets('$backend buffering re-arms after first frame and pause', (
      t,
    ) async {
      await open(t, native: native, confirmed: false);
      report(true);
      await t.pump();
      await t.pump(show);
      expect(phase(), PlaybackUiPhaseKind.bufferingInitial);

      if (native) {
        view.position.report(_confirmed.inMilliseconds);
      } else {
        media.advance(_confirmed);
      }
      await _settle(t);
      expect(driver.hasConfirmedPlaybackFrame, isTrue);
      expect(phase(), idle);

      report(true, echo: true);
      await t.pump();
      await t.pump(show);
      expect(phase(), spinner);
      expect(driver.currentState.isAdaptiveBufferingActive, isFalse);

      if (native) {
        view.playbackState.report(vv.VideoControllerPlaybackState.paused);
      } else {
        media.playing.add(false);
      }
      await t.pump();
      expect(phase(), idle);
      if (native) {
        view.playbackState.report(vv.VideoControllerPlaybackState.playing);
      } else {
        media.playing.add(true);
      }
      report(true, echo: true);
      await t.pump();
      await t.pump(show);
      expect(phase(), spinner);
      expect(driver.currentState.isAdaptiveBufferingActive, isFalse);
      report(false);
      await t.pump();
      await t.pump(hide);
      expect(phase(), idle);
    });
  }

  testWidgets(
    'P438 an actual native pause checkpoints once and clears the loader',
    (t) async {
      await open(t, native: true);
      view.loading.report(true);
      await t.pump();
      await t.pump(show);
      expect(phase(), spinner);
      view.playbackState.report(vv.VideoControllerPlaybackState.paused);
      await t.pump();
      expect(driver.interceptedSaves, 1);
      expect(phase(), idle);
    },
  );

  testWidgets(
    'P439 inactive media timing cannot advance native progress storage',
    (t) async {
      await open(t, native: true);
      media.advance(const Duration(minutes: 1));
      expect(driver.interceptedSaves, 0);
    },
  );

  testWidgets('P440 media pause cannot hide a pending native loader', (
    t,
  ) async {
    await open(t, native: true);
    view.loading.report(true);
    await t.pump();
    media.playing.add(false);
    await t.pump(show);
    expect(phase(), spinner);
  });

  testWidgets('P441 media recovery cannot dismiss a visible native loader', (
    t,
  ) async {
    await open(t, native: true);
    view.loading.report(true);
    await t.pump();
    await t.pump(show);
    expect(phase(), spinner);
    media.buffer(false);
    await t.pump(hide);
    expect(phase(), spinner);
  });

  testWidgets('P442 media loader end and pause recover normally when active', (
    t,
  ) async {
    await open(t);
    media.buffer(true);
    await t.pump(show);
    expect(phase(), spinner);
    media.buffer(false);
    await t.pump(hide);
    expect(phase(), idle);
    media.playing.add(false);
    expect(driver.interceptedSaves, 1);
  });

  testWidgets('P443 pending old stall cannot reopen over a fresh episode', (
    t,
  ) async {
    await open(t);
    media.buffer(true);
    await scene.setup(_backup, video: view);
    media.advance(_confirmed);
    expect(phase(), idle);
    await t.pump(show);
    expect(phase(), idle);
  });

  testWidgets(
    'P444 previous movie stall cannot prime enlarged cache on the next movie',
    (t) async {
      await open(t);
      media.buffer(true);
      media.buffer(false);
      await scene.setup(_backup, video: view);
      media.advance(_confirmed);
      media.buffer(true);
      expect(driver.currentState.isAdaptiveBufferingActive, isFalse);
      media.buffer(false);
      media.buffer(true);
      expect(driver.currentState.isAdaptiveBufferingActive, isTrue);
    },
  );

  testWidgets(
    'P445 repeating init keeps just one error subscription on the same player',
    (t) async {
      await open(t);
      for (var i = 0; i < 4; i++) {
        await scene.setup(_backup, video: view);
      }
      media.errors.add('abort');
      debugPrint('REINIT_ERROR_DELIVERIES ${media.errorDeliveries}');
      expect(media.errorDeliveries, 1);
    },
  );

  testWidgets('P446 teardown after a reopen leaves no hidden error observer', (
    t,
  ) async {
    await open(t);
    await scene.setup(_backup, video: view);
    driver.disposeController(player: media);
    expect(media.errors.hasListener, isFalse);
  });

  testWidgets(
    'P447 an old player cannot fail a replacement while it is opening',
    (t) async {
      await open(t);
      final other = _Player();
      addTearDown(other.close);
      await scene.setup(_backup, video: view, engine: other);
      final before = driver.currentState.sourceAttempts.single.status;
      media.errors.add('late release of retired player');
      await _settle(t);
      expect(driver.currentState.sourceAttempts.single.status, before);
      expect(phase(), isNot(PlaybackUiPhaseKind.error));
      other.advance(_confirmed);
      expect(phase(), idle);
      driver.disposeController(player: other);
    },
  );

  testWidgets(
    'P448 native close error during a quality change cannot revert the selected media source',
    (t) async {
      await open(t, native: true, confirmed: false);
      media.onNextOpen = () => view.error.report('old surface closed');
      final switched = await driver.switchToSource(
        StreamResult(url: _backup, source: 'Mirror'),
      );
      await _settle(t);
      expect(switched, isTrue);
      expect(media.opened, [_primary, _backup]);
      expect(driver.currentState.currentStream?.url, _backup);
      expect(driver.consumeRevertMessage(), isNull);
    },
  );

  testWidgets(
    'P449 a synchronous first media frame inside open is not lost during renderer handoff',
    (t) async {
      await open(t, native: true, confirmed: false);
      media.onNextOpen = () => media.advance(_confirmed);
      final switched = await driver.switchToSource(
        StreamResult(url: _backup, source: 'Mirror'),
      );
      await _settle(t);
      expect(switched, isTrue);
      expect(driver.currentState.useExoPlayer, isFalse);
      expect(driver.hasConfirmedPlaybackFrame, isTrue);
    },
  );

  testWidgets(
    'P450 inherited native loading event cannot cover the new quality after handoff',
    (t) async {
      await open(t, native: true, confirmed: false);
      media.onNextOpen = () => view.loading.report(true);
      final switched = await driver.switchToSource(
        StreamResult(url: _backup, source: 'Mirror'),
      );
      await _settle(t);
      expect(switched, isTrue);
      media.advance(_confirmed);
      await t.pump(show);
      expect(phase(), idle);
    },
  );
}
