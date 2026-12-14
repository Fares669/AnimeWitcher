import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../storage/storage_service.dart';

final displayFpsProvider = NotifierProvider<DisplayFps, bool>(DisplayFps.new);

/// One local display preference, independent of the player and account.
class DisplayFps extends Notifier<bool> {
  static const storageKey = 'display_fps_meter';
  Future<void> _writes = Future<void>.value();

  @override
  bool build() {
    final storage = ref.watch(storageServiceProvider);
    try {
      return storage.getString(storageKey) == 'on';
    } catch (_) {
      // A stale or unreadable preference should never prevent startup.
      return false;
    }
  }

  Future<void> setEnabled(bool enabled) {
    final storage = ref.read(storageServiceProvider);
    bool ownsStorage() =>
        ref.mounted && identical(storage, ref.read(storageServiceProvider));

    final write = _writes.then((_) async {
      if (!ownsStorage() || state == enabled) return;
      await storage.setString(storageKey, enabled ? 'on' : null);
      if (ownsStorage()) state = enabled;
    });
    // Let the active switch report an error without blocking a later retry.
    _writes = write.catchError((Object _) {});
    return write;
  }
}
