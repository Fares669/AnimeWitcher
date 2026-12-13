import 'dart:async';

import 'package:animewitcher/features/player/presentation/player_platform_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final requests = <List<dynamic>>[];
  final applied = <List<dynamic>>[];
  Completer<void>? pendingLandscape;
  var failLandscape = false;
  var failPortrait = false;

  setUp(() {
    requests.clear();
    applied.clear();
    pendingLandscape = null;
    failLandscape = false;
    failPortrait = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method != 'SystemChrome.setPreferredOrientations') {
            return null;
          }
          final orientations = List<dynamic>.from(call.arguments as List);
          requests.add(orientations);
          if (failPortrait &&
              orientations.contains('DeviceOrientation.portraitUp')) {
            throw PlatformException(code: 'restoration_failed');
          }
          if (orientations.contains('DeviceOrientation.landscapeLeft')) {
            await pendingLandscape?.future;
            if (failLandscape) throw PlatformException(code: 'rotation_failed');
          }
          applied.add(orientations);
          return null;
        });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets('$platform restores portrait after pending landscape request', (
      tester,
    ) async {
      final service = PlayerPlatformService();
      pendingLandscape = Completer<void>();
      service.updateOrientation(1920, 1080);
      await tester.pump();
      expect(requests.single, [
        'DeviceOrientation.landscapeLeft',
        'DeviceOrientation.landscapeRight',
      ]);
      var restored = false;
      final restoration = service
          .restoreOrientation(isTablet: false, isTv: false)
          .then((_) => restored = true);
      service.updateOrientation(1920, 1080);
      await tester.pump();
      try {
        expect(restored, isFalse);
        expect(requests, hasLength(1));
      } finally {
        pendingLandscape!.complete();
      }
      await tester.pump();
      await restoration;
      expect(requests.last, ['DeviceOrientation.portraitUp']);
      expect(applied.last, ['DeviceOrientation.portraitUp']);
      expect(requests, hasLength(2));
      await service.restoreOrientation(isTablet: false, isTv: false);
      service.updateOrientation(1920, 1080);
      await tester.pump();
      expect(requests, hasLength(2));
    }, variant: TargetPlatformVariant.only(platform));
  }

  testWidgets(
    'the watch page rotates only when fullscreen changes',
    (tester) async {
      final service = PlayerPlatformService();
      service.setEpisodePageOrientation(fullscreen: false);
      service.updateOrientation(1920, 1080);
      await tester.pump();
      expect(requests.single, contains('DeviceOrientation.portraitUp'));

      service.setEpisodePageOrientation(fullscreen: true);
      service.updateOrientation(720, 1280);
      await tester.pump();
      expect(requests.last, contains('DeviceOrientation.landscapeLeft'));
      expect(requests, hasLength(2));

      service.setEpisodePageOrientation(fullscreen: false);
      await tester.pump();
      expect(requests.last, contains('DeviceOrientation.portraitUp'));
      expect(requests, hasLength(3));
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('same policy metadata does not repeat the platform rotation', (
    tester,
  ) async {
    final service = PlayerPlatformService();
    pendingLandscape = Completer<void>();
    service.updateOrientation(1920, 1080);
    await tester.pump();
    expect(requests, hasLength(1));

    try {
      for (var i = 0; i < 20; i++) {
        service.updateOrientation(1920 + (i.isEven ? 0 : 320), 1080);
      }
    } finally {
      pendingLandscape!.complete();
    }
    await tester.pump();
    service.updateOrientation(1280, 720);
    await tester.pump();
    debugPrint('METRIC playback_rotation_writes=${requests.length}');
    expect(requests, hasLength(1));

    service.updateOrientation(1080, 1920);
    await tester.pump();
    expect(requests, hasLength(2));
    expect(requests.last, [
      'DeviceOrientation.portraitUp',
      'DeviceOrientation.portraitDown',
    ]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('same policy can retry after a failed platform rotation', (
    tester,
  ) async {
    final service = PlayerPlatformService();
    failLandscape = true;
    service.updateOrientation(1920, 1080);
    await tester.pump();
    expect(requests, hasLength(1));
    expect(applied, isEmpty);
    failLandscape = false;
    service.updateOrientation(1920, 1080);
    await tester.pump();
    expect(requests, hasLength(2));
    expect(applied, hasLength(1));
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('queued metadata cannot relock orientation after exit starts', (
    tester,
  ) async {
    final service = PlayerPlatformService();
    service.updateOrientation(1920, 1080);
    service.updateOrientation(1920, 1080);
    await service.restoreOrientation(isTablet: false, isTv: false);
    expect(requests, [
      ['DeviceOrientation.portraitUp'],
    ]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('manual rotation is ignored once exit starts', (tester) async {
    final service = PlayerPlatformService();
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (value) {
            context = value;
            return const SizedBox();
          },
        ),
      ),
    );
    await service.restoreOrientation(isTablet: false, isTv: false);
    service.toggleOrientation(context);
    await tester.pump();
    expect(requests, [
      ['DeviceOrientation.portraitUp'],
    ]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  test('tablet returns to system rotation', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await PlayerPlatformService().restoreOrientation(
      isTablet: true,
      isTv: false,
    );
    expect(requests, [<dynamic>[]]);
  });

  test('TV and desktop exit do not force portrait', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await PlayerPlatformService().restoreOrientation(
      isTablet: false,
      isTv: true,
    );
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await PlayerPlatformService().restoreOrientation(
      isTablet: false,
      isTv: false,
    );
    expect(requests, isEmpty);
  });

  testWidgets('failed playback rotation does not prevent exit restoration', (
    tester,
  ) async {
    final service = PlayerPlatformService();
    failLandscape = true;
    service.updateOrientation(1920, 1080);
    await tester.pump();
    await service.restoreOrientation(isTablet: false, isTv: false);
    expect(requests.last, ['DeviceOrientation.portraitUp']);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets(
    'a failed restore does not strand navigation or reopen rotation',
    (tester) async {
      final service = PlayerPlatformService();
      failPortrait = true;
      await service.restoreOrientation(isTablet: false, isTv: false);
      service.updateOrientation(1920, 1080);
      await tester.pump();
      expect(requests, [
        ['DeviceOrientation.portraitUp'],
      ]);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('a new player can rotate after the previous route restored', (
    tester,
  ) async {
    await PlayerPlatformService().restoreOrientation(
      isTablet: false,
      isTv: false,
    );
    final nextPlayer = PlayerPlatformService();
    nextPlayer.updateOrientation(1920, 1080);
    await tester.pump();
    expect(requests.last, [
      'DeviceOrientation.landscapeLeft',
      'DeviceOrientation.landscapeRight',
    ]);
    nextPlayer.updateOrientation(1080, 1920);
    await tester.pump();
    expect(requests.last, [
      'DeviceOrientation.portraitUp',
      'DeviceOrientation.portraitDown',
    ]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('957 an explicit rotation wins over later video-size metadata', (
    tester,
  ) async {
    final service = PlayerPlatformService();
    final context = await _orientationContext(tester, const Size(780, 360));
    service.updateOrientation(1920, 1080);
    await tester.pump();
    service.toggleOrientation(context);
    await tester.pump();
    // Same video following a renderer refresh after the user chose portrait.
    service.updateOrientation(1920, 1080);
    await tester.pump();
    expect(requests, [_landscape, _portrait]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('958 manual rotation before first frame survives initial metadata', (
    tester,
  ) async {
    final service = PlayerPlatformService();
    final context = await _orientationContext(tester, const Size(360, 780));
    service.toggleOrientation(context);
    service.updateOrientation(1080, 1920);
    await tester.pump();
    expect(applied, [_landscape]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('959 a second tap reverses a still pending native rotation', (
    tester,
  ) async {
    final service = PlayerPlatformService();
    final context = await _orientationContext(tester, const Size(360, 780));
    pendingLandscape = Completer<void>();
    service.toggleOrientation(context);
    await tester.pump();
    expect(requests, [_landscape]);
    service.toggleOrientation(context);
    pendingLandscape!.complete();
    await tester.pump();
    expect(requests, [_landscape, _portrait]);
    expect(applied.last, _portrait);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('960 a queued metadata burst dispatches only the last policy', (
    tester,
  ) async {
    final service = PlayerPlatformService();
    service.updateOrientation(1920, 1080);
    service.updateOrientation(720, 1280);
    service.updateOrientation(1920, 1080);
    await tester.pump();
    expect(requests, [_landscape]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('961 manual intent adopts an identical pending automatic request', (
    tester,
  ) async {
    final service = PlayerPlatformService();
    final context = await _orientationContext(tester, const Size(360, 780));
    pendingLandscape = Completer<void>();
    service.updateOrientation(1920, 1080);
    await tester.pump();
    service.toggleOrientation(context);
    service.updateOrientation(720, 1280);
    pendingLandscape!.complete();
    await tester.pump();
    expect(requests, [_landscape]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('962 failed manual rotation allows a new automatic policy', (
    tester,
  ) async {
    final service = PlayerPlatformService();
    final context = await _orientationContext(tester, const Size(360, 780));
    failLandscape = true;
    service.toggleOrientation(context);
    await tester.pump();
    expect(applied, isEmpty);
    service.updateOrientation(720, 1280);
    await tester.pump();
    expect(requests, [_landscape, _portrait]);
    expect(applied, [_portrait]);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('963 older native failure cannot cancel a later explicit choice', (
    tester,
  ) async {
    final service = PlayerPlatformService();
    final context = await _orientationContext(tester, const Size(360, 780));
    pendingLandscape = Completer<void>();
    failLandscape = true;
    service.toggleOrientation(context);
    await tester.pump();
    service.toggleOrientation(context);
    pendingLandscape!.complete();
    await tester.pump();
    failLandscape = false;
    service.updateOrientation(1920, 1080);
    await tester.pump();
    expect(requests, [_landscape, _portrait]);
    expect(applied, [_portrait]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('964 desktop ignores mobile orientation commands', (
    tester,
  ) async {
    final service = PlayerPlatformService();
    final context = await _orientationContext(tester, const Size(360, 780));
    service.toggleOrientation(context);
    service.updateOrientation(1920, 1080);
    await tester.pump();
    expect(requests, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('965 unknown dimensions never trigger a platform orientation', (
    tester,
  ) async {
    final service = PlayerPlatformService();
    service.updateOrientation(null, 1080);
    service.updateOrientation(1920, null);
    service.updateOrientation(-1, 1080);
    service.updateOrientation(1920, 0);
    await tester.pump();
    expect(requests, isEmpty);
    service.updateOrientation(1920, 1080);
    await tester.pump();
    expect(requests, [_landscape]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

}


const _landscape = [
  'DeviceOrientation.landscapeLeft',
  'DeviceOrientation.landscapeRight',
];
const _portrait = [
  'DeviceOrientation.portraitUp',
  'DeviceOrientation.portraitDown',
];

Future<BuildContext> _orientationContext(WidgetTester tester, Size size) async {
  late BuildContext context;
  await tester.pumpWidget(
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(size: size),
        child: Builder(
          builder: (value) {
            context = value;
            return const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
  return context;
}
