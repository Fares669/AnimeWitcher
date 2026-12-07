import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../l10n/generated/app_localizations.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../player/data/anime4k.dart';
import '../../../player/data/adaptive_line_source.dart';
import '../../../player/data/upscaling_preferences.dart';
import '../../../player/data/upscaling_runtime.dart';
import '../../../player/presentation/upscaling_labels.dart';
import '../../../player/presentation/widgets/anime4k_sample_preview.dart';
import '../player_settings_provider.dart';
import 'anime4k_dialog.dart';

export '../../../player/presentation/upscaling_labels.dart';

/// Settings and the player use the same controls. The optional status belongs
/// to the real player; previewing a still never owns its renderer.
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
  bool _previewOpen = false;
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

  void _selectEngine(PlayerSettings current, UpscalingEngine next) {
    if (next == current.upscalingEngine) return;
    _save((notifier) async {
      if (next == UpscalingEngine.anime4k &&
          current.anime4kMode == Anime4kMode.off) {
        // An explicit choice of Anime4K should enable a real mode. A stored
        // mode is otherwise preserved, even when switching off and back on.
        await notifier.setAnime4kMode(Anime4kMode.a);
      }
      await notifier.setUpscalingEngine(next);
      if (!mounted) return;
      if (next == UpscalingEngine.off) {
        _previewOpen = false;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final settings = ref.watch(playerSettingsProvider);
    final current = settings.asData?.value;
    final enabled =
        current != null && current.upscalingEngine != UpscalingEngine.off;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final heading = Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                strings.builtInPlayer,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 2),
              Semantics(
                header: true,
                child: Text(
                  strings.upscalingTitle,
                  style:
                      theme.dialogTheme.titleTextStyle ??
                      theme.textTheme.titleLarge,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Semantics(
          label: strings.upscalingEnable,
          child: Switch(
            key: const ValueKey('upscaling-engine-off'),
            value: enabled,
            onChanged: current == null || _saving
                ? null
                : (on) => _selectEngine(
                    current,
                    on
                        ? current.lastUpscalingEngine ?? UpscalingEngine.anime4k
                        : UpscalingEngine.off,
                  ),
          ),
        ),
      ],
    );
    final content = current == null
        ? Center(
            child: settings.hasError
                ? TextButton(
                    onPressed: () => ref.invalidate(playerSettingsProvider),
                    child: Text(strings.retry),
                  )
                : const CircularProgressIndicator(),
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              _SectionTitle(strings.upscalingChooseEngine),
              const SizedBox(height: 6),
              _EngineSelector(
                current: current.upscalingEngine,
                onChanged: _saving
                    ? null
                    : (next) => _selectEngine(current, next),
              ),
              if (_saveFailed)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      strings.upscalingSaveFailed,
                      style: TextStyle(color: colors.error),
                    ),
                  ),
                ),
              if (!enabled && current.adaptiveLines == AdaptiveLines.off)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    strings.upscalingOffHint,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
              if (enabled || current.adaptiveLines != AdaptiveLines.off) ...[
                const SizedBox(height: 14),
                _previewCard(context, current),
              ],
              if (enabled) ...[
                const SizedBox(height: 18),
                if (current.upscalingEngine == UpscalingEngine.anime4k)
                  Anime4kConfiguration(
                    onSave: _save,
                    saving: _saving,
                    onShadersReplaced: _refreshReplacedShaders,
                  )
                else
                  _hybridConfiguration(context, current),
              ],
              const SizedBox(height: 14),
              _SectionTitle(
                appText(
                  context,
                  english: 'Adaptive line darkening',
                  arabic: 'تدكين الخطوط التكيفي',
                ),
              ),
              Text(
                appText(
                  context,
                  english:
                      'Emphasize faint lines in SDR, even with upscaling off.',
                  arabic: 'يُبرز الخطوط الباهتة في فيديو SDR حتى عند إيقاف رفع الدقة.',
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              Wrap(
                spacing: 6,
                children: [
                  for (final level in AdaptiveLines.values)
                    ChoiceChip(
                      key: ValueKey('adaptive-lines-${level.name}'),
                      label: Text(
                        appText(
                          context,
                          english: const [
                            'Off',
                            'Light',
                            'Medium',
                            'Strong',
                            'Very strong',
                          ][level.index],
                          arabic: const [
                            'بدون',
                            'خفيف',
                            'متوسط',
                            'قوي',
                            'قوي جداً',
                          ][level.index],
                        ),
                      ),
                      selected: current.adaptiveLines == level,
                      onSelected: _saving
                          ? null
                          : (selected) {
                              if (selected && current.adaptiveLines != level)
                                _save((n) => n.setAdaptiveLines(level));
                            },
                    ),
                ],
              ),
            ],
          );

    // A regular Dialog supplies real bounds rather than asking the two-column
    // selector and draggable preview for speculative intrinsic dimensions.
    return Dialog(
      constraints: const BoxConstraints(maxWidth: 460),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Semantics(
        scopesRoute: true,
        namesRoute: true,
        explicitChildNodes: true,
        label: strings.upscalingTitle,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsetsDirectional.fromSTEB(20, 20, 20, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [heading, const SizedBox(height: 16), content],
                ),
              ),
            ),
            // Remains reachable when the phone is rotated or uses large text.
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 12, 6),
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(strings.close),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _previewCard(BuildContext context, PlayerSettings settings) {
    final strings = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isHybrid = settings.upscalingEngine == UpscalingEngine.hybrid;
    Widget buildSample(CunnyPlaybackStatus? status) => Anime4kSamplePreview(
      engine: settings.upscalingEngine,
      mode: settings.anime4kMode,
      quality: settings.anime4kQuality,
      shaderDirectory: settings.anime4kShaderDirectory,
      shaderRevision: _anime4kShaderRevision,
      nvlPreset: settings.cunnyNvlPreset,
      adaptiveLines: settings.adaptiveLines,
      nativeSize:
          settings.upscalingEngine == UpscalingEngine.off ||
          (isHybrid && status == CunnyPlaybackStatus.activeNativeSize),
      titleColor: colors.onSurface,
      bodyColor: colors.onSurfaceVariant,
      fillColor: colors.surfaceContainerHigh,
    );
    return Material(
      color: colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            expanded: _previewOpen,
            button: true,
            child: InkWell(
              key: const ValueKey('open-shader-preview'),
              onTap: () => setState(() => _previewOpen = !_previewOpen),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.photo_outlined,
                      size: 22,
                      color: colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            strings.upscalingShaderPreview,
                            style: theme.textTheme.titleSmall,
                          ),
                          if (!_previewOpen)
                            Text(
                              strings.upscalingShaderPreviewHint,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      _previewOpen
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                    ),
                  ],
                ),
              ),
            ),
          ),
          // In contrast with an offstage/maintained expansion tile, collapse
          // disposes the widget instead of keeping a hidden renderer alive.
          if (_previewOpen)
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(10, 0, 10, 10),
              child: switch (widget.playbackStatus) {
                final status? when isHybrid =>
                  ValueListenableBuilder<CunnyPlaybackStatus>(
                    valueListenable: status,
                    builder: (_, state, _) => buildSample(state),
                  ),
                _ => buildSample(null),
              },
            ),
        ],
      ),
    );
  }

  Widget _hybridConfiguration(BuildContext context, PlayerSettings settings) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final strings = AppLocalizations.of(context)!;
    final preset = settings.cunnyNvlPreset;
    final chipFont = TextStyle(
      fontFamily: theme.textTheme.labelLarge?.fontFamily,
    );
    final secondary = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    Widget pipeline({bool native = false}) => Text(
      hybridPipelineLabel(preset, restoreOnly: native),
      textDirection: TextDirection.ltr,
      textAlign: Directionality.of(context) == TextDirection.rtl
          ? TextAlign.right
          : TextAlign.left,
      style: theme.textTheme.labelMedium?.copyWith(color: colors.onSurface),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionTitle(strings.cunnyPreset),
        const SizedBox(height: 4),
        Text(strings.hybridHint, style: secondary),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 0,
          children: [
            for (final option in CunnyPreset.values)
              ChoiceChip(
                key: ValueKey('cunny-preset-${option.name}'),
                label: Text(option.label(strings), style: chipFont),
                selected: preset == option,
                onSelected: _saving
                    ? null
                    : (selected) {
                        if (selected && option != preset) {
                          _save(
                            (notifier) => notifier.setCunnyNvlPreset(option),
                          );
                        }
                      },
              ),
          ],
        ),
        const SizedBox(height: 6),
        if (widget.playbackStatus case final status?)
          ValueListenableBuilder<CunnyPlaybackStatus>(
            valueListenable: status,
            builder: (_, state, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                pipeline(native: state == CunnyPlaybackStatus.activeNativeSize),
                const SizedBox(height: 4),
                Text(switch (state) {
                  CunnyPlaybackStatus.inactive => strings.cunnyStatusInactive,
                  CunnyPlaybackStatus.checking => strings.cunnyStatusChecking,
                  CunnyPlaybackStatus.active => strings.hybridStatusActive,
                  CunnyPlaybackStatus.activeNativeSize =>
                    strings.hybridStatusRestoreOnly,
                  CunnyPlaybackStatus.notNeeded => strings.cunnyStatusNotNeeded,
                  CunnyPlaybackStatus.unsupported =>
                    strings.cunnyStatusUnsupported,
                }, style: secondary),
              ],
            ),
          )
        else
          pipeline(),
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title);
  final String title;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Text(title, style: Theme.of(context).textTheme.titleSmall),
  );
}

