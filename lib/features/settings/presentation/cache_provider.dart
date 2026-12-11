import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/storage/settings_repository.dart';

part 'cache_provider.g.dart';

@riverpod
Future<int> cacheSize(Ref ref) {
  return ref.watch(settingsRepositoryProvider).computeImageVideoCacheBytes();
}

enum CacheClearStatus { idle, running, failed }

final cacheClearProvider =
    NotifierProvider<CacheClearController, CacheClearStatus>(
      CacheClearController.new,
    );

class CacheClearController extends Notifier<CacheClearStatus> {
  @override
  CacheClearStatus build() => CacheClearStatus.idle;

  Future<bool> clear() async {
    if (state == CacheClearStatus.running) return false;
    state = CacheClearStatus.running;
    var success = false;
    try {
      await ref.read(settingsRepositoryProvider).clearImageVideoCache();
      success = true;
    } catch (_) {
      // The pane provides safe, actionable copy rather than a raw I/O path.
    } finally {
      if (ref.mounted) {
        ref.invalidate(cacheSizeProvider);
        state = success ? CacheClearStatus.idle : CacheClearStatus.failed;
      }
    }
    return success;
  }
}
