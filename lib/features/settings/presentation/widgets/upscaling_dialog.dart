import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../l10n/generated/app_localizations.dart';
import '../../../player/data/anime4k.dart';
import '../../../player/data/cunny_model_profiles.dart';
import '../../../player/data/upscaling_preferences.dart';
import '../../../player/data/upscaling_runtime.dart';
import '../player_settings_provider.dart';
import 'anime4k_dialog.dart';

extension UpscalingEngineLabel on UpscalingEngine {
  String label(AppLocalizations strings) => switch (this) {
    UpscalingEngine.off => strings.off,
    UpscalingEngine.anime4k => 'Anime4K',
    UpscalingEngine.cunny => 'CuNNy',
  };
}

extension CunnyPresetLabel on CunnyPreset {
  String label(AppLocalizations strings) => switch (this) {
    CunnyPreset.ultraPerformance => strings.cunnyUltraPerformance,
    CunnyPreset.performance => strings.cunnyPerformance,
    CunnyPreset.balanced => strings.cunnyBalanced,
    CunnyPreset.quality => strings.cunnyQuality,
    CunnyPreset.ultraQuality => strings.cunnyUltraQuality,
  };
}

/// Called from both the app settings and the active player. Do not blur the
/// live video, open a second player, or touch a GPU backend to draw this menu.
Future<void> showUpscalingSettings(
  BuildContext context, {
  ValueListenable<CunnyPlaybackStatus>? playbackStatus,
}) => showDialog<void>(
  context: context,
  builder: (_) => UpscalingSettingsDialog(playbackStatus: playbackStatus),
);

class UpscalingSettingsDialog extends ConsumerStatefulWidget {
  const UpscalingSettingsDialog({super.key, this.playbackStatus});

  final ValueListenable<CunnyPlaybackStatus>? playbackStatus;

  @override
  ConsumerState<UpscalingSettingsDialog> createState() =>
      _UpscalingSettingsDialogState();
}

class _UpscalingSettingsDialogState
    extends ConsumerState<UpscalingSettingsDialog> {
  bool _saving = false;
  bool _saveFailed = false;

  Future<void> _save(
    Future<void> Function(PlayerSettingsNotifier) write,
  ) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    try {
      await write(ref.read(playerSettingsProvider.notifier));
    } catch (_) {
      if (mounted) setState(() => _saveFailed = true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final settings = ref.watch(playerSettingsProvider);
    final current = settings.asData?.value;
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(strings.upscalingEngine),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: current == null
              ? settings.hasError
                    ? TextButton(
                        onPressed: () => ref.invalidate(playerSettingsProvider),
                        child: Text(strings.retry),
                      )
                    : const Center(child: CircularProgressIndicator())
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(strings.upscalingPreferenceHint),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        for (final engine in UpscalingEngine.values)
                          ChoiceChip(
                            key: ValueKey('upscaling-engine-${engine.name}'),
                            label: Text(engine.label(strings)),
                            selected: engine == current.upscalingEngine,
                            onSelected: _saving
                                ? null
                                : (_) {
                                    if (engine == current.upscalingEngine)
                                      return;
                                    _save((notifier) async {
                                      await notifier.setUpscalingEngine(engine);
                                      // Selecting Anime4K explicitly should produce
                                      // a picture change once its shader pack exists.
                                      // Do not change any old mode during migration.
                                      if (engine == UpscalingEngine.anime4k &&
                                          current.anime4kMode ==
                                              Anime4kMode.off) {
                                        await notifier.setAnime4kMode(
                                          Anime4kMode.a,
                                        );
                                      }
                                    });
                                  },
                          ),
                      ],
                    ),
                    if (current.upscalingEngine == UpscalingEngine.anime4k) ...[
                      if (current.anime4kShaderDirectory.trim().isEmpty)
                        Text(
                          strings.upscalingAnime4kNeedsShaders,
                          style: theme.textTheme.bodySmall,
                        ),
                      TextButton.icon(
                        icon: const Icon(Icons.tune),
                        label: Text(strings.upscalingSetupAnime4k),
                        onPressed: () => showAnime4kDialog(context, ref),
                      ),
                    ],
                    if (current.upscalingEngine == UpscalingEngine.cunny) ...[
                      if (widget.playbackStatus case final status?)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: ValueListenableBuilder<CunnyPlaybackStatus>(
                            valueListenable: status,
                            builder: (_, state, _) => Text(switch (state) {
                              CunnyPlaybackStatus.inactive =>
                                strings.cunnyStatusInactive,
                              CunnyPlaybackStatus.checking =>
                                strings.cunnyStatusChecking,
                              CunnyPlaybackStatus.active =>
                                strings.cunnyStatusActive,
                              CunnyPlaybackStatus.notNeeded =>
                                strings.cunnyStatusNotNeeded,
                              CunnyPlaybackStatus.unsupported =>
                                strings.cunnyStatusUnsupported,
                            }),
                          ),
                        ),
                      const Divider(height: 24),
                      Text(
                        strings.cunnyPreset,
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          for (final preset in CunnyPreset.values)
                            ChoiceChip(
                              key: ValueKey('cunny-preset-${preset.name}'),
                              label: Text(preset.label(strings)),
                              selected: current.cunnyPreset == preset,
                              onSelected: _saving
                                  ? null
                                  : (_) {
                                      if (preset != current.cunnyPreset) {
                                        _save(
                                          (notifier) =>
                                              notifier.setCunnyPreset(preset),
                                        );
                                      }
                                    },
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        cunnyModelStem(current.cunnyPreset),
                        textDirection: TextDirection.ltr,
                      ),
                      Text(
                        strings.cunnyPresetHint,
                        style: theme.textTheme.bodySmall,
                      ),
                      TextButton(
                        key: const ValueKey('open-cunny-license'),
                        onPressed: () => _showModelLicense(context),
                        child: const Text(
                          'CuNNy © 2024 funnyplanter · LGPL-3.0-or-later',
                        ),
                      ),
                    ],
                    if (_saveFailed)
                      Text(
                        strings.upscalingSaveFailed,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    const SizedBox(height: 12),
                    TextButton.icon(
                      key: const ValueKey('open-cunny-comparison'),
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => const CunnyComparisonDialog(),
                      ),
                      icon: const Icon(Icons.compare_rounded),
                      label: Text(strings.upscalingPreview),
                    ),
                  ],
                ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.close),
        ),
      ],
    );
  }
}

