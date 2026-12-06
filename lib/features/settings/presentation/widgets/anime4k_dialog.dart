import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import 'package:animewitcher/core/utils/localized_text.dart';

import '../../../player/data/anime4k.dart';
import '../../../player/data/anime4k_download.dart';
import '../../../player/data/anime4k_shader_library.dart';
import '../player_settings_provider.dart';

/// The Anime4K-specific section of the shared upscaling page. It is
/// mounted only for Anime4K. Hybrid has a fixed restoration stage.
class Anime4kConfiguration extends ConsumerStatefulWidget {
  const Anime4kConfiguration({
    super.key,
    required this.onSave,
    required this.saving,
    this.onShadersReplaced,
  });
  final Future<void> Function(Future<void> Function(PlayerSettingsNotifier))
  onSave;
  final bool saving;
  final Future<void> Function()? onShadersReplaced;

  @override
  ConsumerState<Anime4kConfiguration> createState() =>
      _Anime4kConfigurationState();
}

class _Anime4kConfigurationState extends ConsumerState<Anime4kConfiguration> {
  Anime4kPipeline? _pipeline;
  bool _checking = false;
  bool _downloading = false;
  double? _downloadProgress;
  String? _downloadError;
  int? _downloaded;

  int _checkGeneration = 0;

  @override
  void initState() {
    super.initState();
    _refreshPipeline();
  }

  PlayerSettings get _settings =>
      ref.read(playerSettingsProvider).asData?.value ?? const PlayerSettings();

  /// Resolves the chosen mode against the folder so the dialog can say what
  /// will actually run, instead of leaving it to be discovered mid-episode.
  Future<void> _refreshPipeline() async {
    if (!mounted) return;
    final generation = ++_checkGeneration;
    final settings = _settings;
    if (settings.anime4kShaderDirectory.trim().isEmpty) {
      setState(() {
        _pipeline = null;
        _checking = false;
      });
      return;
    }
    setState(() => _checking = true);
    final pipeline = await ref
        .read(anime4kShaderLibraryProvider)
        .pipeline(
          mode: settings.anime4kMode == Anime4kMode.off
              ? Anime4kMode.a
              : settings.anime4kMode,
          quality: settings.anime4kQuality,
          directory: settings.anime4kShaderDirectory,
        );
    if (!mounted || generation != _checkGeneration) return;
    setState(() {
      _pipeline = pipeline;
      _checking = false;
    });
  }

