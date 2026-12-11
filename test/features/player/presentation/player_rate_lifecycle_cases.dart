part of 'player_subtitle_lifecycle_test.dart';

class _RateSettings extends _Settings {
  final writes = <double>[];
  bool reject = false;
  Completer<void>? pending;

  @override
  Future<void> setDefaultPlaybackSpeed(double speed) async {
    writes.add(speed);
    final saveGate = pending;
    pending = null;
    await saveGate?.future;
    if (reject) throw StateError('fixture storage unavailable');
    state = AsyncData(state.requireValue.copyWith(defaultPlaybackSpeed: speed));
  }
}

class _RatePlayer extends _Player {
  Completer<void>? pauseWrite;
  bool rejectNext = false;
  bool echo = false;
  int busy = 0;
  int maxBusy = 0;

  @override
  Future<void> setRate(double rate) async {
    rateWrites.add(rate);
    final gate = pauseWrite;
    pauseWrite = null;
    final reject = rejectNext;
    rejectNext = false;
    busy++;
    if (busy > maxBusy) maxBusy = busy;
    try {
      if (gate != null) await gate.future;
      if (reject) throw StateError('fixture rate rejected');
      value = value.copyWith(rate: rate);
      if (echo) rates.add(rate);
    } finally {
      busy--;
    }
  }
}

