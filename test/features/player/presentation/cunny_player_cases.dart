part of 'player_recovery_reviewer_test.dart';

/// Real Riverpod settings + PlayerController + base source-open paths;
/// only GPU/VO admission is deterministic here. This is not a GPU benchmark.
class _CunnyDriver extends Fake implements CunnyMpvBackend {
  int installs = 0;
  int releases = 0;
  bool supports = true;
  final routes = <({CunnyPreset preset, bool ds, bool nativeSize})>[];
  final sharpnesses = <CunnyDsSharpness>[];
  final submitted = <List<String>>[];
  final colors = <(String?, String?)>[];
  Completer<void>? wait;
  final entered = Completer<void>();
  @override
  Future<bool> apply({
    required Future<String> Function(String) getProperty,
    required Future<void> Function(String, String) setProperty,
    required CunnyPreset preset,
    CunnyFamily family = CunnyFamily.soft,
    bool nativeSize = false,
    String? colorMatrix,
    String? colorRange,
    CunnyDsSharpness sharpness = CunnyDsSharpness.original,
    required bool Function() isCurrent,
    media.NativePlayer? nativePlatform,
  }) async {
    installs++;
    final ds = family == CunnyFamily.ds;
    routes.add((preset: preset, ds: ds, nativeSize: nativeSize));
    sharpnesses.add(sharpness);
    if (!entered.isCompleted) entered.complete();
    await wait?.future;
    if (!isCurrent() || !supports) return false;
    colors.add((colorMatrix, colorRange));
    final stages = switch (family) {
      CunnyFamily.nvl => [
        'fixture-Restore-S.glsl',
        if (!nativeSize) 'fixture-CuNNy-${preset.name}-NVL.glsl',
      ],
      CunnyFamily.ds => [
        'fixture-CuNNy-${preset.name}-DS${nativeSize ? '-native' : ''}.glsl',
      ],
      CunnyFamily.soft => throw StateError('SOFT must never be selected'),
    };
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
      'CuNNy DS and Restore-only Hybrid at 1080p on ${local ? 'downloaded' : 'streaming'} playback when no enlargement is needed',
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
        f.prefs.selectEngine(UpscalingEngine.cunnyDs, CunnyPreset.balanced);
        await f.ctrl.applyAnime4kShaders();
        expect(
          f.ctrl.cunnyPlaybackStatus.value,
          CunnyPlaybackStatus.activeNativeSize,
        );
        expect(driver.routes.last, (
          preset: CunnyPreset.balanced,
          ds: true,
          nativeSize: true,
        ));
        expect(
          f.sizes,
          isEmpty,
          reason: 'native restoration must not resize/rebind the surface',
        );
        expect(
          f.mpv.shaderWrites.last,
          'fixture-CuNNy-balanced-DS-native.glsl',
        );

        // Seek and repeated visibility/parameter/reapply events must not rebuild
        // the same native-resolution computation on a stationary video.
        await f.ctrl.seekTo(const Duration(seconds: 9));
        player().formats.add(fhd);
        await f.ctrl.applyAnime4kShaders();
        expect(driver.installs, 2);
        expect(driver.sharpnesses.last, CunnyDsSharpness.original);
        await f.prefs.setCunnyDsSharpness(CunnyDsSharpness.light);
        await flush(); // The real settings listener owns the live swap.
        await f.ctrl.applyAnime4kShaders();
        expect(driver.routes.last.nativeSize, isTrue);
        expect(driver.sharpnesses.last, CunnyDsSharpness.light);
        expect(driver.installs, 3);
        expect(f.sizes, isEmpty);

        width = 2560;
        height = 1440;
        f.ctrl.upscalingViewportChanged(player());
        await f.ctrl.applyAnime4kShaders();
        expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.active);
        expect(driver.routes.last, (
          preset: CunnyPreset.balanced,
          ds: true,
          nativeSize: false,
        ));
        expect(f.sizes, [(width: 2560, height: 1440)]);
        final resized = f.sizes.length;
        expect(driver.sharpnesses.last, CunnyDsSharpness.light);
        for (final level in [
          CunnyDsSharpness.medium,
          CunnyDsSharpness.strong,
          CunnyDsSharpness.veryStrong,
          CunnyDsSharpness.original,
        ]) {
          await f.prefs.setCunnyDsSharpness(level);
          await flush(); // The real settings listener owns the live swap.
          await f.ctrl.applyAnime4kShaders();
          expect(f.sizes.length, resized);
          expect(driver.sharpnesses.last, level);
        }
        // Same preset string is not the same shader. Retain the drawable but
        // replace one shader slot when changing families (or DS preset).
        f.prefs.selectEngine(UpscalingEngine.hybrid, CunnyPreset.balanced);
        await f.ctrl.applyAnime4kShaders();
        expect(driver.routes.last, (
          preset: CunnyPreset.balanced,
          ds: false,
          nativeSize: false,
        ));
        expect(
          f.mpv.shaderWrites.last,
          'fixture-Restore-S.glsl:fixture-CuNNy-balanced-NVL.glsl',
        );
        expect(driver.sharpnesses.last, CunnyDsSharpness.original);
        final installsWithHybrid = driver.installs;
        await f.prefs.setCunnyDsSharpness(CunnyDsSharpness.light);
        await flush();
        expect(driver.installs, installsWithHybrid);
        f.prefs.selectEngine(UpscalingEngine.cunnyDs, CunnyPreset.performance);
        await f.ctrl.applyAnime4kShaders();
        expect(f.mpv.shaderWrites.last, 'fixture-CuNNy-performance-DS.glsl');
        expect(driver.sharpnesses.last, CunnyDsSharpness.light);
        expect(f.sizes.length, resized);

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
      'Hybrid Restore S + NVL: ${local ? 'downloaded' : 'streaming'} 720p→1080p and settings-driven quality changes, isolated from DS',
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
        f.prefs.selectEngine(UpscalingEngine.cunnyDs, CunnyPreset.ultraQuality);
        await f.prefs.setCunnyDsSharpness(CunnyDsSharpness.strong);
        await f.ctrl.applyAnime4kShaders();
        expect(driver.sharpnesses.last, CunnyDsSharpness.strong);
        final installedDs = driver.installs;
        await f.prefs.setCunnyNvlPreset(CunnyPreset.balanced);
        await flush();
        expect(driver.installs, installedDs);
        await f.prefs.setCunnyNvlPreset(CunnyPreset.nvlDefault);
        final previousResizes = f.sizes.length;
        f.prefs.selectEngine(UpscalingEngine.hybrid);
        await f.ctrl.applyAnime4kShaders();
        expect(f.ctrl.cunnyPlaybackStatus.value, CunnyPlaybackStatus.active);
        expect(
          f.mpv.shaderWrites.last,
          'fixture-Restore-S.glsl:fixture-CuNNy-ultraQuality-NVL.glsl',
        );
        expect(driver.sharpnesses.last, CunnyDsSharpness.original);
        expect(f.sizes.length, previousResizes);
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
          expect(driver.sharpnesses.last, CunnyDsSharpness.original);
        }
        expect(f.sizes.length, previousResizes);
        final installed = driver.installs;
        await f.prefs.setCunnyDsSharpness(CunnyDsSharpness.veryStrong);
        await f.ctrl.applyAnime4kShaders();
        expect(driver.installs, installed);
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

  test('CuNNy DS native admission respects HDR, unsupported backend and Off during probing', () async {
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
    f.prefs.selectEngine(UpscalingEngine.cunnyDs);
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
