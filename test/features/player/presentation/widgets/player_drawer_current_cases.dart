part of 'player_episode_drawer_focus_test.dart';

void _registerCurrentEpisodeAffordance() {
  const jumpLabel = 'انتقل إلى الحلقة الحالية';
  final jump = find.byTooltip(jumpLabel);
  final drawer = find.byType(PlayerEpisodesPanel);

  for (final (code, scenario) in [
    ('P561', 'a valid early row outside the large-text viewport owns Jump'),
    ('P562', 'browsing away from the first episode does not lose Jump'),
    ('P563', 'a shorter catalogue keeps Jump on the same live identity'),
    ('P564', 'the already visible current Arabic row retains focus'),
  ]) {
    testWidgets('$code $scenario', (t) async {
      final semantics = t.ensureSemantics();
      t.platformDispatcher.textScaleFactorTestValue = 3.118;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final activeIndex = switch (code) {
        'P561' => 12,
        'P563' => 25,
        _ => 0,
      };
      final rows = [
        for (var index = 0; index < 36; index++)
          Episode(
            name: index == activeIndex
                ? 'الرحلة الأخيرة عند بوابة المدينة القديمة'
                : 'محطة المساء في قرية الجبل البعيدة رقم ${index + 1}',
            url: 'in-memory-queue-row-$index',
            episode: index + 1,
            season: 1,
          ),
      ];
      final active = rows[activeIndex];
      final title = find.text(active.name);
      final f = _Fixture(t, rows, activeUrl: active.url, isTv: true);
      try {
        await f.mount(size: const Size(284, 410), theme: ThemeData.dark());
        expect(f.opened, isTrue);
        expect(f.focusInDrawer, isTrue);

        void visibleCurrent() {
          expect(title.hitTestable(), findsOneWidget);
          expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
          expect(
            t.getSemantics(title).flagsCollection.isSelected,
            ui.Tristate.isTrue,
          );
          expect(
            FocusManager.instance.primaryFocus?.debugLabel,
            'episodes_panel_anchor',
          );
          final name = t.getRect(title);
          final panel = t.getRect(drawer);
          expect(name.left, greaterThanOrEqualTo(panel.left));
          expect(name.right, lessThanOrEqualTo(panel.right));
        }

        Future<void> jumpByPointer() async {
          expect(jump.hitTestable(), findsOneWidget);
          await t.tap(jump);
          await t.pumpAndSettle();
          visibleCurrent();
        }

        switch (code) {
          case 'P561':
            expect(title, findsNothing, reason: 'outside the lazy cache');
            final initial = FocusManager.instance.primaryFocus?.debugLabel;
            debugPrint(
              'DRAWERCURRENT561 focus=$initial jump=${jump.evaluate().length}',
            );
            expect(initial, 'episodes_panel_jump');
            expect(t.getSize(jump).width, greaterThanOrEqualTo(48));
            await t.sendKeyEvent(LogicalKeyboardKey.enter);
            await t.pumpAndSettle();
            visibleCurrent();
          case 'P562':
            visibleCurrent();
            final list = find.descendant(
              of: drawer,
              matching: find.byType(Scrollable),
            );
            for (
              var i = 0;
              i < 3 && title.hitTestable().evaluate().isNotEmpty;
              i++
            ) {
              await t.drag(list, const Offset(0, -340));
              await t.pumpAndSettle();
            }
            expect(title.hitTestable(), findsNothing);
            debugPrint(
              'DRAWERCURRENT562 jump after scroll=${jump.evaluate().length}',
            );
            await jumpByPointer();
          case 'P563':
            expect(jump.hitTestable(), findsOneWidget);
            f.item.value = (show: _item(rows.skip(23).toList()), revision: 1);
            await t.pumpAndSettle();
            debugPrint(
              'DRAWERCURRENT563 jump after shortening=${jump.evaluate().length}',
            );
            await jumpByPointer();
          case 'P564':
            visibleCurrent();
        }
        expect(f.opened, isTrue);
        expect(f.files.probes, 0);
        expect(f.controller.started, isEmpty);
        expect(f.transportTaps, 0);
        expect(f.notifications.errors, isEmpty);
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox.shrink());
        semantics.dispose();
      }
    });
  }
}