  /// Fetches the official release and points the setting at it.
  ///
  /// This is the path almost everyone should take. The alternative is
  /// finding a zip on GitHub, unpacking it, and aiming a file picker at the
  /// right folder inside it — three steps in front of a feature whose whole
  /// appeal is that it improves the picture without being thought about.
  Future<void> _downloadShaders() async {
    setState(() {
      _downloading = true;
      _downloadProgress = null;
      _downloadError = null;
      _downloaded = null;
    });
    try {
      final result = await ref
          .read(anime4kDownloaderProvider)
          .download(
            onProgress: (value) {
              if (mounted) setState(() => _downloadProgress = value);
            },
          );
      if (!mounted) return;
      final previousDirectory = _settings.anime4kShaderDirectory.trim();
      await ref
          .read(playerSettingsProvider.notifier)
          .setAnime4kShaderDirectory(result.directory);
      if (!mounted) return;
      setState(() => _downloaded = result.written);
      await _refreshPipeline();
      // Changing the path already notifies the player and preview. Refresh
      // explicitly when shader bytes were replaced without changing the path.
      if (mounted && previousDirectory == result.directory.trim()) {
        await widget.onShadersReplaced?.call();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() => _downloadError = '$error');
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  Future<void> _chooseFolder() async {
    final chosen = await FilePicker.getDirectoryPath();
    if (chosen == null || !mounted) return;
    await widget.onSave(
      (notifier) => notifier.setAnime4kShaderDirectory(chosen),
    );
    if (!mounted) return;
    await _refreshPipeline();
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
    // The chip theme supplies the selected color/weight but not a font family.
    // Keep the app's Arabic/Latin face instead of a platform fallback.
    final chipFont = TextStyle(
      fontFamily: theme.textTheme.labelLarge?.fontFamily,
    );
    final folder = settings.anime4kShaderDirectory.trim();
    final hasFolder = folder.isNotEmpty;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            appText(
              context,
              english: 'Restoration mode',
              arabic: 'نمط المعالجة',
            ),
            style: theme.textTheme.titleSmall,
          ),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          runSpacing: 0,
          children: [
            for (final mode in Anime4kMode.values)
              if (mode != Anime4kMode.off)
                ChoiceChip(
                  key: ValueKey('anime4k-mode-${mode.name}'),
                  label: Text(
                    mode.label,
                    textDirection: TextDirection.ltr,
                    style: chipFont,
                  ),
                  tooltip: _modeHint(context, mode),
                  selected: settings.anime4kMode == mode,
                  onSelected: widget.saving
                      ? null
                      : (selected) async {
                          if (!selected || mode == settings.anime4kMode) return;
                          await widget.onSave(
                            (notifier) => notifier.setAnime4kMode(mode),
                          );
                          await _refreshPipeline();
                        },
                ),
          ],
        ),
        Text(
          _modeHint(context, settings.anime4kMode),
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        Semantics(
          header: true,
          child: Text(
            appText(context, english: 'Shader size', arabic: 'حجم النموذج'),
            style: theme.textTheme.titleSmall,
          ),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          runSpacing: 0,
          children: [
            for (final quality in Anime4kQuality.values)
              ChoiceChip(
                key: ValueKey('anime4k-quality-${quality.name}'),
                label: Text(quality.suffix, style: chipFont),
                selected: settings.anime4kQuality == quality,
                onSelected: widget.saving
                    ? null
                    : (selected) async {
                        if (!selected || quality == settings.anime4kQuality) {
                          return;
                        }
                        await widget.onSave(
                          (notifier) => notifier.setAnime4kQuality(quality),
                        );
                        await _refreshPipeline();
                      },
              ),
          ],
        ),
        Text(
          appText(
            context,
            english:
                'Smaller models use less GPU time. Start with S on phones.',
            arabic:
                'الأحجام الأصغر أخف على معالج الرسوم. على الهاتف ابدأ بـ S.',
          ),
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        const Divider(height: 28),
        Text(
          appText(context, english: 'Shader folder', arabic: 'مجلد الشيدرات'),
          style: theme.textTheme.labelLarge,
        ),
        const SizedBox(height: 4),
        if (hasFolder)
          // On iOS the container UUID makes the full sandbox path several
          // lines long. Keep it available on a long press/hover instead.
          Tooltip(
            message: folder,
            child: Text(
              p.basename(folder),
              textDirection: TextDirection.ltr,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          )
        else
          Text(
            appText(
              context,
              english: 'Download the official pack or choose a folder on your device.',
              arabic: 'نزّل الشيدرات الرسمية أو اختر مجلدًا من جهازك.',
            ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        const SizedBox(height: 10),
        if (_downloading)
          Row(
            children: [
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  value: _downloadProgress,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                _downloadProgress == null
                    ? appText(
                        context,
                        english: 'Downloading...',
                        arabic: 'جارٍ التنزيل…',
                      )
                    : appText(
                        context,
                        english:
                            'Downloading '
                            '${(_downloadProgress! * 100).round()}%',
                        arabic:
                            'جارٍ التنزيل '
                            '${(_downloadProgress! * 100).round()}٪',
                      ),
                style: theme.textTheme.bodySmall,
              ),
            ],
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: widget.saving ? null : _downloadShaders,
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
              OutlinedButton.icon(
                onPressed: widget.saving ? null : _chooseFolder,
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
          Text(
            _downloadError!,
            style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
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
          _StatusLine(pipeline: _pipeline, checking: _checking),
        ],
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
