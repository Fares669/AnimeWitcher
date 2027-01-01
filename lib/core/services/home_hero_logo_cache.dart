import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../storage/storage_service.dart';
import 'anime_clear_logo_candidates.dart';
import 'anime_logo_settings.dart';

/// Public artwork URLs only. No API credentials, auth tokens or title text.
const homeHeroLogoHitLifetime = Duration(days: 30);
const homeHeroLogoMissLifetime = Duration(minutes: 5);
const _storageKey = 'home_hero_clear_logo_cache_v1';

final homeHeroLogoCacheProvider = Provider<HomeHeroLogoCache>((ref) {
  StorageService? storage;
  try {
    storage = ref.read(storageServiceProvider);
  } catch (_) {
    // Previews and early startup can still share an in-memory cache.
  }
  final cache = HomeHeroLogoCache(
    read: () => storage?.getString(_storageKey),
    write: (value) async {
      await storage?.setString(_storageKey, value);
    },
  );
  ref.listen(animeLogoSettingsProvider, (previous, next) {
    final old = previous?.value;
    final current = next.value;
    if (old == null || current == null) return;
    if (old.tmdbCredential != current.tmdbCredential ||
        old.tvdbApiKey != current.tvdbApiKey ||
        old.tvdbPin != current.tvdbPin) {
      cache.clear();
    }
  });
  return cache;
});

/// Identity and effective provider order must match before a previous logo
/// can be reused. In particular a MAL season is not an episode/series ID.
String? homeHeroLogoCacheKey(
  AnimeClearLogoWork work,
  List<AnimeLogoSource> sources,
) {
  final request = work.artwork;
  if (request.malId == null &&
      request.aniListId == null &&
      request.imdbId == null) {
    return null;
  }
  return jsonEncode([
    request.malId,
    request.aniListId,
    request.imdbId,
    request.verifiedNativeImdb,
    request.allowSeriesFallback,
    work.nativeIsMovie,
    for (final source in sources) source.name,
  ]);
}

bool isPublicClearLogoUrl(String url) {
  if (url.length > 1024) return false;
  final uri = Uri.tryParse(url);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.userInfo.isNotEmpty ||
      uri.hasPort ||
      uri.hasQuery ||
      uri.hasFragment) {
    return false;
  }
  return switch (uri.host) {
    'images.metahub.space' =>
      RegExp(r'^/logo/medium/tt[0-9]{7,10}/img$').hasMatch(uri.path),
    'image.tmdb.org' =>
      RegExp(r'^/t/p/w500/[A-Za-z0-9_-]+\.(png|webp)$',
        caseSensitive: false,
      ).hasMatch(uri.path),
    'artworks.thetvdb.com' =>
      uri.path.startsWith('/banners/') &&
      !uri.pathSegments.contains('..') &&
      RegExp(r'\.(png|webp)$', caseSensitive: false).hasMatch(uri.path),
    _ => false,
  };
}

typedef HomeHeroLogoAnswer = ({String? url, DateTime expires});

/// Small persistent cache of *decoded* Home logo winners and short misses.
/// Survives carousel disposal and app restarts without making startup await
/// network or adding another request. A failed/not-decoded URL is never a hit.
final class HomeHeroLogoCache {
  HomeHeroLogoCache({
    required String? Function() read,
    required Future<void> Function(String?) write,
    DateTime Function()? now,
  }) : _write = write,
       _now = now ?? DateTime.now {
    try {
      final raw = read();
      if (raw == null || raw.length > 256000) return;
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic>) return;
      final current = _now();
      for (final entry in data.entries.take(_maxEntries)) {
        final value = entry.value;
        if (entry.key.length > 256 || value is! Map) continue;
        final url = value['url'];
        final milliseconds = value['expires'];
        if ((url != null && (url is! String || !isPublicClearLogoUrl(url))) ||
            milliseconds is! int ||
            milliseconds <= 0 ||
            milliseconds > current
                .add(homeHeroLogoHitLifetime)
                .millisecondsSinceEpoch) {
          continue;
        }
        final expires = DateTime.fromMillisecondsSinceEpoch(milliseconds);
        final life = url == null
            ? homeHeroLogoMissLifetime
            : homeHeroLogoHitLifetime;
        if (expires.isAfter(current) &&
            !expires.isAfter(current.add(life))) {
          _entries[entry.key] = (url: url as String?, expires: expires);
        }
      }
    } catch (_) {
      // Corruption, storage initialization or disk failure is not fatal.
    }
  }

  static const _maxEntries = 128;
  final Future<void> Function(String?) _write;
  final DateTime Function() _now;
  final _entries = <String, HomeHeroLogoAnswer>{};
  Future<void> _writes = Future<void>.value();

  HomeHeroLogoAnswer? lookup(String? key) {
    if (key == null) return null;
    final found = _entries.remove(key);
    if (found == null || !found.expires.isAfter(_now())) return null;
    _entries[key] = found;
    return found;
  }

  void remember(String? key, String? url) {
    if (key == null ||
        key.length > 256 ||
        (url != null && !isPublicClearLogoUrl(url))) {
      return;
    }
    final existing = lookup(key);
    if (existing != null &&
        (existing.url == url || (url == null && existing.url != null))) {
      // Repainting must not extend TTL; a racing miss cannot erase a hit.
      return;
    }
    _entries[key] = (
      url: url,
      expires: _now().add(
        url == null ? homeHeroLogoMissLifetime : homeHeroLogoHitLifetime,
      ),
    );
    final current = _now();
    _entries.removeWhere((_, answer) => !answer.expires.isAfter(current));
    while (_entries.length > _maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    _persist();
  }

  void forget(String? key, String url) {
    if (key != null && _entries[key]?.url == url) {
      _entries.remove(key);
      _persist();
    }
  }

  void clear() {
    _entries.clear();
    _persist();
  }

  void _persist() {
    final snapshot = _entries.isEmpty
        ? null
        : jsonEncode({
            for (final entry in _entries.entries)
              entry.key: {
                'url': entry.value.url,
                'expires': entry.value.expires.millisecondsSinceEpoch,
              },
          });
    _writes = _writes.then((_) async {
      try {
        await _write(snapshot);
      } catch (_) {
        // Live cache remains useful offline or without persistent storage.
      }
    });
    unawaited(_writes);
  }
}
