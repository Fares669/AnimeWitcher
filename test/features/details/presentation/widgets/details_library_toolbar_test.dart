import 'package:animewitcher/features/details/presentation/widgets/details_hero_actions.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_library_toolbar.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final direction in TextDirection.values) {
    testWidgets('pinned controls fit a narrow, inset ${direction.name} phone', (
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
          home: Builder(
            builder: (context) => Scaffold(
              appBar: buildDesktopArtworkBackBar(
                context,
                libraryActions: DetailsLibraryToolbar(
                  listLabel: label,
                  listIcon: Icons.bookmark,
                  selectedList: 'watch',
                  menuItems: () => const [],
                  onPickList: (_) {},
                  favorite: true,
                  onToggleFavorite: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final back = tester.getRect(find.byType(AppleLiquidGlassBackButton));
      final pill = tester.getRect(find.byType(DetailsHeroPill));
      final heart = tester.getRect(find.byType(DetailsHeroIconButton));
      expect(back.right, lessThanOrEqualTo(pill.left));
      expect(back.right, lessThanOrEqualTo(heart.left));
      expect(pill.overlaps(heart), isFalse);
      expect([pill.right, heart.right], everyElement(lessThanOrEqualTo(304)));
      expect(heart.top, greaterThanOrEqualTo(34));
      expect(heart.center.dy, closeTo(back.center.dy, .5));
      expect(pill.center.dy, closeTo(back.center.dy, .5));
      expect(Directionality.of(tester.element(find.text(label))), direction);
    });
  }
}
