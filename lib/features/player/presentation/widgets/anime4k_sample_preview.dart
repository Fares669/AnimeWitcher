import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/utils/localized_text.dart';
import '../../data/anime4k.dart';
import '../../data/adaptive_line_source.dart';
import '../../data/anime4k_preview_cache.dart';
import '../../data/anime4k_shader_library.dart';
import '../../data/upscaling_preferences.dart';
import '../../data/upscaling_preview_renderer.dart';
import 'lanczos_preview_image.dart';

typedef _Selection = ({
  UpscalingEngine engine,
  Anime4kMode mode,
  Anime4kQuality quality,
  String directory,
  int shaderRevision,
  CunnyPreset preset,
  bool nativeSize,
  AdaptiveLines lines,
});

/// The original Anime4K sample and swipe divider, shared by both engines.
/// All controls belong to the enclosing settings panel. This widget only
/// renders its current selection; it never creates or updates a playback
/// controller and is not mounted until the preview is opened.
class Anime4kSamplePreview extends StatefulWidget {
  const Anime4kSamplePreview({
    super.key,
    this.engine = UpscalingEngine.anime4k,
    required this.mode,
    required this.quality,
    required this.shaderDirectory,
    this.shaderRevision = 0,
    this.nvlPreset = CunnyPreset.hybridDefault,
    this.nativeSize = false,
    this.adaptiveLines = AdaptiveLines.off,
    required this.titleColor,
    required this.bodyColor,
    this.fillColor,
    this.height = 190,
  });

  final UpscalingEngine engine;
  final Anime4kMode mode;
  final Anime4kQuality quality;
  final String shaderDirectory;
  final int shaderRevision;
  final CunnyPreset nvlPreset;
  final bool nativeSize;
  final AdaptiveLines adaptiveLines;
  final Color titleColor;
  final Color bodyColor;
  final Color? fillColor;
  final double height;

  static const assetPath = 'assets/images/anime4k_sample.jpg';

  _Selection get _selection {
    final anime = engine == UpscalingEngine.anime4k;
    final hybrid = engine == UpscalingEngine.hybrid;
    return (
      engine: engine,
      mode: anime ? mode : Anime4kMode.off,
      quality: anime ? quality : Anime4kQuality.s,
      directory: anime ? shaderDirectory.trim() : '',
      shaderRevision: anime ? shaderRevision : 0,
      // Every native-size Hybrid preset runs exactly the same Restore S.
      preset: hybrid && !nativeSize ? nvlPreset : CunnyPreset.hybridDefault,
      nativeSize: (hybrid && nativeSize) ||
          (engine == UpscalingEngine.off && adaptiveLines != AdaptiveLines.off),
      lines: adaptiveLines,
    );
  }

  @override
  State<Anime4kSamplePreview> createState() => _Anime4kSamplePreviewState();
}

enum _SampleState { loading, original, enhanced, unavailable }

class _Anime4kSamplePreviewState extends State<Anime4kSamplePreview> {
  final _split = ValueNotifier<double>(0.5);
  // Only the open section retains compressed frames, never GPU resources.
  // Reference images are shared by all models producing the same size.
  final _frames = Anime4kPreviewCache<Object>(
    maxEntries: 6,
    maxBytes: 2 * 1024 * 1024,
  );
  Future<Uint8List>? _source;
  Timer? _timer;
  int _revision = 0;
  bool _running = false;
  bool _due = false;

  _SampleState _state = _SampleState.loading;
  UpscalingPreviewUnavailable? _failure;
  MemoryImage? _original;
  MemoryImage? _processed;
  bool _shareOriginalAsset = false;

  @override
  void initState() {
    super.initState();
    _schedule(immediate: true);
  }

