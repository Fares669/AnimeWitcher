// BaseCacheManager exposes a legacy getFile method as part of its interface.
// ignore_for_file: deprecated_member_use

import 'dart:typed_data';

import 'package:file/file.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import '../services/home_hero_logo_cache.dart';
import 'poster_cache.dart';

/// Retain the existing cache directory, size cap and cleanup. Only the Home
/// logo consumer opts out of short CDN revalidations on a recent disk hit.
final BaseCacheManager homeHeroLogoDiskCache = HomeHeroLogoDiskCache(
  posterCacheManager,
);

final class HomeHeroLogoDiskCache implements BaseCacheManager {
  HomeHeroLogoDiskCache(this.delegate, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final BaseCacheManager delegate;
  final DateTime Function() _now;

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) async* {
    if ((key == null || key == url) &&
        (headers?.isEmpty ?? true) &&
        isPublicClearLogoUrl(url)) {
      FileInfo? recent;
      try {
        final hit = await delegate.getFileFromCache(url);
        if (hit != null) {
          final modified = await hit.file.lastModified();
          final age = _now().difference(modified);
          if (!age.isNegative && age < homeHeroLogoHitLifetime) {
            recent = hit;
          }
        }
      } catch (_) {
        // Missing files, unsupported web storage or failed lookup: continue
        // through the standard cache manager (including its offline policy).
      }
      if (recent != null) {
        yield recent;
        return;
      }
    }
    yield* delegate.getFileStream(
      url,
      key: key,
      headers: headers,
      withProgress: withProgress,
    );
  }

  @override
  Future<File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) => key == null
      ? (headers == null
            ? delegate.getSingleFile(url)
            : delegate.getSingleFile(url, headers: headers))
      : (headers == null
            ? delegate.getSingleFile(url, key: key)
            : delegate.getSingleFile(url, key: key, headers: headers));

  @override
  Stream<FileInfo> getFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) => key == null
      ? (headers == null
            ? delegate.getFile(url)
            : delegate.getFile(url, headers: headers))
      : (headers == null
            ? delegate.getFile(url, key: key)
            : delegate.getFile(url, key: key, headers: headers));

  @override
  Future<FileInfo> downloadFile(
    String url, {
    String? key,
    Map<String, String>? authHeaders,
    bool force = false,
  }) => delegate.downloadFile(
    url,
    key: key,
    authHeaders: authHeaders,
    force: force,
  );

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) => delegate.getFileFromCache(key, ignoreMemCache: ignoreMemCache);

  @override
  Future<FileInfo?> getFileFromMemory(String key) =>
      delegate.getFileFromMemory(key);

  @override
  Future<File> putFile(
    String url,
    Uint8List fileBytes, {
    String? key,
    String? eTag,
    Duration maxAge = const Duration(days: 30),
    String fileExtension = 'file',
  }) => delegate.putFile(
    url,
    fileBytes,
    key: key,
    eTag: eTag,
    maxAge: maxAge,
    fileExtension: fileExtension,
  );

  @override
  Future<File> putFileStream(
    String url,
    Stream<List<int>> source, {
    String? key,
    String? eTag,
    Duration maxAge = const Duration(days: 30),
    String fileExtension = 'file',
  }) => delegate.putFileStream(
    url,
    source,
    key: key,
    eTag: eTag,
    maxAge: maxAge,
    fileExtension: fileExtension,
  );

  @override
  Future<void> removeFile(String key) => delegate.removeFile(key);

  @override
  Future<void> emptyCache() => delegate.emptyCache();

  @override
  Future<void> dispose() => delegate.dispose();
}
