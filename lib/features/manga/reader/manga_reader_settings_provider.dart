import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/storage/settings_repository.dart';
import 'manga_reader_settings.dart';

final mangaReaderSettingsProvider =
    NotifierProvider<MangaReaderSettingsNotifier, MangaReaderSettings>(
      MangaReaderSettingsNotifier.new,
    );

class MangaReaderSettingsNotifier extends Notifier<MangaReaderSettings> {
  _ReaderSettingsWrite? _active;
  _ReaderSettingsWrite? _pending;

  @override
  MangaReaderSettings build() {
    final raw = ref.watch(settingsRepositoryProvider).getMangaReaderSettings();
    return raw.isEmpty
        ? const MangaReaderSettings()
        : MangaReaderSettings.fromJson(raw);
  }

  Future<void> setSettings(MangaReaderSettings value) async {
    final repository = ref.read(settingsRepositoryProvider);
    // The preview stays live. A drag may generate many complete settings
    // snapshots while storage is busy; only the newest queued one is needed.
    final write = _pending ?? _ReaderSettingsWrite(value, repository);
    write.value = value;
    write.repository = repository;
    _pending = write;
    state = value;
    if (_active == null) unawaited(_drainWrites());
    return write.done.future;
  }

  Future<void> _drainWrites() async {
    while (true) {
      final write = _pending;
      if (write == null) return;
      _pending = null;
      _active = write;
      try {
        await write.repository.saveMangaReaderSettings(write.value.toJson());
        write.done.complete();
      } catch (error, stack) {
        write.done.completeError(error, stack);
      } finally {
        _active = null;
      }
    }
  }

  Future<void> update(
    MangaReaderSettings Function(MangaReaderSettings current) transform,
  ) async {
    final current = state;
    final next = transform(current);
    // An identity transform does not write. An explicit Set or Reset may
    // still retry persistence even when its visible value is unchanged.
    if (identical(current, next)) {
      final latest = _pending ?? _active;
      if (latest != null) return latest.done.future;
      return;
    }
    return setSettings(next);
  }

  Future<void> reset() => setSettings(const MangaReaderSettings());
}

class _ReaderSettingsWrite {
  _ReaderSettingsWrite(this.value, this.repository);

  MangaReaderSettings value;
  SettingsRepository repository;
  final done = Completer<void>();
}
