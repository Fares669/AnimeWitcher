import 'dart:async';

import 'package:animewitcher/features/player/presentation/player_platform_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_view/video_view.dart';
// Exercise the real Dart platform-event handler with a counted notifier.
// ignore: implementation_imports
import 'package:video_view/src/player.native.dart';

class _ReadCountMediaInfo
    extends VideoControllerProperty<VideoControllerMediaInfo?> {
  _ReadCountMediaInfo() : super(null);
  int reads = 0;

  @override
  VideoControllerMediaInfo? get value {
    reads++;
    return super.value;
  }
}

class _NativeClockFixture extends VideoControllerImplementation {
  _NativeClockFixture() : super(deferNativeCreation: true);

  @override
  final _ReadCountMediaInfo mediaInfo = _ReadCountMediaInfo();
}

void main() {
  testWidgets('native position events reuse unchanged media info', (tester) async {
    const native = MethodChannel('VideoViewPlugin');
    const events = MethodChannel('VideoViewPlugin/29');
    const source = 'local-clock-fixture';
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'create') return {'id': 29};
      calls.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(events, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(native, null));
    addTearDown(() => messenger.setMockMethodCallHandler(events, null));

    final controller = _NativeClockFixture();
    Future<void> post(Map<String, Object> e) async {
      final reply = Completer<void>();
      await messenger.handlePlatformMessage(
        events.name,
        const StandardMethodCodec().encodeSuccessEnvelope(e),
        (_) => reply.complete(),
      );
      await reply.future;
      await tester.pump();
    }

    try {
      controller.open(source);
      await tester.pump();
      await post({
        'event': 'mediaInfo',
        'source': source,
        'duration': 12000,
        'audioTracks': {},
        'subtitleTracks': {},
      });
      expect(controller.mediaInfo.value?.duration, 12000);
      controller.mediaInfo.reads = 0;
      for (var i = 1; i <= 20; i++) {
        await post({'event': 'position', 'value': i * 100, 'duration': 12000});
        expect(controller.position.value, i * 100);
      }
      final reads = controller.mediaInfo.reads;
      debugPrint('PLAYBACK0924_NATIVE_CLOCK_INFO_READS $reads');
      await post({'event': 'position', 'value': 25000, 'duration': 20000});
      expect(controller.mediaInfo.value?.duration, 20000);
      expect(controller.position.value, 20000);
      await post({'event': 'position', 'value': -1, 'duration': -1});
      expect(controller.mediaInfo.value?.duration, 20000);
      expect(controller.position.value, 0);
      await post({'event': 'position', 'value': 8300});
      expect(controller.position.value, 8300);
      controller.mediaInfo.reads = 0;
      for (var i = 0; i < 15; i++) {
        expect(controller.seekTo(24000), isTrue);
      }
      final seekReads = controller.mediaInfo.reads;
      debugPrint('PLAYBACK0927_NATIVE_SEEK_INFO_READS $seekReads');
      await tester.pump();
      expect(
        calls.where((call) => call.method == 'seekTo').map((call) => call.arguments),
        List.filled(15, {'id': 29, 'position': 20000, 'fast': false}),
      );
      expect(controller.seekTo(-2, fast: true), isTrue);
      await tester.pump();
      expect(calls.last.arguments, {'id': 29, 'position': 0, 'fast': true});
      await post({'event': 'position', 'value': 100, 'duration': 0});
      expect(controller.seekTo(50), isFalse);
      controller.close();
      await tester.pump();
      await post({'event': 'position', 'value': 7700});
      expect(controller.position.value, 0);
      expect(reads, 20);
      expect(seekReads, 15);
    } finally {
      controller.dispose();
      await tester.pump();
    }
  });

  testWidgets('unused adaptive backend does not create its native player', (
    tester,
  ) async {
    const native = MethodChannel('VideoViewPlugin');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(native, (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(native, null));

    final controller = PlayerPlatformService().createAdaptiveController();
    try {
      await tester.pump();
      controller.close();
      await tester.pump();
      final creates = calls.where((method) => method == 'create').length;
      debugPrint('METRIC playback_unused_adaptive_engine_creates=$creates');
      expect(creates, 0);
    } finally {
      controller.dispose();
      await tester.pump();
    }
  });

  testWidgets('first adaptive open keeps live source options while creating', (
    tester,
  ) async {
    const native = MethodChannel('VideoViewPlugin');
    const events = MethodChannel('VideoViewPlugin/17');
    final messenger = tester.binding.defaultBinaryMessenger;
    final created = Completer<Map<String, int>>();
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(native, (call) async {
      calls.add(call);
      if (call.method == 'create') return created.future;
      return null;
    });
    messenger.setMockMethodCallHandler(events, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(native, null));
    addTearDown(() => messenger.setMockMethodCallHandler(events, null));

    final controller = PlayerPlatformService().createAdaptiveController();
    try {
      // The newest choice still carries its own options even before create
      // returns a native ID. Test uses only the fake method channel.
      controller.open('local-initial-fixture');
      controller.openWithSubtitles(
        'local-active-fixture',
        headers: const {'User-Agent': 'Offline fixture'},
        subtitles: const [
          SubtitleTrackConfig(
            uri: 'local-subtitle-fixture',
            mimeType: 'text/vtt',
            language: 'en',
          ),
        ],
      );
      await tester.pump();
      expect(calls.map((call) => call.method), ['create']);
      expect(controller.loading.value, isTrue);
      created.complete({'id': 17});
      await tester.pump();
      expect(calls.map((call) => call.method), ['create', 'openWithSubtitles']);
      expect(calls.last.arguments, {
        'id': 17,
        'value': 'local-active-fixture',
        'headers': {'User-Agent': 'Offline fixture'},
        'subtitles': [
          {
            'uri': 'local-subtitle-fixture',
            'mimeType': 'text/vtt',
            'language': 'en',
          },
        ],
      });
    } finally {
      if (!created.isCompleted) created.complete({'id': 17});
      controller.dispose();
      await tester.pump();
    }
    expect(calls.last.method, 'dispose');
  });

  testWidgets(
    'closing while native create is pending cancels the queued open',
    (tester) async {
      const native = MethodChannel('VideoViewPlugin');
      const events = MethodChannel('VideoViewPlugin/18');
      final messenger = tester.binding.defaultBinaryMessenger;
      final created = Completer<Map<String, int>>();
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(native, (call) async {
        calls.add(call);
        if (call.method == 'create') return created.future;
        return null;
      });
      messenger.setMockMethodCallHandler(events, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(native, null));
      addTearDown(() => messenger.setMockMethodCallHandler(events, null));

      final controller = PlayerPlatformService().createAdaptiveController();
      controller.open('local-cancelled-fixture');
      controller.close();
      created.complete({'id': 18});
      await tester.pump();
      expect(calls.map((call) => call.method), ['create']);
      expect(controller.loading.value, isFalse);
      controller.dispose();
      await tester.pump();
      expect(calls.map((call) => call.method), ['create', 'dispose']);
    },
  );
}
