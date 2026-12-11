part of 'player_settings_panel_test.dart';

// Real gear + presenter; only the network and media boundaries are controlled.
const _mirror = StreamResult(
  source: 'MF (عربي مترجم)',
  quality: '720p',
  url: 'https://offline.test/alternate',
);
const _arabicDub = StreamResult(
  source: 'Dub (عربي مدبلج)',
  quality: '720p',
  url: 'https://offline.test/dub',
);
const _englishSub = StreamResult(
  source: 'West (English sub)',
  quality: '720p',
  url: 'https://offline.test/en',
);
const _inventory = [_RouteController.active, _mirror, _arabicDub, _englishSub];

class _QualitySession extends _RouteController {
  Episode episode = Episode(
    name: 'حلقة',
    url: 'episode',
    season: 1,
    episode: 1,
    dubStatus: DubStatus.subbed,
  );
  String series = 'series';
  String provider = 'test-fixture';
  final pending = Queue<Completer<bool>>();

  @override
  Episode get currentEpisode => episode;

  @override
  MultimediaItem get multimediaItem => MultimediaItem(
    title: 'العنوان',
    url: series,
    posterUrl: '',
    provider: provider,
  );

  @override
  PlayerState build() => super.build().copyWith(activeEpisodeUrl: episode.url);

  void publish({Episode? next, String? show, String? catalogue}) {
    episode = next ?? episode;
    series = show ?? series;
    provider = catalogue ?? provider;
    state = state.copyWith(
      sourceSessionId: state.sourceSessionId + 1,
      activeEpisodeUrl: episode.url,
      playerTitle: 'عرض جديد',
    );
  }

  @override
  Future<bool> switchToSource(StreamResult source) async {
    switched.add(source);
    if (pending.isNotEmpty) return pending.removeFirst().future;
    reportSource(source);
    return true;
  }
}

Finder _qualityRow(String label, [int n = 0]) => find
    .ancestor(of: find.text(label).at(n), matching: find.byType(InkWell))
    .first;

bool _checked(String label, [int n = 0]) => find
    .descendant(
      of: _qualityRow(label, n),
      matching: find.byIcon(Icons.radio_button_checked_rounded),
    )
    .evaluate()
    .isNotEmpty;

Finder _filter(String suffix) => find.byKey(ValueKey('player-source-$suffix'));

String? _feedback(WidgetTester t) {
  final overlay = ProviderScope.containerOf(
    t.element(find.byType(AnimeWitcherPlayerControls)),
    listen: false,
  ).read(playerGestureHandlerProvider);
  return overlay.showOSD ? overlay.osdLabel : null;
}

Future<_QualitySession> _sourcesOpen(WidgetTester t) async {
  final session = _QualitySession();
  await _openPlayerQuality(t, session);
  session.choices.complete(_inventory);
  await t.pumpAndSettle();
  expect(_checked('PD'), isTrue);
  return session;
}

