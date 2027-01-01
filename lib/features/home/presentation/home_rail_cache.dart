import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/account/account_providers.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/providers/animewitcher_native_provider.dart';
import '../../../core/storage/storage_service.dart';

final homeRailCacheProvider = Provider<HomeRailCache>((ref) {
  try {
    return HomeRailCache(ref.watch(storageServiceProvider));
  } catch (_) {
    // Snapshot persistence is optional; a catalogue provider can still serve
    // Home before storage is attached (or when initialization has failed).
    return HomeRailCache(null);
  }
});

/// These are public catalogue shelves, not account-owned history. Partition
/// native snapshots by the active discovery policy as well as by source.
String homeRailScope(AnimeWitcherProvider source) =>
    source is AnimeWitcherNativeProvider && source.hidesEcchiInDiscovery
    ? '${source.packageName}:hide-ecchi'
    : source.packageName;

final homeRailScopeProvider = Provider.autoDispose.family<String, AnimeWitcherProvider>((ref, source) {
  if (source is AnimeWitcherNativeProvider) ref.watch(accountDataRevisionProvider);
  return homeRailScope(source);
});

List<MultimediaItem> readHomeCards(Object? value) => [
  if (value is List)
    for (final item in value)
      if (item is Map<String, dynamic>) MultimediaItem.fromJson(item),
];

/// Best-effort persistence; no network work or asynchronous read on first
/// paint. Serialize writes per key so a slow write cannot resurrect old data.
class HomeRailCache {
  HomeRailCache(this._storage);

  final StorageService? _storage;
  final _pending = <String, (String?, Future<void>)>{};

  String? readSerialized(String key) {
    try {
      return _pending.containsKey(key)
          ? _pending[key]!.$1
          : _storage?.getString(key);
    } catch (_) {
      return null;
    }
  }

  T? read<T>(String key, T? Function(Object? json) decode) {
    try {
      final raw = readSerialized(key);
      if (raw != null && raw.isNotEmpty) return decode(jsonDecode(raw));
    } catch (_) {
      // Malformed or unavailable storage only costs the warm paint.
    }
    return null;
  }

  void write(String key, Object? snapshot) {
    final storage = _storage;
    if (storage == null) return;
    try {
      final encoded = snapshot == null ? null : jsonEncode(snapshot);
      final queued = _pending[key];
      if (queued != null && queued.$1 == encoded) return;
      Future<void> persist() async {
        try {
          if (storage.getString(key) == encoded) return;
        } catch (_) {
          // Replace a malformed old value.
        }
        try {
          await storage.setString(key, encoded);
        } catch (_) {
          // A storage failure must not prevent live data from being painted.
        }
      }

      final write = queued == null ? persist() : queued.$2.then((_) => persist());
      _pending[key] = (encoded, write);
      unawaited(write.whenComplete(() {
        if (identical(_pending[key]?.$2, write)) _pending.remove(key);
      }));
    } catch (_) {
      // Unserializable optional cache data must not fail the request.
    }
  }
}
