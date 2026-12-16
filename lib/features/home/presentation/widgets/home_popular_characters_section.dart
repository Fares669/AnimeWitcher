import 'package:flutter/material.dart';

import '../../../../core/account/animewitcher_character_models.dart';
import '../../../../shared/widgets/card_flight.dart';
import '../../../../shared/widgets/taskbar_visibility.dart';
import '../../../characters/presentation/character_card.dart';
import '../../../characters/presentation/character_details_screen.dart';
import '../../../characters/presentation/characters_screen.dart';
import 'home_poster_rail_layout.dart';
import 'home_section_header.dart';
import 'home_shelf_rail.dart';

class HomePopularCharactersSection extends StatelessWidget {
  const HomePopularCharactersSection({
    super.key,
    required this.title,
    required this.characters,
  });

  final String title;
  final List<AnimeWitcherCharacterHit> characters;

  @override
  Widget build(BuildContext context) {
    final (:cardWidth, :listHeight, :spacing, :horizontalPadding) =
        homePosterRailLayout(context, isPortrait: true);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          HomeSectionHeader(
            title: title,
            action: HomeViewAllButton(
              section: title,
              onTap: () => pushOverTaskbar<void>(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => CharactersScreen.popular(title: title),
                ),
              ),
            ),
          ),
          SizedBox(
            height: listHeight,
            child: HomeShelfRail<AnimeWitcherCharacterHit>(
              items: characters,
              identity: (item) => item.id,
              stride: cardWidth + spacing,
              gap: spacing,
              inset: horizontalPadding,
              itemBuilder: (context, i) {
                final item = characters[i];
                return Padding(
                  key: ValueKey(item.id),
                  padding: EdgeInsetsDirectional.only(end: spacing),
                  child: CharacterPosterCard(
                    character: item,
                    heroEnabled: false,
                    onTap: () => Navigator.of(context).push(
                      CardFlight.route<void>(
                        builder: (_) => CharacterDetailsScreen(
                          characterId: item.id,
                          initialName: item.name,
                          initialImageUrl: item.imageUrl,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