void _registerQualityJourneys() {
  testWidgets('P169 a fallback while loading is marked on arrival', (t) async {
    final session = _QualitySession();
    await _openPlayerQuality(t, session);
    session.reportSource(_mirror);
    session.choices.complete(_inventory);
    await t.pumpAndSettle();
    expect((_checked('PD'), _checked('MF')), (false, true));
    expect(session.reads, 1);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('P170 the visible check follows an external source switch', (
    t,
  ) async {
    final session = await _sourcesOpen(t);
    session.reportSource(_mirror);
    await t.pumpAndSettle();
    expect((_checked('PD'), _checked('MF')), (false, true));
    expect(session.reads, 1);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'P171 current language follows the stream even if fetch began in Arabic',
    (t) async {
      final session = _QualitySession();
      await _openPlayerQuality(t, session);
      session.reportSource(_englishSub);
      await t.pump();
      session.choices.complete(_inventory);
      await t.pumpAndSettle();
      expect(
        t.widget<ChoiceChip>(_filter('language-english')).selected,
        isTrue,
      );
      expect(_checked('West'), isTrue);
      expect(session.reads, 1);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('P172 audio edition updates live before the user filters', (
    t,
  ) async {
    final session = await _sourcesOpen(t);
    session.reportSource(_arabicDub);
    await t.pumpAndSettle();
    expect(t.widget<ChoiceChip>(_filter('mode-dubbed')).selected, isTrue);
    expect(_checked('Dub'), isTrue);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'P173 deliberately browsing English stays put during an automatic Arabic switch',
    (t) async {
      final session = await _sourcesOpen(t);
      await t.tap(_filter('language-english'));
      await t.pumpAndSettle();
      session.reportSource(_arabicDub);
      await t.pumpAndSettle();
      expect(
        t.widget<ChoiceChip>(_filter('language-english')).selected,
        isTrue,
      );
      expect(find.text('West'), findsOneWidget);
      expect(_checked('West'), isFalse);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'P174 new playback supersedes a filter from the old source on reentry',
    (t) async {
      final session = await _sourcesOpen(t);
      await t.tap(_filter('mode-dubbed'));
      await t.pumpAndSettle();
      await t.tap(find.byIcon(Icons.chevron_left_rounded));
      await t.pumpAndSettle();
      session.reportSource(_mirror);
      await t.pumpAndSettle();
      await t.tap(find.text('720p · MF'));
      await t.pumpAndSettle();
      expect(t.widget<ChoiceChip>(_filter('mode-subtitles')).selected, isTrue);
      expect(_checked('MF'), isTrue);
      expect(session.reads, 1);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'P175 reopening after an external language switch reuses inventory but not its old tab',
    (t) async {
      final session = await _sourcesOpen(t);
      await t.tap(find.byIcon(Icons.chevron_left_rounded));
      await t.pumpAndSettle();
      session.reportSource(_englishSub);
      await t.pumpAndSettle();
      await t.tap(find.text('720p · West'));
      await t.pumpAndSettle();
      expect(
        t.widget<ChoiceChip>(_filter('language-english')).selected,
        isTrue,
      );
      expect(_checked('West'), isTrue);
      expect(session.reads, 1);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final (code, reason) in [
    ('P176', 'season changed during fetch'),
    ('P177', 'audio edition changed under the loaded choices'),
    ('P178', 'same relative episode link came from a different provider'),
    ('P179', 'chapter number changed just before the old tap landed'),
    ('P180', 'new series reuses episode links from the same provider'),
  ]) {
    testWidgets('$code $reason', (t) async {
      final session = _QualitySession();
      await _openPlayerQuality(t, session);
      final previous = session.choices;
      if (code != 'P176') {
        previous.complete(_inventory);
        await t.pumpAndSettle();
        expect(find.text('MF'), findsOneWidget);
      }
      session.choices = Completer<List<StreamResult>>()
        ..complete([_englishSub]);
      switch (code) {
        case 'P176':
          session.publish(next: session.episode.copyWith(season: 2));
          await t.pump();
          previous.complete(_inventory);
        case 'P177':
          session.publish(
            next: session.episode.copyWith(dubStatus: DubStatus.dubbed),
          );
        case 'P178':
          session.publish(catalogue: 'provider-b');
        case 'P179':
          session.publish(next: session.episode.copyWith(episode: 2));
          await t.tap(find.text('MF'));
        case 'P180':
          session.publish(show: 'series-b');
      }
      await t.pumpAndSettle();
      expect(session.switched, isEmpty);
      expect(find.text('MF'), findsNothing);
      expect(find.text('1080p · PD'), findsOneWidget);
      await t.tap(find.text('1080p · PD'));
      await t.pumpAndSettle();
      expect(find.text('West'), findsOneWidget);
      expect(session.reads, 2);
      await t.pumpWidget(const SizedBox.shrink());
    });
  }
  testWidgets('P181 two taps before the menu pops launch a single request', (
    t,
  ) async {
    final session = await _sourcesOpen(t);
    await t.tap(find.text('MF'));
    await t.tap(find.text('MF'));
    await t.pumpAndSettle();
    expect(session.switched, [same(_mirror)]);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'P182 a failed old source cannot put an error over the next episode',
    (t) async {
      final session = await _sourcesOpen(t);
      final request = Completer<bool>();
      session.pending.add(request);
      await t.tap(find.text('MF'));
      await t.pumpAndSettle();
      session.publish(
        next: session.episode.copyWith(url: 'episode02', episode: 2),
      );
      await t.pumpAndSettle();
      request.complete(false);
      await t.pump();
      expect(_feedback(t), isNot('تعذر تشغيل هذا المصدر'));
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'P183 a later server selection owns feedback for the same episode',
    (t) async {
      final session = await _sourcesOpen(t);
      final request = Completer<bool>();
      session.pending.add(request);
      await t.tap(find.text('MF'));
      await t.pumpAndSettle();
      await t.tap(find.text('1080p · PD'));
      await t.pumpAndSettle();
      await t.tap(_filter('mode-dubbed'));
      await t.pumpAndSettle();
      await t.tap(find.text('Dub'));
      await t.pumpAndSettle();
      expect(session.switched, [same(_mirror), same(_arabicDub)]);
      request.complete(false);
      await t.pump();
      expect(_feedback(t), isNot('تعذر تشغيل هذا المصدر'));
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final (code, failure) in [
    ('P184', 'throwing'),
    ('P185', 'unavailable'),
  ]) {
    testWidgets(
      '$code $failure source gets a short Arabic error, then retry works',
      (t) async {
        final session = await _sourcesOpen(t);
        final request = Completer<bool>();
        session.pending.add(request);
        await t.tap(find.text('MF'));
        await t.pumpAndSettle();
        if (failure == 'throwing') {
          request.completeError(StateError('fixture exception'));
        } else {
          request.complete(false);
        }
        await t.pump();
        expect(_feedback(t), 'تعذر تشغيل هذا المصدر');
        expect(t.takeException(), isNull);
        await t.tap(find.text('1080p · PD'));
        await t.pumpAndSettle();
        await t.tap(find.text('MF'));
        await t.pumpAndSettle();
        expect(session.switched, [same(_mirror), same(_mirror)]);
        expect(find.text('720p · MF'), findsOneWidget);
        await t.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('P186 direct mirror wins over an identically-labelled server', (
    t,
  ) async {
    final session = _QualitySession();
    await _openPlayerQuality(t, session);
    session.choices.complete([
      _RouteController.active.copyWith(url: 'https://offline.test/other'),
      _RouteController.active,
    ]);
    await t.pumpAndSettle();
    expect((_checked('PD', 0), _checked('PD', 1)), (false, true));
    await t.tap(find.text('PD').first);
    await t.pumpAndSettle();
    await t.tap(find.text('1080p · PD'));
    await t.pumpAndSettle();
    expect((_checked('PD', 0), _checked('PD', 1)), (true, false));
    expect(session.reads, 1);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'P187 resolved playback points to its refresh mirror, not every server alias',
    (t) async {
      const link = 'https://offline.test/refresh';
      final session = _RouteController(
        initial: _RouteController.active.copyWith(refreshUrl: link),
      );
      await _openPlayerQuality(t, session);
      session.choices.complete([
        _RouteController.active.copyWith(url: link, requiresResolution: true),
        _RouteController.active.copyWith(
          url: 'https://offline.test/b',
          requiresResolution: true,
        ),
      ]);
      await t.pumpAndSettle();
      expect((_checked('PD', 0), _checked('PD', 1)), (true, false));
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'P188 a non-unique server label must not guess the active mirror',
    (t) async {
      final session = _QualitySession();
      await _openPlayerQuality(t, session);
      session.choices.complete([
        _RouteController.active.copyWith(
          url: 'https://offline.test/a',
          requiresResolution: true,
        ),
        _RouteController.active.copyWith(
          url: 'https://offline.test/b',
          requiresResolution: true,
        ),
      ]);
      await t.pumpAndSettle();
      expect(find.text('PD'), findsNWidgets(2));
      expect((_checked('PD', 0), _checked('PD', 1)), (false, false));
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final (code, caseName, reported, heading, first, second) in [
    ('P189', 'HD and SD have different identities', 'HD', '720p', 'HD', 'SD'),
    (
      'P190',
      'display and selection agree for 4K',
      '4K',
      '2160p',
      '2160p',
      '1080p',
    ),
    (
      'P191',
      'frame rates do not change resolution',
      '1080p60',
      '1080p',
      '1080p',
      '720p',
    ),
    ('P193', 'Auto does not also select unknown', 'Auto', 'Auto', 'Auto', null),
  ]) {
    testWidgets('$code $caseName', (t) async {
      final session = _RouteController(
        initial: _RouteController.active.copyWith(quality: reported),
      );
      await _openPlayerQuality(t, session, openChoices: false);
      await t.tap(find.text('$heading · PD'));
      await t.pump();
      session.choices.complete([
        _RouteController.active.copyWith(
          url: 'https://offline.test/a',
          quality: first,
        ),
        StreamResult(
          url: 'https://offline.test/b',
          source: 'PD (عربي مترجم)',
          quality: second,
        ),
      ]);
      await t.pumpAndSettle();
      expect(find.text(heading), findsOneWidget);
      expect(find.text('PD'), findsNWidgets(2));
      expect((_checked('PD', 0), _checked('PD', 1)), (true, false));
      await t.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'P192 a translated audio suffix resolves only to the same edition',
    (t) async {
      final session = _RouteController(
        initial: _RouteController.active.copyWith(source: 'PD (Arabic dub)'),
      );
      await _openPlayerQuality(t, session);
      session.choices.complete([
        _RouteController.active.copyWith(url: 'https://offline.test/sub'),
        _RouteController.active.copyWith(
          url: 'https://offline.test/dub',
          source: 'PD (عربي مدبلج)',
        ),
      ]);
      await t.pumpAndSettle();
      expect(t.widget<ChoiceChip>(_filter('mode-dubbed')).selected, isTrue);
      expect(_checked('PD'), isTrue);
      await t.tap(_filter('mode-subtitles'));
      await t.pumpAndSettle();
      expect(_checked('PD'), isFalse);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'P194 automatic replacement does not inherit the obsolete failure',
    (t) async {
      final session = await _sourcesOpen(t);
      final request = Completer<bool>();
      session.pending.add(request);
      await t.tap(find.text('MF'));
      await t.pumpAndSettle();
      session.reportSource(_englishSub);
      await t.pumpAndSettle();
      request.complete(false);
      await t.pump();
      expect(_feedback(t), isNot('تعذر تشغيل هذا المصدر'));
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'P195 a successful retry clears its stale source error immediately',
    (t) async {
      final session = await _sourcesOpen(t);
      final request = Completer<bool>();
      session.pending.add(request);
      await t.tap(find.text('MF'));
      await t.pumpAndSettle();
      request.complete(false);
      await t.pump();
      expect(_feedback(t), 'تعذر تشغيل هذا المصدر');
      await t.tap(find.text('1080p · PD'));
      await t.pumpAndSettle();
      await t.tap(find.text('MF'));
      await t.pumpAndSettle();
      expect(find.text('720p · MF'), findsOneWidget);
      expect(_feedback(t), isNot('تعذر تشغيل هذا المصدر'));
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final (code, event) in [
    ('P196', 'episode replacement'),
    ('P197', 'panel dismissal and reopen'),
  ]) {
    testWidgets('$code $event skips projection of an orphan inventory', (
      t,
    ) async {
      final session = _QualitySession();
      await _openPlayerQuality(t, session);
      final previous = session.choices;
      session.choices = Completer<List<StreamResult>>()..complete([_mirror]);
      if (code == 'P196') {
        session.publish(
          next: session.episode.copyWith(url: 'episode02', episode: 2),
        );
        await t.pumpAndSettle();
      } else {
        final gear = find.byKey(const ValueKey('playerSettingsButton'));
        await t.tap(gear);
        await t.pumpAndSettle();
        await t.tap(gear);
        await t.pumpAndSettle();
      }
      await t.tap(find.text('1080p · PD'));
      await t.pumpAndSettle();
      final old = List.generate(
        25,
        (i) => _CountedChoiceSource(
          url: 'https://offline.test/old$i',
          rawSource: 'old$i',
          quality: '720p',
        ),
      );
      previous.complete(old);
      await t.pumpAndSettle();
      expect(find.text('MF'), findsOneWidget);
      final reads = old.fold<int>(
        0,
        (total, row) => total + row.reads + row.qualityReads,
      );
      debugPrint('$code obsolete source metadata reads $reads');
      expect(reads, 0);
      await t.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'P198 a renamed title in the same episode does not reset a pending request',
    (t) async {
      final session = _QualitySession();
      await _openPlayerQuality(t, session);
      session.publish(next: session.episode.copyWith(name: 'عنوان مصحح'));
      await t.pump();
      session.choices.complete(_inventory);
      await t.pumpAndSettle();
      expect(_checked('PD'), isTrue);
      expect(session.reads, 1);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('P199 a stale audio row is inert once its chip is changed', (
    t,
  ) async {
    final session = await _sourcesOpen(t);
    await t.tap(_filter('mode-dubbed'));
    await t.tap(find.text('MF'));
    await t.pumpAndSettle();
    expect(session.switched, isEmpty);
    expect(find.text('Dub'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('P200 re-tapping the active language keeps the chosen dub', (
    t,
  ) async {
    await _sourcesOpen(t);
    await t.tap(_filter('mode-dubbed'));
    await t.pumpAndSettle();
    expect(find.text('Dub'), findsOneWidget);
    await t.tap(_filter('language-arabic'));
    await t.pumpAndSettle();
    expect(find.text('Dub'), findsOneWidget);
    expect(t.widget<ChoiceChip>(_filter('mode-dubbed')).selected, isTrue);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'P201 explicitly choosing an audio mode locks its language during fallback',
    (t) async {
      final session = await _sourcesOpen(t);
      await t.tap(_filter('mode-dubbed'));
      await t.pumpAndSettle();
      session.reportSource(_englishSub);
      await t.pumpAndSettle();
      expect(find.text('Dub'), findsOneWidget);
      expect(t.widget<ChoiceChip>(_filter('language-arabic')).selected, isTrue);
      expect(t.widget<ChoiceChip>(_filter('mode-dubbed')).selected, isTrue);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('P202 a new selection must not clear unrelated headset status', (
    t,
  ) async {
    await _sourcesOpen(t);
    ProviderScope.containerOf(
          t.element(find.byType(AnimeWitcherPlayerControls)),
          listen: false,
        )
        .read(playerGestureHandlerProvider.notifier)
        .showToast('متصل', Icons.headset);
    await t.pump();
    await t.tap(find.text('MF'));
    await t.pumpAndSettle();
    expect(_feedback(t), 'متصل');
    await t.pumpWidget(const SizedBox.shrink());
  });
}
