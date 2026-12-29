import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const mediumLongPressImpact = 'HapticFeedbackType.mediumImpact';

/// Record haptics, excluding unrelated platform sound/clipboard messages.
List<Object?> recordHapticVibrations() {
  final signals = <Object?>[];
  final messenger = TestDefaultBinaryMessengerBinding.instance
      .defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'HapticFeedback.vibrate') signals.add(call.arguments);
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return signals;
}
