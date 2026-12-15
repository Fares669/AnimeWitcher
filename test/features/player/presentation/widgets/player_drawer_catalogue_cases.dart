part of 'player_episode_drawer_focus_test.dart';

// The drawer uses the real local-episode launcher with injected storage,
// callbacks and an in-memory catalogue. No device or provider is contacted.
void _registerDrawerContinuity() {
  for (final (code, scenario) in [
    ('P110', 'a re-used URL must not open another audio edition'),
    ('P111', 'a season switch must not reuse a pending local file'),
    ('P112', 'an episode number change invalidates a recycled URL'),
    ('P113', 'the matching row supplies its updated title and flags'),
    ('P114', 'an unavailable old edition no longer interrupts its replacement'),
    ('P115', 'opening the list again retires a pending local launch'),
    ('P116', 'closing a fresh list must not revive the older lookup error'),
    ('P117', 'two taps before the drawer closes perform one local lookup'),
    ('P118', 'the requested audio row survives a reordered mixed list'),
    ('P119', 'the updated edition can be selected in a fresh list'),
  ]) {
    testWidgets('$code $scenario', (t) async {
      final f = await _Fixture.open(t);
      final row = f.episodes[1];
      if (code == 'P117') {
        final title = find.text(row.name);
        await t.ensureVisible(title);
        await t.pumpAndSettle();
        await t.tap(title.hitTestable());
        await t.tap(title.hitTestable());
        await t.pumpAndSettle();
        expect(f.files.probes, 1);
        f.completeSecond();
        await t.pumpAndSettle();
        expect(f.controller.started.single.$1, same(row));
        return;
      }

      await f.chooseSecond();
      final edited = row.copyWith(
        name: 'عنوان الحلقة بعد التحديث',
        isFinal: true,
        dubStatus: switch (code) {
          'P110' || 'P114' || 'P119' => DubStatus.dubbed,
          _ => row.dubStatus,
        },
        season: code == 'P111' ? 2 : row.season,
        episode: code == 'P112' ? 20 : row.episode,
      );
      if (code == 'P115' || code == 'P116') {
        await t.tap(find.byKey(_show));
        await t.pumpAndSettle();
        expect(f.opened, isTrue);
        if (code == 'P116') {
          f.controller.closeEpisodeList();
          await t.pumpAndSettle();
        }
      } else {
        f.item.value = (
          show: _item([
            f.episodes.first,
            if (code == 'P118') row.copyWith(dubStatus: DubStatus.subbed),
            edited,
            f.episodes.last,
          ]),
          revision: 1,
        );
        await t.pumpAndSettle();
      }
      if (code == 'P114' || code == 'P116') {
        f.failSecond();
      } else {
        f.completeSecond();
      }
      await t.pumpAndSettle();
      expect(f.notifications.errors, isEmpty);
      final starts = f.controller.started;
      if (code == 'P113' || code == 'P118') {
        expect(starts.single.$1, same(edited));
        expect(starts.single.$2!.url, endsWith('episode-2.mp4'));
      } else if (code == 'P119') {
        await t.tap(find.byKey(_show));
        await t.pumpAndSettle();
        final fresh = find.text(edited.name);
        await t.ensureVisible(fresh);
        await t.pumpAndSettle();
        await t.tap(fresh.hitTestable());
        await t.pumpAndSettle();
        f.files.requests[edited]!.complete(File('/fixture/edition-2.mp4'));
        await t.pumpAndSettle();
        expect(starts.single.$1, same(edited));
        expect(starts.single.$2!.url, endsWith('edition-2.mp4'));
      } else {
        expect(starts, isEmpty);
        if (code == 'P115') expect(f.opened, isTrue);
      }
      expect(t.takeException(), isNull);
    });
  }

  for (final (code, scenario, name, server, number, expected) in [
    (
      'P136',
      'a numberless edition keeps its only identifying label',
      'مدبلجة',
      '',
      0,
      'مدبلجة',
    ),
    (
      'P137',
      'a catalogued decimal keeps the original Arabic number',
      'الحلقة ١٢٫٥',
      '',
      12,
      'الحلقة ١٢٫٥',
    ),
    (
      'P138',
      'a final suffix on a creative title reaches the episode line',
      'The Chase (Final)',
      '',
      14,
      'حلقة 14 والأخيرة',
    ),
    (
      'P139',
      'a duplicated catalogue heading is drawn once',
      'ليلة المدينة',
      'ليلة المدينة',
      0,
      'ليلة المدينة',
    ),
  ]) {
    testWidgets('$code $scenario', (t) async {
      final row = Episode(
        name: name,
        serverName: server,
        url: 'local:episode',
        episode: number,
      );
      final f = _Fixture(t, [row], activeUrl: row.url, isTv: false);
      await f.mount();
      final title = find.text(expected);
      expect(title, findsOneWidget);
      await t.tap(title.hitTestable());
      await t.pumpAndSettle();
      f.files.requests[row]!.complete(File('/fixture/label.mp4'));
      await t.pumpAndSettle();
      expect(f.controller.started.single.$1, same(row));
    });
  }
}
