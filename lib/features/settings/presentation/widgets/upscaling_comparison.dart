import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/utils/localized_text.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../player/data/anime4k.dart';
import '../../../player/data/cunny_model_profiles.dart';
import '../../../player/data/upscaling_preferences.dart';
import '../../../player/data/upscaling_preview_renderer.dart';
import '../../../player/presentation/upscaling_labels.dart';

const _sourceAssetPath = 'assets/images/anime4k_sample.jpg';

// Keep only the options affecting the chosen effect. Irrelevant persisted
// preferences must not invalidate an otherwise identical recorded pair.
typedef _PreviewKey = ({
  UpscalingEngine engine,
  Anime4kMode anime4kMode,
  Anime4kQuality anime4kQuality,
  String? anime4kShaderDirectory,
  int anime4kShaderRevision,
  CunnyPreset cunnyPreset,
  bool nativeSize,
  CunnyDsSharpness sharpness,
});

/// Compare the selected filter to normal presentation of the same original
/// picture. The separate one-shot renderer never owns the playback controller;
/// this widget never writes the viewer's stored settings.
class UpscalingComparisonDialog extends ConsumerStatefulWidget {
  const UpscalingComparisonDialog({
    super.key,
    required this.initialEngine,
    required this.dsPreset,
    this.nvlPreset = CunnyPreset.hybridDefault,
    required this.anime4kMode,
    required this.anime4kQuality,
    this.embedded = false,
    this.initialNativeSize = false,
    this.dsSharpness = CunnyDsSharpness.original,
    this.anime4kShaderDirectory,
    this.anime4kShaderRevision = 0,
  });

  final UpscalingEngine initialEngine;
  final CunnyPreset dsPreset;
  final CunnyPreset nvlPreset;
  final Anime4kMode anime4kMode;
  final Anime4kQuality anime4kQuality;
  final bool embedded;
  final bool initialNativeSize;
  final CunnyDsSharpness dsSharpness;
  final String? anime4kShaderDirectory;

  /// Changes only when Anime4K's configured files are overwritten in place.
  final int anime4kShaderRevision;

  @override
  ConsumerState<UpscalingComparisonDialog> createState() =>
      _UpscalingComparisonDialogState();
}

