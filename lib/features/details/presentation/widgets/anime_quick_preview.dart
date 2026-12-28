import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/animewitcher_comment_models.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/extensions/native_provider_resolution.dart';
import '../../../../core/utils/artwork_quality.dart';
import '../../../../core/utils/catalog_label.dart';
import '../../../../core/utils/catalog_title.dart';
import '../../../../core/utils/catalog_vocabulary.dart';
import '../../../../core/utils/image_fallbacks.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/fallback_poster_image.dart';
import '../../../../shared/widgets/interface_effects_scope.dart';
import '../../../../shared/widgets/poster_plate.dart';
import '../details_ratings.dart';
import 'anime_preview_actions.dart';
import 'details_ratings_row.dart';

/// Native anime and movies only. Do not reinterpret another provider's URL
/// or an arbitrary title as a native Firestore document.
bool canOpenAnimeQuickPreview(MultimediaItem item) {
  if (!isAnimeWitcherCommentItem(item) ||
      !const {
        MultimediaContentType.anime,
        MultimediaContentType.series,
        MultimediaContentType.movie,
      }.contains(item.contentType)) {
    return false;
  }
  final uri = Uri.tryParse(item.url);
  if (uri == null ||
      !const {'https', 'http'}.contains(uri.scheme) ||
      !const {'animewitcher.com', 'www.animewitcher.com'}.contains(uri.host) ||
      uri.userInfo.isNotEmpty) {
    return false;
  }
  try {
    final parts = uri.pathSegments;
    if (parts.length != 2 || parts.first != 'watch') return false;
    final id = parts.last;
    return id.trim().isNotEmpty &&
        id != '.' &&
        id != '..' &&
        !RegExp(r'[/\\\x00-\x1f\x7f]').hasMatch(id);
  } on FormatException {
    return false;
  }
}

/// On-demand preview metadata. The native provider shares its already warmed
/// projection with Details; no catalogue card watches this provider.
final nativeQuickPreviewSeedProvider = FutureProvider.autoDispose
    .family<MultimediaItem?, MultimediaItem>((ref, item) {
      if (!canOpenAnimeQuickPreview(item)) return null;
      try {
        final provider = ref.nativeProvider;
        if (provider == null) return null;
        final cached = provider.cachedDetailsSeed(item);
        if (cached != null) return cached;
        return provider.loadDetailsSeed(item);
      } catch (_) {
        // A missing provider/offline session still has the source card.
        return null;
      }
    }, retry: (_, _) => null);

// At most one preview on a root stack, including repeated remote/keyboard
// context gestures before focus has transferred into the modal.
final _previewStacks = <NavigatorState>{};

/// Returns true only after the explicit details action and the dialog's exit
/// transition. Dismissing a preview is never a catalogue tap.
Future<bool> showAnimeQuickPreview(
  BuildContext context,
  MultimediaItem item,
) async {
  if (!context.mounted || !canOpenAnimeQuickPreview(item)) return false;
  final navigator = Navigator.of(context, rootNavigator: true);
  if (!_previewStacks.add(navigator)) return false;
  try {
    // Bare widget test shells may not have an account/provider environment.
    // The application always does; don't turn a context gesture into an error
    // for hosts embedding a catalogue tile on its own.
    try {
      ProviderScope.containerOf(context, listen: false);
    } on StateError {
      return false;
    }
    final route = DialogRoute<bool>(
      context: context,
      themes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      barrierDismissible: true,
      barrierColor: Colors.black.withValues(alpha: 0.52),
      builder: (_) => AnimeQuickPreviewDialog(item: item),
    );
    final result = await navigator.push<bool>(route);
    await route.completed;
    return result == true;
  } finally {
    _previewStacks.remove(navigator);
  }
}

class AnimeQuickPreviewDialog extends ConsumerWidget {
  const AnimeQuickPreviewDialog({super.key, required this.item});

