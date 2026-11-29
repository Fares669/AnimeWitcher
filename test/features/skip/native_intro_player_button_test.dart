import 'dart:async';

import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/widgets/skip_segment_overlay.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/skip/data/native_episode_opening.dart';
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
}
