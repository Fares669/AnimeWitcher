import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:animewitcher/core/platform/platform_capabilities.dart';
import 'package:animewitcher/core/utils/localized_text.dart';

import '../../../../shared/widgets/glass_dialog.dart';
import '../../../player/data/adaptive_line_source.dart';
import '../../../player/data/anime4k.dart';
import '../../../player/data/upscaling_preferences.dart';
import '../../../player/data/anime4k_download.dart';
import '../../../player/data/anime4k_shader_library.dart';
import '../../../player/presentation/player_controller.dart';
import '../../../player/presentation/upscaling_labels.dart';
import '../../../player/presentation/widgets/anime4k_sample_preview.dart';
import '../player_settings_provider.dart';

/// Picks an Anime4K pipeline, its network size, and the folder the shaders
/// live in.
///
/// The shaders are not shipped with the app — they are a separate download
/// from the Anime4K project — so the folder comes first here, and the modes
/// are shown against what that folder actually contains rather than as a list
/// of promises.
Future<void> showAnime4kDialog(BuildContext context) => showGlassDialog<void>(
  context: context,
  builder: (_) => const Anime4kDialog(),
);

class Anime4kDialog extends ConsumerStatefulWidget {
  const Anime4kDialog({super.key});

  @override
  ConsumerState<Anime4kDialog> createState() => _Anime4kDialogState();
}

class _Anime4kDialogState extends ConsumerState<Anime4kDialog> {
  Anime4kPipeline? _pipeline;
  bool _checking = false;
  bool _readFailed = false;
  bool _picking = false;
  bool get _inFront => mounted && ModalRoute.isCurrentOf(context) != false;
  bool get _installing => _picking || _downloading || _saving;
  bool _downloading = false;
  final _downloadProgress = ValueNotifier<double?>(null);
  String? _downloadError;
  int? _downloaded;
  int _checkGeneration = 0;
  int _shaderRevision = 0;
  bool _saving = false;
  bool _saveFailed = false;

  @override
  void initState() {
    super.initState();
    // Also cover a cold settings load and changes made while another
    // Settings surface owns the player preferences. Only the resolved
    // shader selection matters, never unrelated playback options.
    ref.listenManual(
      playerSettingsProvider.select((value) {
        final s = value.asData?.value;
        return s == null
            ? null
            : (
                s.anime4kShaderDirectory.trim(),
                s.anime4kMode == Anime4kMode.off
                    ? Anime4kMode.a
                    : s.anime4kMode,
                s.anime4kQuality,
              );
      }),
      (_, next) {
        if (next != null) unawaited(_refreshPipeline());
      },
      fireImmediately: true,
    );
  }

  @override
  void dispose() {
    _downloadProgress.dispose();
    super.dispose();
  }

  PlayerSettings get _settings =>
      ref.read(playerSettingsProvider).asData?.value ?? const PlayerSettings();

  /// Resolves the chosen mode against the folder so the dialog can say what
  /// will actually run, instead of leaving it to be discovered mid-episode.
  Future<void> _refreshPipeline() async {
    if (!mounted) return;
    final generation = ++_checkGeneration;
    final settings = _settings;
    final directory = settings.anime4kShaderDirectory.trim();
    setState(() {
      _pipeline = null;
      _checking = directory.isNotEmpty;
      _readFailed = false;
    });
    if (directory.isEmpty) return;
    try {
      final result = await ref
          .read(anime4kShaderLibraryProvider)
          .pipeline(
            mode: settings.anime4kMode == Anime4kMode.off
                ? Anime4kMode.a
                : settings.anime4kMode,
            quality: settings.anime4kQuality,
            directory: directory,
          );
      if (!mounted || generation != _checkGeneration) return;
      setState(() {
        _pipeline = result;
        _checking = false;
      });
    } catch (_) {
      if (!mounted || generation != _checkGeneration) return;
      setState(() {
        _checking = false;
        _readFailed = true;
      });
    }
  }