/// The two engines are choices; Off is a switch, not a third model. Both
/// choices remain reachable in one tap while playback enhancements are off.
class _EngineSelector extends StatelessWidget {
  const _EngineSelector({required this.current, required this.onChanged});
  final UpscalingEngine current;
  final ValueChanged<UpscalingEngine>? onChanged;

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
    );
    Widget button(UpscalingEngine engine) {
      final selected = current == engine;
      final color = selected && colors.brightness == Brightness.dark
          ? colors.primary
          : colors.onSurface;
      return Semantics(
        key: ValueKey('upscaling-engine-${engine.name}'),
        selected: selected,
        inMutuallyExclusiveGroup: true,
        child: OutlinedButton(
          style: OutlinedButton.styleFrom(
            foregroundColor: color,
            backgroundColor: selected
                ? colors.primary.withValues(alpha: .13)
                : null,
            side: BorderSide(
              color: selected ? colors.primary : colors.outlineVariant,
            ),
            shape: shape,
            minimumSize: const Size(0, 48),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          ),
          onPressed: onChanged == null ? null : () => onChanged!(engine),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                selected ? Icons.check_circle_rounded : Icons.circle_outlined,
                size: 17,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(engine.label(strings), textAlign: TextAlign.center),
              ),
            ],
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        // Stack rather than clip the labels on compact displays with large text.
        if (constraints.maxWidth <
            220 * MediaQuery.textScalerOf(context).scale(14) / 14) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              button(UpscalingEngine.anime4k),
              const SizedBox(height: 6),
              button(UpscalingEngine.hybrid),
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: button(UpscalingEngine.anime4k)),
            const SizedBox(width: 8),
            Expanded(child: button(UpscalingEngine.hybrid)),
          ],
        );
      },
    );
  }
}
