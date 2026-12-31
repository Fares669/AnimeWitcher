import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/account_providers.dart';
import '../../../../core/account/animewitcher_sync_ids.dart';
import '../../../../core/domain/entity/manga.dart';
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
import '../../../../shared/widgets/touch_long_press_feedback.dart';
import 'anime_preview_actions.dart';

/// Native anime, movies and manga. Reuse the same story preview without
/// reinterpreting a third-party URL as a native Firestore document.
bool canOpenAnimeQuickPreview(MultimediaItem item) =>
    AnimeWitcherSyncIds.nativePreviewAnimeId(item) != null ||
    AnimeWitcherSyncIds.nativePreviewMangaId(item) != null;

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
        if (item.contentType == MultimediaContentType.manga) {
          final cached = provider.cachedMangaPreview(item);
          if (cached != null) return cached;
          return provider.loadMangaPreview(item);
        }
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
  MultimediaItem item, {
  bool touchLongPress = false,
}) async {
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
    final sourceY = CardFlight.previewSourceY(context);
    final route = CardFlight.previewRoute<bool>(
      context: context,
      themes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      barrierColor: Colors.black.withValues(alpha: 0.43),
      builder: (_) => AnimeQuickPreviewDialog(item: item, sourceY: sourceY),
    );
    final pending = navigator.push<bool>(route);
    // Only a successfully opened phone preview earns a physical confirmation.
    // Remote select repeats, mouse/context gestures and semantic actions
    // take this same route without vibrating the device.
    if (touchLongPress) TouchLongPressFeedback.confirm(context);
    final result = await pending;
    await route.completed;
    return result == true;
  } finally {
    _previewStacks.remove(navigator);
  }
}

class AnimeQuickPreviewDialog extends ConsumerWidget {
  const AnimeQuickPreviewDialog({
    super.key,
    required this.item,
    this.sourceY,
  });

