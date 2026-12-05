import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../l10n/generated/app_localizations.dart';
import '../../../player/data/anime4k.dart';
import '../../../player/data/cunny_model_profiles.dart';
import '../../../player/data/upscaling_preferences.dart';
import '../../../player/data/upscaling_runtime.dart';
import '../../../player/presentation/upscaling_labels.dart';
import '../../../player/presentation/widgets/anime4k_sample_preview.dart';
import '../player_settings_provider.dart';
import 'anime4k_dialog.dart';
import 'upscaling_comparison.dart';

export '../../../player/presentation/upscaling_labels.dart';
export 'upscaling_comparison.dart';

/// One home for all enhancement settings. Playback status and the optional
/// refresh callback belong to the existing player, never a new renderer.
Future<void> showUpscalingSettings(
  BuildContext context, {
  ValueListenable<CunnyPlaybackStatus>? playbackStatus,
  Future<void> Function()? onAnime4kShadersReplaced,
}) => showDialog<void>(
  context: context,
  builder: (_) => UpscalingSettingsDialog(
    playbackStatus: playbackStatus,
    onAnime4kShadersReplaced: onAnime4kShadersReplaced,
  ),
);

enum _Preview { hidden, comparison, customShader }

class UpscalingSettingsDialog extends ConsumerStatefulWidget {
  const UpscalingSettingsDialog({
    super.key,
    this.playbackStatus,
    this.onAnime4kShadersReplaced,
  });

  final ValueListenable<CunnyPlaybackStatus>? playbackStatus;
  final Future<void> Function()? onAnime4kShadersReplaced;

  @override
  ConsumerState<UpscalingSettingsDialog> createState() =>
      _UpscalingSettingsDialogState();
}

