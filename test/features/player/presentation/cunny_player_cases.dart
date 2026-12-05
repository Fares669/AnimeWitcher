part of 'player_recovery_reviewer_test.dart';

/// Real Riverpod settings + PlayerController + base source-open paths;
/// only GPU/VO admission is deterministic here. This is not a GPU benchmark.
class _CunnyDriver extends Fake implements CunnyMpvBackend {
  int installs = 0;
  int releases = 0;
  bool supports = true;
  Completer<void>? wait;
  final entered = Completer<void>();
  @override
  Future<bool> apply({
    required Future<String> Function(String) getProperty,
    required Future<void> Function(String, String) setProperty,
    required CunnyPreset preset,
    required bool Function() isCurrent,
    media.NativePlayer? nativePlatform,
  }) async {
    installs++;
    if (!entered.isCompleted) entered.complete();
    await wait?.future;
    if (!isCurrent() || !supports) return false;
    await setProperty('glsl-shaders', 'fixture-CuNNy-${preset.name}.glsl');
    return true;
  }

  @override
  Future<void> clear({
    required Future<void> Function(String, String) setProperty,
  }) async {
    releases++;
    await setProperty('glsl-shaders', '');
  }
}

void _registerCunnyCases({
  required ProviderContainer Function() container,
  required _Player Function() player,
  required _CunnyDriver Function() gpu,
  required Future<void> Function() flush,
}) {
  const format = media.VideoParams(
    w: 640,
    h: 480,
    dw: 640,
    dh: 480,
    rotate: 0,
    pixelformat: 'yuv420p',
    gamma: 'bt.1886',
    colormatrix: 'bt.709',
    colorlevels: 'tv',
  );

  Future<
    ({
      enhanced.PlayerController ctrl,
      _Settings prefs,
      _ShaderProbeNative mpv,
      List<CunnySize?> sizes,
    })
  >
  open({
    required bool local,
    required CunnyViewport Function() viewport,
  }) async {
    final p = player();
    final mpv = _ShaderProbeNative()..renderer.complete();
    p.native = mpv;
    p.value = p.value.copyWith(videoParams: format);
    final ctrl = container().read(enhanced.playerControllerProvider.notifier);
    final prefs =
        container().read(playerSettingsProvider.notifier) as _Settings;
    final url = local ? '/saved/fixture.mp4' : 'https://video.test/cunny.mp4';
    await ctrl.init(
      player: p,
      item: _item([_episode(1)]),
      videoUrl: url,
      episode: _episode(1),
      selectedSource: local
          ? null
          : StreamResult(url: url, source: 'Test source'),
    );
    final sizes = <CunnySize?>[];
    ctrl.bindUpscalingSurface(p, (
      viewport: viewport,
      resize: (size, source) async {
        sizes.add(size);
      },
    ));
    addTearDown(() => ctrl.disposeController(player: p));
    await flush();
    return (ctrl: ctrl, prefs: prefs, mpv: mpv, sizes: sizes);
  }

  for (final local in [false, true]) {
    test(
      'CuNNy real controller: ${local ? 'downloaded' : 'streaming'} Off/opt-in/suspend/resize/off',
      () async {
        var width = 1280, height = 720;
        final f = await open(
          local: local,
          viewport: () => (width: width, height: height, cover: false),
        );
        final p = player();
        expect(p.formats.hasListener, isFalse);
        expect(gpu().installs, 0);
        expect(f.sizes, isEmpty);
        f.prefs.selectEngine(UpscalingEngine.cunny, CunnyPreset.quality);
        await f.ctrl.applyAnime4kShaders();
        expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.active);
        expect(f.sizes, [(width: 960, height: 720)]);
        expect(f.mpv.shaderWrites.last, 'fixture-CuNNy-quality.glsl');
        final installs = gpu().installs;
        p.formats.add(format);
        await flush();
        await f.ctrl.applyAnime4kShaders();
        expect(gpu().installs, installs);
        await f.ctrl.seekTo(const Duration(seconds: 10));
        expect(gpu().installs, installs);
        f.prefs.selectEngine(UpscalingEngine.cunny, CunnyPreset.balanced);
        await f.ctrl.applyAnime4kShaders();
        expect(f.sizes, [(width: 960, height: 720)]); // Same surface, no seeks.
        expect(f.mpv.shaderWrites.last, 'fixture-CuNNy-balanced.glsl');
        f.ctrl.setUpscalingHidden(p, true);
        await f.ctrl.applyAnime4kShaders();
        expect(f.sizes.last, isNull);
        expect(f.mpv.shaderWrites.last, '');
        f.ctrl.setUpscalingHidden(p, false);
        await f.ctrl.applyAnime4kShaders();
        expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.active);
        width = 640;
        height = 480;
        f.ctrl.upscalingViewportChanged(p);
        await f.ctrl.applyAnime4kShaders();
        expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.notNeeded);
        expect(f.mpv.shaderWrites.last, '');
        f.prefs.selectEngine(UpscalingEngine.off);
        await f.ctrl.applyAnime4kShaders();
        expect(p.formats.hasListener, isFalse);
        expect(f.sizes.last, isNull);
        expect(p.opened, hasLength(1));
      },
    );
  }

  test(
    'CuNNy retires the old shader before a different source can open',
    () async {
      final f = await open(
        local: false,
        viewport: () => (width: 1280, height: 720, cover: false),
      );
      final p = player();
      f.prefs.selectEngine(UpscalingEngine.cunny);
      await f.ctrl.applyAnime4kShaders();
      const next = StreamResult(
        url: 'https://video.test/new-source.mp4',
        source: 'Another source',
      );
      final original = f.ctrl.currentState.currentStream!;
      f.ctrl.state = f.ctrl.currentState.copyWith(
        streams: [original, next],
        currentStreamIndex: 0,
      );
      String? slotWhenFileOpened;
      p.beforeOpen = (url) {
        if (url == next.url)
          slotWhenFileOpened = f.mpv.properties['glsl-shaders'];
      };
      expect(await f.ctrl.switchToSource(next), isTrue);
      await f.ctrl.applyAnime4kShaders();
      expect(p.opened.last, next.url);
      expect(slotWhenFileOpened, '');
      expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.active);
      expect(gpu().releases, greaterThan(0));
    },
  );

  test('CuNNy -> Anime4K -> CuNNy replaces exactly one shader slot', () async {
    final f = await open(
      local: false,
      viewport: () => (width: 1280, height: 720, cover: false),
    );
    final folder = await Directory.systemTemp.createTemp('cunny-classic-');
    try {
      for (final name in [
        'Anime4K_Clamp_Highlights.glsl',
        'Anime4K_Restore_CNN_M.glsl',
        'Anime4K_Upscale_CNN_x2_M.glsl',
      ]) {
        await File('${folder.path}/$name')
            .writeAsString('// fake stage; this test asserts routing only');
      }
      f.prefs.selectEngine(UpscalingEngine.cunny);
      await f.ctrl.applyAnime4kShaders();
      f.prefs.useShaderFixture(folder.path);
      await f.ctrl.applyAnime4kShaders();
      expect(f.mpv.shaderWrites.last, contains('Anime4K_'));
      expect(f.mpv.shaderWrites.last, isNot(contains('CuNNy')));
      expect(gpu().releases, greaterThan(0));
      expect(f.sizes.last, isNull);
      f.prefs.selectEngine(UpscalingEngine.cunny);
      await f.ctrl.applyAnime4kShaders();
      expect(f.mpv.shaderWrites.last, contains('fixture-CuNNy'));
      expect(f.mpv.shaderWrites.last, isNot(contains('Anime4K_')));
    } finally {
      await folder.delete(recursive: true);
    }
  });

  test('CuNNy releases at end of playback and reattaches to replay', () async {
    final f = await open(
      local: false,
      viewport: () => (width: 1280, height: 720, cover: false),
    );
    final p = player();
    f.prefs.selectEngine(UpscalingEngine.cunny);
    await f.ctrl.applyAnime4kShaders();
    p.value = p.value.copyWith(completed: true, playing: false);
    p.ends.add(true);
    await flush();
    expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.inactive);
    expect(f.mpv.shaderWrites.last, '');
    expect(f.sizes.last, isNull);
    p.value = p.value.copyWith(completed: false, playing: true);
    p.plays.add(true);
    await flush();
    expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.active);
    expect(gpu().installs, 2);
  });

  test('CuNNy held GPU admission cannot win over an Off switch', () async {
    final f = await open(
      local: false,
      viewport: () => (width: 1600, height: 1000, cover: false),
    );
    final driver = gpu();
    driver.wait = Completer<void>();
    f.prefs.selectEngine(UpscalingEngine.cunny);
    await driver.entered.future;
    f.prefs.selectEngine(UpscalingEngine.off);
    final off = f.ctrl.applyAnime4kShaders();
    driver.wait!.complete();
    await off;
    expect(f.mpv.shaderWrites, isNot(contains(startsWith('fixture-CuNNy'))));
    expect(f.mpv.shaderWrites.last, '');
    expect(f.sizes.last, isNull);
    expect(player().formats.hasListener, isFalse);
    expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.inactive);
  });

  test('CuNNy follows format changes and falls back when the renderer cannot execute', () async {
    final f = await open(
      local: false,
      viewport: () => (width: 1600, height: 1000, cover: false),
    );
    final p = player();
    f.prefs.selectEngine(UpscalingEngine.cunny);
    await f.ctrl.applyAnime4kShaders();
    const hdr = media.VideoParams(
      w: 640,
      h: 480,
      dw: 640,
      dh: 480,
      rotate: 0,
      gamma: 'pq',
      colormatrix: 'bt.2020',
    );
    p.value = p.value.copyWith(videoParams: hdr);
    p.formats.add(hdr);
    await flush();
    expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.unsupported);
    expect(f.sizes.last, isNull);
    expect(f.mpv.shaderWrites.last, '');
    final beforeRetry = gpu().installs;
    gpu().supports = false;
    p.value = p.value.copyWith(videoParams: format);
    p.formats.add(format);
    await flush();
    expect(gpu().installs, beforeRetry + 1);
    expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.unsupported);
    expect(f.mpv.shaderWrites.last, '');
    expect(f.sizes.last, isNull);
    f.ctrl.disposeController(player: p);
    expect(p.formats.hasListener, isFalse);
  });
}
