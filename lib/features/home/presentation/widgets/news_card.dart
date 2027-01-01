import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart'
    show SynchronousFuture, TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:octo_image/octo_image.dart';
import 'package:animewitcher/core/utils/localized_text.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/network/queued_poster_image_provider.dart';
import '../../../../core/utils/artwork_quality.dart';
import '../../../../core/utils/catalog_text_direction.dart';
import '../../../../core/utils/image_utils.dart';
import '../../../../core/account/animewitcher_comment_models.dart';
import '../../../comments/presentation/animewitcher_comments_screen.dart';
import '../../../../shared/widgets/card_flight.dart';
import '../../../../shared/widgets/taskbar_visibility.dart';

class NewsCard extends StatelessWidget {
  const NewsCard({
    super.key,
    required this.item,
    this.compact = true,
    this.expandToFill = false,
    this.galleryCoverSize,
    this.onOpen,
    this.onAnimeTap,
  });

  static const _compactWidth = 200.0;
  static const _compactImageHeight = 100.0;
  static const fullImageHeight = 210.0;

  final NewsItem item;
  final bool compact;
  final bool expandToFill;
  final (int, int)? galleryCoverSize;
  final VoidCallback? onOpen;
  final VoidCallback? onAnimeTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final compact = this.compact;
    final publishedAt = item.publishedAt;
    final headline = item.title.trim().isEmpty
        ? appText(context, english: 'Untitled article', arabic: 'خبر بلا عنوان')
        : item.title;
    final expandToFill = this.expandToFill;
    final width = compact ? _compactWidth : double.infinity;
    final imageHeight = compact ? _compactImageHeight : fullImageHeight;

