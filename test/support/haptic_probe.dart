import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const nativeLongPressImpact = 'confirmLongPress';

/// Record native long-press impacts and any stray Flutter feedback. This
/// deliberately excludes the silent iOS preparation and unrelated sounds.
List<Object?> recordHapticVibrations({List<String>? nativeCalls}) {
  final signals = <Object?>[];
  final messenger = TestDefaultBinaryMessengerBinding.instance
      .defaultBinaryMessenger;
  const nativeChannel = MethodChannel('com.animewitcher.app/long_press_haptics');
  messenger.setMockMethodCallHandler(nativeChannel, (call) async {
    nativeCalls?.add(call.method);
    if (call.method == nativeLongPressImpact) signals.add(call.method);
    return null;
  });
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'HapticFeedback.vibrate') signals.add(call.arguments);
    return null;
  });
  addTearDown(() {
    messenger.setMockMethodCallHandler(nativeChannel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });
  return signals;
}