void _registerRateCases(
  ProviderContainer Function() owner,
  PlayerController Function() driver,
  List<_Player> players,
) {
  _RateSettings settings() =>
      owner().read(playerSettingsProvider.notifier) as _RateSettings;
  double current() => owner().read(playerControllerProvider).playbackSpeed;
  Future<void> rate(double value, {bool save = false}) =>
      driver().setPlaybackSpeed(value, persist: save);

  Future<_RatePlayer> start({bool live = false, _RatePlayer? reuse}) async {
    final player = reuse ?? _RatePlayer();
    if (reuse == null) players.add(player);
    final name = 'saved-rate-${players.length}';
    final url = 'https://video.test/$name.mp4';
    await driver().init(
      player: player,
      item: MultimediaItem(
        title: 'Saved lesson',
        url: name,
        posterUrl: '',
        contentType: live
            ? MultimediaContentType.livestream
            : MultimediaContentType.movie,
        provider: 'Remote',
      ),
      videoUrl: url,
      selectedSource: StreamResult(url: url, source: 'Selected'),
    );
    player.confirmPlayback();
    addTearDown(() => driver().disposeController(player: player));
    return player;
  }

  testWidgets('P341 stale shortcut before the engine exists is inert', (
    t,
  ) async {
    await rate(1.25, save: true);
    expect(current(), 1);
    expect(settings().writes, isEmpty);
  });
  testWidgets('P342 dismissing a player ignores its late hold release', (
    t,
  ) async {
    final p = await start();
    driver().disposeController(player: p);
    await rate(1.75);
    expect(p.rateWrites, isEmpty);
  });
  testWidgets('P343 completion after closing cannot repopulate speed', (
    t,
  ) async {
    final p = await start();
    final gate = p.pauseWrite = Completer<void>();
    final slow = rate(1.5);
    driver().disposeController(player: p);
    await t.pump();
    gate.complete();
    await slow;
    expect(current(), 1);
  });
  testWidgets('P344 an old route cannot overwrite a new default', (t) async {
    final old = await start();
    final gate = old.pauseWrite = Completer<void>();
    final stale = rate(2, save: true);
    driver().disposeController(player: old);
    final next = await start();
    await rate(1.25, save: true);
    gate.complete();
    await stale;
    await t.pump();
    expect(settings().writes, [1.25]);
    expect(current(), next.state.rate);
  });
  testWidgets('P345 reopening on the same player loses old rate authority', (
    t,
  ) async {
    final p = await start();
    final gate = p.pauseWrite = Completer<void>();
    final stale = rate(1.5, save: true);
    await start(reuse: p);
    gate.complete();
    await stale;
    expect(current(), 1);
    expect(settings().writes, isEmpty);
  });
  testWidgets('P346 engine rejection does not escape from a rate change', (
    t,
  ) async {
    final p = await start();
    p.rejectNext = true;
    await rate(1.5, save: true);
    expect(current(), 1);
    expect(settings().writes, isEmpty);
    expect(p.rateWrites, [1.5]);
  });
  testWidgets('P347 storage rejection leaves applied playback usable', (
    t,
  ) async {
    final p = await start();
    settings().reject = true;
    await rate(1.25, save: true);
    await t.pump();
    expect(t.takeException(), isNull);
    expect(current(), 1.25);
    expect(p.state.rate, 1.25);
  });
  testWidgets('P348 delayed rejection after route close is contained', (
    t,
  ) async {
    final p = await start();
    p.rejectNext = true;
    final gate = p.pauseWrite = Completer<void>();
    final slow = rate(2, save: true);
    driver().disposeController(player: p);
    await t.pump();
    gate.complete();
    await slow;
    expect(settings().writes, isEmpty);
  });
  testWidgets('P349 a damaged preference cannot jump to maximum speed', (
    t,
  ) async {
    final p = await start();
    await rate(double.nan, save: true);
    expect(p.rateWrites, isEmpty);
    expect(settings().writes, isEmpty);
    expect(current(), 1);
  });
  testWidgets('P350 nonfinite backend events never become display values', (
    t,
  ) async {
    final p = await start();
    final renders = <double>[];
    final log = owner().listen(
      playerControllerProvider.select((s) => s.playbackSpeed),
      (_, next) => renders.add(next),
    );
    p.rates.add(double.nan);
    p.rates.add(double.infinity);
    p.rates.add(1.75);
    expect(renders, [1.75]);
    log.close();
  });
  testWidgets('P351 a paused backend reporting zero keeps chosen speed', (
    t,
  ) async {
    final p = await start();
    await rate(1.25);
    p.rates.add(0);
    expect(current(), 1.25);
  });
  testWidgets('P352 corrupted backend speed cannot exceed source ceiling', (
    t,
  ) async {
    final p = await start();
    p.rates.add(99);
    expect(current(), 1);
  });
  testWidgets('P353 a rate stream error does not stop later valid updates', (
    t,
  ) async {
    final p = await start();
    p.rates.addError(StateError('fixture rate stream interrupted'));
    p.rates.add(1.25);
    await t.pump();
    expect(t.takeException(), isNull);
    expect(current(), 1.25);
  });
  testWidgets('P354 unsupported live shortcut cannot save speed', (t) async {
    final p = await start(live: true);
    expect(
      owner().read(playerControllerProvider).supportsPlaybackSpeed,
      isFalse,
    );
    await rate(2, save: true);
    expect(p.rateWrites, isEmpty);
    expect(settings().writes, isEmpty);
  });
  testWidgets('P355 live drift correction is not a playback selection', (
    t,
  ) async {
    final p = await start(live: true);
    expect(owner().read(playerControllerProvider).isLive, isTrue);
    p.rates.add(1.015);
    expect(current(), 1);
  });
  testWidgets('P356 releasing fast hold cannot finish behind its boost', (
    t,
  ) async {
    final p = await start();
    final gate = p.pauseWrite = Completer<void>();
    final boost = rate(2);
    final release = rate(1);
    gate.complete();
    await Future.wait([boost, release]);
    expect(p.state.rate, 1);
    expect(current(), 1);
    expect(settings().writes, isEmpty);
  });
  testWidgets('P357 rapid scrubbing drops obsolete rate commands', (t) async {
    final p = await start();
    final gate = p.pauseWrite = Completer<void>();
    final writes = [for (var i = 1; i <= 14; i++) rate(1 + i / 20, save: true)];
    gate.complete();
    await Future.wait(writes);
    await t.pump();
    debugPrint(
      'SPEED_BURST calls=${p.rateWrites.length} concurrent=${p.maxBusy} preferences=${settings().writes.length}',
    );
    expect(p.maxBusy, 1);
    expect(p.rateWrites, [1.05, 1.7]);
    expect(settings().writes, [1.7]);
    expect(current(), 1.7);
  });
  testWidgets('P358 duplicate shortcut activation shares its backend write', (
    t,
  ) async {
    final p = await start();
    final gate = p.pauseWrite = Completer<void>();
    final first = rate(1.25, save: true);
    final second = rate(1.25, save: true);
    gate.complete();
    await Future.wait([first, second]);
    expect(p.rateWrites, [1.25]);
    expect(settings().writes, [1.25]);
  });
  testWidgets('P359 a pending explicit choice survives a transient hold', (
    t,
  ) async {
    final p = await start();
    final gate = p.pauseWrite = Completer<void>();
    final choice = rate(1.5, save: true);
    final boost = rate(2);
    gate.complete();
    await Future.wait([choice, boost]);
    expect(settings().writes, [1.5]);
    expect(p.state.rate, 2);
    expect(current(), 2);
  });
  testWidgets('P360 failed queued rate keeps the last successful one', (
    t,
  ) async {
    final p = await start();
    final gate = p.pauseWrite = Completer<void>();
    final first = rate(1.25, save: true);
    p.rejectNext = true;
    final second = rate(2, save: true);
    gate.complete();
    await Future.wait([first, second]);
    expect(current(), 1.25);
    expect(p.state.rate, 1.25);
    expect(settings().writes, [1.25]);
  });
  testWidgets('P361 recovery retries the same choice after a failure', (
    t,
  ) async {
    final p = await start();
    p.rejectNext = true;
    await rate(1.5, save: true);
    await rate(1.5, save: true);
    expect(p.rateWrites, [1.5, 1.5]);
    expect(settings().writes, [1.5]);
  });
  testWidgets('P362 closing with queued edits never sends the trailing write', (
    t,
  ) async {
    final p = await start();
    final gate = p.pauseWrite = Completer<void>();
    final active = rate(1.25, save: true);
    final tail = rate(1.5, save: true);
    driver().disposeController(player: p);
    gate.complete();
    await Future.wait([active, tail]);
    expect(p.rateWrites, [1.25]);
    expect(settings().writes, isEmpty);
  });
  testWidgets('P363 finite high and low shortcuts keep the engine bounds', (
    t,
  ) async {
    final p = await start();
    await rate(8);
    await rate(0.25);
    expect(p.rateWrites, [3, 0.5]);
  });
  testWidgets('P364 independent fractional rate update survives the queue', (
    t,
  ) async {
    final p = await start();
    await rate(2);
    p.rates.add(1.15);
    expect(current(), 1.15);
    expect(settings().writes, isEmpty);
  });
  testWidgets('P365 a successful choice is stored even without a rate echo', (
    t,
  ) async {
    final p = await start();
    await rate(1.35, save: true);
    await t.pump();
    expect(p.state.rate, 1.35);
    expect(current(), 1.35);
    expect(
      owner().read(playerSettingsProvider).requireValue.defaultPlaybackSpeed,
      1.35,
    );
  });
  testWidgets('P366 rapid release does not flash a stale 2x engine echo', (
    t,
  ) async {
    final p = await start();
    p.echo = true;
    final observed = <double>[];
    final subscription = owner().listen(
      playerControllerProvider.select((s) => s.playbackSpeed),
      (_, next) => observed.add(next),
    );
    final gate = p.pauseWrite = Completer<void>();
    final boost = rate(2);
    final release = rate(1.15);
    gate.complete();
    await Future.wait([boost, release]);
    expect(observed, [1.15]);
    subscription.close();
  });
  testWidgets('P367 slower storage cannot win over a later choice', (t) async {
    await start();
    final store = settings();
    final gate = store.pending = Completer<void>();
    final first = rate(1.5, save: true);
    await t.pump();
    final latest = rate(1.75, save: true);
    await t.pump();
    gate.complete();
    await Future.wait([first, latest]);
    await t.pump();
    expect(
      owner().read(playerSettingsProvider).requireValue.defaultPlaybackSpeed,
      1.75,
    );
    expect(store.writes, [1.5, 1.75]);
  });
  testWidgets('P368 slow preferences never block the next playback action', (
    t,
  ) async {
    final p = await start();
    final gate = settings().pending = Completer<void>();
    final first = rate(1.25, save: true);
    await t.pump();
    final boost = rate(2);
    await t.pump();
    final whileBlocked = p.state.rate;
    gate.complete();
    await Future.wait([first, boost]);
    expect(whileBlocked, 2);
    expect(settings().writes, [1.25]);
  });
  testWidgets('P369 queued explicit selection survives a following release', (
    t,
  ) async {
    final p = await start();
    final gate = p.pauseWrite = Completer<void>();
    final initial = rate(2);
    final setting = rate(1.35, save: true);
    final release = rate(1.0);
    gate.complete();
    await Future.wait([initial, setting, release]);
    await t.pump();
    expect(settings().writes, [1.35]);
    expect(p.state.rate, 1);
    expect(current(), 1);
  });
  testWidgets(
    'P370 compatible quality changes preserve choice on the same VOD',
    (t) async {
      final p = await start();
      final gate = p.pauseWrite = Completer<void>();
      final choice = rate(2, save: true);
      p.value = p.value.copyWith(position: Duration.zero);
      expect(
        await driver().switchToSource(
          StreamResult(
            url: 'https://video.test/alternate.mp4',
            source: 'Alternate',
          ),
        ),
        isTrue,
      );
      expect(owner().read(playerControllerProvider).isLive, isFalse);
      expect(
        owner().read(playerControllerProvider).currentStream?.source,
        'Alternate',
      );
      gate.complete();
      await choice;
      expect(settings().writes, [2]);
      expect(current(), 2);
    },
  );
  testWidgets(
    'P371 replacing VOD with a live feed retires pending preference',
    (t) async {
      final p = await start();
      final gate = p.pauseWrite = Completer<void>();
      final choice = rate(2, save: true);
      p.value = p.value.copyWith(position: Duration.zero);
      expect(
        await driver().switchToSource(
          StreamResult(
            url: 'https://video.test/live/fixture.mp4',
            source: 'Alternate',
          ),
        ),
        isTrue,
      );
      expect(owner().read(playerControllerProvider).isLive, isTrue);
      gate.complete();
      await choice;
      expect(settings().writes, isEmpty);
      expect(current(), 1);
    },
  );
}
