import 'dart:async';

import 'package:animewitcher/features/player/presentation/player_platform_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_view/video_view.dart';

void main() {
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