Future<void> _showModelLicense(BuildContext context) {
  final strings = AppLocalizations.of(context)!;
  // Do not register an eager bundle read at application startup.
  final license = Future.wait([
    for (final name in const ['NOTICE.txt', 'COPYING.LESSER', 'COPYING'])
      rootBundle.loadString('assets/cunny/licenses/$name', cache: false),
  ]).then((parts) => parts.join('\n\n'));
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(strings.cunnyLicense),
      content: SizedBox(
        width: 460,
        child: FutureBuilder<String>(
          future: license,
          builder: (_, snapshot) {
            if (snapshot.hasError) return Text(strings.cunnyLicenseUnavailable);
            if (!snapshot.hasData)
              return const Center(child: CircularProgressIndicator());
            return SingleChildScrollView(
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: SelectableText(snapshot.requireData),
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.close),
        ),
      ],
    ),
  );
}

/// One recorded A/B render: same source, same output dimensions and framing.
/// This never temporarily changes the viewer's selected engine or creates
/// a second pipeline. Neither small image is loaded until this route opens.
class CunnyComparisonDialog extends StatefulWidget {
  const CunnyComparisonDialog({super.key});

  @override
  State<CunnyComparisonDialog> createState() => _CunnyComparisonDialogState();
}

class _CunnyComparisonDialogState extends State<CunnyComparisonDialog> {
  final _original = ValueNotifier<double>(0.5);
  bool _usingAnime4k = false;
  static const _anime4kAsset = AssetImage(
    'docs/cunny/benchmarks/visual/anime4k.png',
  );
  static const _originalAsset = AssetImage(
    'docs/cunny/benchmarks/visual/off.png',
  );
  static const _filteredAsset = AssetImage(
    'docs/cunny/benchmarks/visual/cunny.png',
  );
  late ImageConfiguration _imageConfiguration;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _imageConfiguration = createLocalImageConfiguration(context);
  }

  @override
  void dispose() {
    _original.dispose();
    // These private, route-only previews should not retain decoded textures
    // in the application's image cache after the viewer closes.
    unawaited(_originalAsset.evict(configuration: _imageConfiguration));
    unawaited(_anime4kAsset.evict(configuration: _imageConfiguration));
    unawaited(_filteredAsset.evict(configuration: _imageConfiguration));
    super.dispose();
  }

  void _changeReference(bool useAnime4k) {
    if (_usingAnime4k == useAnime4k) return;
    setState(() => _usingAnime4k = useAnime4k);
    // Only keep the selected pair, even if the viewer stays on this route.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _usingAnime4k != useAnime4k) return;
      unawaited(
        (_usingAnime4k ? _originalAsset : _anime4kAsset).evict(
          configuration: _imageConfiguration,
        ),
      );
    });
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
    return AlertDialog(
      title: Text(strings.upscalingPreview),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(strings.cunnyPreviewCaption),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                children: [
                  ChoiceChip(
                    key: const ValueKey('cunny-baseline-off'),
                    label: const Text('Spline36'),
                    selected: !_usingAnime4k,
                    onSelected: (_) => _changeReference(false),
                  ),
                  ChoiceChip(
                    key: const ValueKey('cunny-baseline-anime4k'),
                    label: const Text('Anime4K · A (S)'),
                    selected: _usingAnime4k,
                    onSelected: (_) => _changeReference(true),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 256),
                child: AspectRatio(
                  aspectRatio: 1,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      sample(_filteredAsset),
                      ClipRect(
                        clipper: _OriginalPart(_original),
                        child: sample(
                          _usingAnime4k ? _anime4kAsset : _originalAsset,
                        ),
                      ),
                      ValueListenableBuilder<double>(
                        valueListenable: _original,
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
              ),
              Directionality(
                textDirection: TextDirection.ltr,
                child: ValueListenableBuilder<double>(
                  valueListenable: _original,
                  builder: (_, value, _) => Slider(
                    value: value,
                    semanticFormatterCallback: (v) =>
                        '${strings.cunnyPreviewSlider}: ${(100 * v).round()}%',
                    onChanged: (value) => _original.value = value,
                  ),
                ),
              ),
              Row(
                textDirection: TextDirection.ltr,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton(
                    key: const ValueKey('cunny-compare-original'),
                    onPressed: () => _original.value = 1,
                    child: Text(
                      _usingAnime4k
                          ? 'Anime4K · A (S)'
                          : strings.upscalingOriginal,
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('cunny-compare-processed'),
                    onPressed: () => _original.value = 0,
                    child: const Text('CuNNy'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.close),
        ),
      ],
    );
  }
}

class _OriginalPart extends CustomClipper<Rect> {
  _OriginalPart(this.fraction) : super(reclip: fraction);
  final ValueNotifier<double> fraction;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * fraction.value, size.height);

  @override
  bool shouldReclip(_OriginalPart old) => fraction != old.fraction;
}