  Future<void> _save(
    Future<void> Function(PlayerSettingsNotifier) write,
  ) async {
    if (!_inFront || _saving) return;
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

  /// Fetches the official release and points the setting at it.
  ///
  /// This is the path almost everyone should take. The alternative is
  /// finding a zip on GitHub, unpacking it, and aiming a file picker at the
  /// right folder inside it — three steps in front of a feature whose whole
  /// appeal is that it improves the picture without being thought about.
  Future<void> _downloadShaders() async {
    if (!_inFront || _installing) return;
    setState(() {
      _downloading = true;
      _downloadProgress.value = null;
      _downloadError = null;
      _downloaded = null;
    });
    var received = false;
    try {
      final result = await ref
          .read(anime4kDownloaderProvider)
          .download(
            onProgress: (value) {
              if (!mounted || received || !_downloading) return;
              // Repaint only when the visible whole percentage changes.
              final progress = value == null || !value.isFinite
                  ? null
                  : (value.clamp(0, 1) * 100).round() / 100;
              _downloadProgress.value = progress;
            },
          );
      received = true;
      if (!mounted) return;
      final sameDirectory =
          _settings.anime4kShaderDirectory.trim() == result.directory.trim();
      if (!sameDirectory) {
        await ref
            .read(playerSettingsProvider.notifier)
            .setAnime4kShaderDirectory(result.directory);
        if (!mounted) return;
      }
      setState(() {
        _downloaded = result.written;
        if (sameDirectory) _shaderRevision++;
      });
      if (sameDirectory) {
        await _refreshPipeline();
        if (mounted && ref.read(playerControllerProvider.exists)) {
          await _reapply();
        }
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _downloadError = received
            ? appText(
                context,
                english:
                    'Shaders downloaded, but the folder could not be saved.',
                arabic: 'نُزّلت الشيدرات، لكن تعذّر حفظ مسارها.',
              )
            : appText(
                context,
                english: 'Could not download shaders. Try again.',
                arabic: 'تعذّر تنزيل الشيدرات. حاول مرة أخرى.',
              );
      });
    } finally {
      // Retire this callback on failure too, before a later retry.
      received = true;
      if (mounted) setState(() => _downloading = false);
    }
  }

  Future<void> _chooseFolder() async {
    if (!PlatformCapabilities.current.supportsFilePicker ||
        !_inFront ||
        _installing) {
      return;
    }
    setState(() => _picking = true);
    String? chosen;
    try {
      chosen = (await FilePicker.getDirectoryPath())?.trim();
    } catch (_) {
      if (_inFront) {
        setState(() {
          _downloadError = appText(
            context,
            english: 'Could not choose a folder. Try again.',
            arabic: 'تعذّر اختيار المجلد. حاول مرة أخرى.',
          );
        });
      }
      return;
    } finally {
      if (mounted) setState(() => _picking = false);
    }
    if (!_inFront || chosen == null || chosen.isEmpty) return;
    setState(() {
      _downloadError = null;
      _downloaded = null;
    });
    final folder = chosen;
    if (folder == _settings.anime4kShaderDirectory.trim()) {
      await _refreshPipeline();
      return;
    }
    await _save((notifier) => notifier.setAnime4kShaderDirectory(folder));
  }

