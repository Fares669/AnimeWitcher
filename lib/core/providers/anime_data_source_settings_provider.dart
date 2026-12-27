import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../storage/settings_repository.dart';
import '../utils/artwork_host_fallback.dart';
import '../utils/artwork_quality.dart';

class AnimeDataSourceSettings {
  final bool episodeImagesFromAniZip;

  /// Posters are requested and decoded at their largest available size.
  /// Turning this off keeps the lighter standard artwork.
  final bool highQualityPosters;

  /// Look for a poster elsewhere when the catalog's own artwork host cannot
  /// be reached. Off by default, since it only helps on networks that block
  /// that host.
  final bool artworkFallback;

  const AnimeDataSourceSettings({
    this.episodeImagesFromAniZip = true,
    this.highQualityPosters = true,
    this.artworkFallback = false,
  });

  AnimeDataSourceSettings copyWith({
    bool? episodeImagesFromAniZip,
    bool? highQualityPosters,
    bool? artworkFallback,
  }) {
    return AnimeDataSourceSettings(
      episodeImagesFromAniZip:
          episodeImagesFromAniZip ?? this.episodeImagesFromAniZip,
      highQualityPosters: highQualityPosters ?? this.highQualityPosters,
      artworkFallback: artworkFallback ?? this.artworkFallback,
    );
  }
}

final animeDataSourceSettingsProvider =
    NotifierProvider<AnimeDataSourceSettingsNotifier, AnimeDataSourceSettings>(
      AnimeDataSourceSettingsNotifier.new,
    );

class AnimeDataSourceSettingsNotifier
    extends Notifier<AnimeDataSourceSettings> {
  late SettingsRepository _repository;

  @override
  AnimeDataSourceSettings build() {
    _repository = ref.watch(settingsRepositoryProvider);
    final highQualityPosters = _repository.isHighQualityPostersEnabled();
    applyArtworkQuality(highQualityPosters);
    final artworkFallback = _repository.isArtworkFallbackEnabled();
    applyArtworkFallbackEnabled(artworkFallback);
    return AnimeDataSourceSettings(
      episodeImagesFromAniZip: _repository.isEpisodeImagesFromAniZipEnabled(),
      highQualityPosters: highQualityPosters,
      artworkFallback: artworkFallback,
    );
  }

  /// Keep live artwork responsive, but unwind only the setting that failed.
  /// A repository refresh or another edit owns its own, newer state.
  Future<void> _persist({
    required bool enabled,
    required bool Function(AnimeDataSourceSettings) read,
    required AnimeDataSourceSettings Function(AnimeDataSourceSettings, bool)
    change,
    required Future<void> Function(bool) write,
    void Function(bool)? publish,
  }) async {
    final previous = read(state);
    if (previous == enabled) return;
    final source = _repository;
    state = change(state, enabled);
    publish?.call(enabled);
    try {
      await write(enabled);
    } catch (_) {
      if (ref.mounted &&
          identical(source, _repository) &&
          read(state) == enabled) {
        state = change(state, previous);
        publish?.call(previous);
      }
      rethrow;
    }
  }

  Future<void> setEpisodeImagesFromAniZip(bool enabled) => _persist(
    enabled: enabled,
    read: (s) => s.episodeImagesFromAniZip,
    change: (s, v) => s.copyWith(episodeImagesFromAniZip: v),
    write: _repository.setEpisodeImagesFromAniZipEnabled,
  );

  Future<void> setArtworkFallback(bool enabled) async {
    if (enabled == state.artworkFallback) return;
    final source = _repository;
    await _persist(
      enabled: enabled,
      read: (s) => s.artworkFallback,
      change: (s, v) => s.copyWith(artworkFallback: v),
      write: source.setArtworkFallbackEnabled,
      publish: applyArtworkFallbackEnabled,
    );
    bool current() =>
        ref.mounted && identical(source, _repository) && state.artworkFallback;
    if (!enabled || !current()) return;
    // Turning this on is how someone reacts to blank posters, so probe in the
    // background without delaying the toggle UI.
    unawaited(_probeArtworkReachability(source, current));
  }

  Future<void> _probeArtworkReachability(
    SettingsRepository source,
    bool Function() current,
  ) async {
    final unreachable = await probeMalArtworkUnreachable();
    if (!current() || unreachable == null) return;
    seedMalArtworkReachability(unreachable);
    await source.setMalArtworkUnreachable(unreachable);
  }

  Future<void> setHighQualityPosters(bool enabled) => _persist(
    enabled: enabled,
    read: (s) => s.highQualityPosters,
    change: (s, v) => s.copyWith(highQualityPosters: v),
    write: _repository.setHighQualityPostersEnabled,
    publish: applyArtworkQuality,
  );
}