  final MultimediaItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final seed = ref.watch(nativeQuickPreviewSeedProvider(item));
    final shown = seed.asData?.value ?? item;
    final blur = InterfaceEffectsScope.blurEnabledOf(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        if (blur)
          Positioned.fill(
            child: IgnorePointer(
              child: ClipRect(
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                  child: const ColoredBox(color: Colors.transparent),
                ),
              ),
            ),
          ),
        SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final horizontal = constraints.maxWidth >= 720;
              final margin = horizontal ? 28.0 : 18.0;
              final width = math.min(
                horizontal ? 560.0 : 440.0,
                math.max(1.0, constraints.maxWidth - margin * 2),
              );
              final bannerHeight = math.min(
                width * 9 / 16,
                math.max(84.0, constraints.maxHeight * 0.44),
              );
              return Center(
                child: SingleChildScrollView(
                  padding: EdgeInsets.symmetric(
                    horizontal: margin,
                    vertical: 18,
                  ),
                  child: _OpeningKeyReleaseGuard(
                    child: FocusTraversalGroup(
                      child: SizedBox(
                        key: const ValueKey('anime-quick-preview'),
                        width: width,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _PreviewSummary(
                              item: shown,
                              width: width,
                              bannerHeight: bannerHeight,
                              loading: seed.isLoading,
                            ),
                            const SizedBox(height: 10),
                            _ActionPanel(
                              blur: blur,
                              child: AnimePreviewActions(item: shown),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

// A TV select-repeat opens the preview while Select is still physically held.
// Do not let further repeats activate the newly focused View details button.
class _OpeningKeyReleaseGuard extends StatefulWidget {
  const _OpeningKeyReleaseGuard({required this.child});

  final Widget child;

  @override
  State<_OpeningKeyReleaseGuard> createState() => _OpeningKeyReleaseGuardState();
}

class _OpeningKeyReleaseGuardState extends State<_OpeningKeyReleaseGuard> {
  static final _activationKeys = <LogicalKeyboardKey>{
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.space,
  };
  late final Set<LogicalKeyboardKey> _openingKeys;

  @override
  void initState() {
    super.initState();
    _openingKeys = HardwareKeyboard.instance.logicalKeysPressed
        .intersection(_activationKeys);
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, event) {
      if (!_openingKeys.contains(event.logicalKey)) {
        return KeyEventResult.ignored;
      }
      if (event is KeyUpEvent) {
        _openingKeys.remove(event.logicalKey);
      } else if (event is KeyDownEvent) {
        // A new down (rather than repeat) after a system focus interruption
        // means the old hold has already ended.
        _openingKeys.remove(event.logicalKey);
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    },
    child: widget.child,
  );
}

class _PreviewSummary extends StatelessWidget {
  const _PreviewSummary({
    required this.item,
    required this.width,
    required this.bannerHeight,
    required this.loading,
  });

  final MultimediaItem item;
  final double width;
  final double bannerHeight;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final surface = colors.surfaceContainerLow;
    final title = catalogDisplayTitle(context, item);
    final story = _previewSynopsis(item);
    final overlap = MediaQuery.textScalerOf(context).scale(18) > 27
        ? 12.0
        : 24.0;
    final compact = bannerHeight < 130;
    final titleStyle = theme.textTheme.headlineSmall?.copyWith(
      fontWeight: FontWeight.w800,
      color: colors.onSurface,
      height: 1.2,
    );

    return Material(
      color: surface,
      elevation: 8,
      shadowColor: Colors.black54,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.35)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          SizedBox(
            key: const ValueKey('quick-preview-artwork'),
            width: width,
            height: bannerHeight,
            child: Stack(
              fit: StackFit.expand,
              children: [
                _PreviewArtwork(item: item, width: width),
                IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        stops: const [0.0, 0.48, 0.78, 1.0],
                        colors: [
                          Colors.transparent,
                          surface.withValues(alpha: 0),
                          surface.withValues(alpha: 0.46),
                          surface,
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              18,
              bannerHeight - overlap,
              18,
              16,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    title,
                    key: const ValueKey('quick-preview-title'),
                    style: titleStyle,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(height: 10),
                _PreviewMetadata(item: item),
                if (story.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    story,
                    key: const ValueKey('quick-preview-synopsis'),
                    maxLines: compact ? 3 : 4,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      height: 1.5,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ] else ...[
                  const SizedBox(height: 10),
                  Text(
                    loading
                        ? appText(
                            context,
                            english: 'Loading synopsis…',
                            arabic: 'جارٍ تحميل القصة...',
                          )
                        : appText(
                            context,
                            english: 'Synopsis unavailable',
                            arabic: 'القصة غير متاحة',
                          ),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
                if (loading) ...[
                  const SizedBox(height: 8),
                  const LinearProgressIndicator(minHeight: 2),
                ],
                const SizedBox(height: 14),
                FilledButton.icon(
                  key: const ValueKey('quick-preview-open-details'),
                  autofocus:
                      FocusManager.instance.highlightMode ==
                      FocusHighlightMode.traditional,
                  onPressed: () => Navigator.of(context).pop(true),
                  icon: const Icon(Icons.info_outline_rounded),
                  label: Text(
                    appText(
                      context,
                      english: 'View details',
                      arabic: 'عرض التفاصيل',
                    ),
                  ),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                ),
              ],
            ),
          ),
          PositionedDirectional(
            top: 10,
            end: 10,
            child: Material(
              color: Colors.black.withValues(alpha: 0.55),
              shape: const CircleBorder(),
              child: IconButton(
                key: const ValueKey('quick-preview-close'),
                tooltip: appText(context, english: 'Close', arabic: 'إغلاق'),
                color: Colors.white,
                onPressed: () => Navigator.of(context).pop(false),
                icon: const Icon(Icons.close_rounded),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _previewSynopsis(MultimediaItem item) {
  final text = item.description?.trim() ?? '';
  final type = catalogTypeLabel(item);
  if (text.isEmpty ||
      text == type ||
      const {'null', 'undefined', 'n/a', '-', '—'}.contains(text.toLowerCase())) {
    return '';
  }
  return text;
}

class _PreviewMetadata extends StatelessWidget {
  const _PreviewMetadata({required this.item});

  final MultimediaItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final english = appUsesEnglish(context);
    final fields = item.syncData ?? const <String, String>{};
    final kind = fields['awType']?.trim().isNotEmpty == true
        ? fields['awType']
        : catalogTypeLabel(item);
    final age = fields['awAge']?.trim().isNotEmpty == true
        ? fields['awAge']
        : item.contentRating;
    final state = fields['awState'];
    final year = item.year;
    final labels = <String>[
      if (kind != null && kind.isNotEmpty)
        english ? catalogEnglishLabel('types', kind) : kind,
      if (year != null && year > 0) '$year',
      if (state != null && state.trim().isNotEmpty)
        english ? catalogEnglishLabel('statuses', state) : state,
      if (age != null && age.isNotEmpty)
        english ? catalogEnglishLabel('ageRatings', age) : age,
    ];
    final ratings = AnimeDetailsRatings.fromItem(item);

    if (labels.isEmpty && !ratings.hasSummary) return const SizedBox.shrink();
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 9,
      runSpacing: 6,
      children: [
        if (ratings.hasSummary) DetailsRatingsSummary(ratings: ratings),
        for (final label in labels)
          DecoratedBox(
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _PreviewArtwork extends StatelessWidget {
  const _PreviewArtwork({required this.item, required this.width});

  final MultimediaItem item;
  final double width;

  @override
  Widget build(BuildContext context) {
    final banner = AppImageFallbacks.optional(item.bannerUrl);
    if (banner == null) return _PreviewPosterFallback(item: item);
    return ArtworkDecode(
      paintedWidth: width,
      sizeHighQualityToDisplay: true,
      builder: (context, decodeWidth) => FallbackPosterImage(
        imageUrl: banner,
        malId: null,
        preferBanner: true,
        fit: BoxFit.cover,
        memCacheWidth: decodeWidth,
        placeholder: (_) => _PreviewPosterFallback(item: item),
        errorWidget: (_) => _PreviewPosterFallback(item: item),
      ),
    );
  }
}

/// Preserve a vertical poster when no landscape art exists, instead of
/// magnifying its middle third into an unrecognizable banner.
class _PreviewPosterFallback extends StatelessWidget {
  const _PreviewPosterFallback({required this.item});

  final MultimediaItem item;

  @override
  Widget build(BuildContext context) {
    final poster = AppImageFallbacks.poster(item.posterUrl);
    return PosterPlate(
      seed: item.title,
      child: poster == null
          ? Center(
              child: Icon(
                Icons.movie_outlined,
                size: 44,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            )
          : LayoutBuilder(
              builder: (context, frame) {
                final height = frame.maxHeight;
                final width = math.max(1.0, height * 2 / 3);
                return Center(
                  child: SizedBox(
                    width: width,
                    height: height,
                    child: ArtworkDecode(
                      paintedWidth: width,
                      sizeHighQualityToDisplay: true,
                      builder: (context, decodeWidth) => FallbackPosterImage(
                        imageUrl: poster,
                        malId: null,
                        fit: BoxFit.cover,
                        memCacheWidth: decodeWidth,
                        placeholder: (_) => const SizedBox.expand(),
                        errorWidget: (_) => const Center(
                          child: Icon(Icons.movie_outlined, size: 38),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }
}

class _ActionPanel extends StatelessWidget {
  const _ActionPanel({required this.blur, required this.child});

  final bool blur;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: BackdropFilter(
        enabled: blur,
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Material(
          color: blur
              ? colors.surfaceContainerHigh.withValues(alpha: 0.9)
              : colors.surfaceContainerHigh,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(
              color: colors.outlineVariant.withValues(alpha: 0.4),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
      ),
    );
  }
}
