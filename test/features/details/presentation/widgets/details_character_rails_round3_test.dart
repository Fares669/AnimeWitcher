import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/characters/presentation/character_card.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_character_rails.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Actor _actor(String name, {String? id, String? role = 'شخصية رئيسية'}) =>
    Actor(name: name, id: id, role: role);

Future<NavigatorState> _mount(
  WidgetTester t,
  List<Actor> cast, {
  ValueChanged<Actor>? open,
}) async {
  final navKey = GlobalKey<NavigatorState>();
  t.view.physicalSize = const Size(435, 850);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      navigatorKey: navKey,
      home: Scaffold(
        body: Directionality(
          textDirection: TextDirection.rtl,
          child: DetailsCharacterRails(
            cast: cast,
            onCharacterTap: open ?? (_) {},
          ),
        ),
      ),
    ),
  );
  await t.pump(const Duration(milliseconds: 450));
  await t.pumpAndSettle();
  return navKey.currentState!;
}

Future<void> _navigate(WidgetTester t, NavigatorState navigation) async {
  unawaited(
    navigation.push<void>(
      MaterialPageRoute(
        builder: (_) => const Scaffold(body: Text('صفحة أخرى')),
      ),
    ),
  );
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
  expect(find.text('صفحة أخرى'), findsOneWidget);
}

void main() {
  testWidgets(
    'C440 two unknown character IDs do not crash a Details route push',
    (t) async {
      final nav = await _mount(t, [
        _actor('اسم مجهول أ'),
        _actor('اسم مجهول ب'),
      ]);
      expect(find.byType(CharacterPosterCard), findsNWidgets(2));
      await _navigate(t, nav);
    },
  );

  testWidgets(
    'C441 repeated character in main and supporting rails does not crash navigation',
    (t) async {
      final nav = await _mount(t, [
        _actor('الشخصية نفسها', id: 'same'),
        _actor('الشخصية نفسها (ضيف)', id: 'same', role: 'شخصية مساعدة'),
      ]);
      expect(find.byType(CharacterPosterCard), findsNWidgets(2));
      await _navigate(t, nav);
    },
  );

  testWidgets(
    'C442 duplicate character metadata does not disable opening a valid character',
    (t) async {
      final opened = <String?>[];
      await _mount(t, [
        _actor('أ', id: 'same'),
        _actor('ب', id: 'same'),
      ], open: (actor) => opened.add(actor.id));
      await t.tap(find.byType(CharacterPosterCard).first);
      await t.pump();
      expect(opened, ['same']);
    },
  );

  testWidgets(
    'C443 absent character identity paints its name without a dead focus target',
    (t) async {
      final opened = <String?>[];
      await _mount(t, [
        _actor('الاسم موجود ولكن المعرّف غائب'),
      ], open: (actor) => opened.add(actor.id));
      final card = find.byType(CharacterPosterCard);
      expect(find.text('الاسم موجود ولكن المعرّف غائب'), findsWidgets);
      expect(
        find.descendant(of: card, matching: find.byType(Focus)),
        findsNothing,
      );
      await t.tap(card);
      await t.pump();
      expect(opened, isEmpty);
    },
  );

  testWidgets(
    'C444 a single identified character preserves the shared transition tag',
    (t) async {
      await _mount(t, [_actor('مسرور', id: 'known')]);
      final hero = t.widget<Hero>(find.byType(Hero));
      expect(hero.tag, 'character-known');
    },
  );

  test(
    'C445 provider capitalized Main role is grouped with primary characters',
    () {
      expect(
        DetailsCharacterRails.isMainCast(_actor('ا', role: 'Main')),
        isTrue,
      );
      expect(
        DetailsCharacterRails.isMainCast(_actor('ب', role: 'Supporting')),
        isFalse,
      );
    },
  );

  test('C446 Arabic provider spaces do not misclassify the main cast', () {
    expect(
      DetailsCharacterRails.isMainCast(_actor('ا', role: ' شخصية رئيسية ')),
      isTrue,
    );
    expect(
      DetailsCharacterRails.isMainCast(_actor('ب', role: 'شخصية مساعدة')),
      isFalse,
    );
  });
}