  @override
  void didUpdateWidget(Anime4kSamplePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget._selection != oldWidget._selection) _schedule();
  }

  /// Invalidate before the next build so a previous engine's image never
  /// spends a frame underneath the newly selected engine's label.
  void _schedule({bool immediate = false}) {
    _revision++;
    _timer?.cancel();
    _due = false;
    _releasePictures();
    _state = _SampleState.loading;
    _failure = null;
    _shareOriginalAsset = false;
    if (immediate) {
      _due = true;
      _drain();
    } else {
      _timer = Timer(const Duration(milliseconds: 150), () {
        _due = true;
        _drain();
      });
    }
  }

  void _drain() {
    if (!mounted || !_due || _running) return;
    _running = true;
    _due = false;
    unawaited(_render(widget._selection, _revision));
  }

  Future<Uint8List> _loadSource() async {
    final bytes = await rootBundle.load(Anime4kSamplePreview.assetPath);
    return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
  }

  Future<Uint8List> _sourceBytes() async {
    final pending = _source ??= _loadSource();
    try {
      return await pending;
    } catch (_) {
      if (identical(_source, pending)) _source = null;
      rethrow;
    }
  }

  Future<bool> _hasExactRootSampleVariant() async {
    try {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      final variants = manifest.getAssetVariants(
        Anime4kSamplePreview.assetPath,
      );
      if (variants == null || variants.length != 1) return false;
      final v = variants.single;
      return v.main &&
          v.key == Anime4kSamplePreview.assetPath &&
          (v.targetDevicePixelRatio ?? 1) == 1;
    } catch (_) {
      return false;
    }
  }

  Future<void> _render(_Selection s, int revision) async {
    bool stale() => !mounted || revision != _revision;
    try {
      Anime4kPipeline? installed;
      final anime = s.engine == UpscalingEngine.anime4k;
      if (anime && s.directory.isNotEmpty && s.mode != Anime4kMode.off) {
        installed = await const Anime4kShaderLibrary().pipeline(
          mode: s.mode,
          quality: s.quality,
          directory: s.directory,
        );
        if (stale()) return;
      }

      if ((s.engine == UpscalingEngine.off && s.lines == AdaptiveLines.off) ||
          (anime && (installed?.isEmpty ?? true))) {
        // Missing files do not silently substitute a different bundled model.
        // Keep the installed-shader inspector's zero-I/O, shared-image path.
        final bytes = await _sourceBytes();
        final share =
            (s.directory.isEmpty || s.mode == Anime4kMode.off) &&
            await _hasExactRootSampleVariant();
        if (stale()) return;
        setState(() {
          _shareOriginalAsset = share;
          _processed = MemoryImage(bytes);
          _state = _SampleState.original;
        });
        return;
      }

      final key = (selection: s, hash: installed?.pipelineHash);
      final originalKey = (
        source: Anime4kSamplePreview.assetPath,
        native: s.nativeSize,
      );
      final previous = _frames.lookup(key);
      final reference = _frames.lookup(originalKey);
      if (previous != null && reference != null) {
        _present(reference, previous);
        return;
      }

      final bytes = await _sourceBytes();
      if (!mounted || stale()) return;
      final renderer = ProviderScope.containerOf(
        context,
        listen: false,
      ).read(upscalingPreviewRendererProvider);
      final result = await renderer.render(
        UpscalingPreviewRequest(
          engine: s.engine,
          sourceImageBytes: bytes,
          anime4kMode: s.mode,
          anime4kQuality: s.quality,
          anime4kShaderDirectory: anime ? s.directory : null,
          installedAnime4kPipeline: installed,
          cunnyPreset: s.preset,
          nativeSize: s.nativeSize,
          adaptiveLines: s.lines,
        ),
        isCancelled: stale,
      );
      if (stale()) return;
      final base = result.originalPng;
      final enhanced = result.enhancedPng;
      final width = result.width ?? 0;
      final height = result.height ?? 0;
      if (base == null ||
          base.isEmpty ||
          enhanced == null ||
          enhanced.isEmpty ||
          width <= 0 ||
          height <= 0 ||
          width > 512 ||
          height > 512 ||
          result.unavailableReason != null) {
        _showFailure(
          result.unavailableReason ?? UpscalingPreviewUnavailable.failed,
        );
        return;
      }
      // Use the reference returned by the renderer (same downsample, range
      // and framing), not the higher-resolution asset behind the enhanced half.
      final original = reference ?? base;
      _frames.store(originalKey, original);
      _frames.store(key, enhanced);
      _present(original, enhanced);
    } catch (_) {
      if (!stale()) _showFailure(UpscalingPreviewUnavailable.failed);
    } finally {
      _running = false;
      _drain();
    }
  }

  void _present(Uint8List original, Uint8List processed) {
    setState(() {
      _original = MemoryImage(original);
      _processed = MemoryImage(processed);
      _state = _SampleState.enhanced;
    });
  }

  void _showFailure(UpscalingPreviewUnavailable reason) {
    setState(() {
      _failure = reason;
      _state = _SampleState.unavailable;
    });
  }

  void _releasePictures() {
    final old = [_original, _processed];
    _original = null;
    _processed = null;
    for (final image in old) {
      if (image == null) continue;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || (image != _original && image != _processed)) {
          unawaited(image.evict());
        }
      });
    }
  }

  @override
  void dispose() {
    ++_revision;
    _timer?.cancel();
    _frames.clear();
    _source = null;
    _releasePictures();
    _split.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final enhanced = _state == _SampleState.enhanced;
    final originalOnly = _state == _SampleState.original;
    final hasDivider = enhanced || originalOnly;
    final original = appText(context, english: 'Original', arabic: 'الأصل');
    final hybrid = widget.engine == UpscalingEngine.hybrid;
    final caption = switch (_state) {
      _SampleState.loading => appText(
        context,
        english: 'Preparing the shader preview…',
        arabic: 'جارٍ تطبيق الشيدرات على العينة…',
      ),
      _SampleState.original =>
        widget.engine == UpscalingEngine.off || widget.mode == Anime4kMode.off
            ? appText(
                context,
                english: 'Shaders are off. Showing the original.',
                arabic: 'الشيدرات متوقفة. المعروض هو الأصل.',
              )
            : appText(
                context,
                english: 'No shaders are installed here. Download them or select their folder to preview.',
                arabic: 'المعروض هو الأصل. نزّل شيدرات Anime4K أو اختر مجلدًا يحتوي عليها للمعاينة.',
              ),
      _SampleState.unavailable =>
        _failure == UpscalingPreviewUnavailable.unsupported
            ? appText(
                context,
                english: 'Shader preview is unavailable on this renderer. Showing the original.',
                arabic: 'معاينة الشيدرات غير مدعومة على هذا الجهاز. المعروض هو الأصل.',
              )
            : appText(
                context,
                english: 'Could not render the shaders. Showing the original.',
                arabic: 'تعذّر تطبيق الشيدرات على العينة. المعروض هو الأصل.',
              ),
      _SampleState.enhanced when hybrid && widget.nativeSize => appText(
        context,
        english: 'Drag the divider. At native size only line restoration runs.',
        arabic: 'اسحب الفاصل. عند الدقة الأصلية تعمل استعادة الخطوط فقط.',
      ),
      _SampleState.enhanced => appText(
        context,
        english: 'Drag the divider to see the effect on the lines.',
        arabic: 'اسحب الفاصل لترى أثر المعالجة على الخطوط.',
      ),
    };
    final label = hybrid
        ? (widget.nativeSize ? 'Restore S' : 'Hybrid')
        : widget.engine == UpscalingEngine.off
        ? appText(context, english: 'Line darkening', arabic: 'تدكين الخطوط')
        : 'Anime4K · ${widget.mode.label}';
    final fill =
        widget.fillColor ??
        Theme.of(context).colorScheme.surfaceContainerHighest;

    Widget sourceImage({bool alreadyDrawn = false}) => Image.asset(
      Anime4kSamplePreview.assetPath,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.none,
      frameBuilder: alreadyDrawn
          ? (_, child, _, _) => Opacity(opacity: 0, child: child)
          : lanczosPreviewFrame,
      excludeFromSemantics: true,
    );
    Widget memoryImage(MemoryImage image, {Key? key}) => Image(
      key: key,
      image: image,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.none,
      frameBuilder: lanczosPreviewFrame,
      excludeFromSemantics: true,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(
            height: widget.height,
            child: ColoredBox(
              color: fill,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  void move(double dx) {
                    if (constraints.maxWidth > 0) {
                      _split.value = (dx / constraints.maxWidth).clamp(
                        0.02,
                        0.98,
                      );
                    }
                  }

                  final processed = _processed;
                  final stack = GestureDetector(
                    key: const ValueKey('shader-preview-surface'),
                    excludeFromSemantics: true,
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragStart: !hasDivider
                        ? null
                        : (d) => move(d.localPosition.dx),
                    onHorizontalDragUpdate: !hasDivider
                        ? null
                        : (d) => move(d.localPosition.dx),
                    onTapDown: !hasDivider
                        ? null
                        : (d) => move(d.localPosition.dx),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (_original case final frame?)
                          memoryImage(frame)
                        else
                          sourceImage(),
                        if (processed != null)
                          ClipRect(
                            clipper: _LeftOf(_split),
                            child:
                                _shareOriginalAsset &&
                                    identical(
                                      DefaultAssetBundle.of(context),
                                      rootBundle,
                                    )
                                ? sourceImage(alreadyDrawn: true)
                                : memoryImage(
                                    processed,
                                    key: enhanced
                                        ? const ValueKey(
                                            'shader-preview-enhanced',
                                          )
                                        : null,
                                  ),
                          ),
                        if (hasDivider)
                          IgnorePointer(
                            child: CustomPaint(
                              painter: _DividerPainter(_split),
                            ),
                          ),
                        if (enhanced)
                          Positioned(left: 8, top: 8, child: _Tag(text: label)),
                        Positioned(
                          right: 8,
                          top: 8,
                          child: _Tag(text: original),
                        ),
                        if (_state == _SampleState.loading)
                          const Center(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: Colors.black54,
                                shape: BoxShape.circle,
                              ),
                              child: Padding(
                                padding: EdgeInsets.all(9),
                                child: SizedBox.square(
                                  dimension: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  );
                  return ValueListenableBuilder<double>(
                    valueListenable: _split,
                    child: stack,
                    builder: (_, fraction, child) {
                      final increased = (fraction + 0.1).clamp(0.02, 0.98);
                      final decreased = (fraction - 0.1).clamp(0.02, 0.98);
                      final canIncrease = enhanced && increased > fraction;
                      final canDecrease = enhanced && decreased < fraction;
                      String percent(double v) => '${(v * 100).round()}%';
                      return Semantics(
                        key: const ValueKey('shader-preview-adjust'),
                        image: true,
                        label: enhanced ? '$label / $original' : original,
                        value: enhanced ? percent(fraction) : null,
                        increasedValue: canIncrease ? percent(increased) : null,
                        decreasedValue: canDecrease ? percent(decreased) : null,
                        onIncrease: canIncrease
                            ? () => _split.value = increased
                            : null,
                        onDecrease: canDecrease
                            ? () => _split.value = decreased
                            : null,
                        excludeSemantics: true,
                        child: child,
                      );
                    },
                  );
                },
              ),
            ),
          ),
        ),
        const SizedBox(height: 7),
        Semantics(
          liveRegion: true,
          child: Text(
            caption,
            key: ValueKey('shader-preview-state-${_state.name}'),
            style: TextStyle(
              color: _state == _SampleState.unavailable
                  ? widget.titleColor
                  : widget.bodyColor,
              fontSize: 12,
              height: 1.45,
            ),
          ),
        ),
        if (_state == _SampleState.unavailable &&
            _failure != UpscalingPreviewUnavailable.unsupported)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const ValueKey('shader-preview-retry'),
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: Text(
                appText(context, english: 'Retry', arabic: 'إعادة المحاولة'),
              ),
              onPressed: () => setState(() => _schedule(immediate: true)),
            ),
          ),
      ],
    );
  }
}

class _LeftOf extends CustomClipper<Rect> {
  _LeftOf(this.split) : super(reclip: split);
  final ValueListenable<double> split;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * split.value, size.height);

  @override
  bool shouldReclip(_LeftOf oldClipper) => oldClipper.split != split;
}

class _DividerPainter extends CustomPainter {
  _DividerPainter(this.split) : super(repaint: split);
  final ValueListenable<double> split;

  @override
  void paint(Canvas canvas, Size size) {
    final x = size.width * split.value;
    canvas.drawRect(
      Rect.fromLTWH(x - 1, 0, 2, size.height),
      Paint()..color = Colors.white.withValues(alpha: 0.93),
    );
  }

  @override
  bool shouldRepaint(_DividerPainter oldDelegate) => oldDelegate.split != split;
}

class _Tag extends StatelessWidget {
  const _Tag({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        child: Text(
          text,
          textDirection: TextDirection.ltr,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}
