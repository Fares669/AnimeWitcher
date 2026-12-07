part of 'player_controller.dart';

/// Session-owned, optional CuNNy path. The default Anime4K implementation
/// never loads models, native symbols or capability probes from this mixin.
mixin _OptionalCunnyRendering on base.PlayerController {
  bool get _isApplePlatform;
  int _anime4kApplySerial = 0;
  final _effects = UpscalingMutations();
  bool _mediaOpen = false;
  bool _hidden = false;
  Player? _surfaceOwner;
  CunnySurface? _surface;
  StreamSubscription<VideoParams>? _paramsSubscription;
  StreamSubscription<bool>? _playingSubscription;
  StreamSubscription<bool>? _completedSubscription;
  StreamSubscription<VideoParams>? _adaptiveTransferSubscription;
  // Unlike Hybrid there is no classic observer on every platform. Source
  // transfer can change at an adaptive-stream splice; no polling or frame work.
  void _watchAdaptiveTransfer(bool enabled) {
    if (!enabled) {
      unawaited(_adaptiveTransferSubscription?.cancel());
      _adaptiveTransferSubscription = null;
      return;
    }
    if (_adaptiveTransferSubscription != null) return;
    final owner = player;
    (String?, String?, String?) signal(VideoParams p) =>
        (p.gamma, p.colormatrix, p.primaries);
    var previous = signal(owner.state.videoParams);
    _adaptiveTransferSubscription = owner.stream.videoParams.listen((params) {
      final next = signal(params);
      if (previous == next) return;
      previous = next;
      if (_mediaOpen && !isDisposed && identical(owner, player)) {
        unawaited(applyAnime4kShaders());
      }
    });
  }

  Timer? _viewportDebounce;
  CunnyViewport? _lastViewport;
  _CunnyLease? _cunny;
  CunnyPlaybackStatus _status = CunnyPlaybackStatus.inactive;
  ValueNotifier<CunnyPlaybackStatus>? _statusNotifier;
  ValueListenable<CunnyPlaybackStatus> get cunnyPlaybackStatus {
    final notifier = _statusNotifier ??= ValueNotifier(_status);
    final lease = _cunny;
    if (_status.isProcessing &&
        lease != null &&
        lease.metal != null &&
        !lease.metal!.isReady(lease.handle!)) {
      // The native renderer may reject an unexpected CVPixelBuffer *after*
      // configuration. Reconcile on UI inspection; no per-frame Dart polling.
      scheduleMicrotask(() {
        if (identical(_cunny, lease) && !isDisposed && lease.active) {
          lease.active = false;
          _report(CunnyPlaybackStatus.unsupported);
        }
      });
    }
    return notifier;
  }

  void _report(CunnyPlaybackStatus value) {
    _status = value;
    if (!isDisposed) _statusNotifier?.value = value;
  }

  /// Bound exclusively to the matching route; an outgoing page can continue
  /// to receive metrics for a transition after a newer player has opened.
  void bindUpscalingSurface(Player owner, CunnySurface surface) {
    if (!hasInitializedPlayer || !identical(owner, player)) return;
    _surfaceOwner = owner;
    _surface = surface;
    if (_paramsSubscription != null) unawaited(applyAnime4kShaders());
  }

  bool get observesCunnyViewport => _paramsSubscription != null;

  void upscalingViewportChanged(Player owner) {
    if (_paramsSubscription == null || !identical(owner, _surfaceOwner)) return;
    final viewport = _surface?.viewport();
    if (_lastViewport == viewport) return;
    _lastViewport = viewport;
    _viewportDebounce?.cancel();
    _viewportDebounce = Timer(const Duration(milliseconds: 100), () {
      if (_paramsSubscription != null && !isDisposed) {
        unawaited(applyAnime4kShaders());
      }
    });
  }

  void setUpscalingHidden(Player owner, bool hidden) {
    if (!identical(owner, _surfaceOwner) || _hidden == hidden) return;
    _hidden = hidden;
    if (_paramsSubscription != null) unawaited(applyAnime4kShaders());
  }

  @override
  ({Anime4kProcessingDimensions source, Anime4kProcessingDimensions output})?
  get classicMetalGeometry {
    if (!identical(_surfaceOwner, player)) return null;
    final view = _surface?.viewport();
    final video = player.state.videoParams;
    final grid = decodedGridToDisplay(
      width: video.w,
      height: video.h,
      displayWidth: video.dw,
      displayHeight: video.dh,
      rotation: video.rotate,
      viewport: view,
    );
    if (grid == null) return null;
    return (
      source: Anime4kProcessingDimensions(
        width: grid.source.width,
        height: grid.source.height,
      ),
      output: Anime4kProcessingDimensions(
        width: grid.output.width,
        height: grid.output.height,
      ),
    );
  }

  void _observeEnhancementGeometry(Player owner) {
    // Subscribe only after explicit opt-in, not once per video frame. mpv
    // emits new video parameters for the first decoded stream, ABR changes,
    // pixel format or color changes, but not ordinary frames or seeks.
    _paramsSubscription ??= owner.stream.videoParams.distinct().listen((_) {
      if (!isDisposed && _mediaOpen && identical(owner, player)) {
        unawaited(applyAnime4kShaders());
      }
    });
  }

  void _stopCunnyObservations() {
    _viewportDebounce?.cancel();
    _viewportDebounce = null;
    unawaited(_paramsSubscription?.cancel());
    _paramsSubscription = null;
    unawaited(_playingSubscription?.cancel());
    _playingSubscription = null;
    unawaited(_completedSubscription?.cancel());
    _completedSubscription = null;
    _lastViewport = null;
  }

  @override
  Future<void>? beforeUpscalingSourceChange() {
    _mediaOpen = false;
    _watchAdaptiveTransfer(false);
    ++_anime4kApplySerial;
    _stopCunnyObservations();
    disableActiveAnime4kMetal();
    _cunny?.disableNative();
    _report(CunnyPlaybackStatus.inactive);
    if (_cunny == null && !_effects.busy) return null;
    return _effects.run((_) => _releaseCunny());
  }

  @override
  void upscalingPlaybackOpened() {
    _mediaOpen = true;
    if (currentState.useExoPlayer) {
      final engine = ref
          .read(playerSettingsProvider)
          .asData
          ?.value
          .upscalingEngine;
      if (engine != UpscalingEngine.hybrid) {
        return;
      }
      // AVPlayer/ExoPlayer own this stream. No shader path is available and
      // no CuNNy model/observer should be created just to report that fact.
      _report(CunnyPlaybackStatus.unsupported);
    }
  }

  @override
  void releaseOptionalUpscaling() {
    _mediaOpen = false;
    _watchAdaptiveTransfer(false);
    ++_anime4kApplySerial;
    _effects.invalidate();
    _stopCunnyObservations();
    final lease = _cunny;
    if (lease != null) {
      // The route owns and destroys the mpv context/output. Don't issue new
      // mpv property or Texture calls against it once teardown has begun.
      lease.retired = true;
      lease.disableNative();
    }
    _cunny = null;
    _surface = null;
    _surfaceOwner = null;
    _hidden = false;
    _status = CunnyPlaybackStatus.inactive;
  }

  Future<void> _releaseCunny() async {
    final lease = _cunny;
    _cunny = null;
    if (lease == null) return;
    try {
      await lease.clear();
    } catch (error) {
      // The texture may already be detached during a source/route change.
      if (kDebugMode) debugPrint('CuNNy output detached: $error');
    }
  }

  Future<void> _applyHybrid(CunnyPreset preset, AdaptiveLines lines, bool Function() live) async {
    final platform = player.platform;
    if (platform is! NativePlayer || currentState.useExoPlayer) {
      await _releaseCunny();
      if (live()) _report(CunnyPlaybackStatus.unsupported);
      return;
    }
    final owner = player;
    _observeEnhancementGeometry(owner);
    _playingSubscription ??= owner.stream.playing.distinct().listen((playing) {
      if (playing &&
          !_status.isProcessing &&
          _status != CunnyPlaybackStatus.checking &&
          _mediaOpen &&
          !isDisposed &&
          identical(owner, player)) {
        unawaited(applyAnime4kShaders());
      }
    });
    _completedSubscription ??= owner.stream.completed.distinct().listen((
      ended,
    ) {
      if (ended && _mediaOpen && !isDisposed && identical(owner, player)) {
        unawaited(applyAnime4kShaders());
      }
    });
    final params = owner.state.videoParams;
    final view = identical(_surfaceOwner, owner) ? _surface : null;
    final viewport = _lastViewport = view?.viewport();
    final src = (width: params.w ?? 0, height: params.h ?? 0);
    final target = cunnyTarget(
      decoded: src,
      displayWidth: params.dw,
      displayHeight: params.dh,
      rotation: params.rotate,
      viewport: viewport,
      restoreAtSourceSize: true,
    );
    final nativeSize = target != null && target == src;
    // The model scale determines whether NVL is used, not the presentation
    // resolution. A source-size restoration still needs MTL Lanczos for
    // downscale/near-1×; above 2× run NVL once, then resize its output.
    final useAppleMetal =
        _isApplePlatform &&
        anime4kCanRestoreOnBgra8(
          pixelFormat: params.pixelformat,
          hwPixelFormat: params.hwPixelformat,
          alpha: params.alpha,
        );
    final presented = decodedGridToDisplay(
      width: params.w,
      height: params.h,
      displayWidth: params.dw,
      displayHeight: params.dh,
      rotation: params.rotate,
      viewport: viewport,
    )?.output;
    // At 1x Hybrid uses Restore S (not a neural upscaler). Store the NVL
    // quality for the next enlargement; it does not identify this shader.
    final activePreset = nativeSize ? null : preset;
    final activeStatus = nativeSize
        ? CunnyPlaybackStatus.activeNativeSize
        : CunnyPlaybackStatus.active;
    final key = (params: params, target: presented, preset: activePreset, lines: lines);
    final previous = _cunny;
    if (!_hidden &&
        !owner.state.completed &&
        previous != null &&
        previous.active &&
        identical(platform, previous.platform) &&
        view == previous.surface &&
        previous.key == key)
      return;

    if (!_hidden &&
        !owner.state.completed &&
        previous != null &&
        previous.active &&
        previous.mpv != null &&
        identical(platform, previous.platform) &&
        view == previous.surface &&
        previous.key.params == params &&
        previous.key.target == presented &&
        (previous.key.preset != activePreset || previous.key.lines != lines)) {
      // A quality change at the same size only changes the shader slot. In
      // particular, don't rebind Android's SurfaceProducer twice (its plugin
      // restores playback position on a WID change) just to select a model.
      previous.active = false;
      previous.key = key;
      _report(CunnyPlaybackStatus.checking);
      try {
        await previous.mpv!.clear(setProperty: platform.setProperty);
        if (!live()) return;
        previous.active =
            await previous.mpv!.apply(
              nativePlatform: platform,
              getProperty: platform.getProperty,
              setProperty: platform.setProperty,
              preset: preset,
              adaptiveLines: lines,
              nativeSize: nativeSize,
              colorMatrix: params.colormatrix,
              colorRange: params.colorlevels,
              isCurrent: live,
            ) &&
            live();
      } finally {
        if (!previous.active || !live()) await _releaseCunny();
        if (live())
          _report(
            previous.active ? activeStatus : CunnyPlaybackStatus.unsupported,
          );
      }
      return;
    }
    // Always release the previous shader owner *before* admitting another.
    // In particular, an Anime4K chain survives a preference change in mpv.
    await _releaseCunny();
    if (!live()) return;
    disableActiveAnime4kMetal();
    await platform.setProperty('glsl-shaders', '');
    if (!live()) return;
    if ((await platform.getProperty('glsl-shaders')).trim().isNotEmpty) {
      // media_kit's property setter doesn't surface mpv's result code. Never
      // start a Metal pipeline when mpv retained the outgoing shader chain.
      if (live()) _report(CunnyPlaybackStatus.unsupported);
      return;
    }
    if (!live()) return;
    if (_hidden ||
        owner.state.completed ||
        src.width <= 0 ||
        src.height <= 0 ||
        view == null ||
        viewport == null ||
        viewport.width <= 0 ||
        viewport.height <= 0) {
      _report(
        (_hidden || owner.state.completed)
            ? CunnyPlaybackStatus.inactive
            : CunnyPlaybackStatus.checking,
      );
      return;
    }
    final transfer = classifyAnime4kColorSignal(
      transfer: params.gamma,
      colorSystem: params.colormatrix,
    );
    if (transfer != Anime4kColorSignal.sdr ||
        params.rotate != 0 ||
        params.dw != src.width ||
        params.dh != src.height) {
      _report(CunnyPlaybackStatus.unsupported);
      return;
    }
    if (target == null || presented == null) {
      _report(CunnyPlaybackStatus.notNeeded);
      return;
    }
    _report(CunnyPlaybackStatus.checking);
    // VideoParams and current-vo arrive independently after open. Retry
    // transient unselected output, not a known unsupported renderer.
    var currentVo = await platform.getProperty('current-vo');
    for (
      var i = 0;
      i < 10 && live() && (currentVo.isEmpty || currentVo == 'null');
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      if (!live()) return;
      currentVo = await platform.getProperty('current-vo');
    }
    if (!live()) return;
    if (!anime4kGpuRendererSupportsShaders(currentVo)) {
      _report(CunnyPlaybackStatus.unsupported);
      return;
    }
    final lease = _cunny = _CunnyLease(platform, view, src, key);
    bool accepted = false;
    try {
      // High-depth SDR must not be reduced to the BGRA8 carrier before
      // restoration. Use the same model's GL hook prior to presentation
      // where supported, otherwise leave the underlying player untouched.
      if (useAppleMetal) {
        final matrix = params.colormatrix;
        final range = switch (params.colorlevels) {
          'tv' || 'limited' => 'limited',
          'pc' || 'full' => 'full',
          _ => null,
        };
        if ((matrix != 'bt.601' && matrix != 'bt.709') || range == null) return;
        final handle = await platform.handle;
        if (!live() || handle <= 0) return;
        lease.handle = handle;
        if (nativeSize) {
          final restore = HybridRestoreMetalBridge.tryCreate(handle);
          if (restore == null) return;
          final shader = await resolveHybridRestoreShader();
          if (!live() || shader.isEmpty) return;
          lease.metal = restore;
          accepted = await restore.configure(
            handle: handle,
            shader: shader,
            adaptiveLines: lines,
            width: src.width,
            height: src.height,
            outputWidth: presented.width,
            outputHeight: presented.height,
          );
        } else {
          final metal = CunnyMetalBridge.tryCreate();
          if (metal == null) return;
          final model = await resolveCunnyMetalModel(preset);
          if (model == null || !live()) return;
          lease.metal = metal;
          accepted = await metal.configure(
            handle: handle,
            modelPath: model,
            adaptiveLines: lines,
            sourceWidth: src.width,
            sourceHeight: src.height,
            outputWidth: presented.width,
            outputHeight: presented.height,
            matrix: matrix!,
            range: range,
          );
        }
      } else {
        // Android's entry point may rebind the Surface/seek; never use it on
        // live/non-seekable playback. Unsupported renderers stay unchanged.
        if (!nativeSize && Platform.isAndroid) {
          if (currentState.isLive ||
              (await platform.getProperty('seekable')).trim() != 'yes')
            return;
          if (!live()) return;
        }
        // Hybrid at source size restores the decoded grid; the renderer
        // presents it through the ordinary stock surface, including downscale.
        // Never rebind a live Android surface just to restore a 1:1 frame.
        if (!nativeSize) {
          lease.resized = true;
          await view.resize(presented, src);
          if (!live()) return;
        }
        // The Android plugin rebinds its SurfaceProducer asynchronously. A
        // new WID briefly sets vo=null; don't reject capable hardware (or
        // admit a different target) using the transient old VO.
        if (!nativeSize && Platform.isAndroid) {
          var drawableReady = false;
          for (var attempt = 0; attempt < 20 && live(); attempt++) {
            final vo = (await platform.getProperty('current-vo')).trim();
            final w = int.tryParse(
              (await platform.getProperty('osd-width')).trim(),
            );
            final h = int.tryParse(
              (await platform.getProperty('osd-height')).trim(),
            );
            if (anime4kGpuRendererSupportsShaders(vo) &&
                w == presented.width &&
                h == presented.height) {
              drawableReady = true;
              break;
            }
            if (attempt < 19 && live()) {
              await Future<void>.delayed(const Duration(milliseconds: 60));
            }
          }
          if (!drawableReady || !live()) return;
        }
        final backend = lease.mpv = ref.read(cunnyMpvBackendFactoryProvider)();
        accepted = await backend.apply(
          nativePlatform: platform,
          getProperty: platform.getProperty,
          setProperty: platform.setProperty,
          preset: preset,
              adaptiveLines: lines,
          nativeSize: nativeSize,
          colorMatrix: params.colormatrix,
          colorRange: params.colorlevels,
          isCurrent: live,
        );
      }
      lease.active = accepted && live();
    } finally {
      if (!lease.active || !live()) {
        if (identical(_cunny, lease)) _cunny = null;
        await lease.clear();
      }
      if (live())
        _report(lease.active ? activeStatus : CunnyPlaybackStatus.unsupported);
    }
  }
}

class _CunnyLease {
  _CunnyLease(this.platform, this.surface, this.source, this.key);
  final NativePlayer platform;
  final CunnySurface surface;
  final CunnySize source;
  ({VideoParams params, CunnySize? target, CunnyPreset? preset, AdaptiveLines lines}) key;
  bool active = false;
  bool retired = false;
  bool resized = false;
  int? handle;
  UpscalingMetalOwner? metal;
  CunnyMpvBackend? mpv;

  void disableNative() {
    if (handle case final h?) metal?.disable(h);
  }

  Future<void> clear() async {
    // Revoke again after an asynchronous native configure: the render owner
    // may have closed before the compilation isolate even started.
    disableNative();
    handle = null;
    if (retired) return;
    try {
      await mpv?.clear(setProperty: platform.setProperty);
    } finally {
      if (resized && !retired) {
        resized = false;
        await surface.resize(null, source);
      }
    }
  }
}