class _UpscalingComparisonDialogState
    extends ConsumerState<UpscalingComparisonDialog> {
  late UpscalingEngine _engine = _candidate(widget.initialEngine);
  late Anime4kMode _mode = _enabledMode(widget.anime4kMode);
  late Anime4kQuality _quality = widget.anime4kQuality;
  late CunnyPreset _ds = widget.dsPreset;
  late CunnyPreset _nvl = widget.nvlPreset;
  late bool _nativeSize = widget.initialNativeSize;
  late CunnyDsSharpness _sharpness = widget.dsSharpness;

  static const _settle = Duration(milliseconds: 150);
  static const _maxPairs = 5;
  static const _maxCacheBytes = 3 * 1024 * 1024;
  final _pairs = LinkedHashMap<_PreviewKey, UpscalingPreviewResult>();
  final _fraction = ValueNotifier<double>(0.5);
  Future<Uint8List>? _source;
  _PreviewKey? _target;
  UpscalingPreviewResult? _result;
  Timer? _timer;
  bool _rendering = false;
  bool _due = false;
  int _revision = 0;

  // If playback is Off the comparison can still demo an effect without
  // turning it on. Off is always the fixed left-hand reference.
  static UpscalingEngine _candidate(UpscalingEngine e) =>
      e == UpscalingEngine.off ? UpscalingEngine.anime4k : e;
  static Anime4kMode _enabledMode(Anime4kMode m) =>
      m == Anime4kMode.off ? Anime4kMode.a : m;

  @override
  void initState() {
    super.initState();
    _queue(immediate: true);
  }

  @override
  void didUpdateWidget(UpscalingComparisonDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialEngine != oldWidget.initialEngine) {
      _engine = _candidate(widget.initialEngine);
    }
    if (widget.initialNativeSize != oldWidget.initialNativeSize) {
      _nativeSize = widget.initialNativeSize;
    }
    if (widget.dsPreset != oldWidget.dsPreset) _ds = widget.dsPreset;
    if (widget.nvlPreset != oldWidget.nvlPreset) _nvl = widget.nvlPreset;
    if (widget.dsSharpness != oldWidget.dsSharpness) {
      _sharpness = widget.dsSharpness;
    }
    if (widget.anime4kMode != oldWidget.anime4kMode) {
      _mode = _enabledMode(widget.anime4kMode);
    }
    if (widget.anime4kQuality != oldWidget.anime4kQuality) {
      _quality = widget.anime4kQuality;
    }
    _queue();
  }

  CunnyPreset get _selectedPreset => switch (_engine) {
    UpscalingEngine.cunnyDs => _ds,
    UpscalingEngine.hybrid => _nvl,
    UpscalingEngine.anime4k ||
    UpscalingEngine.off => CunnyPreset.ultraPerformance,
  };

  _PreviewKey get _selection {
    final anime4k = _engine == UpscalingEngine.anime4k;
    final ds = _engine == UpscalingEngine.cunnyDs;
    final folder = anime4k ? widget.anime4kShaderDirectory?.trim() : null;
    return (
      engine: _engine,
      anime4kMode: anime4k ? _mode : Anime4kMode.a,
      anime4kQuality: anime4k ? _quality : Anime4kQuality.m,
      anime4kShaderDirectory: folder == '' ? null : folder,
      anime4kShaderRevision: anime4k ? widget.anime4kShaderRevision : 0,
      // A restore-only frame is independent of every NVL checkpoint.
      cunnyPreset: _engine == UpscalingEngine.hybrid && _nativeSize
          ? CunnyPreset.ultraPerformance
          : _selectedPreset,
      nativeSize: _engine.isCunny && _nativeSize,
      sharpness: ds ? _sharpness : CunnyDsSharpness.original,
    );
  }

  // This method is called only from widget lifecycle, a choice, or Retry.
  // Wiping and Flutter rebuilds never ask for new work.
  void _queue({bool immediate = false, bool retry = false}) {
    final key = _selection;
    if (!retry && key == _target) return;
    _target = key;
    ++_revision;
    _timer?.cancel();
    _due = false;

    final cached = _pairs.remove(key);
    if (!retry && cached != null) {
      _pairs[key] = cached;
      _result = cached;
      return;
    }
    // Never label a previous effect or an old strength as the current one.
    _result = null;
    if (immediate) {
      _due = true;
      _drain();
    } else {
      _timer = Timer(_settle, () {
        _due = true;
        _drain();
      });
    }
  }

  void _drain() {
    if (!mounted || !_due || _rendering) return;
    _due = false;
    _rendering = true;
    unawaited(_render(_target!, _revision));
  }

  Future<Uint8List> _loadSource() async {
    final buffer = await rootBundle.load(_sourceAssetPath);
    return buffer.buffer.asUint8List(
      buffer.offsetInBytes,
      buffer.lengthInBytes,
    );
  }

  Future<void> _render(_PreviewKey key, int revision) async {
    bool stale() => !mounted || revision != _revision;
    final loading = _source ??= _loadSource();
    try {
      final source = await loading.catchError((Object error, StackTrace stack) {
        // Do not permanently retain a failed bundle read.
        if (identical(_source, loading)) _source = null;
        Error.throwWithStackTrace(error, stack);
      });
      if (stale()) return;
      var result = await ref
          .read(upscalingPreviewRendererProvider)
          .render(
            UpscalingPreviewRequest(
              engine: key.engine,
              sourceImageBytes: source,
              anime4kShaderDirectory: key.anime4kShaderDirectory,
              anime4kMode: key.anime4kMode,
              anime4kQuality: key.anime4kQuality,
              cunnyPreset: key.cunnyPreset,
              nativeSize: key.nativeSize,
              sharpness: key.sharpness,
            ),
            isCancelled: stale,
          );
      if (stale()) return;
      if (result.unavailableReason == null) {
        if (!_isPair(result)) {
          result = const UpscalingPreviewResult.unavailable(
            UpscalingPreviewUnavailable.failed,
          );
        } else {
          _remember(key, result);
        }
      }
      setState(() => _result = result);
    } catch (_) {
      if (!stale()) {
        setState(() {
          _result = const UpscalingPreviewResult.unavailable(
            UpscalingPreviewUnavailable.failed,
          );
        });
      }
    } finally {
      _rendering = false;
      // Leave only one frame renderer live at a time, even while the viewer
      // rapidly picks options whose cancelled jobs still owe teardown.
      _drain();
    }
  }

  static bool _isPair(UpscalingPreviewResult r) {
    final width = r.width;
    final height = r.height;
    return r.originalPng?.isNotEmpty == true &&
        r.enhancedPng?.isNotEmpty == true &&
        width != null &&
        height != null &&
        width > 0 &&
        height > 0 &&
        width <= 512 &&
        height <= 512;
  }

  void _remember(_PreviewKey key, UpscalingPreviewResult pair) {
    int weight(UpscalingPreviewResult r) =>
        r.originalPng!.lengthInBytes + r.enhancedPng!.lengthInBytes;
    var total = weight(pair);
    if (total > _maxCacheBytes) return;
    for (final entry in _pairs.values) {
      total += weight(entry);
    }
    _pairs[key] = pair;
    while (_pairs.length > _maxPairs || total > _maxCacheBytes) {
      total -= weight(_pairs.remove(_pairs.keys.first)!);
    }
  }

  @override
  void dispose() {
    ++_revision;
    _timer?.cancel();
    _pairs.clear();
    _result = null;
    _source = null;
    _fraction.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = AppLocalizations.of(context)!;
    final isDS = _engine == UpscalingEngine.cunnyDs;
    final hybrid = _engine == UpscalingEngine.hybrid;
    final native = _engine.isCunny && _nativeSize;
    final label = switch (_engine) {
      UpscalingEngine.off || UpscalingEngine.anime4k =>
        'Anime4K · ${_mode.label} (${_quality.suffix})',
      UpscalingEngine.cunnyDs =>
        'CuNNy ${cunnyModelForPreset(_ds, ds: true)} DS',
      UpscalingEngine.hybrid => hybridPipelineLabel(_nvl, restoreOnly: native),
    };
    final result = _result;
    final pair = result != null && result.unavailableReason == null
        ? result
        : null;

    Widget chip(String key, String title, bool selected, VoidCallback select) {
      return ChoiceChip(
        key: ValueKey('preview-$key'),
        label: Text(title),
        selected: selected,
        onSelected: (value) {
          if (!value || selected) return;
          setState(() {
            select();
            _queue();
          });
        },
      );
    }

    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          appText(
            context,
            english: 'Drag the divider: original on the left, processed on the right. This sample does not change playback settings.',
            arabic: 'اسحب الفاصل: الأصل على اليسار، والتحسين على اليمين. المقارنة على صورة اختبار ولا تغيّر إعدادات المشغّل.',
          ),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final engine in const [
              UpscalingEngine.anime4k,
              UpscalingEngine.cunnyDs,
              UpscalingEngine.hybrid,
            ])
              chip(
                'engine-${engine.name}',
                engine.label(s),
                _engine == engine,
                () => _engine = engine,
              ),
          ],
        ),
        const SizedBox(height: 6),
        if (_engine == UpscalingEngine.anime4k) ...[
          Wrap(
            spacing: 4,
            runSpacing: 2,
            children: [
              for (final m in Anime4kMode.values)
                if (m != Anime4kMode.off)
                  chip('mode-${m.name}', m.label, _mode == m, () => _mode = m),
            ],
          ),
          Wrap(
            spacing: 4,
            runSpacing: 2,
            children: [
              for (final q in Anime4kQuality.values)
                chip(
                  'quality-${q.name}',
                  q.suffix,
                  _quality == q,
                  () => _quality = q,
                ),
            ],
          ),
        ] else ...[
          if (!(hybrid && native))
            Wrap(
              spacing: 4,
              runSpacing: 2,
              children: [
                for (final p in CunnyPreset.values)
                  chip(
                    'preset-${p.name}',
                    p.label(s),
                    _selectedPreset == p,
                    () {
                      if (hybrid) {
                        _nvl = p;
                      } else {
                        _ds = p;
                      }
                    },
                  ),
              ],
            ),
          Wrap(
            spacing: 4,
            children: [
              chip(
                '2x',
                appText(context, english: '2× upscale', arabic: 'تكبير ٢×'),
                !native,
                () => _nativeSize = false,
              ),
              chip(
                '1x',
                appText(
                  context,
                  english: 'Native size (1×)',
                  arabic: 'الدقة الأصلية (١×)',
                ),
                native,
                () => _nativeSize = true,
              ),
            ],
          ),
          if (hybrid && native)
            Text(
              appText(
                context,
                english: 'Only line restoration is active. Select 2× to compare upscaling presets.',
                arabic: 'تعمل استعادة الخطوط وحدها. اختر تكبير ٢× لمقارنة درجات التكبير.',
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          if (isDS) ...[
            Text(
              appText(
                context,
                english: 'Preview sharpness',
                arabic: 'حدة المعاينة',
              ),
              style: Theme.of(context).textTheme.labelLarge,
            ),
            Wrap(
              spacing: 4,
              children: [
                for (final strength in CunnyDsSharpness.values)
                  chip(
                    'sharpness-${strength.name}',
                    strength.label(s),
                    _sharpness == strength,
                    () => _sharpness = strength,
                  ),
              ],
            ),
          ],
        ],
        const SizedBox(height: 10),
        if (pair == null) _previewState(context, result?.unavailableReason),
        _SplitSample(
          original: pair == null
              ? const ResizeImage(AssetImage(_sourceAssetPath), width: 256)
              : MemoryImage(pair.originalPng!),
          processed: pair == null ? null : MemoryImage(pair.enhancedPng!),
          processedLabel: label,
          fraction: _fraction,
          aspect: pair == null ? 1 : pair.width! / pair.height!,
        ),
        if (pair != null)
          Text(
            native
                ? appText(
                    context,
                    english: 'No enlargement. Both sides use the same source dimensions.',
                    arabic: 'بدون تكبير. الصورتان بنفس دقة المصدر.',
                  )
                : appText(
                    context,
                    english: '2× comparison. The original uses normal scaling with the same framing.',
                    arabic: 'مقارنة بتكبير ٢×. الأصل معروض بالتكبير العادي وبنفس التأطير.',
                  ),
            style: Theme.of(context).textTheme.bodySmall,
          ),
      ],
    );
    if (widget.embedded) return body;
    return AlertDialog(
      title: Text(s.upscalingPreview),
      content: SizedBox(width: 420, child: SingleChildScrollView(child: body)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.close),
        ),
      ],
    );
  }

  Widget _previewState(
    BuildContext context,
    UpscalingPreviewUnavailable? reason,
  ) {
    final s = AppLocalizations.of(context)!;
    final label = switch (reason) {
      null => appText(
        context,
        english: 'Preparing comparison. Showing only the original.',
        arabic: 'جارٍ تجهيز المقارنة. الصورة المعروضة بدون تحسين.',
      ),
      UpscalingPreviewUnavailable.unsupported => appText(
        context,
        english: 'This device cannot render this preview. Showing only the original.',
        arabic:
            'هذا الجهاز لا يدعم عرض هذه المقارنة. الصورة المعروضة بدون تحسين.',
      ),
      UpscalingPreviewUnavailable.shadersMissing => appText(
        context,
        english: 'The required preview shader files are unavailable. Showing only the original.',
        arabic: 'ملفات المعالجة اللازمة للمقارنة غير متوفرة. الصورة المعروضة بدون تحسين.',
      ),
      UpscalingPreviewUnavailable.invalidInput ||
      UpscalingPreviewUnavailable.failed ||
      UpscalingPreviewUnavailable.cancelled => appText(
        context,
        english: 'Could not render the comparison. Showing only the original.',
        arabic: 'تعذّر تجهيز المقارنة. الصورة المعروضة بدون تحسين.',
      ),
    };
    return Semantics(
      liveRegion: true,
      child: Wrap(
        spacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            label,
            key: ValueKey('preview-state-${reason?.name ?? 'loading'}'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (reason != null &&
              reason != UpscalingPreviewUnavailable.unsupported)
            TextButton(
              key: const ValueKey('preview-retry'),
              onPressed: () =>
                  setState(() => _queue(immediate: true, retry: true)),
              child: Text(s.retry),
            ),
        ],
      ),
    );
  }
}

