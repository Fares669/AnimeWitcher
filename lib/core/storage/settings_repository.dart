import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../services/download_concurrency.dart';
import 'storage_service.dart';

part 'settings_repository.g.dart';

@Riverpod(keepAlive: true)
SettingsRepository settingsRepository(Ref ref) {
  return SettingsRepository(ref.watch(storageServiceProvider));
}

class SettingsRepository {
  final StorageService _storageService;

  Future<int>? _cacheSizeScan;
  Completer<void>? _cacheClearBarrier;
  int _pendingCacheClears = 0;

  @visibleForTesting
  void Function(int entries, bool reusedDecodedMap)? debugJsonMapProjection;

  SettingsRepository(this._storageService);

  Future<void> saveThemeMode(String mode) async {
    await _storageService.saveThemeMode(mode);
  }

  String? getThemeMode() {
    return _storageService.getThemeMode();
  }

  Future<void> setSidebarExpanded(bool expanded) async {
    await _storageService.setSidebarExpanded(expanded);
  }

  bool? getSidebarExpanded() {
    return _storageService.getSidebarExpanded();
  }

  Future<void> setDefaultHomeScreen(String path) async {
    await _storageService.setDefaultHomeScreen(path);
  }

  String getDefaultHomeScreen() {
    return _storageService.getDefaultHomeScreen();
  }

  Future<void> saveTaskbarPreferences({
    required List<String> order,
    required Set<String> hidden,
    String? startRoute,
  }) => _storageService.saveTaskbarPreferences(
    order: order,
    hidden: hidden,
    startRoute: startRoute,
  );

  Future<void> setTaskbarOrder(List<String> order) =>
      _storageService.setTaskbarOrder(order);

  List<String> getTaskbarOrder() => _storageService.getTaskbarOrder();

  Future<void> setHiddenTaskbarItems(Set<String> hidden) =>
      _storageService.setHiddenTaskbarItems(hidden);

  Set<String> getHiddenTaskbarItems() =>
      _storageService.getHiddenTaskbarItems();

  Future<void> setDownloadConcurrency(int value) =>
      _storageService.setDownloadConcurrency(value);

  Future<void> setDownloadDiagnosticLog(bool enabled) =>
      _storageService.setDownloadDiagnosticLog(enabled);

  bool getDownloadDiagnosticLog() => _storageService.getDownloadDiagnosticLog();

  int getDownloadConcurrency() => _storageService.getDownloadConcurrency();

  Future<void> setDownloadParallelParts(int value) =>
      _storageService.setDownloadParallelParts(value);

  int getDownloadParallelParts() => _storageService.getDownloadParallelParts();

  Future<void> setDownloadNotificationPrefs(DownloadNotificationPrefs prefs) =>
      _storageService.setDownloadNotificationPrefs(prefs);

  DownloadNotificationPrefs getDownloadNotificationPrefs() =>
      _storageService.getDownloadNotificationPrefs();

  Future<void> setIosContinuedProcessingEnabled(bool enabled) =>
      _storageService.setIosContinuedProcessingEnabled(enabled);

  bool getIosContinuedProcessingEnabled() =>
      _storageService.getIosContinuedProcessingEnabled();

  Future<void> setIosBackgroundLocationEnabled(bool enabled) =>
      _storageService.setIosBackgroundLocationEnabled(enabled);

  bool getIosBackgroundLocationEnabled() =>
      _storageService.getIosBackgroundLocationEnabled();

  Future<void> setDevLoadAssets(bool enabled) async {
    await _storageService.setDevLoadAssets(enabled);
  }

  bool getDevLoadAssets() {
    return _storageService.getDevLoadAssets();
  }

  Future<void> setActiveProviderId(String? id) =>
      _storageService.setActiveProviderId(id);

  String? getActiveProviderId() {
    return _storageService.getActiveProviderId();
  }

  Future<void> setEpisodeImagesFromAniZipEnabled(bool enabled) =>
      _storageService.setEpisodeImagesFromAniZipEnabled(enabled);

  bool isEpisodeImagesFromAniZipEnabled() =>
      _storageService.isEpisodeImagesFromAniZipEnabled();

  Future<void> setHighQualityPostersEnabled(bool enabled) =>
      _storageService.setHighQualityPostersEnabled(enabled);

  bool isHighQualityPostersEnabled() => _storageService.isHighQualityPostersEnabled();

  Future<void> setCustomBaseUrl(String packageName, String? url) =>
      _storageService.setCustomBaseUrl(packageName, url);

  String? getCustomBaseUrl(String packageName) =>
      _storageService.getCustomBaseUrl(packageName);

  Future<void> setLanguage(String lang) async {
    await _storageService.setLanguage(lang);
  }

  String getLanguage() {
    return _storageService.getLanguage();
  }

  Future<void> setExploreLanguage(String lang) async {
    await _storageService.setExploreLanguage(lang);
  }

  String getExploreLanguage() {
    return _storageService.getExploreLanguage();
  }

  Future<void> setAlwaysOnTop(bool enabled) async {
    await _storageService.setAlwaysOnTop(enabled);
  }

  bool isAlwaysOnTop() {
    return _storageService.isAlwaysOnTop();
  }

