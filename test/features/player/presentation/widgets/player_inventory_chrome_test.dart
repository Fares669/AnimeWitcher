import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/features/player/presentation/player_controller.dart';
import 'package:animewitcher/features/player/presentation/player_platform_service.dart';
import 'package:animewitcher/features/player/presentation/widgets/animewitcher_player_controls.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_control_components.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_settings_panel.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_stream_widgets.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as mk;

const _gear = ValueKey<String>('playerSettingsButton');
const _idle = PlaybackUiPhase(kind: PlaybackUiPhaseKind.idle);
const _modeA = StreamResult(url: '', source: 'Offline A', quality: '1080p');
const _modeB = StreamResult(url: '', source: 'Offline B', quality: '720p');

class _ClockFixture extends mk.PlatformPlayer {
  _ClockFixture() : super(configuration: const mk.PlayerConfiguration());
}

class _LocalSettings extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings(
    showAnime4kButton: false,
    showResize: false,
    showPlaybackSpeed: false,
  );
}

// These publications change only in-memory display inputs. Nothing is opened,
// resolved or played, and both StreamResult values are deliberately URL-free.
class _DisplayFixture extends PlayerController {
  @override
  PlayerState build() => const PlayerState(uiPhase: _idle);

  @override
  MultimediaItem? get multimediaItem => null;

  @override
  Episode? get currentEpisode => null;

  @override
  String? get currentEpisodeUrl => null;

  @override
  bool get isSeries => false;

  @override
  bool get hasEpisodePicker => false;

  int inventories = 0;
  int activeWrites = 0;
  int fetchRequests = 0;
  int switchRequests = 0;

  void republishInventory() {
    inventories++;
    state = state.copyWith(streams: <StreamResult>[_modeA, _modeB]);
  }

  void publishActive(StreamResult? value) {
    activeWrites++;
    state = PlayerState(
      streams: state.streams,
      currentStream: value,
      uiPhase: _idle,
    );
  }

  @override
  Future<double> getVolumeLevel() async => .25;

  @override
  Future<List<StreamResult>> episodeSources() async {
    fetchRequests++;
    return const [];
  }

  @override
  Future<bool> switchToSource(StreamResult source) async {
    switchRequests++;
    return false;
  }
}

Future<void> _mount(
  WidgetTester tester,
  mk.Player player,
  _DisplayFixture controller,
) async {
  final messenger = tester.binding.defaultBinaryMessenger;
  for (final channel in const [
    MethodChannel('com.yosemiteyss.flutter_volume_controller/method'),
    MethodChannel('com.yosemiteyss.flutter_volume_controller/event'),
  ]) {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        playerControllerProvider.overrideWith(() => controller),
        playerSettingsProvider.overrideWith(_LocalSettings.new),
        deviceProfileProvider.overrideWithValue(
          const AsyncData(DeviceProfile()),
        ),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: PlayerLtr(
            child: AnimeWitcherPlayerControls(
              player: player,
              platformService: PlayerPlatformService(nativePip: false),
              title: 'Chrome fixture',
              onBackPointer: () {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tapAt(const Offset(250, 230));
  await tester.pumpAndSettle();
  expect(
    tester.widget<PlayerChromeFade>(find.byType(PlayerChromeFade)).visible,
    isTrue,
  );
}

void main() {
  testWidgets(
    'P583 inert metadata republishes do not replace closed-settings chrome',
    (tester) async {
      final player = mk.Player(platformPlayer: _ClockFixture());
      final controller = _DisplayFixture();
      try {
        await _mount(tester, player, controller);
        controller.publishActive(_modeA);
        await tester.pumpAndSettle();
        expect(find.byKey(_gear).hitTestable(), findsOneWidget);
        expect(find.byType(PlayerSettingsPanel), findsNothing);

        final bar = find.byType(PlayerBottomBar);
        var last = tester.widget<PlayerBottomBar>(bar);
        var inventoryReplacements = 0;
        var activeReplacements = 0;

        for (var index = 0; index < 12; index++) {
          controller.republishInventory();
          await tester.pump();
          final current = tester.widget<PlayerBottomBar>(bar);
          if (!identical(last, current)) inventoryReplacements++;
          last = current;
        }
        for (var index = 0; index < 12; index++) {
          controller.publishActive(index.isEven ? _modeB : _modeA);
          await tester.pump();
          final current = tester.widget<PlayerBottomBar>(bar);
          if (!identical(last, current)) activeReplacements++;
          last = current;
        }
        debugPrint(
          'CHROME583 inventory=$inventoryReplacements active=$activeReplacements '
          'writes=${controller.inventories + controller.activeWrites - 1}',
        );
        expect(controller.inventories, 12);
        expect(controller.activeWrites, 13);
        expect((inventoryReplacements, activeReplacements), (0, 0));
        expect(find.byKey(_gear).hitTestable(), findsOneWidget);
        expect((controller.fetchRequests, controller.switchRequests), (0, 0));
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    },
  );

  testWidgets(
    'P584 settings still track availability and the visible quality label',
    (tester) async {
      final player = mk.Player(platformPlayer: _ClockFixture());
      final controller = _DisplayFixture();
      try {
        await _mount(tester, player, controller);
        final gear = find.byKey(_gear);
        expect(gear, findsNothing);

        controller.publishActive(_modeA);
        await tester.pumpAndSettle();
        expect(gear.hitTestable(), findsOneWidget);
        // Open the settings shell; never activate its Quality row.
        await tester.tap(gear);
        await tester.pumpAndSettle();
        expect(find.byType(PlayerSettingsPanel), findsOneWidget);
        expect(find.text('1080p · Offline A'), findsOneWidget);

        controller.publishActive(_modeB);
        await tester.pumpAndSettle();
        expect(find.text('1080p · Offline A'), findsNothing);
        expect(find.text('720p · Offline B'), findsOneWidget);

        await tester.tapAt(const Offset(24, 132));
        await tester.pumpAndSettle();
        expect(find.byType(PlayerSettingsPanel), findsNothing);
        controller.publishActive(null);
        await tester.pumpAndSettle();
        expect(gear, findsNothing);
        expect((controller.fetchRequests, controller.switchRequests), (0, 0));
        debugPrint('CHROME584 gear 0→1→0, open label updated, source calls=0');
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await player.dispose();
      }
    },
  );
}
