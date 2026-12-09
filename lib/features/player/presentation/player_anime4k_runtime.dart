part of 'player_controller.dart';

/// Tracks the decoded grid and physical drawable without polling on frames.
mixin _Anime4kRendering on base.PlayerController {
  bool get _isApplePlatform;
  int _anime4kApplySerial = 0;
  final _effects = UpscalingMutations();
  bool _mediaOpen = false;
  Player? _surfaceOwner;
  Anime4kViewport? Function()? _readViewport;
  StreamSubscription<VideoParams>? _paramsSubscription;
  StreamSubscription<VideoParams>? _adaptiveTransferSubscription;
  Timer? _viewportDebounce;
  Anime4kViewport? _lastViewport;

  void bindUpscalingSurface(
    Player owner,
    Anime4kViewport? Function() viewport,
  ) {
    if (!hasInitializedPlayer || !identical(owner, player)) return;
    _surfaceOwner = owner;
    _readViewport = viewport;
    if (_paramsSubscription != null) unawaited(applyAnime4kShaders());
  }

  bool get observesAnime4kViewport => _paramsSubscription != null;

  // Source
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

  void upscalingViewportChanged(Player owner) {
    if (_paramsSubscription == null || !identical(owner, _surfaceOwner)) return;
    final viewport = _readViewport?.call();
    if (_lastViewport == viewport) return;
    _lastViewport = viewport;
    _viewportDebounce?.cancel();
    _viewportDebounce = Timer(const Duration(milliseconds: 100), () {
      if (_paramsSubscription != null && !isDisposed) {
        unawaited(applyAnime4kShaders());
      }
    });
  }

  @override
  ({Anime4kProcessingDimensions source, Anime4kProcessingDimensions output})?
  get classicMetalGeometry {
    if (!identical(_surfaceOwner, player)) return null;
    final view = _readViewport?.call();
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

  void _stopAnime4kObservations() {
    _viewportDebounce?.cancel();
    _viewportDebounce = null;
    unawaited(_paramsSubscription?.cancel());
    _paramsSubscription = null;
    _lastViewport = null;
  }

  @override
  Future<void>? beforeUpscalingSourceChange() {
    _mediaOpen = false;
    _watchAdaptiveTransfer(false);
    ++_anime4kApplySerial;
    _stopAnime4kObservations();
    disableActiveAnime4kMetal();
    // Drain any preceding apply before the new source takes ownership.
    return _effects.busy ? _effects.run((_) async {}) : null;
  }

  @override
  void upscalingPlaybackOpened() => _mediaOpen = true;

  @override
  void releaseOptionalUpscaling() {
    _mediaOpen = false;
    _watchAdaptiveTransfer(false);
    ++_anime4kApplySerial;
    _effects.invalidate();
    _stopAnime4kObservations();
    _readViewport = null;
    _surfaceOwner = null;
  }
}