class _UpscalingSettingsDialogState
    extends ConsumerState<UpscalingSettingsDialog> {
  bool _saving = false;
  bool _saveFailed = false;
  // Neither entry point starts a preview renderer until the user asks.
  _Preview _preview = _Preview.hidden;
  int _anime4kShaderRevision = 0;

  Future<void> _refreshReplacedShaders() async {
    if (!mounted) return;
    setState(() => _anime4kShaderRevision++);
    await widget.onAnime4kShadersReplaced?.call();
  }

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
    final engine = current?.upscalingEngine ?? UpscalingEngine.off;
    final ds = engine == UpscalingEngine.cunnyDs;
    final nvl = engine == UpscalingEngine.cunny2;
    final preset = switch (engine.cunnyFamily) {
      CunnyFamily.soft => current?.cunnyPreset,
      CunnyFamily.ds => current?.cunnyDsPreset,
      CunnyFamily.nvl => current?.cunnyNvlPreset,
      null => null,
    };
    return AlertDialog(
      title: Text(strings.upscalingEngine),
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      content: SizedBox(
        width: 430,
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
                                    if (_preview == _Preview.customShader) {
                                      _preview = _Preview.hidden;
                                    }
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
                    if (engine.isCunny) ...[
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
                              CunnyPlaybackStatus.activeNativeSize =>
                                strings.cunnyDsStatusNative,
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
                          for (final option in CunnyPreset.values)
                            ChoiceChip(
                              key: ValueKey('cunny-preset-${option.name}'),
                              label: Text(option.label(strings)),
                              selected: preset == option,
                              onSelected: _saving
                                  ? null
                                  : (selected) {
                                      if (!selected || option == preset) return;
                                      _save(
                                        (
                                          notifier,
                                        ) => switch (engine.cunnyFamily) {
                                          CunnyFamily.nvl =>
                                            notifier.setCunnyNvlPreset(option),
                                          CunnyFamily.ds =>
                                            notifier.setCunnyDsPreset(option),
                                          CunnyFamily.soft =>
                                            notifier.setCunnyPreset(option),
                                          null => Future<void>.value(),
                                        },
                                      );
                                    },
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        nvl
                            ? cunny2ModelDisplayName(preset!)
                            : cunnyModelStem(preset!, ds: ds),
                        textDirection: TextDirection.ltr,
                      ),
                      Text(
                        nvl
                            ? strings.cunny2Hint
                            : ds
                            ? strings.cunnyDsHint
                            : strings.cunnySoftHint,
                        style: theme.textTheme.bodySmall,
                      ),
                      if (ds) ...[
                        const SizedBox(height: 12),
                        Semantics(
                          header: true,
                          child: Text(
                            strings.cunnyDsSharpness,
                            style: theme.textTheme.titleSmall,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            for (final option in CunnyDsSharpness.values)
                              ChoiceChip(
                                key: ValueKey(
                                  'cunny-ds-sharpness-${option.name}',
                                ),
                                label: Text(option.label(strings)),
                                selected: current.cunnyDsSharpness == option,
                                onSelected: _saving
                                    ? null
                                    : (selected) {
                                        if (selected) {
                                          _save(
                                            (notifier) => notifier
                                                .setCunnyDsSharpness(option),
                                          );
                                        }
                                      },
                              ),
                          ],
                        ),
                        Text(
                          strings.cunnyDsSharpnessHint,
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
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
                    const Divider(height: 24),
                    TextButton.icon(
                      key: const ValueKey('open-cunny-comparison'),
                      onPressed: () => setState(() {
                        _preview = _preview == _Preview.comparison
                            ? _Preview.hidden
                            : _Preview.comparison;
                      }),
                      icon: Icon(
                        _preview == _Preview.comparison
                            ? Icons.expand_less
                            : Icons.compare_rounded,
                      ),
                      label: Text(strings.upscalingPreview),
                    ),
                    if (_preview == _Preview.comparison)
                      UpscalingComparisonDialog(
                        embedded: true,
                        initialEngine: engine,
                        initialNativeSize:
                            ds &&
                            widget.playbackStatus?.value ==
                                CunnyPlaybackStatus.activeNativeSize,
                        anime4kMode: current.anime4kMode,
                        anime4kQuality: current.anime4kQuality,
                        anime4kShaderDirectory: current.anime4kShaderDirectory,
                        anime4kShaderRevision: _anime4kShaderRevision,
                        softPreset: current.cunnyPreset,
                        dsPreset: current.cunnyDsPreset,
                        nvlPreset: current.cunnyNvlPreset,
                        dsSharpness: current.cunnyDsSharpness,
                      ),
                    if (engine == UpscalingEngine.anime4k) ...[
                      const Divider(height: 24),
                      Anime4kConfiguration(
                        onShadersReplaced: _refreshReplacedShaders,
                      ),
                      // Retain the advanced installed-shader-only inspector
                      // in Settings. It never runs alongside the comparison.
                      if (widget.playbackStatus == null) ...[
                        TextButton.icon(
                          key: const ValueKey('preview-local-anime4k'),
                          icon: const Icon(Icons.folder_open),
                          label: Text(strings.previewLocalAnime4k),
                          onPressed: () => setState(() {
                            _preview = _preview == _Preview.customShader
                                ? _Preview.hidden
                                : _Preview.customShader;
                          }),
                        ),
                        if (_preview == _Preview.customShader) ...[
                          if (current.anime4kShaderDirectory.trim().isEmpty)
                            Text(strings.previewMissingAnime4k),
                          Anime4kSamplePreview(
                            key: ValueKey(_anime4kShaderRevision),
                            mode: current.anime4kMode,
                            quality: current.anime4kQuality,
                            shaderDirectory: current.anime4kShaderDirectory,
                            titleColor: theme.colorScheme.onSurface,
                            bodyColor: theme.colorScheme.onSurfaceVariant,
                            fillColor:
                                theme.colorScheme.surfaceContainerHighest,
                          ),
                        ],
                      ],
                    ],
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
