part of 'player_episode_drawer_focus_test.dart';

void _registerDrawerIdentity() {
  for (final (code, scenario) in [
    ('P140', 'a standalone subbed edition is not badged a second time'),
    ('P141', 'a numberless creative title has no phantom primary line'),
    ('P142', 'one URL reused across seasons has a single current marker'),
    ('P143', 'Enter reselects the active episode number, not an older alias'),
    ('P144', 'the active dub wins when the subtitle URL is identical'),
    ('P145', 'legacy URL-only playback highlights a single fallback row'),
    ('P146', 'an unrelated season cannot impersonate a removed active episode'),
    ('P147', 'an audio switch on the same URL refreshes the visible catalogue'),
  ]) {
    testWidgets('$code $scenario', (t) async {
      final audio = code == 'P144' || code == 'P147';
      final first = Episode(
        name: code == 'P140'
            ? 'مترجمة'
            : code == 'P141'
            ? 'Night Market'
            : 'Earlier',
        url: 'local:shared',
        season: 1,
        episode: code == 'P140' || code == 'P141' ? 0 : 1,
        dubStatus: audio || code == 'P140' ? DubStatus.subbed : DubStatus.none,
      );
      final current = first.copyWith(
        name: 'Active',
        season: code == 'P143' || audio ? 1 : 2,
        episode: code == 'P143' ? 8 : 1,
        dubStatus: audio ? DubStatus.dubbed : DubStatus.none,
      );
      final f = _Fixture(
        t,
        [
          first,
          if (!const {'P140', 'P141', 'P146'}.contains(code)) current,
          if (audio)
            current.copyWith(
              name: 'Dub companion',
              url: 'local:dub-tail',
              episode: 2,
            ),
        ],
        activeUrl: first.url,
        isTv: false,
      );
      f.controller.selected = switch (code) {
        'P140' || 'P141' || 'P147' => first,
        'P145' => null,
        _ => current,
      };
      await f.mount();
      final marks = find.byIcon(Icons.play_arrow_rounded);
      switch (code) {
        case 'P140':
          final l10n = AppLocalizations.of(
            t.element(find.byType(PlayerEpisodesPanel)),
          )!;
          expect(find.text(l10n.sub.toUpperCase()), findsNothing);
          expect(find.text(first.name), findsOneWidget);
        case 'P141':
          final row = find
              .ancestor(
                of: find.text(first.name),
                matching: find.byType(AnimatedContainer),
              )
              .first;
          expect(
            find.descendant(of: row, matching: find.text('')),
            findsNothing,
          );
        case 'P142':
        case 'P145':
          expect(marks, findsOneWidget);
          final label = find.text(code == 'P142' ? current.name : first.name);
          final row = find
              .ancestor(of: label, matching: find.byType(AnimatedContainer))
              .first;
          expect(find.descendant(of: row, matching: marks), findsOneWidget);
        case 'P143':
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
          await t.pumpAndSettle();
          expect(f.files.requests.keys.single, same(current));
          f.files.requests[current]!.complete(File('/fixture/active.mp4'));
          await t.pumpAndSettle();
          expect(f.controller.started.single.$1, same(current));
        case 'P144':
        case 'P147':
          if (code == 'P147') {
            expect(find.text(first.name), findsOneWidget);
            f.controller.publishIdentity(current);
            await t.pumpAndSettle();
          }
          expect(find.text('Dub companion'), findsOneWidget);
          expect(find.text(first.name), findsNothing);
          expect(find.text(current.name), findsOneWidget);
        case 'P146':
          expect(marks, findsNothing);
          expect(f.focusInDrawer, isTrue);
          await t.sendKeyEvent(LogicalKeyboardKey.enter);
          await t.pumpAndSettle();
          expect(f.files.probes, 0);
      }
      expect(t.takeException(), isNull);
    });
  }
}
