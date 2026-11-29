import 'package:animewitcher/features/details/presentation/widgets/details_hero_actions.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_hero_library_actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final direction in TextDirection.values) {
    testWidgets('hero controls fit a narrow, inset ${direction.name} phone', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(320, 640)
        ..devicePixelRatio = 1
        ..padding = const FakeViewPadding(top: 34, left: 8, right: 16);
      addTearDown(tester.view.reset);

      const label = 'أرغب بمشاهدته · معلّق';
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(2)),
            child: Directionality(textDirection: direction, child: child!),
          ),
          home: Scaffold(
            body: SafeArea(
              minimum: const EdgeInsets.symmetric(horizontal: 16),
              child: Align(
                alignment: AlignmentDirectional.topStart,
                child: DetailsHeroActionRow(
                  children: [
                    DetailsHeroLibraryMenu(
                      label: label,
                      icon: Icons.bookmark,
                      selectedList: 'watch',
                      menuItems: () => const [],
                      onPick: (_) {},
                    ),
                    DetailsHeroFavoriteButton(favorite: true, onPressed: () {}),
                    for (final icon in [
                      Icons.comment,
                      Icons.star,
                      Icons.movie,
                      Icons.flag_outlined,
                    ])
                      DetailsHeroIconButton(
                        tooltip: '$icon',
                        icon: icon,
                        onPressed: () {},
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      final pill = tester.getRect(find.byType(DetailsHeroPill));
      final heart = tester.getRect(find.byType(DetailsHeroFavoriteButton));
      final trailer = tester.getRect(find.byIcon(Icons.movie));
      final report = tester.getRect(find.byIcon(Icons.flag_outlined));
      expect(pill.bottom, lessThan(heart.top));
      expect(report.center.dy, closeTo(heart.center.dy, .5));
      expect(
        report.center.dx,
        direction == TextDirection.rtl
            ? lessThan(trailer.center.dx)
            : greaterThan(trailer.center.dx),
      );
      expect([
        pill.right,
        heart.right,
        report.right,
      ], everyElement(lessThanOrEqualTo(304)));
      expect(Directionality.of(tester.element(find.text(label))), direction);
    });
  }
}
