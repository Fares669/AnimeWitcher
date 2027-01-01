import 'package:device_info_plus/device_info_plus.dart';

/// Android's SDK level is fixed for this process. Keep just a positively
/// resolved integer, never the device-info map or other runtime properties.
final class AndroidSdkIntCache {
  AndroidSdkIntCache({required Future<int> Function() load}) : _load = load;

  final Future<int> Function() _load;
  int? _known;

  void remember(int sdkInt) {
    if (sdkInt > 0) _known = sdkInt;
  }

  Future<int> read() async {
    final known = _known;
    if (known != null) return known;
    // Keep independent cold requests/failures independent. A failed or
    // invalid lookup is never cached; each caller receives its own result.
    final sdkInt = await _load();
    remember(sdkInt);
    return sdkInt;
  }
}

final _sdkInt = AndroidSdkIntCache(load: () async {
  final info = await DeviceInfoPlugin().androidInfo;
  return info.version.sdkInt;
});

Future<int> readAndroidSdkInt() => _sdkInt.read();

/// Reuse the static scalar when startup already paid for its device profile.
void rememberAndroidSdkInt(int sdkInt) => _sdkInt.remember(sdkInt);
