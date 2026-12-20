import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/account/animewitcher_character_models.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../../shared/widgets/embedded_poster_grid.dart';
import '../../../../shared/widgets/multimedia_card.dart';
import '../../../characters/presentation/character_portrait_image.dart';
import 'details_character_rails.dart';

/// Uses the ready grid's slot count, aspect ratio, gaps and RTL order.
class DetailsPosterGridSkeleton extends StatelessWidget {
  const DetailsPosterGridSkeleton({super.key, required this.section});

  final String section;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.surfaceContainerHighest;
    final captionExtent = MultimediaCardLayout.animeCaptionExtent(context);
    return _DetailsLoadingSemantics(
      child: Align(
        alignment: Alignment.topCenter,
        child: buildEmbeddedPosterGrid(
          context,
          key: ValueKey('$section-loading-grid'),
          itemCount: animeWitcherExtraTabPreviewSlots,
          itemBuilder: (_, index) => CustomPaint(
            key: ValueKey('$section-loading-$index'),
            painter: _PosterLoadingPainter(
              color: color,
              captionExtent: captionExtent,
              index: index,
            ),
          ),
        ),
      ),
    );
  }
}

/// One placeholder rail per possible role, in the same position as ready cast.
class DetailsCharacterRailsSkeleton extends StatelessWidget {
  const DetailsCharacterRailsSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.surfaceContainerHighest;
    return _DetailsLoadingSemantics(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final captionExtent =
              characterPortraitCaptionGap +
              MediaQuery.textScalerOf(context).scale(
                    Theme.of(context).textTheme.bodySmall?.fontSize ?? 12,
                  ) *
                  1.15;
          Widget role(String name, String title, double headingWidth) {
            final titleHeight = detailsCharacterRailTitleBlockHeight(
              context,
              title,
              maxWidth: constraints.maxWidth,
            );
            final textHeight =
                titleHeight - 2 * detailsCharacterRailTitleVerticalPadding;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: titleHeight,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Container(
                      width: math.min(headingWidth, constraints.maxWidth),
                      height: textHeight * .56,
                      decoration: BoxDecoration(
                        color: color,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  key: ValueKey('characters-loading-$name'),
                  height: detailsCharacterRailRowHeight,
                  child: CustomPaint(
                    painter: _CharacterRailLoadingPainter(
                      color: color,
                      direction: Directionality.of(context),
                      captionExtent: captionExtent,
                    ),
                  ),
                ),
              ],
            );
          }

          // During a tab swipe the pager can still have the outgoing tab's
          // height. Clip the inert preview during that brief overlap instead
          // of overflowing or adding a vertical scrollable.
          return ClipRect(
            child: OverflowBox(
              alignment: Alignment.topCenter,
              minHeight: 0,
              maxHeight: double.infinity,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  role('main', animeWitcherMainCharactersHeader, 144),
                  const SizedBox(height: detailsCharacterRailSectionGap),
                  role(
                    'supporting',
                    animeWitcherSupportingCharactersHeader,
                    116,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _DetailsLoadingSemantics extends StatelessWidget {
  const _DetailsLoadingSemantics({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      liveRegion: true,
      label: AppLocalizations.of(context)?.loading ?? 'Loading…',
      excludeSemantics: true,
      child: IgnorePointer(child: child),
    );
  }
}

// These silhouettes stay static. The selected panel shares a single sweep
// across every poster, title and caption instead of ticking individual cards.
class _PosterLoadingPainter extends CustomPainter {
  const _PosterLoadingPainter({
    required this.color,
    required this.captionExtent,
    required this.index,
  });

  final Color color;
  final double captionExtent;
  final int index;

  @override
  void paint(Canvas canvas, Size size) {
    _paintCard(
      canvas,
      Offset.zero & size,
      Paint()..color = color,
      captionExtent: captionExtent,
      index: index,
    );
  }

  @override
  bool shouldRepaint(_PosterLoadingPainter oldDelegate) =>
      color != oldDelegate.color ||
      captionExtent != oldDelegate.captionExtent ||
      index != oldDelegate.index;
}

class _CharacterRailLoadingPainter extends CustomPainter {
  const _CharacterRailLoadingPainter({
    required this.color,
    required this.direction,
    required this.captionExtent,
  });

  final Color color;
  final TextDirection direction;
  final double captionExtent;

  @override
  void paint(Canvas canvas, Size size) {
    const card = detailsCharacterRailCardWidth;
    const stride = card + detailsCharacterRailCardSpacing;
    final paint = Paint()..color = color;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    for (
      var i = 0;
      i < animeWitcherAnimeCastStripLimit && i * stride < size.width;
      i++
    ) {
      final left = direction == TextDirection.rtl
          ? size.width - card - i * stride
          : i * stride;
      _paintCard(
        canvas,
        Rect.fromLTWH(left, 0, card, size.height),
        paint,
        captionExtent: captionExtent,
        index: i,
        character: true,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CharacterRailLoadingPainter oldDelegate) =>
      color != oldDelegate.color ||
      direction != oldDelegate.direction ||
      captionExtent != oldDelegate.captionExtent;
}

void _paintCard(
  Canvas canvas,
  Rect bounds,
  Paint paint, {
  required double captionExtent,
  required int index,
  bool character = false,
}) {
  if (bounds.isEmpty) return;
  final captionHeight = math.min(captionExtent, bounds.height * .45);
  final posterHeight = bounds.height - captionHeight;
  final bottom = bounds.top + posterHeight;
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromLTWH(bounds.left, bounds.top, bounds.width, posterHeight),
      const Radius.circular(MultimediaCardLayout.posterRadius),
    ),
    paint,
  );

  void line(double width, double top, double height, {bool centered = false}) {
    final left = centered
        ? bounds.center.dx - width / 2
        : bounds.left + bounds.width * .03;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(left, bottom + top, width, height),
        const Radius.circular(4),
      ),
      paint,
    );
  }

  final titleWidth = bounds.width * (.83 - (index % 3) * .075);
  if (character) {
    line(titleWidth, captionHeight * .38, captionHeight * .5, centered: true);
  } else {
    line(titleWidth, captionHeight * .20, captionHeight * .28);
    line(bounds.width * .5, captionHeight * .62, captionHeight * .22);
  }
}
