import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/account_providers.dart';
import '../../../../core/account/animewitcher_comment_models.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/router/app_router.dart';
import '../../../../core/extensions/native_provider_resolution.dart';
import '../../../../core/utils/artwork_quality.dart';
import '../../../../core/utils/catalog_label.dart';
import '../../../../core/utils/catalog_title.dart';
import '../../../../core/utils/catalog_vocabulary.dart';
import '../../../../core/utils/image_fallbacks.dart';
import '../../../../core/utils/localized_text.dart';
import '../../../../shared/widgets/card_flight.dart';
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
      const {'Local', 'Remote'}.contains(item.provider?.trim()) ||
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
      ref.watch(animeWitcherAccountControllerProvider.select((state) {
        final profile = state.asData?.value.profile;
        return (
          profile?.uid,
          profile?.documentId,
          profile?.privacySettings.hideEcchiAnime,
        );
      }));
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
    final route = CardFlight.previewRoute<bool>(
      context: context,
      themes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      barrierColor: Colors.black.withValues(alpha: 0.43),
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
                child: AnimatedBuilder(
                  animation: ModalRoute.of(context)?.animation ??
                      kAlwaysCompleteAnimation,
                  builder: (context, child) {
                    final progress =
                        ModalRoute.of(context)?.animation?.value ?? 1.0;
                    final sigma = 2.5 * progress.clamp(0.0, 1.0);
                    return BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                      child: child!,
                    );
                  },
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
              // The separate glass menu stays narrower than the full
              // landscape summary, with a physical right edge in Arabic.
              final menuWidth = MediaQuery.textScalerOf(context).scale(14) > 22
                  ? width
                  : math.min(width, math.max(240.0, width * 0.70));
              void dismiss() => Navigator.of(context).pop(false);
              return Center(
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: margin,
                    vertical: 18,
                  ),
                  child: SingleChildScrollView(
                    child: _OpeningKeyReleaseGuard(
                      child: FocusTraversalGroup(
                        child: SizedBox(
                          key: const ValueKey('anime-quick-preview'),
                          width: width,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              CardFlightPreviewTarget(
                                child: AnimatedSize(
                                  duration: MediaQuery.disableAnimationsOf(context)
                                      ? Duration.zero
                                      : const Duration(milliseconds: 180),
                                  alignment: Alignment.topCenter,
                                  child: _PreviewSummary(
                                    key: const ValueKey('quick-preview-summary'),
                                    item: shown,
                                    width: width,
                                    bannerHeight: bannerHeight,
                                    loading: seed.isLoading,
                                  ),
                                ),
                              ),
                              GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                excludeFromSemantics: true,
                                onTap: dismiss,
                                child: const SizedBox(height: 10),
                              ),
                              CardFlightPreviewReveal(
                                child: Stack(
                                  alignment: AlignmentDirectional.centerStart,
                                  children: [
                                    Positioned.fill(
                                      child: GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        excludeFromSemantics: true,
                                        onTap: dismiss,
                                      ),
                                    ),
                                    SizedBox(
                                      width: menuWidth,
                                      child: _ActionPanel(
                                        child: AnimePreviewActions(item: shown),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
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
    super.key,
    required this.item,
    required this.width,
    required this.bannerHeight,
    required this.loading,
  });

  final MultimediaItem item;
  final double width;
  final double bannerHeight;
  final bool loading;

  void _open(BuildContext context) {
    if (CardFlight.openFromPreview(
      context,
      () => item.openCatalogDetails(context),
    )) {
      return;
    }
    // With CardFlight disabled or a missing source, preserve the ordinary
    // catalogue action after removing this dialog.
    Navigator.of(context).pop(true);
  }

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
      child: Semantics(
        button: true,
        hint: appText(context, english: 'View details', arabic: 'عرض التفاصيل'),
        child: InkWell(
          autofocus: FocusManager.instance.highlightMode ==
              FocusHighlightMode.traditional,
          onTap: () => _open(context),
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
                  ],
                ),
              ),
            ],
          ),
        ),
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
    final genres = (item.tags ?? const <String>[])
        .map((tag) => tag.trim())
        .where((tag) => tag.isNotEmpty)
        .toSet()
        .take(3)
        .map((tag) => english ? catalogEnglishLabel('genres', tag) : tag)
        .join('  •  ');

    if (labels.isEmpty && !ratings.hasSummary && genres.isEmpty) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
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
        ),
        if (genres.isNotEmpty) ...[
          if (labels.isNotEmpty || ratings.hasSummary)
            const SizedBox(height: 8),
          Text(
            genres,
            key: const ValueKey('quick-preview-genres'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.primary,
            ),
          ),
        ],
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
  const _ActionPanel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: colors.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}
