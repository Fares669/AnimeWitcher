import 'dart:convert';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    '9.8.1 native store accepts and retires an exact legacy checkpoint',
    () async {
      const channel = MethodChannel('com.bbflight.background_downloader');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final seen = <String>[];
      final native = <String, String>{};
      messenger.setMockMethodCallHandler(channel, (call) async {
        seen.add(call.method);
        switch (call.method) {
          case 'setResumeData':
            final raw = call.arguments as String;
            final value = ResumeData.fromJsonString(raw);
            native[value.task.taskId] = raw;
            return true;
          case 'getResumeData':
            return native[call.arguments as String];
          case 'removeResumeData':
            native.remove(call.arguments as String);
            return null;
          default:
            throw MissingPluginException('Unexpected method: ${call.method}');
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final fixture = jsonDecode(
        File(
          'test/core/services/download_v2/fixtures/'
          'background_downloader_9_6_6_checkpoint.json',
        ).readAsStringSync(),
      ) as Map<String, dynamic>;
      final wire = fixture['resume'] as Map<String, dynamic>;
      final first = ResumeData.fromJson(wire);
      final second = ResumeData.fromJson({
        ...wire,
        'task': {
          ...wire['task'] as Map<String, dynamic>,
          'taskId': 'other-paused-owner',
        },
      });

      final store = NativePersistentStorage();
      await store.storeResumeData(first);
      await store.storeResumeData(second);
      final restored = await store.retrieveResumeData(first.task.taskId);
      expect(restored?.task.taskId, first.task.taskId);
      expect(restored?.requiredStartByte, 140);
      expect(restored?.eTag, '"legacy-e1"');
      expect(restored?.data, 'legacy-synthetic-checkpoint');
      expect(await store.retrieveResumeData('missing-owner'), isNull);

      await store.removeResumeData(first.task.taskId);
      expect(await store.retrieveResumeData(first.task.taskId), isNull);
      expect(
        (await store.retrieveResumeData(second.task.taskId))?.task.taskId,
        second.task.taskId,
      );
      expect(seen, [
        'setResumeData',
        'setResumeData',
        'getResumeData',
        'getResumeData',
        'removeResumeData',
        'getResumeData',
        'getResumeData',
      ]);
    },
  );
}
