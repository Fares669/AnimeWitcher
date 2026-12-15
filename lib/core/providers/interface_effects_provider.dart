import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../storage/storage_service.dart';

final interfaceBlurProvider = NotifierProvider<InterfaceEffectPreference, bool>(
  () => InterfaceEffectPreference('interface_blur'),
);

final cardFlightAnimationsProvider =
    NotifierProvider<InterfaceEffectPreference, bool>(
      () => InterfaceEffectPreference('card_flight_animations'),
    );

/// Independent, device-local preferences. A missing value preserves the
/// original appearance and motion, including on an existing installation.
class InterfaceEffectPreference extends Notifier<bool> {
  InterfaceEffectPreference(this.storageKey);

  final String storageKey;
  Future<void> _writes = Future<void>.value();

  @override
  bool build() {
    final storage = ref.watch(storageServiceProvider);
    try {
      return storage.getString(storageKey) != 'off';
    } catch (_) {
      return true;
    }
  }

  Future<void> setEnabled(bool enabled) {
    final storage = ref.read(storageServiceProvider);
    bool ownsStorage() =>
        ref.mounted && identical(storage, ref.read(storageServiceProvider));

    final write = _writes.then((_) async {
      if (!ownsStorage() || state == enabled) return;
      await storage.setString(storageKey, enabled ? null : 'off');
      if (ownsStorage()) state = enabled;
    });
    // The Settings toggle handles its own save failure. A later retry is
    // independent of that failed transaction.
    _writes = write.catchError((Object _) {});
    return write;
  }
}
