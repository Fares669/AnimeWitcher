import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter_hooks/flutter_hooks.dart';

import '../../../core/account/animewitcher_character_models.dart';
import '../../../core/utils/responsive_breakpoints.dart';
import '../../../shared/widgets/cards_wrapper.dart';
import '../../../shared/widgets/multimedia_card.dart';
import 'character_portrait_image.dart';

class CharacterPosterCard extends HookWidget {
  const CharacterPosterCard({
    super.key,
    required this.character,
    required this.onTap,
    this.heroTag,
    this.heroEnabled = true,
    this.isInteractive = true,
    this.focusNode,
  });

  final AnimeWitcherCharacterHit character;
  final VoidCallback onTap;
  final String? heroTag;
  final bool heroEnabled;
  final bool isInteractive;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final imageUrl = character.imageUrl ?? '';
    final tag = heroTag ?? 'character-${character.id}';

    // Reuse only the image widget configuration when the portrait is
    // unchanged. The image still owns its MediaQuery, quality and constraints.
    final portraitImage = useMemoized(
      () => CharacterPortraitImage(
        url: imageUrl,
        name: character.name,
        radius: MultimediaCardLayout.posterRadius,
        standardWidth: 160,
        filterQuality: FilterQuality.medium,
      ),
      [imageUrl, character.name, defaultTargetPlatform,
        ResponsiveBreakpoints.isDesktopPlatform()],
    );

    final portrait = ClipRRect(
      borderRadius: BorderRadius.circular(MultimediaCardLayout.posterRadius),
      child: Stack(
        fit: StackFit.expand,
        children: [
          portraitImage,
          if (character.likes > 0)
            Positioned(
              left: 6,
              bottom: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.92),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.favorite_rounded,
                      size: 11,
                      color: colors.onPrimary,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      '${character.likes}',
                      style: TextStyle(
                        color: colors.onPrimary,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        height: 1.1,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: heroEnabled && isInteractive
              ? Hero(tag: tag, child: portrait)
              : portrait,
        ),
        const SizedBox(height: characterPortraitCaptionGap),
        Directionality(
          textDirection: TextDirection.ltr,
          child: Text(
            character.name,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            textDirection: TextDirection.ltr,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w700,
              height: 1.15,
            ),
          ),
        ),
      ],
    );
    return isInteractive
        ? CardsWrapper(
            key: ValueKey(('character', character.id)),
            onTap: onTap,
            focusNode: focusNode,
            borderRadius: BorderRadius.circular(
              MultimediaCardLayout.posterRadius,
            ),
            child: content,
          )
        : content;
  }
}
