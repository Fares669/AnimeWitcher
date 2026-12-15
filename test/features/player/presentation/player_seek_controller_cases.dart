part of 'player_nonblocking_start_test.dart';

// Match media_kit's public seek lock: the engine waits for the attached
// surface inside the shared lock. The route must wait before invoking seek.
class _SeekNative extends _ReadinessNative {
  bool lockEntered = false;
  @override
  Future<void> seek(Duration duration, {bool synchronized = true}) =>
      media.NativePlayer.lock.synchronized(() async {
        lockEntered = true;
        await waitForPlayerInitialization;
        await waitForVideoControllerInitializationIfAttached;
      });
}

void _registerSeekCases(
  _CountedNavigationController Function() controller,
  _Player Function() engine,
  Future<void> Function() open,
  Future<_Player> Function() replace,
  Future<void> Function() flush,
) {
  Duration sec(int seconds) => Duration(seconds: seconds);
  Future<void> jump(int seconds) => controller().seekTo(sec(seconds));
  Future<void> step(int seconds) => controller().seekRelative(sec(seconds));
  Future<_Player> movie({int length = 120, int start = 5}) async {
    await open();
    final p = engine();
    p.value = p.value.copyWith(duration: sec(length), position: sec(start));
    p.stateReads = 0;
    return p;
  }

  Future<List<Duration>> burst(
    _Player p,
    List<Future<void> Function()> actions,
  ) async {
    final gate = p.holdNextSeek = Completer<void>();
    final commands = [for (final action in actions) action()];
    await flush();
    gate.complete();
    await Future.wait(commands);
    return p.seeks;
  }

  test('P451 a timeline release before engine attachment is inert', () async {
    await jump(45);
    expect(engine().seeks, isEmpty);
  });
  test(
    'P452 an early D-pad jump must not read a missing player clock',
    () async {
      await step(10);
      expect(engine().stateReads, 0);
    },
  );
  test(
    'P453 keyboard toggle before engine attachment leaves the route paused',
    () async {
      await controller().togglePlayPause();
      expect(controller().isPlaying, isFalse);
    },
  );
  test(
    'P454 lifecycle pause and foreground play are safe before attachment',
    () async {
      await Future.wait([controller().pause(), controller().play()]);
      expect(engine().opened, isEmpty);
    },
  );
  test(
    'P455 stale seek release after player teardown never reaches the decoder',
    () async {
      final p = await movie();
      controller().disposeController(player: p);
      await jump(48);
      expect(p.seeks, isEmpty);
    },
  );
  test(
    'P456 a late skip button must not even query a retired engine',
    () async {
      final p = await movie();
      controller().disposeController(player: p);
      p.stateReads = 0;
      await step(10);
      expect(p.stateReads, 0);
      expect(p.seeks, isEmpty);
    },
  );
  test(
    'P457 a zero-distance relative command cannot disturb playback',
    () async {
      final p = await movie();
      await step(0);
      expect(p.seeks, isEmpty);
      expect(p.stateReads, 0);
    },
  );
  test(
    'P458 an outro beyond the real media length stops at the movie end',
    () async {
      final p = await movie();
      await jump(127);
      expect(p.seeks, [sec(120)]);
    },
  );
  test(
    'P459 fast-forward near the end never seeks outside a downloaded episode',
    () async {
      final p = await movie(start: 116);
      await step(15);
      expect(p.seeks, [sec(120)]);
    },
  );
  test(
    'P460 a rolling live window does not cap DVR offsets to VOD length',
    () async {
      final p = await movie(length: 12);
      controller().selectRenderer(live: true);
      await jump(90);
      expect(p.seeks, [sec(90)]);
    },
  );
  test(
    'P461 missing duration does not turn a real direct jump into zero',
    () async {
      final p = await movie(length: 0);
      await jump(42);
      expect(p.seeks, [sec(42)]);
    },
  );
  test('P462 rapid forward pulses add up against the pending target', () async {
    final p = await movie();
    final calls = await burst(
      p,
      List.generate(
        5,
        (_) =>
            () => step(10),
      ),
    );
    debugPrint(
      'SEEK_PULSES calls=${calls.map((v) => v.inSeconds).toList()} end=${p.value.position.inSeconds}',
    );
    expect(p.value.position, sec(55));
    expect(calls, [sec(15), sec(55)]);
  });
  test('P463 changing direction during a seek retains the net skip', () async {
    final p = await movie(start: 35);
    await burst(p, [() => step(15), () => step(-10), () => step(-5)]);
    expect(p.value.position, sec(35));
  });
  test('P464 an absolute timeline pick supersedes pending skips before a relative adjustment', () async {
    final p = await movie();
    final calls = await burst(p, [
      () => step(5),
      () => jump(80),
      () => step(7),
    ]);
    expect(calls, [sec(10), sec(87)]);
  });
  test(
    'P465 duplicate unresolved seek targets only need one decoder call',
    () async {
      final p = await movie();
      final calls = await burst(
        p,
        List.generate(
          4,
          (_) =>
              () => jump(37),
        ),
      );
      expect(calls, [sec(37)]);
    },
  );
  test(
    'P466 a rapid turn after reaching the start uses the clamped position',
    () async {
      final p = await movie(start: 3);
      final calls = await burst(p, [() => step(-30), () => step(10)]);
      expect(p.value.position, sec(10));
      expect(calls, [Duration.zero, sec(10)]);
    },
  );
  test('P467 many scrub destinations only dispatch first and newest without overlap', () async {
    final p = await movie();
    final calls = await burst(
      p,
      List.generate(
        30,
        (i) =>
            () => jump(20 + i),
      ),
    );
    debugPrint(
      'SEEK_SCRUB dispatches=${calls.length} parallel=${p.peakSeeks} landed=${p.value.position.inSeconds}',
    );
    expect(p.peakSeeks, 1);
    expect(calls, [sec(20), sec(49)]);
    expect(p.value.position, sec(49));
  });
  test('P468 after changing the target and returning to the first no duplicate seek is due', () async {
    final p = await movie();
    expect(await burst(p, [() => jump(30), () => jump(72), () => jump(30)]), [
      sec(30),
    ]);
  });
  test('P469 handlers for overwritten seeks wait for the real accepted destination', () async {
    final p = await movie();
    final gate = p.holdNextSeek = Completer<void>();
    var resolved = false;
    final one = jump(39);
    final two = jump(59).whenComplete(() => resolved = true);
    await flush();
    final early = resolved;
    gate.complete();
    await Future.wait([one, two]);
    expect(early, isFalse);
    expect(p.value.position, sec(59));
  });
  test(
    'P470 an unsupported user jump cannot escape from an unawaited control',
    () async {
      final p = await movie();
      p.failNextSeek = true;
      await jump(31);
      expect(p.value.position, sec(5));
      await jump(61);
      expect(p.value.position, sec(61));
    },
  );
  test(
    'P471 a rejected busy seek still allows the newest pending slider target',
    () async {
      final p = await movie();
      p.failNextSeek = true;
      final calls = await burst(p, [
        () => jump(20),
        () => jump(40),
        () => jump(60),
      ]);
      expect(calls, [sec(20), sec(60)]);
      expect(p.value.position, sec(60));
    },
  );
  test(
    'P472 route replacement cancels the unsent destination, not new commands',
    () async {
      final p = await movie();
      final gate = p.holdNextSeek = Completer<void>();
      final one = jump(15);
      final two = jump(95);
      await flush();
      final next = await replace();
      final three = jump(8);
      await flush();
      final newDestinations = next.seeks.toList();
      gate.complete();
      await Future.wait([one, two, three]);
      expect(newDestinations, [sec(8)]);
      expect(p.seeks, [sec(15)]);
      expect(next.seeks, [sec(8)]);
    },
  );
  test(
    'P473 reusing the same engine for a different episode drops its old target',
    () async {
      final p = await movie();
      final gate = p.holdNextSeek = Completer<void>();
      final one = jump(19);
      final two = jump(99);
      await flush();
      await open();
      gate.complete();
      await Future.wait([one, two]);
      await jump(8);
      expect(p.seeks, [sec(19), sec(8)]);
      expect(p.value.position, sec(8));
    },
  );
  test('P474 swapping to native during a media seek cannot write the old queued target', () async {
    final p = await movie();
    final gate = p.holdNextSeek = Completer<void>();
    final one = jump(15);
    final two = jump(30);
    await flush();
    controller().selectRenderer(native: true);
    gate.complete();
    await Future.wait([one, two]);
    expect(p.seeks, [sec(15)]);
  });
  test('P475 stale playing state does not leak past route shutdown', () async {
    final p = await movie();
    expect(controller().isPlaying, isTrue);
    controller().disposeController(player: p);
    p.stateReads = 0;
    expect(controller().isPlaying, isFalse);
    expect(p.stateReads, 0);
  });

  Future<(_Player, _SeekNative)> lockFixture() async {
    final p = await movie();
    final native = _SeekNative();
    p.native = native;
    p.trackSeekLock = true;
    return (p, native);
  }

  test(
    'P476 awaiting seek readiness does not monopolize the shared media lock',
    () async {
      final (p, native) = await lockFixture();
      final op = jump(52);
      await flush();
      var free = false;
      final next = media.NativePlayer.lock.synchronized(() => free = true);
      await flush();
      final blocked = !free;
      final entered = native.lockEntered;
      native.renderer.complete();
      await Future.wait([op, next]);
      debugPrint('SEEK_SHARED_LOCK blocked=$blocked entered=$entered');
      expect(blocked, isFalse);
      expect(entered, isFalse);
      expect(p.seeks, [sec(52)]);
    },
  );
  test('P477 a renderer becoming ready after disposal cannot execute an abandoned jump', () async {
    final (p, native) = await lockFixture();
    final op = jump(79);
    await flush();
    controller().disposeController(player: p);
    native.renderer.complete();
    await op;
    expect(p.seeks, isEmpty);
  });
  test(
    'P478 late readiness cannot corrupt transport of the replacement route',
    () async {
      final (p, native) = await lockFixture();
      final op = step(10);
      await flush();
      final next = await replace();
      native.renderer.complete();
      await op;
      expect(p.seeks, isEmpty);
      expect(next.seeks, isEmpty);
      expect(next.value.position, sec(5));
    },
  );
  test('P479 before the renderer is ready only the final requested position is sent', () async {
    final (p, native) = await lockFixture();
    final ops = [jump(12), jump(43), jump(83)];
    await flush();
    native.renderer.complete();
    await Future.wait(ops);
    expect(p.seeks, [sec(83)]);
  });
  test('P480 changing the active stream while a command waits withdraws its authority', () async {
    final (p, native) = await lockFixture();
    final op = jump(29);
    await flush();
    p.native = null;
    p.trackSeekLock = false;
    final switched = await controller().switchToSource(
      const StreamResult(url: 'https://video.test/b.mp4', source: 'B'),
    );
    native.renderer.complete();
    await op;
    expect(switched, isTrue);
    expect(p.seeks, isNot(contains(sec(29))));
  });
  test('P481 a fast native seek stays on video_view and preserves millisecond precision', () async {
    final p = engine();
    final native = _VideoController();
    await controller().init(
      player: p,
      videoViewController: native,
      item: _item([_episode(1)]),
      videoUrl: '/saved/episode.mp4',
      episode: _episode(1),
    );
    controller().selectRenderer(native: true);
    native.position.report(5020);
    await flush();
    await controller().seekRelative(
      const Duration(milliseconds: 387),
      fast: true,
    );
    expect(native.jumps, [(5407, true)]);
    expect(p.seeks, isEmpty);
  });
  test('P482 an unavailable native view never routes a seek into the hidden MediaKit player', () async {
    final p = await movie();
    controller().selectRenderer(native: true);
    await jump(45);
    expect(p.seeks, isEmpty);
  });
  test('P483 explicitly unseekable live video does not dispatch or query a decoder', () async {
    final p = await movie();
    controller().selectRenderer(native: true, live: true, seekable: false);
    await step(10);
    await jump(15);
    expect(p.stateReads, 0);
    expect(p.seeks, isEmpty);
  });

  test(
    'P484 a paused restart at zero is not discarded as a zero-delta pulse',
    () async {
      final p = await movie(start: 55);
      await controller().pause();
      await jump(0);
      expect(p.seeks, [Duration.zero]);
      expect(p.value.playing, isFalse);
    },
  );
  test('P485 reversing just after a fast-forward beyond the end starts from the real endpoint', () async {
    final p = await movie(start: 112);
    final calls = await burst(p, [() => step(30), () => step(-7)]);
    expect(calls, [sec(120), sec(113)]);
    expect(p.value.position, sec(113));
  });
  test('P486 a duration learned while waiting for a renderer bounds the queued target', () async {
    final (p, native) = await lockFixture();
    p.value = p.value.copyWith(duration: Duration.zero);
    final op = jump(56);
    await flush();
    p.value = p.value.copyWith(duration: const Duration(milliseconds: 40321));
    native.renderer.complete();
    await op;
    expect(p.seeks, [const Duration(milliseconds: 40321)]);
  });

  test('a second, completed seek is not suppressed as a duplicate', () async {
    final p = await movie();
    await jump(15);
    p.advance(sec(22));
    await jump(15);
    expect(p.seeks, [sec(15), sec(15)]);
    expect(p.value.position, sec(15));
  });
}
