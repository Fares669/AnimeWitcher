import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../../core/utils/localized_text.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../player/data/anime4k.dart';
import '../../../player/data/cunny_model_profiles.dart';
import '../../../player/data/upscaling_preferences.dart';

/// Compare two *aligned recordings* of the same pixels. This is intentionally
/// not backed by a second player. Local choices cannot modify playback.
class UpscalingComparisonDialog extends StatefulWidget {
  const UpscalingComparisonDialog({
    super.key,
    required this.initialEngine,
    required this.softPreset,
    required this.dsPreset,
    required this.anime4kMode,
    required this.anime4kQuality,
    this.embedded = false,
    this.initialNativeSize = false,
  });

  final UpscalingEngine initialEngine;
  final CunnyPreset softPreset;
  final CunnyPreset dsPreset;
  final Anime4kMode anime4kMode;
  final Anime4kQuality anime4kQuality;
  final bool embedded;
  final bool initialNativeSize;

  @override
  State<UpscalingComparisonDialog> createState() =>
      _UpscalingComparisonDialogState();
}

class _UpscalingComparisonDialogState extends State<UpscalingComparisonDialog> {
  late UpscalingEngine _engine = _candidate(widget.initialEngine);
  late Anime4kMode _mode = _enabledMode(widget.anime4kMode);
  late Anime4kQuality _quality = widget.anime4kQuality;
  late CunnyPreset _soft = widget.softPreset;
  late CunnyPreset _ds = widget.dsPreset;
  late bool _nativeSize = widget.initialNativeSize;

  // If playback is Off the comparison can still demo an effect without
  // turning it on. Off is always the fixed left-hand reference.
  static UpscalingEngine _candidate(UpscalingEngine e) =>
      e == UpscalingEngine.off ? UpscalingEngine.anime4k : e;
  static Anime4kMode _enabledMode(Anime4kMode m) =>
      m == Anime4kMode.off ? Anime4kMode.a : m;

