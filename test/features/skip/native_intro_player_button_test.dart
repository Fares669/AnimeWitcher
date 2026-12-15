import 'dart:async';
import 'dart:collection';

import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/widgets/skip_segment_overlay.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/skip/data/native_episode_opening.dart';
import 'package:animewitcher/features/skip/data/skip_service.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as media;

class _Timeline extends Fake implements media.PlayerStream {
  _Timeline(this.position);
  @override
  final Stream<Duration> position;
}

class _Media extends Fake implements media.Player {
  _Media(this.stream);
  @override
  final media.PlayerStream stream;
  @override
  media.PlayerState state = const media.PlayerState();
}

class _Controller extends PlayerController {
  _Controller(this.seeks);
  final List<Duration> seeks;
  @override
  PlayerState build() => const PlayerState();
  @override
  Future<void> seekTo(Duration position, {bool fast = false}) async {
    seeks.add(position);
  }
}

class _Settings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async =>
      const PlayerSettings(autoSkipIntro: true);
}

class _CountedSegments extends ListBase<SkipSegment> {
  _CountedSegments(this.items);
  final List<SkipSegment> items;
  int reads = 0;

  @override
  int get length => items.length;
  @override
  set length(int value) => throw UnsupportedError('read-only');
  @override
  SkipSegment operator [](int index) {
    reads++;
    return items[index];
  }

  @override
  void operator []=(int index, SkipSegment value) =>
      throw UnsupportedError('read-only');
}

void main() {
  testWidgets(
    'a native-only opening uses the existing Arabic pill without auto-seeking',
    (tester) async {
      final positions = StreamController<Duration>.broadcast();
      addTearDown(positions.close);
      final seeks = <Duration>[];
      final container = ProviderContainer(
        overrides: [
          playerControllerProvider.overrideWith(() => _Controller(seeks)),
          playerSettingsProvider.overrideWith(_Settings.new),
        ],
      );
      addTearDown(container.dispose);
      final subscription = container.listen(playerSettingsProvider, (_, _) {});
      addTearDown(subscription.close);
      expect(
        (await container.read(playerSettingsProvider.future)).autoSkipIntro,
        isTrue,
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('ar'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(
              body: Stack(
                children: [
                  SkipSegmentOverlay(
                    player: _Media(_Timeline(positions.stream)),
                    skipSegments: withNativeEpisodeOpening(
                      intro: (start: 5000, end: 95000),
                      fileDurationSec: 1440,
                      fallback: const [],
                      verifiedUnit: 'milliseconds',
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      positions.add(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(SkipPill));
      final label = AppLocalizations.of(context)!.skipIntro;
      expect(find.text(label), findsOneWidget);
      expect(
        seeks,
        isEmpty,
        reason: 'auto skip is on but the encode is unconfirmed',
      );
      await tester.tap(find.text(label));
      await tester.pump();
      expect(seeks, [const Duration(seconds: 95)]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('skip overlay does not rescan stable playback intervals', (
    tester,
  ) async {
    final positions = StreamController<Duration>.broadcast(sync: true);
    addTearDown(positions.close);
    final player = _Media(_Timeline(positions.stream));
    final segments = _CountedSegments([
      // Earlier list item wins at an overlap, regardless of timestamp order.
      SkipSegment(startTime: 20, endTime: 30, type: SkipType.intro),
      SkipSegment(startTime: 10, endTime: 25, type: SkipType.recap),
      SkipSegment(startTime: 1260, endTime: 1360, type: SkipType.outro),
    ]);
    List<SkipSegment> displayed = segments;
    late StateSetter update;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          playerControllerProvider.overrideWith(() => _Controller([])),
        ],
        child: MaterialApp(
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return Stack(
                  children: [
                    SkipSegmentOverlay(player: player, skipSegments: displayed),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    final pill = find.byType(SkipPill);
    Future<void> move(int ms, SkipType? active) async {
      final position = Duration(milliseconds: ms);
      player.state = player.state.copyWith(position: position);
      positions.add(position);
      await tester.pumpAndSettle();
      if (active == null) {
        expect(pill, findsNothing);
      } else {
        expect(pill, findsOneWidget);
        expect(
          tester.widget<SkipPill>(pill).key,
          ValueKey('skip_${active.name}'),
        );
      }
    }

    // Binding may inspect the cached initial position. The first incoming
    // sample crosses a boundary, so establish the body interval separately.
    final beforeFirst = segments.reads;
    await move(100000, null);
    expect(segments.reads - beforeFirst, segments.length);
    final bodyReads = segments.reads;
    for (var i = 1; i < 1200; i++) {
      positions.add(Duration(milliseconds: 100000 + 200 * i));
    }
    expect(segments.reads, bodyReads, reason: 'Stable ticks must not scan');

    await move(10000, SkipType.recap);
    await move(19999, SkipType.recap);
    await move(20000, SkipType.intro);
    await move(25000, SkipType.intro);
    await move(30000, null);
    await move(1260000, SkipType.outro);
    await move(1360000, null);
    await move(24999, SkipType.intro); // back across the seam

    update(() {
      displayed = [
        SkipSegment(startTime: 24, endTime: 26, type: SkipType.recap),
      ];
    });
    await tester.pumpAndSettle();
    await move(24999, SkipType.recap); // same sample, different snapshot
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
