import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/characters/presentation/character_card.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_character_rails.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_poster_grid.dart';
import 'package:animewitcher/shared/widgets/paged_rail.dart';
// Keep the Material compatibility API used by the Details widgets.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'large cast keeps both first-ten previews and existing rail reset',
    (tester) async {
      tester.view.physicalSize = const Size(390, 750);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final cast = [
        for (var i = 0; i < 240; i++)
          Actor(
            name: 'Actor $i',
            id: 'a$i',
            role: i.isEven ? 'شخصية رئيسية' : 'شخصية مساعدة',
          ),
      ];
      final source = ValueNotifier(cast);
      addTearDown(source.dispose);
      final tapped = <Actor>[];
      final roles = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<List<Actor>>(
              valueListenable: source,
              builder: (_, next, _) => DetailsCharacterRails(
                cast: next,
                onCharacterTap: tapped.add,
                onShowMore: roles.add,
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      PagedRail check(String name, int shift) {
        final locator = find.byKey(ValueKey('details-character-rail-$name'));
        final rail = tester.widget<PagedRail>(locator);
        final context = tester.element(locator);
        expect(rail.itemCount, 11);
        for (var i = 0; i < 10; i++) {
          final box = rail.itemBuilder(context, i) as SizedBox;
          final card = box.child! as CharacterPosterCard;
          expect(card.character.id, cast[i * 2 + shift].id);
          if (i == 9) card.onTap();
        }
        final last = rail.itemBuilder(context, 10) as SizedBox;
        (last.child! as DetailsShowMoreTile).onTap();
        return rail;
      }

      final main = check('Main', 0);
      final supporting = check('Supporting', 1);
      expect(tapped, [same(cast[18]), same(cast[19])]);
      expect(roles, ['Main', 'Supporting']);

      main.controller!.jumpTo(main.itemExtent);
      supporting.controller!.jumpTo(supporting.itemExtent);
      await tester.pumpAndSettle();
      expect(main.controller!.offset, main.itemExtent);
      expect(supporting.controller!.offset, supporting.itemExtent);

      source.value = [
        ...cast,
        Actor(name: 'New off-preview actor', id: 'new', role: 'شخصية رئيسية'),
      ];
      await tester.pumpAndSettle();
      expect(main.controller!.offset, 0);
      expect(supporting.controller!.offset, supporting.itemExtent);
      expect(tester.takeException(), isNull);
    },
  );
}