  /// Pushes the change onto whatever is playing, so a mode can be judged
  /// against the picture rather than on the next episode.
  Future<void> _reapply() async {
    try {
      await ref.read(playerControllerProvider.notifier).applyAnime4kShaders();
    } catch (_) {
      // Nothing is playing, which is the common case from the settings page.
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(
      playerSettingsProvider.select(
        (value) => value.asData?.value ?? const PlayerSettings(),
      ),
    );
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    // Material's chip typography can override the family inherited by this
    // dialog. Explicitly keep the app's Arabic/Latin face without overriding
    // the selected/unselected color supplied by the chip theme.
    final label = theme.textTheme.labelLarge;
    final chipFont = TextStyle(
      fontFamily: label?.fontFamily,
      fontFamilyFallback: label?.fontFamilyFallback,
    );
    final phone =
        theme.platform == TargetPlatform.android ||
        theme.platform == TargetPlatform.iOS;
    final folder = settings.anime4kShaderDirectory.trim();
    final hasFolder = folder.isNotEmpty;

    return AlertDialog(
      surfaceTintColor: Colors.transparent,
      title: const Text('Anime4K'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                appText(
                  context,
                  english: 'Enhance video in the built-in player only.',
                  arabic: 'تحسين الصورة في المشغّل المدمج فقط.',
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),

              // --- the folder ------------------------------------------------
              Text(
                appText(
                  context,
                  english: 'Shader folder',
                  arabic: 'مجلد الشيدرات',
                ),
                style: theme.textTheme.labelLarge,
              ),
              const SizedBox(height: 4),
              Text(
                hasFolder
                    ? folder
                    : appText(
                        context,
                        english:
                            'None yet. The app can fetch the official '
                            'release for you.',
                        arabic:
                            'لا يوجد بعد. يمكن للتطبيق تنزيل الإصدار '
                            'الرسمي نيابةً عنك.',
                      ),
                textDirection: hasFolder ? TextDirection.ltr : null,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 10),
              if (_downloading)
                ValueListenableBuilder<double?>(
                  valueListenable: _downloadProgress,
                  builder: (context, progress, _) => Row(
                    children: [
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          value: progress,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(
                          progress == null
                              ? appText(
                                  context,
                                  english: 'Downloading...',
                                  arabic: 'جارٍ التنزيل…',
                                )
                              : appText(
                                  context,
                                  english:
                                      'Downloading '
                                      '${(progress * 100).round()}%',
                                  arabic:
                                      'جارٍ التنزيل '
                                      '${(progress * 100).round()}٪',
                                ),
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                )
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: _installing ? null : _downloadShaders,
                      icon: const Icon(Icons.download_rounded, size: 18),
                      label: Text(
                        hasFolder
                            ? appText(
                                context,
                                english: 'Download again',
                                arabic: 'إعادة التنزيل',
                              )
                            : appText(
                                context,
                                english: 'Download shaders',
                                arabic: 'تنزيل الشيدرات',
                              ),
                      ),
                    ),
                    if (PlatformCapabilities.current.supportsFilePicker)
                      OutlinedButton.icon(
                        onPressed: _installing ? null : _chooseFolder,
                        icon: const Icon(Icons.folder_open_rounded, size: 18),
                        label: Text(
                          hasFolder
                              ? appText(
                                  context,
                                  english: 'Change folder',
                                  arabic: 'تغيير المجلد',
                                )
                              : appText(
                                  context,
                                  english: 'I already have them',
                                  arabic: 'لديّ الملفات',
                                ),
                        ),
                      ),
                  ],
                ),
              if (_downloadError != null) ...[
                const SizedBox(height: 8),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    _downloadError!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.error,
                    ),
                  ),
                ),
              ],
              if (_downloaded != null && _downloadError == null) ...[
                const SizedBox(height: 8),
                Text(
                  appText(
                    context,
                    english: 'Downloaded $_downloaded shaders',
                    arabic: 'تم تنزيل $_downloaded ملفًا',
                  ),
                  style: theme.textTheme.bodySmall,
                ),
              ],
              if (hasFolder) ...[
                const SizedBox(height: 8),
                if (_readFailed) ...[
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      appText(
                        context,
                        english: 'Could not read the shader folder.',
                        arabic: 'تعذّرت قراءة مجلد الشيدرات.',
                      ),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.error,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _installing
                        ? null
                        : () {
                            if (_inFront && !_checking) _refreshPipeline();
                          },
                    child: Text(
                      appText(
                        context,
                        english: 'Retry',
                        arabic: 'إعادة المحاولة',
                      ),
                    ),
                  ),
                ] else
                  _StatusLine(pipeline: _pipeline, checking: _checking),
              ],