    final image = Stack(
      fit: StackFit.expand,
      children: [
        _buildImage(context),
        const Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Color.from(alpha: 0.88, red: 0, green: 0, blue: 0),
                  ],
                  stops: [0.42, 1],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: compact ? 1 : 4,
          bottom: 0,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (item.hasAnimeLink && onAnimeTap != null) ...[
                _NewsActionIcon(
                  icon: Icons.link_rounded,
                  label: appText(
                    context,
                    english: 'Open anime',
                    arabic: 'فتح الأنمي',
                  ),
                  articleTitle: headline,
                  onTap: () => CardFlight.run(
                    context,
                    onAnimeTap!,
                    identity: item.animeId,
                  ),
                  size: compact ? 20 : 28,
                ),
              ],
              _NewsActionIcon(
                icon: Icons.chat_bubble_outline_rounded,
                label: appText(
                  context,
                  english: 'Article comments',
                  arabic: 'تعليقات الخبر',
                ),
                articleTitle: headline,
                onTap: () {
                  final target = animeWitcherNewsCommentTarget(item);
                  pushOverTaskbar<void>(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          AnimeWitcherCommentsScreen(target: target),
                    ),
                  );
                },
                size: compact ? 20 : 28,
              ),
            ],
          ),
        ),
      ],
    );

    final card = SizedBox(
      width: width,
      child: Card(
        // A refresh may reuse an ID with a different story or anime URL.
        // Never complete a gesture against a destination the user didn't tap.
        key: ValueKey((item.id, item.newsUrl, item.docRef, item.animeId)),
        margin: EdgeInsets.zero,
        elevation: 3,
        color: colors.surfaceContainerHighest,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(compact ? 8 : 5),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          // The headline exposes the article separately from the two
          // thumbnail actions so assistive activation has one clear target.
          excludeFromSemantics: true,
          onTap: onOpen,
          child: Column(
            mainAxisSize: expandToFill ? MainAxisSize.max : MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (expandToFill)
                Expanded(child: image)
              else
                SizedBox(height: imageHeight, child: image),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  compact ? 10 : 12,
                  compact ? 7 : 9,
                  compact ? 10 : 12,
                  publishedAt == null ? (compact ? 8 : 10) : (compact ? 3 : 5),
                ),
                child: Semantics(
                  container: true,
                  link: onOpen != null,
                  onTap: onOpen,
                  child: Text(
                    headline,
                    textDirection: catalogTextDirection(
                      headline,
                      fallback: TextDirection.rtl,
                    ),
                    maxLines: compact ? 2 : 3,
                    overflow: TextOverflow.ellipsis,
                    // Keep the text block aligned with the rest of the Arabic
                    // card even when its catalogue title is in another script.
                    textAlign: appUsesEnglish(context)
                        ? TextAlign.left
                        : TextAlign.right,
                    style: TextStyle(
                      color: colors.onSurface,
                      fontSize: compact ? 12 : 15,
                      height: 1.25,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
              if (publishedAt != null)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    compact ? 12 : 14,
                    0,
                    compact ? 12 : 14,
                    compact ? 8 : 10,
                  ),
                  child: Directionality(
                    textDirection: appUsesEnglish(context)
                        ? TextDirection.ltr
                        : TextDirection.rtl,
                    child: Text(
                      _newsTimeAgo(context, publishedAt),
                      semanticsLabel: appText(
                        context,
                        english:
                            'Published: ${MaterialLocalizations.of(context).formatFullDate(publishedAt.toLocal())}',
                        arabic:
                            'تاريخ النشر: ${MaterialLocalizations.of(context).formatFullDate(publishedAt.toLocal())}',
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.onSurfaceVariant,
                        fontSize: compact ? 10 : 11,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    return onAnimeTap == null
        ? card
        : CardFlightSource(
            key: ValueKey((item.id, item.newsUrl, item.docRef, item.animeId)),
            child: card,
          );
  }

  Widget _buildImage(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final url = item.imageUrl.trim();
    if (url.isEmpty) return _imageFallback(colors);

    return ValueListenableBuilder<bool>(
      valueListenable: highQualityArtwork,
      builder: (context, highQuality, _) {
        final sizeCompactCover =
            !kIsWeb &&
            compact &&
            highQuality &&
            defaultTargetPlatform == TargetPlatform.android &&
            artworkUsesLowRamAndroid;
        // Only display-sized artwork needs to listen to the device scale.
        final dpr = highQuality && !sizeCompactCover
            ? 1.0
            : MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
        final decodeWidth = highQuality
            ? null
            : artworkDisplayDecodeWidth(
                paintedWidth: compact
                    ? _compactWidth
                    : MediaQuery.sizeOf(context).width,
                devicePixelRatio: dpr,
                highQuality: false,
              );
        Widget original() => CachedNetworkImage(
          imageUrl: url,
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          memCacheWidth: decodeWidth,
          filterQuality: FilterQuality.medium,
          fadeInDuration: const Duration(milliseconds: 120),
          fadeOutDuration: Duration.zero,
          placeholder: (context, url) => _imageFallback(colors),
          errorWidget: (context, url, error) => _imageFallback(colors),
        );

        Widget cover(int width, int height, {int? maxWidth}) => OctoImage(
          image: _NewsCover(
            kIsWeb || defaultTargetPlatform == TargetPlatform.windows
                ? CachedNetworkImageProvider(url)
                : QueuedPosterImageProvider.defaultCacheDisk(
                    url,
                    reportProgress: false,
                  ),
            width,
            height,
            maxWidth,
          ),
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          filterQuality: FilterQuality.medium,
          fadeInDuration: const Duration(milliseconds: 120),
          fadeOutDuration: Duration.zero,
          placeholderBuilder: (_) => _imageFallback(colors),
          errorBuilder: (_, _, _) => _imageFallback(colors),
        );

        // On low-memory Android, decode compact previews for their display
        // slot with some headroom. The cover height still governs very wide
        // artwork; cutting only its width could leave it under-resolved.
        if (sizeCompactCover && dpr.isFinite && dpr > 0) {
          final scale = dpr * 1.25;
          return cover(
            (_compactWidth * scale / 32).ceil() * 32,
            (_compactImageHeight * scale / 32).ceil() * 32,
          );
        }

        // The full gallery can supply a single conservative target for both
        // orientations on low-memory phones. The same cover decoder clamps
        // to the source, so small and extreme-aspect art is never upscaled.
        if (galleryCoverSize case (final w, final h)
            when !compact && highQuality) {
          return cover(w, h);
        }

        // The standard-quality two-column grid uses the actual tile
        // constraints instead of decoding for the entire viewport.
        if (kIsWeb || compact || !expandToFill || decodeWidth == null) {
          return original();
        }
        return LayoutBuilder(
          builder: (context, slot) {
            final width = slot.maxWidth * dpr;
            final height = slot.maxHeight * dpr;
            if (!width.isFinite ||
                !height.isFinite ||
                width <= 0 ||
                height <= 0 ||
                width >= decodeWidth) {
              return original();
            }
            return cover(
              (width / 32).ceil() * 32,
              (height / 32).ceil() * 32,
              maxWidth: decodeWidth,
            );
          },
        );
      },
    );
  }

  Widget _imageFallback(ColorScheme colors) {
    return ColoredBox(
      color: colors.surfaceContainerHighest,
      child: Center(
        child: Icon(
          Icons.article_outlined,
          color: colors.onSurfaceVariant.withValues(alpha: 0.55),
          size: compact ? 30 : 42,
        ),
      ),
    );
  }
}

class _NewsActionIcon extends StatelessWidget {
  const _NewsActionIcon({
    required this.icon,
    required this.onTap,
    required this.label,
    required this.articleTitle,
    required this.size,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final String label;
  final String articleTitle;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      excludeSemantics: true,
      button: true,
      label: '$label: $articleTitle',
      onTap: onTap,
      child: IconButton(
        tooltip: label,
        onPressed: onTap,
        iconSize: size,
        // These icons sit over the dark image gradient in both app themes.
        color: Colors.white,
        icon: Icon(icon),
      ),
    );
  }
}

enum _NewsTimeUnit { futureDate, justNow, minute, hour, day }

_NewsTimeUnit _newsTimeUnit(Duration elapsed) {
  if (elapsed < const Duration(minutes: -1)) return _NewsTimeUnit.futureDate;
  if (elapsed.inMinutes < 1) return _NewsTimeUnit.justNow;
  if (elapsed.inHours < 1) return _NewsTimeUnit.minute;
  if (elapsed.inDays < 1) return _NewsTimeUnit.hour;
  return _NewsTimeUnit.day;
}

int _newsTimeCount(_NewsTimeUnit unit, Duration elapsed) => switch (unit) {
  _NewsTimeUnit.minute => elapsed.inMinutes,
  _NewsTimeUnit.hour => elapsed.inHours,
  _NewsTimeUnit.day => elapsed.inDays,
  _ => 0,
};

/// Equality token for the current news date label and its full-date semantics.
/// The widget itself still observes locale and formats when inherited inputs
/// change; a feed-only rebuild can retain the card while this token is stable.
Object? newsCardTimeBucket(DateTime? date, {DateTime? now}) {
  if (date == null) return null;
  final elapsed = (now ?? DateTime.now()).difference(date);
  final unit = _newsTimeUnit(elapsed);
  final local = date.toLocal();
  return (unit, _newsTimeCount(unit, elapsed), local.year, local.month, local.day);
}

String _newsTimeAgo(BuildContext context, DateTime date) {
  final elapsed = DateTime.now().difference(date);
  final unit = _newsTimeUnit(elapsed);
  if (unit == _NewsTimeUnit.futureDate) {
    return MaterialLocalizations.of(context).formatShortDate(date.toLocal());
  }
  final english = appUsesEnglish(context);
  if (unit == _NewsTimeUnit.justNow) return english ? 'Just now' : 'الآن';
  final n = _newsTimeCount(unit, elapsed);
  if (english) {
    final unitLabel = switch (unit) {
      _NewsTimeUnit.minute => 'minute',
      _NewsTimeUnit.hour => 'hour',
      _ => 'day',
    };
    final count = MaterialLocalizations.of(context).formatDecimal(n);
    return '$count $unitLabel${n == 1 ? '' : 's'} ago';
  }
  final (one, two, few) = switch (unit) {
    _NewsTimeUnit.minute => ('دقيقة', 'دقيقتين', 'دقائق'),
    _NewsTimeUnit.hour => ('ساعة', 'ساعتين', 'ساعات'),
    _ => ('يوم', 'يومين', 'أيام'),
  };
  if (n == 1) return 'منذ $one';
  if (n == 2) return 'منذ $two';
  final mod = n % 100;
  return 'منذ $n ${mod >= 3 && mod <= 10 ? few : one}';
}

/// Decode enough for a cover crop, with the existing budget cap when one is
/// supplied. The original encoded file/cache is unchanged.
@immutable
class _NewsCover extends ImageProvider<_NewsCover> {
  const _NewsCover(this.source, this.width, this.height, this.maxWidth);

  final CachedNetworkImageProvider source;
  final int width;
  final int height;
  final int? maxWidth;

  @override
  Future<_NewsCover> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_NewsCover key, ImageDecoderCallback decode) {
    final stream = key.source.loadImage(
      key.source,
      (buffer, {getTargetSize}) => decode(
        buffer,
        getTargetSize: coverDecodeTarget(key.width, key.height, key.maxWidth),
      ),
    );
    stream.addEphemeralErrorListener(
      (_, _) => scheduleMicrotask(() => imageCache.evict(key)),
    );
    return stream;
  }

  @override
  bool operator ==(Object other) =>
      other is _NewsCover &&
      other.source == source &&
      other.width == width &&
      other.height == height &&
      other.maxWidth == maxWidth;

  @override
  int get hashCode => Object.hash(source, width, height, maxWidth);
}
