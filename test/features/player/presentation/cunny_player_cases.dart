part of 'player_recovery_reviewer_test.dart';

/// Real Riverpod settings + PlayerController + base source-open paths;
/// only GPU/VO admission is deterministic here. This is not a GPU benchmark.
class _CunnyDriver extends Fake implements CunnyMpvBackend {
  int installs = 0;
  int releases = 0;
  bool supports = true;
  final routes = <({CunnyPreset preset, bool nativeSize})>[];
  final submitted = <List<String>>[];
  final colors = <(String?, String?)>[];
  Completer<void>? wait;
  final entered = Completer<void>();
  @override
  Future<bool> apply({
    required Future<String> Function(String) getProperty,
    required Future<void> Function(String, String) setProperty,
    required CunnyPreset preset,
    bool nativeSize = false,
    AdaptiveLines adaptiveLines = AdaptiveLines.off,
    String? colorMatrix,
    String? colorRange,
    required bool Function() isCurrent,
    media.NativePlayer? nativePlatform,
  }) async {
    installs++;
    routes.add((preset: preset, nativeSize: nativeSize));
    if (!entered.isCompleted) entered.complete();
    await wait?.future;
    if (!isCurrent() || !supports) return false;
    colors.add((colorMatrix, colorRange));
    final stages = [
      if (adaptiveLines != AdaptiveLines.off) 'fixture-adaptive-${adaptiveLines.name}.glsl',
      'fixture-Restore-S.glsl',
      if (!nativeSize) 'fixture-CuNNy-${preset.name}-NVL.glsl',
    ];
    submitted.add(stages);
    await setProperty('glsl-shaders', stages.join(':'));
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
    media.VideoParams source = format,
  }) async {
    final p = player();
    final mpv = _ShaderProbeNative()..renderer.complete();
    p.native = mpv;
    p.value = p.value.copyWith(videoParams: source);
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

  test('Hybrid fits a greater-than-2x drawable without a second neural stage', () async {
    final f = await open(
      local: false,
      viewport: () => (width: 2560, height: 1500, cover: false),
    );
    f.prefs.selectEngine(UpscalingEngine.hybrid, CunnyPreset.performance);
    await f.ctrl.applyAnime4kShaders();
    expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.active);
    expect(f.sizes, [(width: 2000, height: 1500)]); // 640×480 root, physical contain
    expect(gpu().submitted.single, ['fixture-Restore-S.glsl', 'fixture-CuNNy-performance-NVL.glsl']);
  });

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
        f.prefs.selectEngine(UpscalingEngine.hybrid, CunnyPreset.quality);
        await f.ctrl.applyAnime4kShaders();
        expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.active);
        expect(f.sizes, [(width: 960, height: 720)]);
        expect(
          f.mpv.shaderWrites.last,
          'fixture-Restore-S.glsl:fixture-CuNNy-quality-NVL.glsl',
        );
        final installs = gpu().installs;
        p.formats.add(format);
        await flush();
        await f.ctrl.applyAnime4kShaders();
        expect(gpu().installs, installs);
        await f.ctrl.seekTo(const Duration(seconds: 10));
        expect(gpu().installs, installs);
        f.prefs.selectEngine(UpscalingEngine.hybrid, CunnyPreset.balanced);
        await f.ctrl.applyAnime4kShaders();
        expect(f.sizes, [(width: 960, height: 720)]); // Same surface, no seeks.
        expect(
          f.mpv.shaderWrites.last,
          'fixture-Restore-S.glsl:fixture-CuNNy-balanced-NVL.glsl',
        );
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
        expect(
          f.ctrl.cunnyPlaybackStatus.value,
          CunnyPlaybackStatus.activeNativeSize,
        );
        expect(f.mpv.shaderWrites.last, 'fixture-Restore-S.glsl');
        f.prefs.selectEngine(UpscalingEngine.off);
        await f.ctrl.applyAnime4kShaders();
        expect(p.formats.hasListener, isFalse);
        expect(f.sizes.last, isNull);
        expect(p.opened, hasLength(1));
      },
    );
  }

  for (final local in [false, true]) {
    test(
      'Restore-only Hybrid at 1080p on ${local ? 'downloaded' : 'streaming'} playback when no enlargement is needed',
      () async {
        const fhd = media.VideoParams(
          w: 1920,
          h: 1080,
          dw: 1920,
          dh: 1080,
          rotate: 0,
          pixelformat: 'yuv420p',
          gamma: 'bt.1886',
          colormatrix: 'bt.709',
          colorlevels: 'tv',
        );
        var width = 1920, height = 1080;
        final f = await open(
          local: local,
          viewport: () => (width: width, height: height, cover: false),
          source: fhd,
        );
        final driver = gpu();
        f.prefs.selectEngine(UpscalingEngine.hybrid, CunnyPreset.quality);
        await f.ctrl.applyAnime4kShaders();
        expect(
          f.ctrl.cunnyPlaybackStatus.value,
          CunnyPlaybackStatus.activeNativeSize,
        );
        expect(driver.installs, 1);
        expect(driver.submitted.single, ['fixture-Restore-S.glsl']);
        expect(driver.colors.single, ('bt.709', 'tv'));
        // Even while paused, changing only the unused NVL tier at 1x must
        // not resolve a new shader, rebind the texture or redraw the frame.
        await f.prefs.setCunnyNvlPreset(CunnyPreset.ultraQuality);
        await flush();
        await f.ctrl.applyAnime4kShaders();
        expect(driver.installs, 1);
        expect(f.sizes, isEmpty);
        await f.ctrl.seekTo(const Duration(seconds: 9));
        player().formats.add(fhd);
        await f.ctrl.applyAnime4kShaders();
        expect(driver.installs, 1);
        expect(f.sizes, isEmpty);

        width = 2560;
        height = 1440;
        f.ctrl.upscalingViewportChanged(player());
        await f.ctrl.applyAnime4kShaders();
        expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.active);
        expect(driver.routes.last, (
          preset: CunnyPreset.ultraQuality,
          nativeSize: false,
        ));
        expect(driver.submitted.last, [
          'fixture-Restore-S.glsl',
          'fixture-CuNNy-ultraQuality-NVL.glsl',
        ]);
        expect(f.sizes, [(width: 2560, height: 1440)]);

        width = 960;
        height = 540;
        f.ctrl.upscalingViewportChanged(player());
        await f.ctrl.applyAnime4kShaders();
        expect(
          f.ctrl.cunnyPlaybackStatus.value,
          CunnyPlaybackStatus.activeNativeSize,
        );
        expect(f.sizes, [(width: 2560, height: 1440), null]);
        f.ctrl.setUpscalingHidden(player(), true);
        await f.ctrl.applyAnime4kShaders();
        expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.inactive);
        expect(f.mpv.shaderWrites.last, '');
        f.ctrl.setUpscalingHidden(player(), false);
        await f.ctrl.applyAnime4kShaders();
        expect(
          f.ctrl.cunnyPlaybackStatus.value,
          CunnyPlaybackStatus.activeNativeSize,
        );
        f.prefs.selectEngine(UpscalingEngine.off);
        await f.ctrl.applyAnime4kShaders();
        expect(f.mpv.shaderWrites.last, '');
        expect(f.sizes.length, 2);
        expect(player().formats.hasListener, isFalse);
        expect(player().opened, hasLength(1));
      },
    );
  }

  for (final local in [false, true]) {
    test(
      'Hybrid Restore S + NVL: ${local ? 'downloaded' : 'streaming'} 720p→1080p and settings-driven quality changes',
      () async {
        const hd = media.VideoParams(
          w: 1280,
          h: 720,
          dw: 1280,
          dh: 720,
          rotate: 0,
          pixelformat: 'yuv420p',
          gamma: 'bt.1886',
          colormatrix: 'bt.709',
          colorlevels: 'tv',
        );
        var width = 1920, height = 1080;
        final f = await open(
          local: local,
          source: hd,
          viewport: () => (width: width, height: height, cover: false),
        );
        final driver = gpu(), p = player();
        // A saved Hybrid tier must stay idle while the selected engine is Off.
        await f.prefs.setCunnyNvlPreset(CunnyPreset.nvlDefault);
        await flush();
        expect(driver.installs, 0);
        expect(f.sizes, isEmpty);
        f.prefs.selectEngine(UpscalingEngine.hybrid);
        await f.ctrl.applyAnime4kShaders();
        expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.active);
        expect(
          f.mpv.shaderWrites.last,
          'fixture-Restore-S.glsl:fixture-CuNNy-ultraQuality-NVL.glsl',
        );
        final previousResizes = f.sizes.length;
        expect(previousResizes, 1);
        for (final preset in CunnyPreset.values) {
          await f.prefs.setCunnyNvlPreset(preset);
          // The real settings listener should apply it without manually
          // requesting another shader refresh.
          await flush();
          expect(
            f.mpv.shaderWrites.last,
            'fixture-Restore-S.glsl:fixture-CuNNy-${preset.name}-NVL.glsl',
          );
          expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.active);
        }
        expect(f.sizes.length, previousResizes);
        width = 1280;
        height = 720;
        f.ctrl.upscalingViewportChanged(p);
        await f.ctrl.applyAnime4kShaders();
        expect(
          f.ctrl.cunnyPlaybackStatus.value,
          CunnyPlaybackStatus.activeNativeSize,
        );
        expect(driver.submitted.last, ['fixture-Restore-S.glsl']);
        expect(f.sizes.last, isNull);
        final installsAtNativeSize = driver.installs;
        await f.prefs.setCunnyNvlPreset(CunnyPreset.performance);
        await flush();
        await f.ctrl.applyAnime4kShaders();
        expect(driver.installs, installsAtNativeSize);
        // Crossing up from 1x uses the most recently saved tier, exactly once.
        width = 1920;
        height = 1080;
        f.ctrl.upscalingViewportChanged(p);
        await f.ctrl.applyAnime4kShaders();
        expect(driver.submitted.last, [
          'fixture-Restore-S.glsl',
          'fixture-CuNNy-performance-NVL.glsl',
        ]);
        expect(driver.installs, installsAtNativeSize + 1);
        f.prefs.selectEngine(UpscalingEngine.off);
        await f.ctrl.applyAnime4kShaders();
        expect(p.formats.hasListener, isFalse);
      },
    );
  }

  test('Hybrid native admission respects HDR, unsupported backend and Off during probing', () async {
    final f = await open(
      local: true,
      viewport: () => (width: 640, height: 480, cover: false),
    );
    final p = player(), driver = gpu();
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
    f.prefs.selectEngine(UpscalingEngine.hybrid);
    await f.ctrl.applyAnime4kShaders();
    expect(driver.installs, 0);
    expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.unsupported);
    driver.supports = false;
    p.value = p.value.copyWith(videoParams: format);
    p.formats.add(format);
    await flush();
    expect(driver.installs, 1);
    expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.unsupported);
    expect(f.mpv.shaderWrites.last, '');

    driver.supports = true;
    final wait = driver.wait = Completer<void>();
    final probe = f.ctrl.applyAnime4kShaders();
    await flush();
    expect(driver.installs, 2);
    expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.checking);
    f.prefs.selectEngine(UpscalingEngine.off);
    final off = f.ctrl.applyAnime4kShaders();
    wait.complete();
    await Future.wait([probe, off]);
    expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.inactive);
    expect(f.mpv.shaderWrites.where((s) => s.startsWith('fixture-')), isEmpty);
    expect(f.sizes, isEmpty);
  });

  test(
    'CuNNy retires the old shader before a different source can open',
    () async {
      final f = await open(
        local: false,
        viewport: () => (width: 1280, height: 720, cover: false),
      );
      final p = player();
      f.prefs.selectEngine(UpscalingEngine.hybrid);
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

  test('a paused frame switches Hybrid → Anime4K → Hybrid → Off without reopening, seeking or advancing', () async {
    final f = await open(
      local: false,
      viewport: () => (width: 1280, height: 720, cover: false),
    );
    final p = player();
    p.advance(const Duration(seconds: 9));
    await f.ctrl.pause();
    final held = p.state.position;
    final oldSeeks = List.of(p.seeks);
    expect(p.state.playing, isFalse);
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
      f.prefs.selectEngine(UpscalingEngine.hybrid);
      await f.ctrl.applyAnime4kShaders();
      f.prefs.useShaderFixture(folder.path);
      await f.ctrl.applyAnime4kShaders();
      expect(f.mpv.shaderWrites.last, contains('Anime4K_'));
      expect(f.mpv.shaderWrites.last, isNot(contains('CuNNy')));
      expect(gpu().releases, greaterThan(0));
      expect(f.sizes.last, isNull);
      f.prefs.selectEngine(UpscalingEngine.hybrid);
      await f.ctrl.applyAnime4kShaders();
      expect(f.mpv.shaderWrites.last, contains('fixture-CuNNy'));
      expect(f.mpv.shaderWrites.last, isNot(contains('Anime4K_')));
      f.prefs.selectEngine(UpscalingEngine.off);
      await f.ctrl.applyAnime4kShaders();
      expect(f.mpv.shaderWrites.last, isEmpty);
      expect(p.state.playing, isFalse);
      expect(p.state.position, held);
      expect(p.seeks, oldSeeks);
      expect(p.opened, hasLength(1));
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
    f.prefs.selectEngine(UpscalingEngine.hybrid);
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
    f.prefs.selectEngine(UpscalingEngine.hybrid);
    await driver.entered.future;
    f.prefs.selectEngine(UpscalingEngine.off);
    final off = f.ctrl.applyAnime4kShaders();
    driver.wait!.complete();
    await off;
    expect(f.mpv.shaderWrites, isNot(contains(startsWith('fixture-'))));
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
    f.prefs.selectEngine(UpscalingEngine.hybrid);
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