              const Divider(height: 28),

              // --- on, then what kind ----------------------------------------
              //
              // Off used to be one option among seven modes, which made
              // switching the feature off read as choosing a kind of
              // enhancement. It is a state of the feature, not a flavour of
              // it, so it gets the switch and the modes appear underneath.
              SwitchListTile(
                key: const ValueKey('anime4k-enable'),
                value: settings.anime4kEnabled,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  appText(
                    context,
                    english: 'Enhance the picture',
                    arabic: 'تحسين الصورة',
                  ),
                  style: theme.textTheme.titleSmall,
                ),
                onChanged: _saving
                    ? null
                    : (on) => _save((notifier) async {
                        if (on && settings.anime4kMode == Anime4kMode.off) {
                          await notifier.setAnime4kMode(Anime4kMode.a);
                        }
                        await notifier.setAnime4kEnabled(on);
                      }),
              ),

              const Divider(height: 28),
              Text(
                adaptiveLineTitle(context),
                style: theme.textTheme.labelLarge,
              ),
              Text(
                appText(
                  context,
                  english:
                      'Bring out faint lines in SDR, even when Anime4K is off.',
                  arabic: 'يُبرز الخطوط الباهتة في فيديو SDR حتى عند إيقاف Anime4K.',
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final level in AdaptiveLines.values)
                    ChoiceChip(
                      key: ValueKey('adaptive-lines-${level.name}'),
                      label: Text(level.label(context), style: chipFont),
                      selected: settings.adaptiveLines == level,
                      onSelected: _saving
                          ? null
                          : (selected) {
                              if (selected) {
                                _save(
                                  (notifier) =>
                                      notifier.setAdaptiveLines(level),
                                );
                              }
                            },
                    ),
                ],
              ),
              if (settings.anime4kEnabled) ...[
                const SizedBox(height: 8),
                Text(
                  appText(context, english: 'Mode', arabic: 'النمط'),
                  style: theme.textTheme.labelLarge,
                ),
                RadioGroup<Anime4kMode>(
                  groupValue: settings.anime4kMode,
                  onChanged: (value) {
                    if (value != null && value != settings.anime4kMode) {
                      _save((notifier) => notifier.setAnime4kMode(value));
                    }
                  },
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final mode in Anime4kMode.values)
                        if (mode != Anime4kMode.off)
                          RadioListTile<Anime4kMode>(
                            value: mode,
                            enabled: !_saving,
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              '${appText(context, english: "Mode", arabic: "النمط")} ${mode.label}',
                            ),
                            subtitle: Text(_modeHint(context, mode)),
                          ),
                    ],
                  ),
                ),
              ],

              if (settings.anime4kEnabled) ...[
                const Divider(height: 28),
                Text(
                  appText(context, english: 'Quality', arabic: 'الجودة'),
                  style: theme.textTheme.labelLarge,
                ),
                Text(
                  appText(
                    context,
                    english: phone
                        ? 'Start with S. Higher settings can increase heat and battery use.'
                        : 'Higher settings use more GPU power.',
                    arabic: phone
                        ? 'ابدأ بـ S. قد تزيد الدرجات الأعلى الحرارة واستهلاك البطارية.'
                        : 'الدرجات الأعلى تستهلك قدرة أكبر من معالج الرسوميات.',
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final quality in Anime4kQuality.values)
                      ChoiceChip(
                        label: Text(quality.suffix, style: chipFont),
                        selected: settings.anime4kQuality == quality,
                        onSelected: _saving
                            ? null
                            : (selected) {
                                if (selected) {
                                  _save(
                                    (notifier) =>
                                        notifier.setAnime4kQuality(quality),
                                  );
                                }
                              },
                      ),
                  ],
                ),
              ],
              if (_saveFailed)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    appText(
                      context,
                      english: 'Could not save your selection.',
                      arabic: 'تعذّر حفظ اختيارك.',
                    ),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.error,
                    ),
                  ),
                ),
              if (settings.anime4kEnabled ||
                  settings.adaptiveLines != AdaptiveLines.off) ...[
                const Divider(height: 28),
                Anime4kSamplePreview(
                  engine: settings.anime4kEnabled
                      ? UpscalingEngine.anime4k
                      : UpscalingEngine.off,
                  mode: settings.anime4kMode,
                  quality: settings.anime4kQuality,
                  shaderDirectory: settings.anime4kShaderDirectory,
                  shaderRevision: _shaderRevision,
                  adaptiveLines: settings.adaptiveLines,
                  titleColor: colors.onSurface,
                  bodyColor: colors.onSurfaceVariant,
                  fillColor: colors.surfaceContainerHighest,
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            if (_inFront) Navigator.pop<void>(context);
          },
          child: Text(appText(context, english: 'Done', arabic: 'تم')),
        ),
      ],
    );
  }

  String _modeHint(BuildContext context, Anime4kMode mode) {
    return switch (mode) {
      Anime4kMode.off => appText(
        context,
        english: 'The picture is left as the source made it',
        arabic: 'تُترك الصورة كما هي من المصدر',
      ),
      Anime4kMode.a => appText(
        context,
        english: 'For compressed sources — most of what streams',
        arabic: 'للمصادر المضغوطة — وهي أغلب ما يُبَث',
      ),
      Anime4kMode.b => appText(
        context,
        english: 'A gentler restore, when A over-sharpens',
        arabic: 'ترميم أخف، حين يبالغ النمط A في الحدة',
      ),
      Anime4kMode.c => appText(
        context,
        english: 'For sources that are already clean',
        arabic: 'للمصادر النظيفة أصلًا',
      ),
      Anime4kMode.aa => appText(
        context,
        english: 'A run twice — slower, for badly degraded sources',
        arabic: 'النمط A مرتين — أبطأ، للمصادر السيئة جدًا',
      ),
      Anime4kMode.bb => appText(
        context,
        english: 'B run twice',
        arabic: 'النمط B مرتين',
      ),
      Anime4kMode.ca => appText(
        context,
        english: 'C followed by a restore pass',
        arabic: 'النمط C يتبعه ترميم',
      ),
    };
  }
}