  @override
  void didUpdateWidget(UpscalingComparisonDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialEngine != oldWidget.initialEngine) {
      _engine = _candidate(widget.initialEngine);
    }
    if (widget.initialNativeSize != oldWidget.initialNativeSize) {
      _nativeSize = widget.initialNativeSize;
    }
    if (widget.softPreset != oldWidget.softPreset) _soft = widget.softPreset;
    if (widget.dsPreset != oldWidget.dsPreset) _ds = widget.dsPreset;
    if (widget.anime4kMode != oldWidget.anime4kMode) {
      _mode = _enabledMode(widget.anime4kMode);
    }
    if (widget.anime4kQuality != oldWidget.anime4kQuality) {
      _quality = widget.anime4kQuality;
    }
  }

  static String _presetText(CunnyPreset preset, AppLocalizations strings) =>
      switch (preset) {
        CunnyPreset.ultraPerformance => strings.cunnyUltraPerformance,
        CunnyPreset.performance => strings.cunnyPerformance,
        CunnyPreset.balanced => strings.cunnyBalanced,
        CunnyPreset.quality => strings.cunnyQuality,
        CunnyPreset.ultraQuality => strings.cunnyUltraQuality,
      };

  @override
  Widget build(BuildContext context) {
    final s = AppLocalizations.of(context)!;
    final isDS = _engine == UpscalingEngine.cunnyDs;
    final native = isDS && _nativeSize;
    final model = cunnyModelForPreset(isDS ? _ds : _soft, ds: isDS);
    final stem = native ? 'native-' : '';
    final label = switch (_engine) {
      UpscalingEngine.off || UpscalingEngine.anime4k =>
        'Anime4K · ${_mode.label} (${_quality.suffix})',
      UpscalingEngine.cunny => 'CuNNy $model SOFT',
      UpscalingEngine.cunnyDs => 'CuNNy $model DS',
    };
    final candidate = switch (_engine) {
      UpscalingEngine.off ||
      UpscalingEngine.anime4k => 'anime4k-${_mode.name}-${_quality.name}',
      UpscalingEngine.cunny => 'soft-$model',
      UpscalingEngine.cunnyDs => '${stem}ds-$model',
    };

    Widget chip(String key, String title, bool selected, VoidCallback select) {
      return ChoiceChip(
        key: ValueKey('preview-$key'),
        label: Text(title),
        selected: selected,
        onSelected: (value) {
          if (value) setState(select);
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
            english: 'Drag the divider: original on the left, processed on the right. This is a sample, not your episode; preview controls do not change playback.',
            arabic: 'اسحب الفاصل: الأصل على اليسار، والتحسين على اليمين. هذه لقطة اختبار، ولا تغيّر المقارنة إعدادات المشغّل.',
          ),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final (engine, name) in const [
              (UpscalingEngine.anime4k, 'Anime4K'),
              (UpscalingEngine.cunny, 'CuNNy SOFT'),
              (UpscalingEngine.cunnyDs, 'CuNNy DS'),
            ])
              chip(
                'engine-${engine.name}',
                name,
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
          Wrap(
            spacing: 4,
            runSpacing: 2,
            children: [
              for (final p in CunnyPreset.values)
                chip(
                  'preset-${p.name}',
                  _presetText(p, s),
                  (isDS ? _ds : _soft) == p,
                  () {
                    if (isDS) {
                      _ds = p;
                    } else {
                      _soft = p;
                    }
                  },
                ),
            ],
          ),
          if (isDS)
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
        ],
        const SizedBox(height: 10),
        _SplitSample(
          original: AssetImage('assets/images/upscaling/${stem}original.webp'),
          processed: AssetImage('assets/images/upscaling/$candidate.webp'),
          processedLabel: label,
        ),
        Text(
          native
              ? appText(
                  context,
                  english: 'No enlargement: 256 × 256 on both sides.',
                  arabic: 'بدون تكبير: الصورتان من إطار 256 × 256.',
                )
              : appText(
                  context,
                  english: '256 × 256 to 512 × 512. The original uses standard scaling; both sides show the same framing.',
                  arabic: 'من 256 × 256 إلى 512 × 512. الأصل معروض بالتكبير العادي؛ والتأطير متطابق.',
                ),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (isDS)
          Text(
            s.cunnyDsSharpnessPreview,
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
}

/// Sliding the divider repaints the clip, never rebuilds or decodes the pair.
class _SplitSample extends StatefulWidget {
  const _SplitSample({
    required this.original,
    required this.processed,
    required this.processedLabel,
  });

  final AssetImage original;
  final AssetImage processed;
  final String processedLabel;

  @override
  State<_SplitSample> createState() => _SplitSampleState();
}

class _SplitSampleState extends State<_SplitSample> {
  final _fraction = ValueNotifier<double>(0.5);
  late ImageConfiguration _configuration;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _configuration = createLocalImageConfiguration(context);
  }

  @override
  void didUpdateWidget(_SplitSample oldWidget) {
    super.didUpdateWidget(oldWidget);
    for (final old in [oldWidget.original, oldWidget.processed]) {
      if (old == widget.original || old == widget.processed) continue;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || old != widget.original && old != widget.processed) {
          unawaited(old.evict(configuration: _configuration));
        }
      });
    }
  }

  @override
  void dispose() {
    _fraction.dispose();
    unawaited(widget.original.evict(configuration: _configuration));
    unawaited(widget.processed.evict(configuration: _configuration));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    Widget sample(AssetImage source) => Image(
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
            aspectRatio: 1,
            child: LayoutBuilder(
              builder: (context, constraints) {
                void setDivider(Offset position) {
                  if (constraints.maxWidth > 0) {
                    _fraction.value = (position.dx / constraints.maxWidth)
                        .clamp(0, 1);
                  }
                }

                return GestureDetector(
                  key: const ValueKey('preview-image-drag'),
                  excludeFromSemantics: true,
                  onTapDown: (details) => setDivider(details.localPosition),
                  onHorizontalDragStart: (details) =>
                      setDivider(details.localPosition),
                  onHorizontalDragUpdate: (details) =>
                      setDivider(details.localPosition),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        sample(widget.processed),
                        ClipRect(
                          clipper: _LeftClip(_fraction),
                          child: sample(widget.original),
                        ),
                        ValueListenableBuilder<double>(
                          valueListenable: _fraction,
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
        Directionality(
          textDirection: TextDirection.ltr,
          child: ValueListenableBuilder<double>(
            valueListenable: _fraction,
            builder: (_, value, _) => Slider(
              key: const ValueKey('preview-divider'),
              value: value,
              semanticFormatterCallback: (v) =>
                  '${strings.cunnyPreviewSlider}: ${(100 * v).round()}%',
              onChanged: (v) => _fraction.value = v,
            ),
          ),
        ),
        Wrap(
          textDirection: TextDirection.ltr,
          alignment: WrapAlignment.spaceBetween,
          children: [
            TextButton(
              key: const ValueKey('preview-original'),
              onPressed: () => _fraction.value = 1,
              child: Text(strings.upscalingOriginal),
            ),
            TextButton(
              key: const ValueKey('preview-processed'),
              onPressed: () => _fraction.value = 0,
              child: Text(
                widget.processedLabel,
                textDirection: TextDirection.ltr,
              ),
            ),
          ],
        ),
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