  Future<void> setArtworkFallbackEnabled(bool enabled) =>
      _storageService.setArtworkFallbackEnabled(enabled);

  bool isArtworkFallbackEnabled() => _storageService.isArtworkFallbackEnabled();

  Future<void> setMalArtworkUnreachable(bool unreachable) =>
      _storageService.setMalArtworkUnreachable(unreachable);

  bool isMalArtworkUnreachable() => _storageService.isMalArtworkUnreachable();

  DateTime? malArtworkProbedAt() => _storageService.malArtworkProbedAt();

  Future<void> setPlayerSetting(String key, dynamic value) async {
    await _storageService.setPlayerSetting(key, value);
  }

  T? getPlayerSetting<T>(String key, {T? defaultValue}) {
    return _storageService.getPlayerSetting<T>(key, defaultValue: defaultValue);
  }

  static const String _kMangaReaderSettings =
      'manga_reader_settings_json';

  Future<void> saveMangaReaderSettings(Map<String, dynamic> value) =>
      _writeJsonMap(_kMangaReaderSettings, value);

  Map<String, dynamic> getMangaReaderSettings() =>
      _readJsonMap(_kMangaReaderSettings);

  static const String _kMangaReaderCustomCovers =
      'manga_reader_custom_covers_json';

  Future<void> saveMangaReaderCustomCovers(Map<String, String> value) =>
      _writeJsonMap(
        _kMangaReaderCustomCovers,
        <String, dynamic>{...value},
      );

  Map<String, String> getMangaReaderCustomCovers() {
    final raw = _readJsonMap(_kMangaReaderCustomCovers);
    return <String, String>{
      for (final entry in raw.entries)
        if (entry.value != null && entry.value.toString().trim().isNotEmpty)
          entry.key: entry.value.toString(),
    };
  }

  /// Cached AnimeWitcher `Settings/constants.search_settings`.
  ///
  /// The official Android client persists these in SharedPreferences so Algolia
  /// still works when Firestore Settings is down.
  static const String _kAnimeWitcherSearchSettings =
      'animewitcher_search_settings_json';
  static const String _kAnimeWitcherSearchSettings2 =
      'animewitcher_search_settings2_json';

  Future<void> saveAnimeWitcherSearchSettings(Map<String, dynamic> value) =>
      _writeJsonMap(_kAnimeWitcherSearchSettings, value);

  Map<String, dynamic> getAnimeWitcherSearchSettings() =>
      _readJsonMap(_kAnimeWitcherSearchSettings);

  Future<void> saveAnimeWitcherSearchSettings2(Map<String, dynamic> value) =>
      _writeJsonMap(_kAnimeWitcherSearchSettings2, value);

  Map<String, dynamic> getAnimeWitcherSearchSettings2() =>
      _readJsonMap(_kAnimeWitcherSearchSettings2);

  Map<String, dynamic> _readJsonMap(String key) {
    try {
      final raw = _storageService.getString(key);
      if (raw == null || raw.trim().isEmpty) {
        return const <String, dynamic>{};
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const <String, dynamic>{};
      // The standard JSON decoder creates a fresh mutable string-key map.
      // It is already owned by this read. Never retain a parsed settings map.
      final result = decoded is Map<String, dynamic>
          ? decoded
          : decoded.map<String, dynamic>(
              (dynamic nestedKey, dynamic nestedValue) =>
                  MapEntry<String, dynamic>(nestedKey.toString(), nestedValue),
            );
      assert(() {
        debugJsonMapProjection?.call(result.length, identical(decoded, result));
        return true;
      }());
      return result;
    } catch (_) {
      return const <String, dynamic>{};
    }
  }

  Future<void> _writeJsonMap(String key, Map<String, dynamic> value) async {
    try {
      await _storageService.setString(key, jsonEncode(value));
    } catch (_) {}
  }

  Future<void> deleteAllData() =>
      _whileImageVideoCacheClears(_storageService.deleteAllData);

  Future<int> computeImageVideoCacheBytes() {
    final clearing = _cacheClearBarrier;
    if (clearing != null) {
      // A reopened pane must measure after a clear, not observe the stale
      // scan or traverse the cache partway through deleting it.
      return clearing.future.then((_) => computeImageVideoCacheBytes());
    }

    final running = _cacheSizeScan;
    if (running != null) return running;

    // Share the uncancellable scan, not provider state or a finished value.
    late final Future<int> scan;
    scan = Future<int>.sync(_storageService.computeImageVideoCacheBytes)
        .whenComplete(() {
          if (identical(_cacheSizeScan, scan)) _cacheSizeScan = null;
        });
    return _cacheSizeScan = scan;
  }

  Future<void> clearImageVideoCache() =>
      _whileImageVideoCacheClears(_storageService.clearImageVideoCache);

  Future<void> _whileImageVideoCacheClears(
    Future<void> Function() clear,
  ) async {
    final barrier = _cacheClearBarrier ??= Completer<void>();
    _pendingCacheClears++;
    _cacheSizeScan = null;
    try {
      await clear();
    } finally {
      if (--_pendingCacheClears == 0) {
        _cacheClearBarrier = null;
        barrier.complete();
      }
    }
  }
}