/// Says what the chosen folder can actually run.
class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.pipeline, required this.checking});

  final Anime4kPipeline? pipeline;
  final bool checking;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    if (checking) {
      return Text(
        appText(context, english: 'Reading…', arabic: 'جارٍ القراءة…'),
        style: theme.textTheme.bodySmall,
      );
    }
    final resolved = pipeline;
    if (resolved == null) return const SizedBox.shrink();

    if (resolved.files.isEmpty) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, size: 16, color: colors.error),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              appText(
                context,
                english: 'No Anime4K shaders found in this folder',
                arabic: 'لا توجد ملفات Anime4K في هذا المجلد',
              ),
              style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
            ),
          ),
        ],
      );
    }

    final found = appText(
      context,
      english: '${resolved.files.length} shaders found',
      arabic: 'تم العثور على ${resolved.files.length} ملفات',
    );
    if (resolved.missing.isEmpty) {
      return Row(
        children: [
          Icon(
            Icons.check_circle_outline_rounded,
            size: 16,
            color: colors.primary,
          ),
          const SizedBox(width: 6),
          Expanded(child: Text(found, style: theme.textTheme.bodySmall)),
        ],
      );
    }
    return Text(
      '$found — ${appText(context, english: "missing", arabic: "ناقص")}: '
      '${resolved.missing.join(", ")}',
      style: theme.textTheme.bodySmall?.copyWith(
        color: colors.onSurfaceVariant,
      ),
    );
  }
}