/// Sliding the divider repaints the clip, never rebuilds or decodes the pair.
class _SplitSample extends StatefulWidget {
  const _SplitSample({
    required this.original,
    required this.processed,
    required this.processedLabel,
    required this.fraction,
    required this.aspect,
  });

  final ImageProvider<Object> original;
  final ImageProvider<Object>? processed;
  final String processedLabel;
  final ValueNotifier<double> fraction;
  final double aspect;

  @override
  State<_SplitSample> createState() => _SplitSampleState();
}

class _SplitSampleState extends State<_SplitSample> {
  late ImageConfiguration _configuration;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _configuration = createLocalImageConfiguration(context);
  }

  @override
  void didUpdateWidget(_SplitSample oldWidget) {
    super.didUpdateWidget(oldWidget);
    final config = _configuration;
    for (final old in [oldWidget.original, oldWidget.processed]) {
      if (old is! MemoryImage ||
          old == widget.original ||
          old == widget.processed)
        continue;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || old != widget.original && old != widget.processed) {
          unawaited(old.evict(configuration: config));
        }
      });
    }
  }

  @override
  void dispose() {
    // Drop decoded preview textures; the route-local LRU only retains bounded
    // compressed bytes. A shared, original thumbnail can remain in Flutter's
    // ordinary image cache, like any other single asset.
    for (final image in [widget.original, widget.processed]) {
      if (image is MemoryImage)
        unawaited(image.evict(configuration: _configuration));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final processed = widget.processed;
    final fraction = widget.fraction;
    Widget sample(ImageProvider<Object> source) => Image(
      image: source,
      fit: BoxFit.contain,
      excludeFromSemantics: true,
      errorBuilder: (_, _, _) =>
          Center(child: Text(strings.upscalingPreviewUnavailable)),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 300),
          child: AspectRatio(
            aspectRatio: widget.aspect,
            child: LayoutBuilder(
              builder: (context, constraints) {
                void setDivider(Offset position) {
                  if (constraints.maxWidth > 0) {
                    fraction.value = (position.dx / constraints.maxWidth).clamp(
                      0,
                      1,
                    );
                  }
                }

                return GestureDetector(
                  key: const ValueKey('preview-image-drag'),
                  excludeFromSemantics: true,
                  onTapDown: processed == null
                      ? null
                      : (details) => setDivider(details.localPosition),
                  onHorizontalDragStart: processed == null
                      ? null
                      : (details) => setDivider(details.localPosition),
                  onHorizontalDragUpdate: processed == null
                      ? null
                      : (details) => setDivider(details.localPosition),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: processed == null
                        ? sample(widget.original)
                        : Stack(
                            fit: StackFit.expand,
                            children: [
                              sample(processed),
                              ClipRect(
                                clipper: _LeftClip(fraction),
                                child: sample(widget.original),
                              ),
                              ValueListenableBuilder<double>(
                                valueListenable: fraction,
                                child: const VerticalDivider(
                                  width: 1,
                                  thickness: 1,
                                  color: Colors.white,
                                ),
                                builder: (_, value, child) => Align(
                                  alignment: Alignment(2 * value - 1, 0),
                                  child: child,
                                ),
                              ),
                            ],
                          ),
                  ),
                );
              },
            ),
          ),
        ),
        if (processed != null) ...[
          Directionality(
            textDirection: TextDirection.ltr,
            child: ValueListenableBuilder<double>(
              valueListenable: fraction,
              builder: (_, value, _) => Slider(
                key: const ValueKey('preview-divider'),
                value: value,
                semanticFormatterCallback: (v) =>
                    '${strings.cunnyPreviewSlider}: ${(100 * v).round()}%',
                onChanged: (v) => fraction.value = v,
              ),
            ),
          ),
          Wrap(
            textDirection: TextDirection.ltr,
            alignment: WrapAlignment.spaceBetween,
            children: [
              TextButton(
                key: const ValueKey('preview-original'),
                onPressed: () => fraction.value = 1,
                child: Text(strings.upscalingOriginal),
              ),
              TextButton(
                key: const ValueKey('preview-processed'),
                onPressed: () => fraction.value = 0,
                child: Text(
                  widget.processedLabel,
                  textDirection: TextDirection.ltr,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _LeftClip extends CustomClipper<Rect> {
  _LeftClip(this.fraction) : super(reclip: fraction);
  final ValueListenable<double> fraction;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * fraction.value, size.height);

  @override
  bool shouldReclip(_LeftClip oldClipper) => fraction != oldClipper.fraction;
}