  final MultimediaItem item;
  final double? sourceY;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Placement depends on the source item's content type, viewport and
    // inherited styles, not the asynchronously filled metadata. Keep the
    // original watch for subclasses with potentially virtual source getters.
    final rootSeed = item.runtimeType != MultimediaItem
        ? ref.watch(nativeQuickPreviewSeedProvider(item))
        : null;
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
              final placement = _previewPlacement(
                context,
                item: item,
                width: width,
                height: constraints.maxHeight,
                sourceY: sourceY,
              );
              void dismiss() => Navigator.of(context).pop(false);
              final reduceMotion = MediaQuery.disableAnimationsOf(context);
              return Padding(
                padding: EdgeInsets.fromLTRB(
                  margin,
                  placement.top,
                  margin,
                  placement.bottom,
                ),
                child: Align(
                  alignment: Alignment.topCenter,
                  child: SingleChildScrollView(
                    key: const ValueKey('quick-preview-viewport'),
                    physics: placement.needsScroll
                        ? const ClampingScrollPhysics()
                        : const NeverScrollableScrollPhysics(),
                    child: _OpeningKeyReleaseGuard(
                      child: FocusTraversalGroup(
                        child: SizedBox(
                          key: const ValueKey('anime-quick-preview'),
                          width: width,
                          child: Consumer(
                            builder: (context, ref, _) {
                              final AsyncValue<MultimediaItem?> seed = rootSeed ??
                                  ref.watch<AsyncValue<MultimediaItem?>>(
                                    nativeQuickPreviewSeedProvider(item),
                                  );
                              final shown = seed.asData?.value ?? item;
                              return Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  CardFlightPreviewTarget(
                                    child: AnimatedSize(
                                      duration: reduceMotion
                                          ? Duration.zero
                                          : const Duration(milliseconds: 180),
                                      alignment: Alignment.topCenter,
                                      child: _PreviewSummary(
                                        key: const ValueKey('quick-preview-summary'),
                                        item: shown,
                                        width: width,
                                        bannerHeight: placement.bannerHeight,
                                        loading: seed.isLoading,
                                        confirmedArtwork: !seed.isLoading &&
                                            (seed.asData?.value != null ||
                                                shown.contentType ==
                                                    MultimediaContentType.manga),
                                      ),
                                    ),
                                  ),
                                  GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    excludeFromSemantics: true,
                                    onTap: dismiss,
                                    child: const SizedBox(height: _actionGap),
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
                                        // The pill and heart paint their own
                                        // theme surfaces, as on full Details.
                                        // The inline chooser owns its panel too.
                                        AnimePreviewActions(item: shown),
                                      ],
                                      ),
                                  ),
                                ],
                              );
                            },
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

const _actionGap = 10.0;
const _titleSize = 17.0;
const _titleHeight = 1.2;
const _bodySize = 12.0;
const _storyHeight = 1.45;
const _storyLines = 5;
const _genreHeight = 1.4;
const _genreLines = 2;

double _titleOverlap(TextScaler scaler) => scaler.scale(18) > 27 ? 12 : 24;

/// Budget for the largest expanded state up front, including the optional
/// remove choice. Artwork may be more compact on short phones so that all
/// choices remain tappable without shifting or scrolling the rectangle.
({double top, double bottom, double bannerHeight, bool needsScroll})
_previewPlacement(
  BuildContext context, {
  required MultimediaItem item,
  required double width,
  required double height,
  required double? sourceY,
}) {
  final scaler = MediaQuery.textScalerOf(context);
  final edge = math.min(18.0, height * .06);
  final usable = math.max(0.0, height - edge * 2);
  // Allow the full story and genres even if metadata is still pending. The
  // result never depends on the panel being open or the seed being ready.
  final summaryText = scaler.scale(_titleSize) * _titleHeight +
      scaler.scale(_bodySize) *
          (_storyLines * _storyHeight + _genreLines * _genreHeight) +
      (8 + 6 + 16 + 10 + 5) - _titleOverlap(scaler);
  final expandedBelowArt = summaryText +
      _actionGap +
      previewExpandedActionsHeight(context, item, width);
  final preferredArt = math.min(width * 9 / 16, math.max(84.0, height * .44));
  final liftRange = math.min(40.0, usable * .06);
  final bannerHeight = math.min(
    preferredArt,
    math.max(84.0, usable - expandedBelowArt - liftRange),
  );
  final fullHeight = expandedBelowArt + bannerHeight;
  final bottomLimit = math.max(0.0, math.min(usable * .45, usable - fullHeight));
  final position = (((sourceY ?? .5) - .14) / .56).clamp(0.0, 1.0);
  return (
    top: edge + bottomLimit * position,
    bottom: edge,
    bannerHeight: bannerHeight,
    // Preserve scrolling for compact landscape or accessibility sizes
    // where it is physically impossible to fit the expanded panel.
    needsScroll: fullHeight > usable,
  );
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
    required this.confirmedArtwork,
  });

  final MultimediaItem item;
  final double width;
  final double bannerHeight;
  final bool loading;
  final bool confirmedArtwork;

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
    final overlap = _titleOverlap(MediaQuery.textScalerOf(context));
    final titleStyle = theme.textTheme.titleMedium?.copyWith(
      fontSize: _titleSize,
      fontWeight: FontWeight.w800,
      color: colors.onSurface,
      height: _titleHeight,
    );

    return Material(
      color: surface,
      // The gradient must end at the actual painted Material color, not
      // a version silently tinted by elevation in another app theme.
      surfaceTintColor: Colors.transparent,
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
                child: _PreviewArtwork(
                  item: item,
                  width: width,
                  height: bannerHeight,
                  confirmedArtwork: confirmedArtwork,
                ),
              ),
              // End fully opaque before the image ends, then paint across
              // its bottom edge. This removes even a fractional-pixel seam
              // between a decoded image layer and the card body.
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: bannerHeight + 2,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        stops: const [0.0, 0.38, 0.60, 0.77, 0.93, 1.0],
                        colors: [
                          surface.withValues(alpha: 0),
                          surface.withValues(alpha: 0),
                          surface.withValues(alpha: 0.28),
                          surface.withValues(alpha: 0.65),
                          surface,
                          surface,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              CardFlightPreviewReveal(
                start: .78,
                verticalShift: 0,
                child: Padding(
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
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (story.isNotEmpty) ...[
                        Text(
                          story,
                          key: const ValueKey('quick-preview-synopsis'),
                          maxLines: _storyLines,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: _bodySize,
                            height: _storyHeight,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ] else ...[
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
                      _PreviewGenres(item: item),
                      if (loading) ...[
                        const SizedBox(height: 8),
                        const LinearProgressIndicator(minHeight: 2),
                      ],
                    ],
                  ),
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

/// Quick preview shows genres only. Full Details keeps the complete metadata,
/// ratings, airing status, type, release date and age classification.
class _PreviewGenres extends StatelessWidget {
  const _PreviewGenres({required this.item});

  final MultimediaItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final english = appUsesEnglish(context);
    final tags = item.contentType == MultimediaContentType.manga
        ? mangaGenreLabels(item.tags)
        : item.tags ?? const <String>[];
    final genres = tags
        .map((tag) => tag.trim())
        .where((tag) => tag.isNotEmpty)
        .toSet()
        .take(3)
        .map((tag) => english ? catalogEnglishLabel('genres', tag) : tag)
        .join('  •  ');
    if (genres.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(
        genres,
        key: const ValueKey('quick-preview-genres'),
        maxLines: _genreLines,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(
          fontSize: _bodySize,
          height: _genreHeight,
          color: theme.colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

class _PreviewArtwork extends StatelessWidget {
  const _PreviewArtwork({
    required this.item,
    required this.width,
    required this.height,
    required this.confirmedArtwork,
  });

  final MultimediaItem item;
  final double width;
  final double height;
  final bool confirmedArtwork;

  @override
  Widget build(BuildContext context) {
    final banner = AppImageFallbacks.optional(item.bannerUrl);
    final manga = item.contentType == MultimediaContentType.manga;
    // An unknown URL while metadata is still loading is not evidence that
    // the title has no banner. Wait until the native seed has answered.
    if (banner == null && !confirmedArtwork) {
      return const _PreviewBlankArtwork();
    }
    return ArtworkDecode(
      paintedWidth: width,
      sizeHighQualityToDisplay: true,
      builder: (context, decodeWidth) {
        Widget posterCrop() {
          final poster = AppImageFallbacks.optional(item.posterUrl);
          if (poster == null || poster == banner) {
            return const _PreviewBlankArtwork();
          }
          return FallbackPosterImage(
            key: const ValueKey('quick-preview-poster-crop'),
            imageUrl: poster,
            quietNativeDisk: true,
            malId: null,
            fit: BoxFit.cover,
            alignment: const Alignment(0, -0.2),
            width: width,
            height: height,
            memCacheWidth: decodeWidth,
            reuseDecodedCache: true,
            placeholder: (_) => const _PreviewBlankArtwork(),
            errorWidget: (_) => const _PreviewBlankArtwork(),
          );
        }
        if (banner == null && manga) {
          // Reuse Details' manga-only artwork resolver. No image or
          // AniList resolution starts until this preview is actually open.
          return FallbackPosterImage(
            key: const ValueKey('quick-preview-manga-banner'),
            imageUrl: '',
            quietNativeDisk: true,
            manga: true,
            malId: item.artworkLookupMalId,
            title: item.artworkLookupTitle,
            preferBanner: true,
            showLoadingWhileResolvingEmpty: true,
            fit: BoxFit.cover,
            memCacheWidth: decodeWidth,
            placeholder: (_) => const _PreviewBlankArtwork(),
            errorWidget: (_) => posterCrop(),
          );
        }
        if (banner == null) return posterCrop();
        return FallbackPosterImage(
          key: ValueKey(('quick-preview-banner', banner)),
          imageUrl: banner,
          quietNativeDisk: true,
          malId: null,
          preferBanner: true,
          fit: BoxFit.cover,
          memCacheWidth: decodeWidth,
          placeholder: (_) => const _PreviewBlankArtwork(),
          errorWidget: (_) => posterCrop(),
        );
      },
    );
  }
}

/// The destination stays neutral while its landscape art is pending. Only
/// confirmed missing/failed banner art can reveal the wide poster crop.
class _PreviewBlankArtwork extends StatelessWidget {
  const _PreviewBlankArtwork();

  @override
  Widget build(BuildContext context) => ColoredBox(
    key: const ValueKey('quick-preview-blank-artwork'),
    color: Theme.of(context).colorScheme.surfaceContainerLow,
    child: const SizedBox.expand(),
  );
}
